-- Ending an agreement: 30 days' notice (partner or admin), automatic consequences at the end date, deposit due date rule.
-- Throwaway database only (fake data, rolled back). Needs migrations through 20261211.
begin;
create schema test_h; grant usage on schema test_h to public;
create function test_h.ok(cond boolean, msg text) returns void language plpgsql as $$
begin if cond is not true then raise exception 'FAIL: %', msg; else raise notice 'ok - %', msg; end if; end $$;
create function test_h.as_user(u uuid) returns void language plpgsql as $$ begin perform set_config('request.jwt.claim.sub', coalesce(u::text, ''), true); end $$;
insert into auth.users (id, email, created_at) values
  ('00000000-0000-0000-0000-0000000000a1', 'admin@test.invalid', now()), ('00000000-0000-0000-0000-0000000000b1', 'partnerb@test.invalid', now()),
  ('00000000-0000-0000-0000-0000000000c1', 'partnerc@test.invalid', now()), ('00000000-0000-0000-0000-0000000000d1', 'couple1@test.invalid', now()),
  ('00000000-0000-0000-0000-0000000000d2', 'couple2@test.invalid', now());
insert into public.app_admins (user_id) values ('00000000-0000-0000-0000-0000000000a1');
insert into public.partners (id, user_id, code, name, rate, vendor_id, click_list_enabled) values
  ('10000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-0000000000b1', 'testb', 'Test Partner B', 0.2, 'testb', true),
  ('10000000-0000-0000-0000-00000000000c', '00000000-0000-0000-0000-0000000000c1', 'testc', 'Test Partner C', 0.1, 'testc', true);
delete from public.partner_terms;
insert into public.vendor_clicks (vendor_id, link, clicked_at, user_id) values
  ('testb', 'website', now() - interval '3 days', '00000000-0000-0000-0000-0000000000d1');
do $$
declare
  admin uuid := '00000000-0000-0000-0000-0000000000a1'; ub uuid := '00000000-0000-0000-0000-0000000000b1'; uc uuid := '00000000-0000-0000-0000-0000000000c1';
  pb uuid := '10000000-0000-0000-0000-00000000000b'; pc uuid := '10000000-0000-0000-0000-00000000000c';
  t uuid; r jsonb; ref1 text; today date := (now() at time zone 'Australia/Brisbane')::date; v jsonb; n int;
begin
  ref1 := left(md5('00000000-0000-0000-0000-0000000000d1:testb'), 10);
  set local role authenticated; perform test_h.as_user(admin);
  t := ((public.admin_publish_agreement(null, 'v1', 'Agreement', 'text', null))->>'terms_id')::uuid;
  -- notice needs an active agreement
  perform test_h.as_user(ub);
  perform test_h.ok(public.give_notice()->>'error' = 'not_active', 'cannot give notice before the agreement is active');
  perform public.confirm_agreement(t, true, 'Ben Test'); perform test_h.as_user(admin); perform public.admin_confirm_agreement(pb, t, true, 'Nth Quay');
  -- the agreement started on 15 Jan 2026, so the fixed-date clicks below count (clause 8.5: nothing before the Start Date counts)
  reset role; set local session_replication_role = replica; update public.agreement_confirmations set confirmed_at = timestamptz '2026-01-15 10:00+10'; set local session_replication_role = origin; set local role authenticated;
  -- permissions
  perform test_h.as_user(ub);
  perform test_h.ok(public.give_notice(pc)->>'error' = 'admin_only', 'a partner cannot give notice for someone else');
  perform test_h.as_user(uc);
  perform test_h.ok(public.give_notice()->>'error' = 'not_active', 'a partner with no active agreement cannot give notice');
  -- partner gives notice: end date = today + 30
  perform test_h.as_user(ub);
  perform test_h.ok(public.vendor_click_list_access(), 'click list open while active');
  r := public.give_notice();
  perform test_h.ok((r->>'ok')::boolean and (r->>'end_date')::date = today + 30 and r->>'by' = 'partner', 'notice by partner: end date is 30 days away');
  perform test_h.ok(public.give_notice()->>'error' = 'already_given', 'notice cannot be given twice');
  perform test_h.ok(public.partner_agreement_status(pb) = 'active', 'agreement stays active during the notice period');
  perform test_h.ok(public.partner_agreement_live(pb), 'still live during notice period');
  perform test_h.ok((public.my_agreement()->>'end_date')::date = today + 30, 'portal can read the end date');
  perform test_h.as_user(admin);
  perform test_h.ok(public.give_notice(pb)->>'error' = 'already_given', 'admin cannot give a second notice');
  perform test_h.ok((select end_date from public.admin_agreements() where partner_id = pb) = today + 30, 'admin sees the end date');
  reset role;
  perform test_h.ok(exists (select 1 from public.audit_log where action = 'agreement.notice_given' and partner_id = pb and detail->>'by' = 'partner'), 'notice is audited');
  -- the end date arrives
  update public.partners set agreement_end_date = today where id = pb;
  perform test_h.ok(public.partner_agreement_status(pb) = 'ended', 'status becomes ended on the end date');
  perform test_h.ok(public.partner_has_accepted_current_terms(pb), 'payouts / statements stay available for final settlement');
  perform test_h.ok(not public.partner_agreement_live(pb), 'no longer live (featured label and shared details stop)');
  perform test_h.ok(not exists (select 1 from jsonb_array_elements(coalesce(public.recommended_vendors(), '[]'::jsonb)) e where (e->>'sharesDetails')::boolean and e->>'id' = 'testb'), 'listing no longer says details are shared');
  -- clicks after the end date are not shown to the partner
  insert into public.vendor_clicks (vendor_id, link, clicked_at, user_id) values ('testb', 'contact', now() + interval '2 days', '00000000-0000-0000-0000-0000000000d2');
  set local role authenticated; perform test_h.as_user(ub);
  select count(*) into n from public.vendor_click_list(); perform test_h.ok(n = 1, 'a click after the end date is not on the Click List');
  -- bookings after the end date: only if the deposit was due on or before it
  r := public.vendor_set_booking(ref1, 'celebrancy_package', 100000, today + 5, (now() at time zone 'Australia/Brisbane')::date);
  perform test_h.ok(r->>'error' = 'after_end_date', 'deposit due after the end date cannot be reported');
  r := public.vendor_set_booking(ref1, 'celebrancy_package', 100000, today - 10, (now() at time zone 'Australia/Brisbane')::date);
  perform test_h.ok((r->>'ok')::boolean, 'deposit due before the end date can still be reported');
  perform test_h.ok(public.vendor_set_booking(ref1, 'celebrancy_package', 100000, null, (now() at time zone 'Australia/Brisbane')::date)->>'error' = 'bad_deposit_date', 'deposit due date is required');
  perform test_h.ok((select deposit_due_date from public.vendor_bookings() where couple_ref = ref1) = today - 10, 'deposit due date is stored and shown');
  reset role;
  -- no new attribution once ended
  insert into public.referrals (id, user_id, partner_id, code, clicked_at, signed_up_at, status)
    values ('20000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000000d1', pb, 'testb', now() - interval '5 days', now() - interval '5 days', 'attributed');
  set local role authenticated; perform test_h.as_user('00000000-0000-0000-0000-0000000000d2');
  v := public.claim_referral('testb', now());
  perform test_h.ok(coalesce((v->>'ok')::boolean, false) = false and v->>'error' = 'invalid_code', 'no new referrals attributed after the end date');
  reset role;
  -- no new commission after the end date; earlier payments unaffected
  perform test_h.ok(public.affiliate_record_payment('evt_x', 'inv_x', 'ch_x', 'cus_x', 7800, 0, now() + interval '1 day')->>'status' <> 'recorded', 'payments after the end date earn nothing');
  -- admin can give notice for Union Vault on another partner
  update public.partners set agreement_end_date = null, notice_given_at = null, notice_given_by = null where id = pb;
  set local role authenticated; perform test_h.as_user(admin);
  r := public.give_notice(pb); perform test_h.ok((r->>'ok')::boolean and r->>'by' = 'union_vault' and (r->>'end_date')::date = today + 30, 'admin gives notice for Union Vault');
  reset role;
  raise notice 'ALL ENDING TESTS PASSED';
end $$;
rollback;
