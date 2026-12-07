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
  -- the day before the end date SC still has full access: it can report bookings and confirm Deposits through the whole notice period
  update public.partners set agreement_end_date = today + 1 where id = pb;
  set local role authenticated; perform test_h.as_user(ub);
  perform test_h.ok(public.vendor_click_list_access(), 'full access on the last day of the notice period');
  select count(*) into n from public.vendor_click_list(); perform test_h.ok(n = 1, 'the Click List is complete during the notice period');
  r := public.vendor_set_booking(ref1, 'celebrancy_package', 100000, today - 10, today); perform test_h.ok((r->>'ok')::boolean, 'a booking can be reported during the notice period');
  perform test_h.ok(public.vendor_confirm_deposit(ref1, today)->>'ok' = 'true', 'a Deposit can be confirmed during the notice period');
  reset role;
  -- the end date arrives
  update public.partners set agreement_end_date = today where id = pb;
  perform test_h.ok(public.partner_agreement_status(pb) = 'ended', 'status becomes ended on the end date');
  perform test_h.ok(public.partner_has_accepted_current_terms(pb), 'UV can still settle the final statement');
  perform test_h.ok(not public.partner_agreement_live(pb), 'no longer live (featured label and shared details stop)');
  perform test_h.ok(not exists (select 1 from jsonb_array_elements(coalesce(public.recommended_vendors(), '[]'::jsonb)) e where (e->>'sharesDetails')::boolean and e->>'id' = 'testb'), 'listing no longer says details are shared');
  -- the whole Vendor Portal closes on the end date: no Click List, bookings, referrals, statements, payment details or listing editor for SC
  set local role authenticated; perform test_h.as_user(ub);
  perform test_h.ok(not public.vendor_click_list_access(), 'Click List access ends on the end date');
  select count(*) into n from public.vendor_click_list(); perform test_h.ok(n = 0, 'the Click List (and so its CSV) is empty for SC once ended');
  select count(*) into n from public.vendor_bookings(); perform test_h.ok(n = 0, 'bookings are not readable once ended');
  perform test_h.ok(public.vendor_set_booking(ref1, 'celebrancy_package', 100000, today - 10, today)->>'error' = 'not_allowed', 'no new or edited bookings once ended');
  perform test_h.ok(public.vendor_confirm_deposit(ref1, today)->>'error' = 'not_allowed', 'no Deposit confirmations once ended');
  perform test_h.ok(public.my_vendor_id() is null, 'the listing editor and click counts close once ended');
  select count(*) into n from public.vendor_clicks_all(); perform test_h.ok(n = 0, 'click counts are closed once ended');
  select count(*) into n from public.vendor_recent_clicks(); perform test_h.ok(n = 0, 'recent clicks are closed once ended');
  select count(*) into n from public.partner_referrals(); perform test_h.ok(n = 0, 'referrals are closed once ended');
  select count(*) into n from public.vendor_statements(); perform test_h.ok(n = 0, 'statements are closed once ended');
  select count(*) into n from public.commission_entries; perform test_h.ok(n = 0, 'commission rows are not readable once ended');
  select count(*) into n from public.statements; perform test_h.ok(n = 0, 'statement rows are not readable once ended');
  perform test_h.ok((public.partner_summary()->>'ended')::boolean and public.partner_summary()->'signups' is null, 'the overview shows only that the agreement ended');
  perform test_h.ok(public.my_agreement()->>'status' = 'ended' and public.my_agreement()->'terms' = 'null'::jsonb, 'the agreement screen shows only that it ended');
  perform test_h.ok(public.payment_details_view()->'uv' = 'null'::jsonb, 'UV bank details are not shown once ended');
  perform test_h.ok(public.save_my_payment_details('X', '123456', '12345678')->>'error' = 'portal_closed', 'bank details cannot be changed once ended');
  perform test_h.ok(public.submit_profile_change('{"name":"x"}'::jsonb)->>'error' = 'not_a_partner', 'the listing cannot be edited once ended');
  -- nothing is deleted: UV still has all of it
  reset role;
  perform test_h.ok((select count(*) from public.vendor_clicks where vendor_id = 'testb') = 1 and (select count(*) from public.vendor_bookings where couple_ref = ref1) = 1, 'the Click List and bookings are kept in the database');
  set local role authenticated; perform test_h.as_user(admin);
  perform test_h.ok((select count(*) from public.admin_vendor_bookings() where couple_ref = ref1) = 1, 'UV still sees the bookings');
  -- the final statement and invoice: issued by UV, emailed (SC cannot log in), settled by UV on SC's behalf
  reset role; update public.partners set agreement_end_date = today - 1 where id = pb; set local role authenticated; perform test_h.as_user(admin);
  r := public.admin_issue_statement(pb, null, true); perform test_h.ok((r->>'ok')::boolean, 'UV can still issue the final statement');
  reset role;
  v := public.statement_for_email((r->>'statement_id')::uuid);
  perform test_h.ok((v->>'portal_ended')::boolean and jsonb_array_length(v->'lines') = 1 and v->>'invoice_no' is not null and v->'invoice_from' is not null and v->'invoice_to' is not null, 'the final statement email data carries the lines and the invoice');
  set local role authenticated; perform test_h.as_user(ub);
  perform test_h.ok(public.record_statement_payment((r->>'statement_id')::uuid, today, 'REF123', ub::text)->>'error' = 'not_allowed', 'SC cannot record a payment once ended');
  perform test_h.as_user(admin);
  perform test_h.ok(public.record_statement_payment((r->>'statement_id')::uuid, today, 'REF123', pb::text || '/' || (r->>'statement_id') || '/r.pdf')->>'ok' = 'true', 'UV records the final payment on SC''s behalf');
  reset role; update public.partners set agreement_end_date = today where id = pb;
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
