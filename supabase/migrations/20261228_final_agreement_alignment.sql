-- Aligns the Vendor Portal with the final agreement (6.1, 7.3, 7.4, 5.3, 8.4(d)). Depends on everything up to 20261227.
--  * 6.1(b): a booking counts only if the couple books SC within 6 months after a Click. The portal stores the first Click time, the Click the
--    window is measured from, and the booking date SC reports; a booking outside the window is flagged, shown to both sides and left off the
--    statement unless an admin approves it.
--  * 6.1 / 7.3: a Deposit counts in the Quarter in which SC confirms it (Brisbane time). There is no "late" any more. The confirmation time is stored.
--    A second one-off reminder goes out after the Quarter ends for deposits still not marked paid.
--  * 5.3 / 6.2: Referral Commission is always 20% of the subscription fee collected excluding GST. No payment-processing fee is ever deducted.
--  * 7.4: statement referral lines carry the plan and the amount collected excluding GST (refunds are their own negative lines).
--  * 8.4(d): SC uploads its invoice for the Referral Commission; the date UV receives it is recorded; UV's 14 days to pay run from the later of
--    the statement date and that date; SC is reminded if it has not arrived 14 days after the statement.
-- Nothing is deleted. Existing columns (including bookings.late, now always false) stay.

-- ── bookings: window, booked date, confirmation time ────────────────────────────────────────────────────────────
alter table public.vendor_bookings add column if not exists booked_date date;
alter table public.vendor_bookings add column if not exists first_click_at timestamptz;
alter table public.vendor_bookings add column if not exists window_click_at timestamptz;
alter table public.vendor_bookings add column if not exists outside_window boolean not null default false;
alter table public.vendor_bookings add column if not exists window_approved_at timestamptz;
alter table public.vendor_bookings add column if not exists window_approved_by uuid;
alter table public.vendor_bookings add column if not exists deposit_confirmed_at timestamptz;
alter table public.vendor_bookings add column if not exists quarter_reminded_for date;
alter table public.vendor_booking_history add column if not exists booked_date date;
-- bookings already reported keep working: the first click is the click window start, nothing is flagged retroactively
update public.vendor_bookings set late = false where late;

-- a Deposit counts in the Quarter in which SC confirms it, in Australia/Brisbane time. (p_paid is kept so existing callers still work.)
create or replace function public.booking_quarter_for(p_paid date, p_now timestamptz default now()) returns table (settles date, late boolean)
language sql immutable as $$
  select date_trunc('quarter', p_now at time zone 'Australia/Brisbane')::date, false;
$$;

-- ── read functions: no "late"; add the window fields ────────────────────────────────────────────────────────────
drop function if exists public.vendor_bookings();
create function public.vendor_bookings()
returns table (couple_ref text, service text, vendor_fee_cents integer, commission_cents integer, status text, settles_quarter date,
               reported_at timestamptz, updated_at timestamptz, edits bigint, deposit_due_date date, deposit_paid_date date,
               booked_date date, outside_window boolean, window_approved boolean, deposit_confirmed_at timestamptz)
language sql stable security definer set search_path = public as $$
  select b.couple_ref, b.service, b.vendor_fee_cents, b.commission_cents, b.status, b.settles_quarter, b.reported_at, b.updated_at,
         (select count(*) - 1 from public.vendor_booking_history h where h.booking_id = b.id and h.action in ('reported', 'edited', 'withdrawn', 'reinstated')),
         b.deposit_due_date, b.deposit_paid_date, b.booked_date, b.outside_window, b.window_approved_at is not null, b.deposit_confirmed_at
  from public.vendor_bookings b join public.partners p on p.id = b.partner_id
  where p.user_id = auth.uid() and public.vendor_click_list_access()
  order by b.updated_at desc;
$$;

drop function if exists public.admin_vendor_bookings();
create function public.admin_vendor_bookings()
returns table (booking_id uuid, partner_id uuid, partner_name text, couple_ref text, service text, vendor_fee_cents integer, commission_cents integer,
               status text, click_quarter date, settles_quarter date, reported_at timestamptz, updated_at timestamptz, edits bigint,
               deposit_due_date date, deposit_paid_date date, booked_date date, first_click_at timestamptz, window_click_at timestamptz,
               outside_window boolean, window_approved_at timestamptz, deposit_confirmed_at timestamptz)
language sql stable security definer set search_path = public as $$
  select b.id, b.partner_id, p.name, b.couple_ref, b.service, b.vendor_fee_cents, b.commission_cents, b.status,
         b.click_quarter, b.settles_quarter, b.reported_at, b.updated_at,
         (select count(*) - 1 from public.vendor_booking_history h where h.booking_id = b.id and h.action in ('reported', 'edited', 'withdrawn', 'reinstated')),
         b.deposit_due_date, b.deposit_paid_date, b.booked_date, b.first_click_at, b.window_click_at, b.outside_window, b.window_approved_at, b.deposit_confirmed_at
  from public.vendor_bookings b join public.partners p on p.id = b.partner_id
  where public.is_admin() order by b.settles_quarter desc nulls first, b.updated_at desc;
$$;

drop function if exists public.admin_booking_history(uuid);
create function public.admin_booking_history(p_booking uuid)
returns table (at timestamptz, action text, service text, vendor_fee_cents integer, commission_cents integer, status text, deposit_due_date date, deposit_paid_date date, booked_date date)
language sql stable security definer set search_path = public as $$
  select h.at, h.action, h.service, h.vendor_fee_cents, h.commission_cents, h.status, h.deposit_due_date, h.deposit_paid_date, h.booked_date
  from public.vendor_booking_history h where public.is_admin() and h.booking_id = p_booking order by h.id desc;
$$;

-- ── report / edit a booking (now with the date the couple booked) ───────────────────────────────────────────────
drop function if exists public.vendor_set_booking(text, text, integer, date);
create or replace function public.vendor_set_booking(p_couple_ref text, p_service text, p_fee_cents integer, p_deposit_due date, p_booked date default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare p public.partners; first_click timestamptz; win_click timestamptz; b public.vendor_bookings; c integer; act text; bd date; outside boolean;
        today date := (now() at time zone 'Australia/Brisbane')::date;
begin
  if auth.uid() is null or not public.vendor_click_list_access() then return jsonb_build_object('error', 'not_allowed'); end if;
  select * into p from public.partners where user_id = auth.uid();
  if p_service not in ('celebrancy_package', 'standalone_mc') then return jsonb_build_object('error', 'bad_service'); end if;
  if p_fee_cents is null or p_fee_cents < 100 or p_fee_cents > 50000000 then return jsonb_build_object('error', 'bad_fee'); end if;
  if p_deposit_due is null or p_deposit_due < date '2020-01-01' or p_deposit_due > today + 1100 then return jsonb_build_object('error', 'bad_deposit_date'); end if;
  if p.agreement_end_date is not null and today >= p.agreement_end_date and p_deposit_due > p.agreement_end_date then
    return jsonb_build_object('error', 'after_end_date'); end if;
  select * into b from public.vendor_bookings where partner_id = p.id and couple_ref = p_couple_ref;
  bd := coalesce(p_booked, b.booked_date);
  if bd is null then return jsonb_build_object('error', 'booked_date_required'); end if;
  if bd < date '2020-01-01' or bd > today then return jsonb_build_object('error', 'bad_booked_date'); end if;
  select min(vc.clicked_at) into first_click from public.vendor_clicks vc
   where vc.vendor_id = p.vendor_id and vc.user_id is not null and not vc.is_bot
     and vc.clicked_at >= public.partner_agreement_started_at(p.id)
     and left(md5(vc.user_id::text || ':' || vc.vendor_id::text), 10) = p_couple_ref;
  if first_click is null then return jsonb_build_object('error', 'unknown_couple'); end if;
  -- the Click the 6 months are measured from: the latest Click on or before the booking date
  select max(vc.clicked_at) into win_click from public.vendor_clicks vc
   where vc.vendor_id = p.vendor_id and vc.user_id is not null and not vc.is_bot
     and vc.clicked_at >= public.partner_agreement_started_at(p.id)
     and (vc.clicked_at at time zone 'Australia/Brisbane')::date <= bd
     and left(md5(vc.user_id::text || ':' || vc.vendor_id::text), 10) = p_couple_ref;
  outside := win_click is null or bd > ((win_click at time zone 'Australia/Brisbane')::date + interval '6 months')::date;
  c := public.vendor_booking_commission(p_fee_cents);
  if b.id is null then
    insert into public.vendor_bookings (partner_id, couple_ref, service, vendor_fee_cents, commission_cents, click_quarter, settles_quarter, late, deposit_due_date,
                                        booked_date, first_click_at, window_click_at, outside_window)
      values (p.id, p_couple_ref, p_service, p_fee_cents, c, date_trunc('quarter', first_click)::date, null, false, p_deposit_due, bd, first_click, win_click, outside) returning * into b;
    act := 'reported';
  else
    act := case when b.status = 'withdrawn' then 'reinstated' else 'edited' end;
    update public.vendor_bookings set service = p_service, vendor_fee_cents = p_fee_cents, commission_cents = c, status = 'active',
           deposit_due_date = p_deposit_due, booked_date = bd, first_click_at = first_click, window_click_at = win_click, outside_window = outside,
           window_approved_at = case when outside and bd is distinct from b.booked_date then null else b.window_approved_at end,
           window_approved_by = case when outside and bd is distinct from b.booked_date then null else b.window_approved_by end,
           deposit_reminded_at = case when p_deposit_due is distinct from b.deposit_due_date then null else b.deposit_reminded_at end,
           updated_at = now() where id = b.id returning * into b;
  end if;
  insert into public.vendor_booking_history (booking_id, actor, action, service, vendor_fee_cents, commission_cents, status, deposit_due_date, deposit_paid_date, booked_date)
    values (b.id, auth.uid(), act, b.service, b.vendor_fee_cents, b.commission_cents, b.status, b.deposit_due_date, b.deposit_paid_date, b.booked_date);
  perform public.audit_write('booking.' || act, p.id, jsonb_build_object('couple_ref', p_couple_ref, 'service', b.service,
          'fee_cents', b.vendor_fee_cents, 'commission_cents', b.commission_cents, 'deposit_due', b.deposit_due_date, 'booked', b.booked_date, 'outside_window', b.outside_window));
  return jsonb_build_object('ok', true, 'commission_cents', c, 'settles_quarter', b.settles_quarter, 'outside_window', b.outside_window);
end $$;
revoke all on function public.vendor_set_booking(text, text, integer, date, date) from public, anon;
grant execute on function public.vendor_set_booking(text, text, integer, date, date) to authenticated;

-- ── confirm the deposit was paid: counts in the Quarter of this confirmation ────────────────────────────────────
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
    update public.vendor_bookings set deposit_paid_date = null, deposit_confirmed_at = null, settles_quarter = null, late = false, updated_at = now() where id = b.id returning * into b;
    act := 'deposit_cleared';
  else
    select min(vc.clicked_at) into first_click from public.vendor_clicks vc
     where vc.vendor_id = p.vendor_id and vc.user_id is not null and not vc.is_bot
       and left(md5(vc.user_id::text || ':' || vc.vendor_id::text), 10) = p_couple_ref;
    if p_paid > today or p_paid < (first_click at time zone 'Australia/Brisbane')::date then return jsonb_build_object('error', 'bad_paid_date'); end if;
    if p.agreement_end_date is not null and p_paid > p.agreement_end_date then return jsonb_build_object('error', 'after_end_date'); end if;
    select * into q from public.booking_quarter_for(p_paid);
    update public.vendor_bookings set deposit_paid_date = p_paid, deposit_confirmed_at = now(), settles_quarter = q.settles, late = false, updated_at = now() where id = b.id returning * into b;
    act := 'deposit_paid';
  end if;
  insert into public.vendor_booking_history (booking_id, actor, action, service, vendor_fee_cents, commission_cents, status, deposit_due_date, deposit_paid_date, booked_date)
    values (b.id, auth.uid(), act, b.service, b.vendor_fee_cents, b.commission_cents, b.status, b.deposit_due_date, b.deposit_paid_date, b.booked_date);
  perform public.audit_write('booking.' || act, p.id, jsonb_build_object('couple_ref', p_couple_ref, 'paid', b.deposit_paid_date,
          'settles_quarter', b.settles_quarter, 'confirmed_at', b.deposit_confirmed_at));
  return jsonb_build_object('ok', true, 'settles_quarter', b.settles_quarter);
end $$;

-- admin approves (or withdraws approval of) a booking made more than 6 months after the Click
create or replace function public.admin_set_booking_window(p_booking uuid, p_approve boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare b public.vendor_bookings;
begin
  if not public.is_admin() then return jsonb_build_object('error', 'admin_only'); end if;
  select * into b from public.vendor_bookings where id = p_booking for update;
  if b.id is null then return jsonb_build_object('error', 'not_found'); end if;
  if not b.outside_window then return jsonb_build_object('error', 'not_outside_window'); end if;
  if b.statement_id is not null then return jsonb_build_object('error', 'already_on_statement'); end if;
  update public.vendor_bookings set window_approved_at = case when coalesce(p_approve, false) then now() end,
         window_approved_by = case when coalesce(p_approve, false) then auth.uid() end, updated_at = now() where id = b.id;
  perform public.audit_write(case when coalesce(p_approve, false) then 'booking.window_approved' else 'booking.window_unapproved' end, b.partner_id,
          jsonb_build_object('couple_ref', b.couple_ref, 'booked', b.booked_date));
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.admin_set_booking_window(uuid, boolean) from public, anon;
grant execute on function public.admin_set_booking_window(uuid, boolean) to authenticated;

-- ── Referral Commission: always 20% of the amount collected excluding GST; never a processing fee ────────────────
update public.affiliate_settings set default_basis = 'ex_tax' where default_basis <> 'ex_tax';
alter table public.partners drop constraint if exists partners_basis_ex_tax;
alter table public.partners add constraint partners_basis_ex_tax check (basis = 'ex_tax');
alter table public.affiliate_settings drop constraint if exists affiliate_settings_basis_ex_tax;
alter table public.affiliate_settings add constraint affiliate_settings_basis_ex_tax check (default_basis = 'ex_tax');

do $$
declare src text;
begin
  select pg_get_functiondef(p.oid) into src from pg_proc p where p.proname = 'affiliate_record_payment' and p.pronamespace = 'public'::regnamespace;
  if src like '%net_of_fees%' then
    src := replace(src, E'v_base := case pt.basis\n    when ''gross''  then p_gross_cents\n    when ''ex_tax'' then p_gross_cents - coalesce(p_tax_cents, 0)\n    else p_gross_cents - coalesce(p_tax_cents, 0) - coalesce(p_fee_cents, 0) end;',
                          'v_base := p_gross_cents - coalesce(p_tax_cents, 0);   -- 20% of the amount collected excluding GST; no processing fee is ever deducted');
    src := replace(src, E'  if pt.basis = ''net_of_fees'' and p_fee_cents is null then return jsonb_build_object(''status'', ''fee_missing''); end if;\n', '');
    src := replace(src, 'p_gross_cents, coalesce(p_tax_cents, 0), p_fee_cents, pt.basis, pt.rate,', 'p_gross_cents, coalesce(p_tax_cents, 0), null, ''ex_tax'', pt.rate,');
    if src like '%net_of_fees%' or src like '%pt.basis%' then raise exception 'affiliate_record_payment was not fully rewritten'; end if;
    execute src;
  end if;
end $$;

-- ── statements: only what SC confirmed (and is inside the window); referral lines carry plan and amount ex GST ─────
do $$
declare src text;
begin
  select pg_get_functiondef('public._statement_calc(uuid,date,boolean)'::regprocedure) into src;
  if src like '%''late'', b.late%' then
    src := replace(src, '''deposit_paid_date'', b.deposit_paid_date, ''late'', b.late)', '''deposit_paid_date'', b.deposit_paid_date, ''booked_date'', b.booked_date, ''confirmed_at'', b.deposit_confirmed_at)');
    src := replace(src, 'and b.deposit_paid_date is not null and b.statement_id is null', 'and b.deposit_paid_date is not null and b.statement_id is null and (not b.outside_window or b.window_approved_at is not null)');
    src := replace(src, '''kind'', ce.kind, ''commission_cents'', ce.commission_cents)', '''kind'', ce.kind, ''plan_months'', ce.plan_months, ''paid_cents'', ce.gross_cents - ce.tax_cents, ''commission_cents'', ce.commission_cents)');
    if src like '%b.late%' or src not like '%outside_window%' or src not like '%paid_cents%' then raise exception '_statement_calc was not fully rewritten'; end if;
    execute src;
  end if;
end $$;

-- ── SC's invoice for the Referral Commission (8.4(d)) ───────────────────────────────────────────────────────────
alter table public.statements add column if not exists sc_invoice_path text;
alter table public.statements add column if not exists sc_invoice_received_at date;
alter table public.statements add column if not exists sc_invoice_recorded_by text check (sc_invoice_recorded_by in ('sc', 'uv'));
alter table public.statements add column if not exists sc_invoice_reminded_at timestamptz;

-- the partner uploads its invoice (file already in the statement-receipts bucket under <partner>/<statement>/...); the received date is today
create or replace function public.record_sc_invoice(p_statement uuid, p_path text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s public.statements; me uuid; today date := (now() at time zone 'Australia/Brisbane')::date;
begin
  select * into s from public.statements where id = p_statement for update;
  if s.id is null then return jsonb_build_object('error', 'not_found'); end if;
  select id into me from public.partners where user_id = auth.uid();
  if me is distinct from s.partner_id then return jsonb_build_object('error', 'not_allowed'); end if;
  if s.status = 'void' then return jsonb_build_object('error', 'void'); end if;
  if s.referral_cents <= 0 then return jsonb_build_object('error', 'no_referral_commission'); end if;
  if p_path is null or p_path !~ ('^' || s.partner_id::text || '/' || s.id::text || '/[^/]{1,120}$') then return jsonb_build_object('error', 'file_required'); end if;
  update public.statements set sc_invoice_path = p_path, sc_invoice_received_at = coalesce(sc_invoice_received_at, today),
         sc_invoice_recorded_by = coalesce(sc_invoice_recorded_by, 'sc') where id = s.id;
  perform public.audit_write('statement.sc_invoice', s.partner_id, jsonb_build_object('statement_id', s.id, 'by', 'sc'));
  return jsonb_build_object('ok', true);
end $$;

-- the admin records the date UV received SC's invoice (for example when it came by email)
create or replace function public.admin_mark_sc_invoice_received(p_statement uuid, p_date date) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s public.statements; today date := (now() at time zone 'Australia/Brisbane')::date;
begin
  if not public.is_admin() then return jsonb_build_object('error', 'admin_only'); end if;
  select * into s from public.statements where id = p_statement for update;
  if s.id is null then return jsonb_build_object('error', 'not_found'); end if;
  if s.status = 'void' then return jsonb_build_object('error', 'void'); end if;
  if s.referral_cents <= 0 then return jsonb_build_object('error', 'no_referral_commission'); end if;
  if p_date is null or p_date > today or p_date < (s.issued_at at time zone 'Australia/Brisbane')::date - 30 then return jsonb_build_object('error', 'bad_date'); end if;
  update public.statements set sc_invoice_received_at = p_date, sc_invoice_recorded_by = 'uv' where id = s.id;
  perform public.audit_write('statement.sc_invoice', s.partner_id, jsonb_build_object('statement_id', s.id, 'by', 'uv', 'received', p_date));
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.record_sc_invoice(uuid, text), public.admin_mark_sc_invoice_received(uuid, date) from public, anon;
grant execute on function public.record_sc_invoice(uuid, text), public.admin_mark_sc_invoice_received(uuid, date) to authenticated;

-- lists carry the invoice and the payment due date. When UV pays, the 14 days run from the later of the statement date and the day UV receives
-- SC's invoice; until it arrives there is no due date yet.
drop function if exists public.admin_statements();
create function public.admin_statements() returns table (id uuid, partner_id uuid, partner_name text, kind text, period_start date, period_end date,
  referral_cents bigint, booking_cents bigint, adjustment_cents bigint, net_cents bigint, payer text, status text, issued_at timestamptz, due_date date,
  paid_date date, payment_reference text, receipt_path text, payment_recorded_by text, email_sent_at timestamptz, lines jsonb, invoice_no text, invoice_cents bigint,
  invoice_from jsonb, invoice_to jsonb, void_reason text, voided_at timestamptz, sc_invoice_path text, sc_invoice_received_at date, effective_due date)
language sql stable security definer set search_path = public as $$
  select s.id, s.partner_id, p.name, s.kind, s.period_start, s.period_end, s.referral_cents, s.booking_cents, s.adjustment_cents, s.net_cents, s.payer, s.status,
         s.issued_at, s.due_date, s.paid_date, s.payment_reference, s.receipt_path, s.payment_recorded_by, s.email_sent_at, s.lines, s.invoice_no, s.invoice_cents,
         s.invoice_from, s.invoice_to, s.void_reason, s.voided_at, s.sc_invoice_path, s.sc_invoice_received_at,
         case when s.payer = 'uv' then case when s.sc_invoice_received_at is null then null
                                            else greatest((s.issued_at at time zone 'Australia/Brisbane')::date, s.sc_invoice_received_at) + 14 end
              else s.due_date end
    from public.statements s join public.partners p on p.id = s.partner_id where public.is_admin() order by s.issued_at desc, s.period_start desc;
$$;
drop function if exists public.vendor_statements();
create function public.vendor_statements() returns table (id uuid, kind text, period_start date, period_end date,
  referral_cents bigint, booking_cents bigint, adjustment_cents bigint, net_cents bigint, payer text, status text, issued_at timestamptz, due_date date,
  paid_date date, payment_reference text, receipt_path text, payment_recorded_by text, lines jsonb, partner_id uuid, invoice_no text, invoice_cents bigint,
  invoice_from jsonb, invoice_to jsonb, void_reason text, voided_at timestamptz, sc_invoice_path text, sc_invoice_received_at date, effective_due date)
language sql stable security definer set search_path = public as $$
  select s.id, s.kind, s.period_start, s.period_end, s.referral_cents, s.booking_cents, s.adjustment_cents, s.net_cents, s.payer, s.status, s.issued_at, s.due_date,
         s.paid_date, s.payment_reference, s.receipt_path, s.payment_recorded_by, s.lines, s.partner_id, s.invoice_no, s.invoice_cents, s.invoice_from, s.invoice_to,
         s.void_reason, s.voided_at, s.sc_invoice_path, s.sc_invoice_received_at,
         case when s.payer = 'uv' then case when s.sc_invoice_received_at is null then null
                                            else greatest((s.issued_at at time zone 'Australia/Brisbane')::date, s.sc_invoice_received_at) + 14 end
              else s.due_date end
    from public.statements s join public.partners p on p.id = s.partner_id
   where p.user_id = auth.uid() and public.partner_has_accepted_current_terms(p.id) order by s.issued_at desc, s.period_start desc;
$$;
revoke all on function public.admin_statements(), public.vendor_statements() from public, anon;
grant execute on function public.admin_statements(), public.vendor_statements() to authenticated;

-- ── reminders (called by the send-deposit-reminders function with the shared secret) ─────────────────────────────
-- (1) one reminder after a Quarter ends for deposits still not marked paid, sent between day 8 and day 14 of the new Quarter
create or replace function public.deposit_quarter_reminders_due()
returns table (booking_id uuid, partner_id uuid, partner_name text, contact_email text, user_id uuid, couple_ref text, first_names text, service text,
               vendor_fee_cents integer, deposit_due_date date, quarter_start date)
language sql stable security definer set search_path = public as $$
  with t as (select (now() at time zone 'Australia/Brisbane')::date d),
  q as (select date_trunc('quarter', t.d)::date cq, (date_trunc('quarter', t.d) - interval '3 months')::date pq, t.d from t)
  select b.id, p.id, p.name, p.contact_email, p.user_id, b.couple_ref,
         (select nullif(concat_ws(' & ', nullif(split_part(btrim(coalesce(ev.data->>'partner1', '')), ' ', 1), ''),
                                         nullif(split_part(btrim(coalesce(ev.data->>'partner2', '')), ' ', 1), '')), '')
            from public.vendor_clicks c left join public.planner_data ev on ev.user_id = c.user_id and ev.section = 'event'
           where c.vendor_id = p.vendor_id and c.user_id is not null and left(md5(c.user_id::text || ':' || c.vendor_id::text), 10) = b.couple_ref limit 1),
         b.service, b.vendor_fee_cents, b.deposit_due_date, q.pq
  from q, public.vendor_bookings b join public.partners p on p.id = b.partner_id
  where q.d - q.cq between 7 and 13
    and b.status = 'active' and b.deposit_paid_date is null and b.deposit_due_date < q.cq
    and b.quarter_reminded_for is distinct from q.pq
    and public.partner_agreement_live(p.id)
  order by p.id, b.deposit_due_date;
$$;
create or replace function public.mark_deposits_quarter_reminded(p_booking_ids uuid[]) returns void
language sql security definer set search_path = public as $$
  update public.vendor_bookings set quarter_reminded_for = (date_trunc('quarter', (now() at time zone 'Australia/Brisbane')) - interval '3 months')::date where id = any(p_booking_ids);
$$;
-- (2) SC's invoice has not arrived 14 days after the statement
create or replace function public.sc_invoice_reminders_due()
returns table (statement_id uuid, partner_id uuid, partner_name text, contact_email text, user_id uuid, kind text, period_start date, period_end date, referral_cents bigint, issued_at timestamptz)
language sql stable security definer set search_path = public as $$
  select s.id, p.id, p.name, p.contact_email, p.user_id, s.kind, s.period_start, s.period_end, s.referral_cents, s.issued_at
  from public.statements s join public.partners p on p.id = s.partner_id
  where s.status <> 'void' and s.payer = 'uv' and s.referral_cents > 0 and s.sc_invoice_received_at is null and s.sc_invoice_reminded_at is null
    and (s.issued_at at time zone 'Australia/Brisbane')::date + 14 < (now() at time zone 'Australia/Brisbane')::date
  order by s.issued_at;
$$;
create or replace function public.mark_sc_invoice_reminded(p_statement_ids uuid[]) returns void
language sql security definer set search_path = public as $$
  update public.statements set sc_invoice_reminded_at = now() where id = any(p_statement_ids) and sc_invoice_reminded_at is null;
$$;
revoke all on function public.deposit_quarter_reminders_due(), public.mark_deposits_quarter_reminded(uuid[]), public.sc_invoice_reminders_due(), public.mark_sc_invoice_reminded(uuid[]) from public, anon, authenticated;
grant execute on function public.deposit_quarter_reminders_due(), public.mark_deposits_quarter_reminded(uuid[]), public.sc_invoice_reminders_due(), public.mark_sc_invoice_reminded(uuid[]) to service_role;

revoke all on function public.vendor_bookings(), public.admin_vendor_bookings(), public.admin_booking_history(uuid), public.vendor_confirm_deposit(text, date) from public, anon;
grant execute on function public.vendor_bookings(), public.admin_vendor_bookings(), public.admin_booking_history(uuid), public.vendor_confirm_deposit(text, date) to authenticated;
