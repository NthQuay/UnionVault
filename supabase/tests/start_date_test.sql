-- Clause 8.5: nothing before the Start Date counts (Click List, bookings, referrals, commission). Fake data only, rolled back. Needs migrations through 20261224.
begin;
create schema test_h; grant usage on schema test_h to public;
create function test_h.ok(cond boolean, msg text) returns void language plpgsql as $$
begin if cond is not true then raise exception 'FAIL: %', msg; else raise notice 'ok - %', msg; end if; end $$;
create function test_h.as_user(u uuid) returns void language plpgsql as $$ begin perform set_config('request.jwt.claim.sub', coalesce(u::text, ''), true); end $$;
insert into auth.users (id, email, created_at) values
  ('00000000-0000-0000-0000-0000000000a1', 'admin@test.invalid', now()), ('00000000-0000-0000-0000-0000000000b1', 'partnerb@test.invalid', now()),
  ('00000000-0000-0000-0000-0000000000d1', 'couple1@test.invalid', now()), ('00000000-0000-0000-0000-0000000000d2', 'couple2@test.invalid', now()),
  ('00000000-0000-0000-0000-0000000000d3', 'couple3@test.invalid', now());
insert into public.app_admins (user_id) values ('00000000-0000-0000-0000-0000000000a1');
insert into public.partners (id, user_id, code, name, rate, vendor_id, click_list_enabled) values
  ('10000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-0000000000b1', 'testb', 'Test Partner B', 0.2, 'testb', true);
delete from public.partner_terms;
-- couple1 clicked 3 days before the agreement is signed, couple2 one hour after
insert into public.vendor_clicks (vendor_id, link, clicked_at, user_id) values
  ('testb', 'website', now() - interval '3 days', '00000000-0000-0000-0000-0000000000d1'),
  ('testb', 'website', now() + interval '1 hour', '00000000-0000-0000-0000-0000000000d2');
do $$
declare
  admin uuid := '00000000-0000-0000-0000-0000000000a1'; ub uuid := '00000000-0000-0000-0000-0000000000b1'; pb uuid := '10000000-0000-0000-0000-00000000000b';
  ref1 text := left(md5('00000000-0000-0000-0000-0000000000d1:testb'), 10); ref2 text := left(md5('00000000-0000-0000-0000-0000000000d2:testb'), 10);
  t uuid; r jsonb; n int;
begin
  set local role authenticated; perform test_h.as_user(admin);
  t := ((public.admin_publish_agreement(null, 'v1', 'Agreement', 'text', null))->>'terms_id')::uuid;
  perform test_h.as_user(ub); perform public.confirm_agreement(t, true, 'Test Signer');
  perform test_h.as_user(admin); perform public.admin_confirm_agreement(pb, t, true, 'Test Signer');
  perform test_h.as_user(ub);
  select count(*) into n from public.vendor_click_list(); perform test_h.ok(n = 1, 'the Click List shows only the click after the Start Date');
  perform test_h.ok(not exists (select 1 from public.vendor_click_list() where couple_ref = ref1), 'the click before the Start Date is not listed');
  r := public.vendor_set_booking(ref1, 'celebrancy_package', 100000, current_date + 30, (now() at time zone 'Australia/Brisbane')::date);
  perform test_h.ok(r->>'error' = 'unknown_couple', 'a booking cannot be reported for a couple who only clicked before the Start Date');
  r := public.vendor_set_booking(ref2, 'celebrancy_package', 100000, current_date + 30, (now() at time zone 'Australia/Brisbane')::date);
  perform test_h.ok((r->>'ok')::boolean, 'a couple who clicked after the Start Date can be reported');
  reset role;
  -- referrals and commission: a sign-up from before the Start Date earns nothing; one after it does
  insert into public.referrals (id, user_id, partner_id, code, clicked_at, signed_up_at, status) values
    ('20000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000000d1', pb, 'testb', now() - interval '5 days', now() - interval '4 days', 'attributed'),
    ('20000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-0000000000d3', pb, 'testb', now() + interval '1 hour', now() + interval '2 hours', 'attributed');
  insert into public.subscriptions (user_id, stripe_customer_id) values ('00000000-0000-0000-0000-0000000000d1', 'cus_before'), ('00000000-0000-0000-0000-0000000000d3', 'cus_after');
  perform test_h.ok(public.affiliate_record_payment('evt_b', 'inv_b', 'ch_b', 'cus_before', 7800, 0, now())->>'status' = 'before_start_date', 'a referral from before the Start Date earns no commission');
  perform test_h.ok(public.affiliate_record_payment('evt_a', 'inv_a', 'ch_a', 'cus_after', 7800, 0, now() + interval '3 hours')->>'status' = 'recorded', 'a referral from after the Start Date earns commission');
  set local role authenticated; perform test_h.as_user(ub);
  select count(*) into n from public.partner_referrals(); perform test_h.ok(n = 1, 'the Sign-ups tab shows only referrals from the Start Date');
  reset role;
end $$;
rollback;
