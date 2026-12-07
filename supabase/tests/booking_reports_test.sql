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
  pb uuid := '10000000-0000-0000-0000-00000000000b'; t uuid; r jsonb; n int; ref1 text; ref2 text; bid uuid; d jsonb;
begin
  ref1 := left(md5('00000000-0000-0000-0000-0000000000d1:testb'), 10); ref2 := left(md5('00000000-0000-0000-0000-0000000000d2:testb'), 10);
  -- gate: no active agreement -> no access
  set local role authenticated; perform test_h.as_user(admin);
  t := ((public.admin_publish_agreement(null, 'v1', 'Agreement', 'text', null))->>'terms_id')::uuid;
  perform test_h.as_user(ub);
  r := public.vendor_set_booking(ref1, 'celebrancy_package', 100000, current_date + 30, (now() at time zone 'Australia/Brisbane')::date); perform test_h.ok(r->>'error' = 'not_allowed', 'cannot report a booking before the agreement is active');
  perform public.confirm_agreement(t, true, 'Test Signer'); perform test_h.as_user(admin); perform public.admin_confirm_agreement(pb, t, true, 'Test Signer');
  -- the agreement started on 15 Jan 2026, so the fixed-date clicks below count (clause 8.5: nothing before the Start Date counts)
  reset role; set local session_replication_role = replica; update public.agreement_confirmations set confirmed_at = timestamptz '2026-01-15 10:00+10'; set local session_replication_role = origin; set local role authenticated;
  perform test_h.as_user(ub);
  -- 5% calculated by the database
  r := public.vendor_set_booking(ref1, 'celebrancy_package', 100000, current_date + 30, (now() at time zone 'Australia/Brisbane')::date);
  perform test_h.ok((r->>'commission_cents')::int = 5000, '5% of $1,000.00 is $50.00');
  perform test_h.ok(r->>'settles_quarter' is null and not r ? 'late', 'a new report is deposit-pending: no Quarter until the deposit is confirmed, and there is no late flag');
  r := public.vendor_set_booking(ref2, 'standalone_mc', 33333, current_date + 30, (now() at time zone 'Australia/Brisbane')::date); perform test_h.ok((r->>'commission_cents')::int = 1667, 'commission is rounded to the cent (33333 -> 1667)');
  perform test_h.ok(r->>'settles_quarter' is null, 'a second report is also deposit-pending');
  -- validation
  perform test_h.ok(public.vendor_set_booking(ref1, 'wedding_cake', 100000, current_date + 30, (now() at time zone 'Australia/Brisbane')::date)->>'error' = 'bad_service', 'unknown service refused');
  perform test_h.ok(public.vendor_set_booking(ref1, 'standalone_mc', 0, current_date + 30, (now() at time zone 'Australia/Brisbane')::date)->>'error' = 'bad_fee', 'zero price refused');
  perform test_h.ok(public.vendor_set_booking(ref1, 'standalone_mc', -500, current_date + 30, (now() at time zone 'Australia/Brisbane')::date)->>'error' = 'bad_fee', 'negative price refused');
  perform test_h.ok(public.vendor_set_booking('deadbeef00', 'standalone_mc', 50000, current_date + 30, (now() at time zone 'Australia/Brisbane')::date)->>'error' = 'unknown_couple', 'a couple who never clicked cannot be booked');
  perform test_h.ok(public.vendor_set_booking(left(md5('00000000-0000-0000-0000-0000000000d1:testc'), 10), 'standalone_mc', 50000, current_date + 30, (now() at time zone 'Australia/Brisbane')::date)->>'error' = 'unknown_couple', 'another vendor''s click cannot be booked');
  -- one per couple, edit keeps history
  r := public.vendor_set_booking(ref1, 'celebrancy_package', 120000, current_date + 30, (now() at time zone 'Australia/Brisbane')::date);
  select count(*) into n from public.vendor_bookings(); perform test_h.ok(n = 2, 'editing does not create a duplicate booking');
  perform test_h.ok((select commission_cents from public.vendor_bookings() where couple_ref = ref1) = 6000, 'edit recalculates the commission');
  select count(*) into n from public.vendor_booking_history_for(ref1); perform test_h.ok(n = 2, 'history keeps the original and the edit');
  perform test_h.ok((select vendor_fee_cents from public.vendor_booking_history_for(ref1) order by at, vendor_fee_cents limit 1) = 100000, 'original price is still on record');
  perform test_h.ok((select edits from public.vendor_bookings() where couple_ref = ref1) = 1, 'edit count shown');
  -- withdraw and reinstate
  perform public.vendor_withdraw_booking(ref1);
  perform test_h.ok((select status from public.vendor_bookings() where couple_ref = ref1) = 'withdrawn', 'un-ticking withdraws the booking');
  select count(*) into n from public.vendor_booking_history_for(ref1); perform test_h.ok(n = 3, 'withdrawal is in the history');
  perform public.vendor_set_booking(ref1, 'celebrancy_package', 120000, current_date + 30, (now() at time zone 'Australia/Brisbane')::date);
  perform test_h.ok((select status from public.vendor_bookings() where couple_ref = ref1) = 'active', 'ticking again reinstates it');
  -- isolation
  perform test_h.as_user(uc);
  select count(*) into n from public.vendor_bookings(); perform test_h.ok(n = 0, 'another partner sees none of these bookings');
  perform test_h.ok(public.vendor_set_booking(ref1, 'standalone_mc', 50000, current_date + 30, (now() at time zone 'Australia/Brisbane')::date)->>'error' = 'not_allowed', 'another partner (no agreement) cannot report');
  perform test_h.as_user(ub);
  select count(*) into n from public.admin_vendor_bookings(); perform test_h.ok(n = 0, 'a partner cannot use the admin booking list');
  -- admin view
  perform test_h.as_user(admin);
  select count(*) into n from public.admin_vendor_bookings(); perform test_h.ok(n = 2, 'admin sees all bookings');
  select booking_id into bid from public.admin_vendor_bookings() where couple_ref = ref1;
  select count(*) into n from public.admin_booking_history(bid); perform test_h.ok(n = 4, 'admin sees the full history');
  reset role;
  -- no direct table access, history is permanent, audit has no personal info
  set local role authenticated; perform test_h.as_user(ub);
  begin update public.vendor_bookings set vendor_fee_cents = 1; perform test_h.ok(false, 'direct update must be refused'); exception when insufficient_privilege then perform test_h.ok(true, 'direct table writes are refused'); end;
  reset role;
  begin delete from public.vendor_booking_history; perform test_h.ok(false, 'history delete must fail'); exception when others then perform test_h.ok(sqlerrm not like 'FAIL%', 'booking history cannot be deleted'); end;
  perform test_h.ok(exists (select 1 from public.audit_log where action = 'booking.reported' and partner_id = pb), 'bookings are audited');
  perform test_h.ok(not exists (select 1 from public.audit_log where action like 'booking.%' and detail::text ~* '@|test\.invalid'), 'booking audit holds no email addresses');
  raise notice 'ALL STEP 6 TESTS PASSED';
end $$;
rollback;
