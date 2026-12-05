-- Ending an agreement (30 days' written notice, clause 11.2) and the deposit due date on booking reports.
-- Depends on 20261206-20261210 and the vendors repo's 20261208. Ships together with the portal screens.
--
-- WHAT "ENDED" MEANS (clauses 11.4 / 11.5), all automatic once the end date arrives:
--   * no new referral attributions (claim_referral) and no new Referral Commission (affiliate_record_payment);
--   * the "featured partner" label and the "What <vendor> sees" note come off the listing, and no new clicks are shared;
--   * statements, payouts and the Click List stay readable up to the end date until the final settlement is paid;
--   * a booking can still be reported after the end date only if its deposit was due on or before the end date.

alter table public.partners add column if not exists notice_given_at timestamptz;
alter table public.partners add column if not exists notice_given_by text check (notice_given_by in ('partner', 'union_vault'));
alter table public.partners add column if not exists agreement_end_date date;
alter table public.partners add column if not exists notice_email_sent_at timestamptz;

-- status: 'active' becomes 'ended' on the end date
create or replace function public.partner_agreement_status(p_partner uuid) returns text
language plpgsql stable security definer set search_path = public as $$
declare t uuid := public.current_terms_id(p_partner); p boolean; u boolean; e date;
begin
  if t is null then return 'not_accepted'; end if;
  select coalesce(bool_or(party = 'partner'), false), coalesce(bool_or(party = 'union_vault'), false) into p, u
    from public.agreement_confirmations where partner_id = p_partner and terms_id = t;
  if p and u then
    select agreement_end_date into e from public.partners where id = p_partner;
    return case when e is not null and e <= (now() at time zone 'Australia/Brisbane')::date then 'ended' else 'active' end;
  end if;
  return case when p then 'partner_confirmed' when u then 'union_vault_confirmed' else 'not_accepted' end;
end $$;

-- existing gates (payouts, statements, Click List read access) keep working through the final settlement
create or replace function public.partner_has_accepted_current_terms(p_partner uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select public.partner_agreement_status(p_partner) in ('active', 'ended');
$$;
-- "live" = the agreement is running now (not ended): featured label, shared details, new attribution, new commission
create or replace function public.partner_agreement_live(p_partner uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select public.partner_agreement_status(p_partner) = 'active';
$$;
revoke all on function public.partner_agreement_live(uuid) from public, anon;
grant execute on function public.partner_agreement_live(uuid) to authenticated;

-- give notice: partner for itself, or admin on behalf of Union Vault. End date = 30 days after today (Brisbane).
create or replace function public.give_notice(p_partner uuid default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.partners; who text; d date := (now() at time zone 'Australia/Brisbane')::date + 30;
begin
  if p_partner is not null then
    if not public.is_admin() then return jsonb_build_object('ok', false, 'error', 'admin_only'); end if;
    select * into p from public.partners where id = p_partner; who := 'union_vault';
  else
    select * into p from public.partners where user_id = auth.uid() and active; who := 'partner';
  end if;
  if p.id is null then return jsonb_build_object('ok', false, 'error', 'not_a_partner'); end if;
  if p.notice_given_at is not null then return jsonb_build_object('ok', false, 'error', 'already_given', 'end_date', p.agreement_end_date); end if;
  if public.partner_agreement_status(p.id) <> 'active' then return jsonb_build_object('ok', false, 'error', 'not_active'); end if;
  update public.partners set notice_given_at = now(), notice_given_by = who, agreement_end_date = d where id = p.id;
  perform public.audit_write('agreement.notice_given', p.id, jsonb_build_object('by', who, 'end_date', d));
  return jsonb_build_object('ok', true, 'by', who, 'end_date', d, 'partner_id', p.id);
end $$;
revoke all on function public.give_notice(uuid) from public, anon;
grant execute on function public.give_notice(uuid) to authenticated;

-- the portal reads the notice state from here
create or replace function public.my_agreement() returns jsonb language plpgsql stable security definer set search_path = public as $$
declare pid uuid; t public.partner_terms; p public.partners;
begin
  select * into p from public.partners where user_id = auth.uid();
  if p.id is null then return null; end if; pid := p.id;
  select * into t from public.partner_terms where id = public.current_terms_id(pid);
  if not found then return jsonb_build_object('status', 'not_accepted', 'terms', null); end if;
  return jsonb_build_object('status', public.partner_agreement_status(pid), 'started_at', public.partner_agreement_started_at(pid),
    'notice_given_at', p.notice_given_at, 'notice_given_by', p.notice_given_by, 'end_date', p.agreement_end_date,
    'terms', jsonb_build_object('id', t.id, 'version', t.version, 'title', t.title, 'body_md', t.body_md, 'effective_from', t.effective_from),
    'partner_confirmed_at', (select confirmed_at from public.agreement_confirmations where partner_id = pid and terms_id = t.id and party = 'partner'),
    'partner_signed_name', (select signed_name from public.agreement_confirmations where partner_id = pid and terms_id = t.id and party = 'partner'),
    'union_vault_confirmed_at', (select confirmed_at from public.agreement_confirmations where partner_id = pid and terms_id = t.id and party = 'union_vault'),
    'union_vault_signed_name', (select signed_name from public.agreement_confirmations where partner_id = pid and terms_id = t.id and party = 'union_vault'));
end $$;

drop function if exists public.admin_agreements();
create function public.admin_agreements() returns table (partner_id uuid, name text, terms_id uuid, version text, status text, started_at timestamptz,
  partner_confirmed_at timestamptz, union_vault_confirmed_at timestamptz, notice_given_at timestamptz, notice_given_by text, end_date date)
language sql stable security definer set search_path = public as $$
  select p.id, p.name, t.id, t.version, public.partner_agreement_status(p.id), public.partner_agreement_started_at(p.id),
         (select c.confirmed_at from public.agreement_confirmations c where c.partner_id = p.id and c.terms_id = t.id and c.party = 'partner'),
         (select c.confirmed_at from public.agreement_confirmations c where c.partner_id = p.id and c.terms_id = t.id and c.party = 'union_vault'),
         p.notice_given_at, p.notice_given_by, p.agreement_end_date
  from public.partners p left join public.partner_terms t on t.id = public.current_terms_id(p.id)
  where public.is_admin() order by p.name;
$$;
revoke all on function public.admin_agreements() from public, anon;
grant execute on function public.admin_agreements() to authenticated;

-- the email function (service role) reads the notice to send it
create or replace function public.notice_for_email(p_partner uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('name', p.name, 'contact_email', p.contact_email, 'user_id', p.user_id, 'by', p.notice_given_by,
         'given_at', p.notice_given_at, 'end_date', p.agreement_end_date, 'email_sent_at', p.notice_email_sent_at)
  from public.partners p where p.id = p_partner and p.notice_given_at is not null;
$$;
revoke all on function public.notice_for_email(uuid) from public, anon, authenticated;

-- ── automatic consequences ───────────────────────────────────────────────────────────────────────────────────────
do $$
declare src text;
begin
  -- no new referral attribution once the agreement has ended
  select pg_get_functiondef('public.claim_referral(text,timestamptz)'::regprocedure) into src;
  if src not like '%agreement_end_date%' then
    src := replace(src, E'where code = lower(btrim(coalesce(p_code, ''''))) and active;',
      E'where code = lower(btrim(coalesce(p_code, ''''))) and active\n    and (agreement_end_date is null or agreement_end_date > (now() at time zone ''Australia/Brisbane'')::date);');
    execute src;
  end if;
  -- no new Referral Commission on payments collected after the end date (refunds still reverse)
  select pg_get_functiondef('public.affiliate_record_payment(text,text,text,text,bigint,bigint,timestamptz,text,bigint,integer)'::regprocedure) into src;
  if src not like '%agreement_ended%' then
    src := replace(src, E'  if pt.rate is null then return jsonb_build_object(''status'', ''no_rate''); end if;',
      E'  if pt.agreement_end_date is not null and (p_occurred_at at time zone ''Australia/Brisbane'')::date > pt.agreement_end_date then return jsonb_build_object(''status'', ''agreement_ended''); end if;\n  if pt.rate is null then return jsonb_build_object(''status'', ''no_rate''); end if;');
    execute src;
  end if;
  -- the featured label / "What <vendor> sees" note and the shared details stop at the end date
  select pg_get_functiondef('public.recommended_vendors()'::regprocedure) into src;
  if src like '%partner_has_accepted_current_terms%' then
    execute replace(src, 'public.partner_has_accepted_current_terms(p.id)', 'public.partner_agreement_live(p.id)');
  end if;
  -- the Click List shows no clicks made after the end date
  select pg_get_functiondef('public.vendor_click_list(integer)'::regprocedure) into src;
  if src not like '%agreement_end_date%' then
    execute replace(src, 'and c.user_id is not null and not c.is_bot',
      'and c.user_id is not null and not c.is_bot and (p.agreement_end_date is null or c.clicked_at < (p.agreement_end_date + 1))');
  end if;
end $$;

-- ── deposit due date on booking reports ──────────────────────────────────────────────────────────────────────────
alter table public.vendor_bookings add column if not exists deposit_due_date date;
alter table public.vendor_booking_history add column if not exists deposit_due_date date;

drop function if exists public.vendor_bookings();
create function public.vendor_bookings()
returns table (couple_ref text, service text, vendor_fee_cents integer, commission_cents integer, status text, late boolean,
               settles_quarter date, reported_at timestamptz, updated_at timestamptz, edits bigint, deposit_due_date date)
language sql stable security definer set search_path = public as $$
  select b.couple_ref, b.service, b.vendor_fee_cents, b.commission_cents, b.status, b.late, b.settles_quarter, b.reported_at, b.updated_at,
         (select count(*) - 1 from public.vendor_booking_history h where h.booking_id = b.id), b.deposit_due_date
  from public.vendor_bookings b join public.partners p on p.id = b.partner_id
  where p.user_id = auth.uid() and public.vendor_click_list_access()
  order by b.updated_at desc;
$$;
drop function if exists public.vendor_booking_history_for(text);
create function public.vendor_booking_history_for(p_couple_ref text)
returns table (at timestamptz, action text, service text, vendor_fee_cents integer, commission_cents integer, status text, deposit_due_date date)
language sql stable security definer set search_path = public as $$
  select h.at, h.action, h.service, h.vendor_fee_cents, h.commission_cents, h.status, h.deposit_due_date
  from public.vendor_booking_history h join public.vendor_bookings b on b.id = h.booking_id join public.partners p on p.id = b.partner_id
  where p.user_id = auth.uid() and public.vendor_click_list_access() and b.couple_ref = p_couple_ref
  order by h.id desc;
$$;
drop function if exists public.admin_vendor_bookings();
create function public.admin_vendor_bookings()
returns table (booking_id uuid, partner_id uuid, partner_name text, couple_ref text, service text, vendor_fee_cents integer,
               commission_cents integer, status text, late boolean, click_quarter date, settles_quarter date,
               reported_at timestamptz, updated_at timestamptz, edits bigint, deposit_due_date date)
language sql stable security definer set search_path = public as $$
  select b.id, b.partner_id, p.name, b.couple_ref, b.service, b.vendor_fee_cents, b.commission_cents, b.status, b.late,
         b.click_quarter, b.settles_quarter, b.reported_at, b.updated_at,
         (select count(*) - 1 from public.vendor_booking_history h where h.booking_id = b.id), b.deposit_due_date
  from public.vendor_bookings b join public.partners p on p.id = b.partner_id
  where public.is_admin() order by b.settles_quarter desc, b.updated_at desc;
$$;
drop function if exists public.admin_booking_history(uuid);
create function public.admin_booking_history(p_booking uuid)
returns table (at timestamptz, action text, service text, vendor_fee_cents integer, commission_cents integer, status text, deposit_due_date date)
language sql stable security definer set search_path = public as $$
  select h.at, h.action, h.service, h.vendor_fee_cents, h.commission_cents, h.status, h.deposit_due_date
  from public.vendor_booking_history h where public.is_admin() and h.booking_id = p_booking order by h.id desc;
$$;

drop function if exists public.vendor_set_booking(text, text, integer);
create function public.vendor_set_booking(p_couple_ref text, p_service text, p_fee_cents integer, p_deposit_due date)
returns jsonb language plpgsql security definer set search_path = public as $$
declare p public.partners; first_click timestamptz; cq date; sq date; b public.vendor_bookings; c integer; act text;
        today date := (now() at time zone 'Australia/Brisbane')::date;
begin
  if auth.uid() is null or not public.vendor_click_list_access() then return jsonb_build_object('error', 'not_allowed'); end if;
  select * into p from public.partners where user_id = auth.uid();
  if p_service not in ('celebrancy_package', 'standalone_mc') then return jsonb_build_object('error', 'bad_service'); end if;
  if p_fee_cents is null or p_fee_cents < 100 or p_fee_cents > 50000000 then return jsonb_build_object('error', 'bad_fee'); end if;
  if p_deposit_due is null or p_deposit_due < date '2020-01-01' or p_deposit_due > today + 1100 then return jsonb_build_object('error', 'bad_deposit_date'); end if;
  -- after the end date only bookings whose deposit was due on or before it can still be reported (clause 11.4)
  if p.agreement_end_date is not null and today >= p.agreement_end_date and p_deposit_due > p.agreement_end_date then
    return jsonb_build_object('error', 'after_end_date'); end if;
  select min(vc.clicked_at) into first_click from public.vendor_clicks vc
   where vc.vendor_id = p.vendor_id and vc.user_id is not null and not vc.is_bot
     and left(md5(vc.user_id::text || ':' || vc.vendor_id::text), 10) = p_couple_ref;
  if first_click is null then return jsonb_build_object('error', 'unknown_couple'); end if;
  c := public.vendor_booking_commission(p_fee_cents);
  select * into b from public.vendor_bookings where partner_id = p.id and couple_ref = p_couple_ref;
  if b.id is null then
    cq := date_trunc('quarter', first_click)::date;
    sq := case when now() > (cq + interval '3 months' + interval '14 days') then date_trunc('quarter', now())::date else cq end;
    insert into public.vendor_bookings (partner_id, couple_ref, service, vendor_fee_cents, commission_cents, click_quarter, settles_quarter, late, deposit_due_date)
      values (p.id, p_couple_ref, p_service, p_fee_cents, c, cq, sq, sq <> cq, p_deposit_due) returning * into b;
    act := 'reported';
  else
    act := case when b.status = 'withdrawn' then 'reinstated' else 'edited' end;
    update public.vendor_bookings set service = p_service, vendor_fee_cents = p_fee_cents, commission_cents = c, status = 'active',
           deposit_due_date = p_deposit_due, updated_at = now() where id = b.id returning * into b;
  end if;
  insert into public.vendor_booking_history (booking_id, actor, action, service, vendor_fee_cents, commission_cents, status, deposit_due_date)
    values (b.id, auth.uid(), act, b.service, b.vendor_fee_cents, b.commission_cents, b.status, b.deposit_due_date);
  perform public.audit_write('booking.' || act, p.id, jsonb_build_object('couple_ref', p_couple_ref, 'service', b.service,
          'fee_cents', b.vendor_fee_cents, 'commission_cents', b.commission_cents, 'late', b.late, 'deposit_due', b.deposit_due_date));
  return jsonb_build_object('ok', true, 'commission_cents', c, 'late', b.late, 'settles_quarter', b.settles_quarter);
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
  insert into public.vendor_booking_history (booking_id, actor, action, service, vendor_fee_cents, commission_cents, status, deposit_due_date)
    values (b.id, auth.uid(), 'withdrawn', b.service, b.vendor_fee_cents, b.commission_cents, 'withdrawn', b.deposit_due_date);
  perform public.audit_write('booking.withdrawn', p.id, jsonb_build_object('couple_ref', p_couple_ref, 'fee_cents', b.vendor_fee_cents));
  return jsonb_build_object('ok', true);
end $$;

revoke all on function public.vendor_bookings(), public.vendor_booking_history_for(text), public.admin_vendor_bookings(),
  public.admin_booking_history(uuid), public.vendor_set_booking(text, text, integer, date), public.vendor_withdraw_booking(text) from public, anon;
grant execute on function public.vendor_bookings(), public.vendor_booking_history_for(text), public.admin_vendor_bookings(),
  public.admin_booking_history(uuid), public.vendor_set_booking(text, text, integer, date), public.vendor_withdraw_booking(text) to authenticated;
