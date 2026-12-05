-- Step 6: booking reports and the 5% Booking Commission (Storyline Ceremonies pays Union Vault on bookings that came
-- through Union Vault). The vendor ticks "Booked" on a Click List couple and enters the service and the price paid
-- (Vendor Fee, ex GST, excluding add-ons); the 5% is calculated here, not in the browser.
-- Depends on: 20261206/20261207 (audit_write, forbid_change, is_admin) and the vendors repo's 20261208 (couple_ref).
-- One booking per couple per vendor. Every change is kept in vendor_booking_history (append-only) and audit_log.
-- Late reports: a booking is assigned to the quarter of the couple's first click. If it is reported more than 14 days
-- after that quarter ended, it is flagged late and settles in the quarter it was reported instead.

create table if not exists public.vendor_bookings (
  id                uuid primary key default gen_random_uuid(),
  partner_id        uuid not null references public.partners(id),
  couple_ref        text not null,
  service           text not null check (service in ('celebrancy_package', 'standalone_mc')),
  vendor_fee_cents  integer not null check (vendor_fee_cents between 100 and 50000000),
  commission_rate   numeric(5,4) not null default 0.05,
  commission_cents  integer not null,
  status            text not null default 'active' check (status in ('active', 'withdrawn')),
  click_quarter     date not null,
  settles_quarter   date not null,
  late              boolean not null default false,
  reported_at       timestamptz not null default now(),
  updated_at        timestamptz not null default now(),
  unique (partner_id, couple_ref)
);
create table if not exists public.vendor_booking_history (
  id                bigint generated always as identity primary key,
  booking_id        uuid not null references public.vendor_bookings(id),
  at                timestamptz not null default now(),
  actor             uuid,
  action            text not null check (action in ('reported', 'edited', 'withdrawn', 'reinstated')),
  service           text not null,
  vendor_fee_cents  integer not null,
  commission_cents  integer not null,
  status            text not null
);
drop trigger if exists vbh_ro on public.vendor_booking_history;
create trigger vbh_ro before update or delete on public.vendor_booking_history for each row execute function public.forbid_change();
drop trigger if exists vbh_ro_t on public.vendor_booking_history;
create trigger vbh_ro_t before truncate on public.vendor_booking_history for each statement execute function public.forbid_change();
alter table public.vendor_bookings enable row level security;
alter table public.vendor_booking_history enable row level security;
revoke all on public.vendor_bookings, public.vendor_booking_history from anon, authenticated;   -- reached only through the functions below

create or replace function public.vendor_booking_commission(p_fee_cents integer) returns integer
language sql immutable as $$ select round(p_fee_cents * 0.05)::integer $$;

-- the vendor's own bookings
create or replace function public.vendor_bookings()
returns table (couple_ref text, service text, vendor_fee_cents integer, commission_cents integer, status text,
               late boolean, settles_quarter date, reported_at timestamptz, updated_at timestamptz, edits bigint)
language sql stable security definer set search_path = public as $$
  select b.couple_ref, b.service, b.vendor_fee_cents, b.commission_cents, b.status, b.late, b.settles_quarter, b.reported_at, b.updated_at,
         (select count(*) - 1 from public.vendor_booking_history h where h.booking_id = b.id)
  from public.vendor_bookings b join public.partners p on p.id = b.partner_id
  where p.user_id = auth.uid() and public.vendor_click_list_access()
  order by b.updated_at desc;
$$;

create or replace function public.vendor_booking_history_for(p_couple_ref text)
returns table (at timestamptz, action text, service text, vendor_fee_cents integer, commission_cents integer, status text)
language sql stable security definer set search_path = public as $$
  select h.at, h.action, h.service, h.vendor_fee_cents, h.commission_cents, h.status
  from public.vendor_booking_history h join public.vendor_bookings b on b.id = h.booking_id join public.partners p on p.id = b.partner_id
  where p.user_id = auth.uid() and public.vendor_click_list_access() and b.couple_ref = p_couple_ref
  order by h.id desc;
$$;

-- report or edit a booking (also reinstates a withdrawn one)
create or replace function public.vendor_set_booking(p_couple_ref text, p_service text, p_fee_cents integer)
returns jsonb language plpgsql security definer set search_path = public as $$
declare p public.partners; first_click timestamptz; cq date; sq date; b public.vendor_bookings; c integer; act text;
begin
  if auth.uid() is null or not public.vendor_click_list_access() then return jsonb_build_object('error', 'not_allowed'); end if;
  select * into p from public.partners where user_id = auth.uid();
  if p_service not in ('celebrancy_package', 'standalone_mc') then return jsonb_build_object('error', 'bad_service'); end if;
  if p_fee_cents is null or p_fee_cents < 100 or p_fee_cents > 50000000 then return jsonb_build_object('error', 'bad_fee'); end if;
  select min(vc.clicked_at) into first_click from public.vendor_clicks vc
   where vc.vendor_id = p.vendor_id and vc.user_id is not null and not vc.is_bot
     and left(md5(vc.user_id::text || ':' || vc.vendor_id::text), 10) = p_couple_ref;
  if first_click is null then return jsonb_build_object('error', 'unknown_couple'); end if;
  c := public.vendor_booking_commission(p_fee_cents);
  select * into b from public.vendor_bookings where partner_id = p.id and couple_ref = p_couple_ref;
  if b.id is null then
    cq := date_trunc('quarter', first_click)::date;
    sq := case when now() > (cq + interval '3 months' + interval '14 days') then date_trunc('quarter', now())::date else cq end;
    insert into public.vendor_bookings (partner_id, couple_ref, service, vendor_fee_cents, commission_cents, click_quarter, settles_quarter, late)
      values (p.id, p_couple_ref, p_service, p_fee_cents, c, cq, sq, sq <> cq) returning * into b;
    act := 'reported';
  else
    act := case when b.status = 'withdrawn' then 'reinstated' else 'edited' end;
    update public.vendor_bookings set service = p_service, vendor_fee_cents = p_fee_cents, commission_cents = c, status = 'active', updated_at = now()
      where id = b.id returning * into b;
  end if;
  insert into public.vendor_booking_history (booking_id, actor, action, service, vendor_fee_cents, commission_cents, status)
    values (b.id, auth.uid(), act, b.service, b.vendor_fee_cents, b.commission_cents, b.status);
  perform public.audit_write('booking.' || act, p.id, jsonb_build_object('couple_ref', p_couple_ref, 'service', b.service,
          'fee_cents', b.vendor_fee_cents, 'commission_cents', b.commission_cents, 'late', b.late));
  return jsonb_build_object('ok', true, 'commission_cents', c, 'late', b.late, 'settles_quarter', b.settles_quarter);
end $$;

-- un-tick "Booked": kept on record as withdrawn, never deleted
create or replace function public.vendor_withdraw_booking(p_couple_ref text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare p public.partners; b public.vendor_bookings;
begin
  if auth.uid() is null or not public.vendor_click_list_access() then return jsonb_build_object('error', 'not_allowed'); end if;
  select * into p from public.partners where user_id = auth.uid();
  select * into b from public.vendor_bookings where partner_id = p.id and couple_ref = p_couple_ref and status = 'active';
  if b.id is null then return jsonb_build_object('error', 'no_booking'); end if;
  update public.vendor_bookings set status = 'withdrawn', updated_at = now() where id = b.id;
  insert into public.vendor_booking_history (booking_id, actor, action, service, vendor_fee_cents, commission_cents, status)
    values (b.id, auth.uid(), 'withdrawn', b.service, b.vendor_fee_cents, b.commission_cents, 'withdrawn');
  perform public.audit_write('booking.withdrawn', p.id, jsonb_build_object('couple_ref', p_couple_ref, 'fee_cents', b.vendor_fee_cents));
  return jsonb_build_object('ok', true);
end $$;

-- admin: every partner's bookings, with commission owed per settlement quarter
create or replace function public.admin_vendor_bookings()
returns table (booking_id uuid, partner_id uuid, partner_name text, couple_ref text, service text, vendor_fee_cents integer,
               commission_cents integer, status text, late boolean, click_quarter date, settles_quarter date,
               reported_at timestamptz, updated_at timestamptz, edits bigint)
language sql stable security definer set search_path = public as $$
  select b.id, b.partner_id, p.name, b.couple_ref, b.service, b.vendor_fee_cents, b.commission_cents, b.status, b.late,
         b.click_quarter, b.settles_quarter, b.reported_at, b.updated_at,
         (select count(*) - 1 from public.vendor_booking_history h where h.booking_id = b.id)
  from public.vendor_bookings b join public.partners p on p.id = b.partner_id
  where public.is_admin() order by b.settles_quarter desc, b.updated_at desc;
$$;
create or replace function public.admin_booking_history(p_booking uuid)
returns table (at timestamptz, action text, service text, vendor_fee_cents integer, commission_cents integer, status text)
language sql stable security definer set search_path = public as $$
  select h.at, h.action, h.service, h.vendor_fee_cents, h.commission_cents, h.status
  from public.vendor_booking_history h where public.is_admin() and h.booking_id = p_booking order by h.id desc;
$$;

revoke all on function public.vendor_booking_commission(integer), public.vendor_bookings(), public.vendor_booking_history_for(text),
  public.vendor_set_booking(text, text, integer), public.vendor_withdraw_booking(text), public.admin_vendor_bookings(),
  public.admin_booking_history(uuid) from public, anon;
grant execute on function public.vendor_bookings(), public.vendor_booking_history_for(text), public.vendor_set_booking(text, text, integer),
  public.vendor_withdraw_booking(text), public.admin_vendor_bookings(), public.admin_booking_history(uuid) to authenticated;
