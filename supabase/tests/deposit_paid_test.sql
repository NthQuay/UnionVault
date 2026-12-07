-- Step 6 tests: booking reports and the 5% Booking Commission. Throwaway database only (fake data, rolled back).
-- Needs 20261206, 20261207, vendors 20261208, and 20261209 applied.
begin;
create schema test_h; grant usage on schema test_h to public;
create function test_h.ok(cond boolean, msg text) returns void language plpgsql as $$
begin if cond is not true then raise exception 'FAIL: %', msg; else raise notice 'ok - %', msg; end if; end $$;
create function test_h.as_user(u uuid) returns void language plpgsql as $$ begin perform set_config('request.jwt.claim.sub', coalesce(u::text, ''), true); end $$;
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000000a1', 'admin@test.invalid'), ('00000000-0000-0000-0000-0000000000b1', 'partnerb@test.invalid'),
  ('00000000-0000-0000-0000-0000000000c1', 'partnerc@test.invalid'), ('00000000-0000-0000-0000-0000000000d1', 'couple1@test.invalid'),
  ('00000000-0000-0000-0000-0000000000d2', 'couple2@test.invalid');
insert into public.app_admins (user_id) values ('00000000-0000-0000-0000-0000000000a1');
insert into public.partners (id, user_id, code, name, rate, vendor_id, click_list_enabled) values
  ('10000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-0000000000b1', 'testb', 'Test Partner B', 0.2, 'testb', true),
  ('10000000-0000-0000-0000-00000000000c', '00000000-0000-0000-0000-0000000000c1', 'testc', 'Test Partner C', 0.1, 'testc', true);
delete from public.partner_terms;
insert into public.vendor_clicks (vendor_id, link, clicked_at, user_id) values
  ('testb', 'website', '2026-07-10', '00000000-0000-0000-0000-0000000000d1'),
  ('testb', 'contact', '2026-07-20', '00000000-0000-0000-0000-0000000000d1'),
  ('testb', 'website', '2026-12-01', '00000000-0000-0000-0000-0000000000d2'),
  ('testc', 'website', '2026-12-01', '00000000-0000-0000-0000-0000000000d1');
do $$
declare
  admin uuid := '00000000-0000-0000-0000-0000000000a1'; ub uuid := '00000000-0000-0000-0000-0000000000b1'; uc uuid := '00000000-0000-0000-0000-0000000000c1';
  pb uuid := '10000000-0000-0000-0000-00000000000b'; t uuid; r jsonb; n int; ref1 text; ref2 text; q record; today date := (now() at time zone 'Australia/Brisbane')::date;
begin
  ref1 := left(md5('00000000-0000-0000-0000-0000000000d1:testb'), 10); ref2 := left(md5('00000000-0000-0000-0000-0000000000d2:testb'), 10);
  set local role authenticated; perform test_h.as_user(admin);
  t := ((public.admin_publish_agreement(null, 'v1', 'Agreement', 'text', null))->>'terms_id')::uuid;
  perform test_h.as_user(ub); perform public.confirm_agreement(t, true, 'Test Signer');
  perform test_h.as_user(admin); perform public.admin_confirm_agreement(pb, t, true, 'Test Signer');
  -- the agreement started on 15 Jan 2026, so the fixed-date clicks below count (clause 8.5: nothing before the Start Date counts)
  reset role; set local session_replication_role = replica; update public.agreement_confirmations set confirmed_at = timestamptz '2026-01-15 10:00+10'; set local session_replication_role = origin; set local role authenticated;
  perform test_h.as_user(ub);
  -- which Quarter a paid deposit counts in
  -- a Deposit counts in the Quarter in which SC confirms it (Brisbane time), however late, and is never marked late
  select * into q from public.booking_quarter_for(date '2026-11-20', timestamptz '2026-12-05'); perform test_h.ok(q.settles = date '2026-10-01' and not q.late, 'confirmed in Q4 counts in Q4');
  select * into q from public.booking_quarter_for(date '2026-12-20', timestamptz '2027-01-10'); perform test_h.ok(q.settles = date '2027-01-01' and not q.late, 'paid in Q4 but confirmed in Q1 counts in Q1, not late');
  select * into q from public.booking_quarter_for(date '2026-12-20', timestamptz '2027-01-20'); perform test_h.ok(q.settles = date '2027-01-01' and not q.late, 'confirmed long after the Quarter ended is still payable, in the Quarter confirmed, not late');
  select * into q from public.booking_quarter_for(date '2026-12-30', timestamptz '2026-12-31 15:00+00'); perform test_h.ok(q.settles = date '2027-01-01', '1am Brisbane on 1 January is Q1 even though it is still 31 December UTC');
  select * into q from public.booking_quarter_for(date '2026-12-30', timestamptz '2026-12-31 13:00+00'); perform test_h.ok(q.settles = date '2026-10-01', '11pm Brisbane on 31 December is still Q4');
  -- report, then confirm
  r := public.vendor_set_booking(ref1, 'celebrancy_package', 100000, today + 20, (now() at time zone 'Australia/Brisbane')::date);
  perform test_h.ok((select deposit_paid_date from public.vendor_bookings() where couple_ref = ref1) is null, 'a new booking has no paid date');
  r := public.vendor_confirm_deposit(ref1, today);
  perform test_h.ok(r->>'ok' = 'true' and r->>'settles_quarter' = date_trunc('quarter', today)::date::text, 'confirming today counts in the current Quarter');
  perform test_h.ok(public.vendor_confirm_deposit(ref1, today + 1)->>'error' = 'bad_paid_date', 'a paid date in the future is refused');
  perform test_h.ok(public.vendor_confirm_deposit(ref1, date '2026-01-01')->>'error' = 'bad_paid_date', 'a paid date before the couple clicked is refused');
  perform test_h.ok(public.vendor_confirm_deposit(ref2, today)->>'error' = 'no_booking', 'no booking, nothing to confirm');
  perform test_h.ok(public.vendor_confirm_deposit('deadbeef00', today)->>'error' = 'no_booking', 'unknown couple cannot be confirmed');
  -- history and audit
  select count(*) into n from public.vendor_booking_history_for(ref1); perform test_h.ok(n = 2, 'confirmation is in the history');
  perform test_h.ok((select edits from public.vendor_bookings() where couple_ref = ref1) = 0, 'deposit steps are not counted as edits');
  -- editing keeps the paid date and Quarter
  r := public.vendor_set_booking(ref1, 'celebrancy_package', 120000, today + 20, (now() at time zone 'Australia/Brisbane')::date);
  perform test_h.ok((select deposit_paid_date from public.vendor_bookings() where couple_ref = ref1) = today and (select commission_cents from public.vendor_bookings() where couple_ref = ref1) = 6000, 'editing the price keeps the paid date and recalculates the commission');
  -- clear
  r := public.vendor_confirm_deposit(ref1, null);
  perform test_h.ok((select settles_quarter from public.vendor_bookings() where couple_ref = ref1) is null and (select deposit_paid_date from public.vendor_bookings() where couple_ref = ref1) is null, 'clearing puts the booking back to deposit-pending');
  -- withdrawn bookings cannot be confirmed
  perform public.vendor_withdraw_booking(ref1);
  perform test_h.ok(public.vendor_confirm_deposit(ref1, today)->>'error' = 'no_booking', 'a withdrawn booking cannot be confirmed');
  perform public.vendor_set_booking(ref1, 'celebrancy_package', 100000, today + 20, (now() at time zone 'Australia/Brisbane')::date);
  -- another partner cannot confirm ours
  perform test_h.as_user(uc);
  perform test_h.ok(public.vendor_confirm_deposit(ref1, today)->>'error' = 'not_allowed', 'a partner without an agreement cannot confirm');
  perform test_h.as_user(ub);
  -- after the end date
  reset role; update public.partners set agreement_end_date = today - 3 where id = pb; set local role authenticated; perform test_h.as_user(ub);
  perform test_h.ok(public.vendor_confirm_deposit(ref1, today - 1)->>'error' = 'not_allowed', 'once the end date has passed the portal is closed, so nothing can be confirmed');
  perform test_h.ok(public.vendor_confirm_deposit(ref1, today - 5)->>'error' = 'not_allowed', 'not even one paid before the end date (SC confirms during the notice period)');
  reset role; update public.partners set agreement_end_date = null where id = pb; set local role authenticated; perform test_h.as_user(ub);
  -- reminders: service role only
  perform test_h.ok(has_function_privilege('authenticated', 'public.deposit_reminders_due()', 'execute') = false, 'reminder list is not callable by signed-in users');
  perform test_h.ok(has_function_privilege('anon', 'public.deposit_reminders_due()', 'execute') = false, 'reminder list is not callable by anon');
  perform test_h.ok(has_function_privilege('authenticated', 'public.mark_deposits_reminded(uuid[])', 'execute') = false, 'marking reminders is not callable by signed-in users');
  reset role;
  -- a due, unpaid booking is listed once, a paid or future one is not
  perform public.vendor_set_booking(ref2, 'standalone_mc', 50000, today + 5, (now() at time zone 'Australia/Brisbane')::date) from (select 1) x where false;
  update public.vendor_bookings set deposit_paid_date = null, settles_quarter = null, deposit_due_date = today, deposit_reminded_at = null where couple_ref = ref1;
  select count(*) into n from public.deposit_reminders_due(); perform test_h.ok(n = 0, 'a deposit due today is not reminded yet');
  update public.vendor_bookings set deposit_due_date = today - 1 where couple_ref = ref1;
  select count(*) into n from public.deposit_reminders_due(); perform test_h.ok(n = 1, 'a deposit that fell due yesterday is listed (reminded the day after)');
  perform public.mark_deposits_reminded(array(select booking_id from public.deposit_reminders_due()));
  select count(*) into n from public.deposit_reminders_due(); perform test_h.ok(n = 0, 'it is listed only once');
  update public.vendor_bookings set deposit_reminded_at = null, deposit_due_date = today + 1 where couple_ref = ref1;
  select count(*) into n from public.deposit_reminders_due(); perform test_h.ok(n = 0, 'a future due date is not listed');
  update public.vendor_bookings set deposit_due_date = today, deposit_paid_date = today where couple_ref = ref1;
  select count(*) into n from public.deposit_reminders_due(); perform test_h.ok(n = 0, 'a paid deposit is not listed');
  update public.vendor_bookings set deposit_paid_date = null, status = 'withdrawn' where couple_ref = ref1;
  select count(*) into n from public.deposit_reminders_due(); perform test_h.ok(n = 0, 'a withdrawn booking is not listed');
  update public.vendor_bookings set status = 'active' where couple_ref = ref1;
  update public.partners set agreement_end_date = today - 1 where id = pb;
  select count(*) into n from public.deposit_reminders_due(); perform test_h.ok(n = 0, 'no reminders once the agreement has ended');
  perform test_h.ok(exists (select 1 from public.audit_log where action = 'booking.deposit_paid' and partner_id = pb), 'deposit confirmation is audited');
  perform test_h.ok(not exists (select 1 from public.audit_log where action like 'booking.%' and detail::text ~* '@|test\.invalid'), 'booking audit holds no email addresses');
  raise notice 'ALL DEPOSIT TESTS PASSED';
end $$;
rollback;
