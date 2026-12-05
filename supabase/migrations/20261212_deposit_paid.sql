-- Booking Commission counts in the Quarter the couple pays the deposit.
-- Before: a booking report settled in the quarter of the couple's first click. Now:
--   * the vendor reports the booking (service, price ex GST, deposit due date): it is "deposit pending", no quarter yet;
--   * when the deposit is paid the vendor confirms the date it was paid: the booking counts in the Quarter of that date;
--   * it is flagged late if confirmed more than 14 days after that Quarter ended, and then settles in the Quarter it was confirmed;
--   * a deposit reminder is sent on the due date (deposit_reminders_due / mark_deposits_reminded, called by an edge function).
-- After the agreement's end date a deposit can only be confirmed as paid on or before the end date (clause 11.4).
-- Depends on 20261209 and 20261211.

alter table public.vendor_bookings add column if not exists deposit_paid_date date;
alter table public.vendor_bookings add column if not exists deposit_reminded_at timestamptz;
alter table public.vendor_bookings alter column settles_quarter drop not null;
alter table public.vendor_booking_history add column if not exists deposit_paid_date date;
alter table public.vendor_booking_history drop constraint if exists vendor_booking_history_action_check;
alter table public.vendor_booking_history add constraint vendor_booking_history_action_check
  check (action in ('reported', 'edited', 'withdrawn', 'reinstated', 'deposit_paid', 'deposit_cleared'));

-- bookings reported under the old rule have no paid date yet: they become "deposit pending" until the vendor confirms
update public.vendor_bookings set settles_quarter = null, late = false where deposit_paid_date is null;

-- which Quarter a paid deposit counts in, and whether that makes it late
create or replace function public.booking_quarter_for(p_paid date, p_now timestamptz default now()) returns table (settles date, late boolean)
language sql immutable as $$
  select case when p_now > (date_trunc('quarter', p_paid) + interval '3 months' + interval '14 days') then date_trunc('quarter', p_now)::date
              else date_trunc('quarter', p_paid)::date end,
         p_now > (date_trunc('quarter', p_paid) + interval '3 months' + interval '14 days');
$$;

-- ── reads ────────────────────────────────────────────────────────────────────────────────────────────────────────
drop function if exists public.vendor_bookings();
create function public.vendor_bookings()
returns table (couple_ref text, service text, vendor_fee_cents integer, commission_cents integer, status text, late boolean,
               settles_quarter date, reported_at timestamptz, updated_at timestamptz, edits bigint, deposit_due_date date, deposit_paid_date date)
language sql stable security definer set search_path = public as $$
  select b.couple_ref, b.service, b.vendor_fee_cents, b.commission_cents, b.status, b.late, b.settles_quarter, b.reported_at, b.updated_at,
         (select count(*) - 1 from public.vendor_booking_history h where h.booking_id = b.id and h.action in ('reported', 'edited', 'withdrawn', 'reinstated')),
         b.deposit_due_date, b.deposit_paid_date
  from public.vendor_bookings b join public.partners p on p.id = b.partner_id
  where p.user_id = auth.uid() and public.vendor_click_list_access()
  order by b.updated_at desc;
$$;
drop function if exists public.vendor_booking_history_for(text);
create function public.vendor_booking_history_for(p_couple_ref text)
returns table (at timestamptz, action text, service text, vendor_fee_cents integer, commission_cents integer, status text, deposit_due_date date, deposit_paid_date date)
language sql stable security definer set search_path = public as $$
  select h.at, h.action, h.service, h.vendor_fee_cents, h.commission_cents, h.status, h.deposit_due_date, h.deposit_paid_date
  from public.vendor_booking_history h join public.vendor_bookings b on b.id = h.booking_id join public.partners p on p.id = b.partner_id
  where p.user_id = auth.uid() and public.vendor_click_list_access() and b.couple_ref = p_couple_ref
  order by h.id desc;
$$;
drop function if exists public.admin_vendor_bookings();
create function public.admin_vendor_bookings()
returns table (booking_id uuid, partner_id uuid, partner_name text, couple_ref text, service text, vendor_fee_cents integer,
               commission_cents integer, status text, late boolean, click_quarter date, settles_quarter date,
               reported_at timestamptz, updated_at timestamptz, edits bigint, deposit_due_date date, deposit_paid_date date)
language sql stable security definer set search_path = public as $$
  select b.id, b.partner_id, p.name, b.couple_ref, b.service, b.vendor_fee_cents, b.commission_cents, b.status, b.late,
         b.click_quarter, b.settles_quarter, b.reported_at, b.updated_at,
         (select count(*) - 1 from public.vendor_booking_history h where h.booking_id = b.id and h.action in ('reported', 'edited', 'withdrawn', 'reinstated')),
         b.deposit_due_date, b.deposit_paid_date
  from public.vendor_bookings b join public.partners p on p.id = b.partner_id
  where public.is_admin() order by b.settles_quarter desc nulls first, b.updated_at desc;
$$;
drop function if exists public.admin_booking_history(uuid);
create function public.admin_booking_history(p_booking uuid)
returns table (at timestamptz, action text, service text, vendor_fee_cents integer, commission_cents integer, status text, deposit_due_date date, deposit_paid_date date)
language sql stable security definer set search_path = public as $$
  select h.at, h.action, h.service, h.vendor_fee_cents, h.commission_cents, h.status, h.deposit_due_date, h.deposit_paid_date
  from public.vendor_booking_history h where public.is_admin() and h.booking_id = p_booking order by h.id desc;
$$;

-- ── report / edit a booking: no Quarter yet (that comes when the deposit is paid) ────────────────────────────────
create or replace function public.vendor_set_booking(p_couple_ref text, p_service text, p_fee_cents integer, p_deposit_due date)
returns jsonb language plpgsql security definer set search_path = public as $$
declare p public.partners; first_click timestamptz; b public.vendor_bookings; c integer; act text;
        today date := (now() at time zone 'Australia/Brisbane')::date;
begin
  if auth.uid() is null or not public.vendor_click_list_access() then return jsonb_build_object('error', 'not_allowed'); end if;
  select * into p from public.partners where user_id = auth.uid();
  if p_service not in ('celebrancy_package', 'standalone_mc') then return jsonb_build_object('error', 'bad_service'); end if;
  if p_fee_cents is null or p_fee_cents < 100 or p_fee_cents > 50000000 then return jsonb_build_object('error', 'bad_fee'); end if;
  if p_deposit_due is null or p_deposit_due < date '2020-01-01' or p_deposit_due > today + 1100 then return jsonb_build_object('error', 'bad_deposit_date'); end if;
  if p.agreement_end_date is not null and today >= p.agreement_end_date and p_deposit_due > p.agreement_end_date then
    return jsonb_build_object('error', 'after_end_date'); end if;
  select min(vc.clicked_at) into first_click from public.vendor_clicks vc
   where vc.vendor_id = p.vendor_id and vc.user_id is not null and not vc.is_bot
     and left(md5(vc.user_id::text || ':' || vc.vendor_id::text), 10) = p_couple_ref;
  if first_click is null then return jsonb_build_object('error', 'unknown_couple'); end if;
  c := public.vendor_booking_commission(p_fee_cents);
  select * into b from public.vendor_bookings where partner_id = p.id and couple_ref = p_couple_ref;
  if b.id is null then
    insert into public.vendor_bookings (partner_id, couple_ref, service, vendor_fee_cents, commission_cents, click_quarter, settles_quarter, late, deposit_due_date)
      values (p.id, p_couple_ref, p_service, p_fee_cents, c, date_trunc('quarter', first_click)::date, null, false, p_deposit_due) returning * into b;
    act := 'reported';
  else
    act := case when b.status = 'withdrawn' then 'reinstated' else 'edited' end;
    update public.vendor_bookings set service = p_service, vendor_fee_cents = p_fee_cents, commission_cents = c, status = 'active',
           deposit_due_date = p_deposit_due,
           deposit_reminded_at = case when p_deposit_due is distinct from b.deposit_due_date then null else b.deposit_reminded_at end,
           updated_at = now() where id = b.id returning * into b;
  end if;
  insert into public.vendor_booking_history (booking_id, actor, action, service, vendor_fee_cents, commission_cents, status, deposit_due_date, deposit_paid_date)
    values (b.id, auth.uid(), act, b.service, b.vendor_fee_cents, b.commission_cents, b.status, b.deposit_due_date, b.deposit_paid_date);
  perform public.audit_write('booking.' || act, p.id, jsonb_build_object('couple_ref', p_couple_ref, 'service', b.service,
          'fee_cents', b.vendor_fee_cents, 'commission_cents', b.commission_cents, 'deposit_due', b.deposit_due_date));
  return jsonb_build_object('ok', true, 'commission_cents', c, 'late', b.late, 'settles_quarter', b.settles_quarter);
end $$;

-- ── confirm that the deposit was paid (or clear it by passing null) ──────────────────────────────────────────────
create or replace function public.vendor_confirm_deposit(p_couple_ref text, p_paid date)
returns jsonb language plpgsql security definer set search_path = public as $$
declare p public.partners; b public.vendor_bookings; first_click timestamptz; q record; act text;
        today date := (now() at time zone 'Australia/Brisbane')::date;
begin
  if auth.uid() is null or not public.vendor_click_list_access() then return jsonb_build_object('error', 'not_allowed'); end if;
  select * into p from public.partners where user_id = auth.uid();
  select * into b from public.vendor_bookings where partner_id = p.id and couple_ref = p_couple_ref and status = 'active';
  if b.id is null then return jsonb_build_object('error', 'no_booking'); end if;
  if p_paid is null then
    update public.vendor_bookings set deposit_paid_date = null, settles_quarter = null, late = false, updated_at = now() where id = b.id returning * into b;
    act := 'deposit_cleared';
  else
    select min(vc.clicked_at) into first_click from public.vendor_clicks vc
     where vc.vendor_id = p.vendor_id and vc.user_id is not null and not vc.is_bot
       and left(md5(vc.user_id::text || ':' || vc.vendor_id::text), 10) = p_couple_ref;
    if p_paid > today or p_paid < (first_click at time zone 'Australia/Brisbane')::date then return jsonb_build_object('error', 'bad_paid_date'); end if;
    if p.agreement_end_date is not null and p_paid > p.agreement_end_date then return jsonb_build_object('error', 'after_end_date'); end if;
    select * into q from public.booking_quarter_for(p_paid);
    update public.vendor_bookings set deposit_paid_date = p_paid, settles_quarter = q.settles, late = q.late, updated_at = now() where id = b.id returning * into b;
    act := 'deposit_paid';
  end if;
  insert into public.vendor_booking_history (booking_id, actor, action, service, vendor_fee_cents, commission_cents, status, deposit_due_date, deposit_paid_date)
    values (b.id, auth.uid(), act, b.service, b.vendor_fee_cents, b.commission_cents, b.status, b.deposit_due_date, b.deposit_paid_date);
  perform public.audit_write('booking.' || act, p.id, jsonb_build_object('couple_ref', p_couple_ref, 'paid', b.deposit_paid_date,
          'settles_quarter', b.settles_quarter, 'late', b.late));
  return jsonb_build_object('ok', true, 'settles_quarter', b.settles_quarter, 'late', b.late);
end $$;

create or replace function public.vendor_withdraw_booking(p_couple_ref text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare p public.partners; b public.vendor_bookings;
begin
  if auth.uid() is null or not public.vendor_click_list_access() then return jsonb_build_object('error', 'not_allowed'); end if;
  select * into p from public.partners where user_id = auth.uid();
  select * into b from public.vendor_bookings where partner_id = p.id and couple_ref = p_couple_ref and status = 'active';
  if b.id is null then return jsonb_build_object('error', 'no_booking'); end if;
  update public.vendor_bookings set status = 'withdrawn', updated_at = now() where id = b.id;
  insert into public.vendor_booking_history (booking_id, actor, action, service, vendor_fee_cents, commission_cents, status, deposit_due_date, deposit_paid_date)
    values (b.id, auth.uid(), 'withdrawn', b.service, b.vendor_fee_cents, b.commission_cents, 'withdrawn', b.deposit_due_date, b.deposit_paid_date);
  perform public.audit_write('booking.withdrawn', p.id, jsonb_build_object('couple_ref', p_couple_ref, 'fee_cents', b.vendor_fee_cents));
  return jsonb_build_object('ok', true);
end $$;

-- ── deposit reminders: one email per vendor on the day a deposit falls due (sent by the send-deposit-reminders edge function) ──
-- Service role only. Lists active, unpaid bookings whose due date has arrived and that have not been reminded yet.
create or replace function public.deposit_reminders_due()
returns table (booking_id uuid, partner_id uuid, partner_name text, contact_email text, user_id uuid, couple_ref text, first_names text,
               service text, vendor_fee_cents integer, deposit_due_date date)
language sql stable security definer set search_path = public as $$
  select b.id, p.id, p.name, p.contact_email, p.user_id, b.couple_ref,
         (select nullif(concat_ws(' & ', nullif(split_part(btrim(coalesce(ev.data->>'partner1', '')), ' ', 1), ''),
                                         nullif(split_part(btrim(coalesce(ev.data->>'partner2', '')), ' ', 1), '')), '')
            from public.vendor_clicks c left join public.planner_data ev on ev.user_id = c.user_id and ev.section = 'event'
           where c.vendor_id = p.vendor_id and c.user_id is not null and left(md5(c.user_id::text || ':' || c.vendor_id::text), 10) = b.couple_ref limit 1),
         b.service, b.vendor_fee_cents, b.deposit_due_date
  from public.vendor_bookings b join public.partners p on p.id = b.partner_id
  where b.status = 'active' and b.deposit_paid_date is null and b.deposit_reminded_at is null
    and b.deposit_due_date <= (now() at time zone 'Australia/Brisbane')::date
    and public.partner_agreement_live(p.id)
  order by p.id, b.deposit_due_date;
$$;
create or replace function public.mark_deposits_reminded(p_booking_ids uuid[]) returns void
language sql security definer set search_path = public as $$
  update public.vendor_bookings set deposit_reminded_at = now() where id = any(p_booking_ids);
$$;

revoke all on function public.booking_quarter_for(date, timestamptz), public.vendor_bookings(), public.vendor_booking_history_for(text),
  public.admin_vendor_bookings(), public.admin_booking_history(uuid), public.vendor_set_booking(text, text, integer, date),
  public.vendor_confirm_deposit(text, date), public.vendor_withdraw_booking(text), public.deposit_reminders_due(), public.mark_deposits_reminded(uuid[]) from public, anon, authenticated;
grant execute on function public.vendor_bookings(), public.vendor_booking_history_for(text), public.admin_vendor_bookings(),
  public.admin_booking_history(uuid), public.vendor_set_booking(text, text, integer, date), public.vendor_confirm_deposit(text, date),
  public.vendor_withdraw_booking(text) to authenticated;
grant execute on function public.booking_quarter_for(date, timestamptz) to authenticated;   -- pure calculation, no data
grant execute on function public.booking_quarter_for(date, timestamptz), public.deposit_reminders_due(), public.mark_deposits_reminded(uuid[]) to service_role;
