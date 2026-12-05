-- Step 2 tests: statement gate, held (pending) commission, audit of rate changes / payouts / exports.
-- Throwaway database only (fake data, rolled back). Needs 20261206 and 20261207 applied.
begin;
create schema test_h; grant usage on schema test_h to public;
create function test_h.ok(cond boolean, msg text) returns void language plpgsql as $$
begin if cond is not true then raise exception 'FAIL: %', msg; else raise notice 'ok - %', msg; end if; end $$;
create function test_h.as_user(u uuid) returns void language plpgsql as $$ begin perform set_config('request.jwt.claim.sub', coalesce(u::text, ''), true); end $$;

insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000000a1', 'admin@test.invalid'), ('00000000-0000-0000-0000-0000000000b1', 'partnerb@test.invalid'),
  ('00000000-0000-0000-0000-0000000000c1', 'partnerc@test.invalid'), ('00000000-0000-0000-0000-0000000000d1', 'couple@test.invalid');
insert into public.app_admins (user_id) values ('00000000-0000-0000-0000-0000000000a1');
insert into public.partners (id, user_id, code, name, rate, vendor_id) values
  ('10000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-0000000000b1', 'testb', 'Test Partner B', 0.2, 'testb'),
  ('10000000-0000-0000-0000-00000000000c', '00000000-0000-0000-0000-0000000000c1', 'testc', 'Test Partner C', 0.1, 'testc');
delete from public.partner_terms; delete from public.audit_log where false;
-- one referred couple with commission in Q3 2026 for partner B
insert into public.referrals (id, user_id, partner_id, code, clicked_at, signed_up_at, status)
  values ('20000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000000d1', '10000000-0000-0000-0000-00000000000b', 'testb', '2026-07-01', '2026-07-01', 'attributed');
insert into public.commission_entries (partner_id, referral_id, kind, status, source, stripe_event_id, stripe_invoice_id, currency, gross_cents, tax_cents, basis, rate, commission_cents, occurred_at, period_start, plan_months)
  values ('10000000-0000-0000-0000-00000000000b', '20000000-0000-0000-0000-000000000001', 'payment', 'pending', 'subscription', 'evt_t1', 'inv_t1', 'aud', 7800, 0, 'ex_tax', 0.2, 1560, '2026-07-15', '2026-07-01', 12);

do $$
declare
  admin uuid := '00000000-0000-0000-0000-0000000000a1'; ub uuid := '00000000-0000-0000-0000-0000000000b1'; uc uuid := '00000000-0000-0000-0000-0000000000c1';
  pb uuid := '10000000-0000-0000-0000-00000000000b'; pc uuid := '10000000-0000-0000-0000-00000000000c';
  r jsonb; t1 uuid; t2 uuid; n int; po uuid; d jsonb;
begin
  r := (select public.admin_publish_agreement(null, 'v1', 'Agreement', 'text', null)); -- as superuser is_admin() is false, so this is refused
  perform test_h.ok(r->>'error' = 'admin_only', 'sanity: publishing needs an admin session');
  set local role authenticated; perform test_h.as_user(admin);
  t1 := ((public.admin_publish_agreement(null, 'v1', 'Agreement', 'text', null))->>'terms_id')::uuid;
  reset role;

  -- STATEMENT GATE: commission accrues but the partner sees no statements until active
  select count(*) into n from public.commission_entries where partner_id = pb; perform test_h.ok(n = 1, 'commission accrued as pending while no agreement is active (never voided)');
  perform test_h.ok((select status from public.commission_entries where partner_id = pb) = 'pending', 'held commission stays pending');
  set local role authenticated; perform test_h.as_user(ub);
  select count(*) into n from public.partner_statements(); perform test_h.ok(n = 0, 'no statements before the agreement is active');
  select count(*) into n from public.partner_statement_lines(date '2026-07-01'); perform test_h.ok(n = 0, 'no statement lines before the agreement is active');
  perform public.confirm_agreement(t1, true, 'Test Signer');
  select count(*) into n from public.partner_statements(); perform test_h.ok(n = 0, 'still none with only the partner confirmed');
  perform test_h.as_user(admin); perform public.admin_confirm_agreement(pb, t1, true, 'Test Signer');
  perform test_h.as_user(ub);
  select count(*) into n from public.partner_statements(); perform test_h.ok(n = 1, 'statements appear once both have confirmed');
  select count(*) into n from public.partner_statement_lines(date '2026-07-01'); perform test_h.ok(n >= 1, 'statement lines appear once active');
  perform test_h.ok((select earned_cents from public.partner_statements()) = 1560, 'held commission is released in full when active');
  -- another partner never sees B's statements
  perform test_h.as_user(uc);
  select count(*) into n from public.partner_statements(); perform test_h.ok(n = 0, 'other partner sees none of B''s statements');
  -- a new version closes the gate again
  perform test_h.as_user(admin); t2 := ((public.admin_publish_agreement(null, 'v2', 'Agreement', 'text 2', null))->>'terms_id')::uuid;
  perform test_h.as_user(ub);
  select count(*) into n from public.partner_statements(); perform test_h.ok(n = 0, 'a new agreement version hides statements until both re-confirm');
  perform public.confirm_agreement(t2, true, 'Test Signer'); perform test_h.as_user(admin); perform public.admin_confirm_agreement(pb, t2, true, 'Test Signer');
  reset role;

  -- AUDIT: rate / terms changes
  update public.partners set rate = 0.25 where id = pb;
  select detail into d from public.audit_log where action = 'partner.terms_changed' and partner_id = pb order by id desc limit 1;
  perform test_h.ok(d->'rate' = '[0.2000, 0.2500]'::jsonb, 'rate change is logged with old and new values');
  select count(*) into n from public.audit_log where action = 'partner.terms_changed' and partner_id = pb;
  update public.partners set name = 'Renamed' where id = pb;
  perform test_h.ok((select count(*) from public.audit_log where action = 'partner.terms_changed' and partner_id = pb) = n, 'unrelated edits are not logged as term changes');
  update public.partners set attribution_days = 90 where id = pb;
  perform test_h.ok((select detail->'attribution_days' from public.audit_log where action = 'partner.terms_changed' and partner_id = pb order by id desc limit 1) = '[null, 90]'::jsonb, 'attribution change is logged');

  -- AUDIT: payouts
  set local role authenticated; perform test_h.as_user(admin);
  r := public.affiliate_create_payout(pb, date '2026-07-01'); perform test_h.ok(r->>'status' = 'created', 'payout created for the active partner');
  po := (r->>'payout_id')::uuid;
  perform test_h.ok(exists (select 1 from public.audit_log where action = 'payout.created' and detail->>'payout_id' = po::text), 'payout creation is logged');
  r := public.affiliate_void_payout(po); perform test_h.ok(r->>'status' = 'voided', 'draft payout cancelled');
  perform test_h.ok(exists (select 1 from public.audit_log where action = 'payout.cancelled' and detail->>'payout_id' = po::text), 'payout cancellation is logged');
  r := public.affiliate_create_payout(pb, date '2026-07-01'); po := (r->>'payout_id')::uuid;
  r := public.affiliate_mark_payout_paid(po, 'REF1', null); perform test_h.ok(r->>'status' = 'receipt_required', 'marking paid still needs a receipt');
  r := public.affiliate_mark_payout_paid(po, 'REF1', 'receipts/x.pdf'); perform test_h.ok(r->>'status' = 'paid', 'payout marked paid with receipt');
  reset role;
  select detail into d from public.audit_log where action = 'payout.paid' and detail->>'payout_id' = po::text;
  perform test_h.ok((d->>'has_receipt')::boolean and d->>'total_cents' = '1560', 'payout paid is logged (amount and receipt flag)');

  -- AUDIT: exports
  set local role authenticated; perform test_h.as_user(ub);
  perform public.log_export('click_list_csv', pc, 7);     -- tries to log against another partner
  perform public.log_export('not_a_kind', pb, 1);
  reset role;
  perform test_h.ok(exists (select 1 from public.audit_log where action = 'export.click_list_csv' and partner_id = pb and detail->>'rows' = '7'), 'partner export is logged against its own partner id');
  perform test_h.ok(not exists (select 1 from public.audit_log where action = 'export.click_list_csv' and partner_id = pc), 'a partner cannot log against someone else');
  perform test_h.ok(not exists (select 1 from public.audit_log where action = 'export.not_a_kind'), 'unknown export kinds are ignored');
  set local role authenticated; perform test_h.as_user(ub);
  select count(*) into n from public.admin_vendor_referral_export('testb', now() - interval '1 day', now() + interval '1 day'); perform test_h.ok(n = 0, 'partner gets nothing from the admin export');
  reset role;
  perform test_h.ok(not exists (select 1 from public.audit_log where action = 'export.admin_referral_export'), 'failed (non-admin) export attempts are not logged as exports');
  set local role authenticated; perform test_h.as_user(admin);
  perform public.admin_vendor_referral_export('testb', now() - interval '1 day', now() + interval '1 day');
  reset role;
  perform test_h.ok(exists (select 1 from public.audit_log where action = 'export.admin_referral_export' and detail->>'vendor' = 'testb'), 'admin referral export is logged');

  -- audit readable by admin only, and holds no personal information
  set local role authenticated; perform test_h.as_user(ub);
  select count(*) into n from public.admin_audit_log(100); perform test_h.ok(n = 0, 'partner cannot read the audit trail');
  perform test_h.as_user(admin);
  select count(*) into n from public.admin_audit_log(100); perform test_h.ok(n >= 8, 'admin can read the audit trail');
  reset role;
  perform test_h.ok(not exists (select 1 from public.audit_log where detail::text ~* '@|test\.invalid'), 'audit trail holds no email addresses');
  raise notice 'ALL STEP 2 TESTS PASSED';
end $$;
rollback;
