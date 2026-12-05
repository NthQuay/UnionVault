-- Step 1 tests: agreement gating, two-party confirmation, re-acceptance, append-only, RLS, request details.
-- Runs against a THROWAWAY database only (uses fake users/partners; everything is rolled back at the end).
-- Usage: psql -d <scratch db> -v ON_ERROR_STOP=1 -f supabase/tests/agreements_test.sql
begin;
create schema test_h;
grant usage on schema test_h to public;
create or replace function test_h.ok(cond boolean, msg text) returns void language plpgsql as $$
begin if cond is not true then raise exception 'FAIL: %', msg; else raise notice 'ok - %', msg; end if; end $$;
create or replace function test_h.as_user(u uuid) returns void language plpgsql as $$
begin perform set_config('request.jwt.claim.sub', coalesce(u::text, ''), true); end $$;

insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000000a1', 'admin@test.invalid'),
  ('00000000-0000-0000-0000-0000000000b1', 'partnerb@test.invalid'),
  ('00000000-0000-0000-0000-0000000000c1', 'partnerc@test.invalid');
insert into public.app_admins (user_id) values ('00000000-0000-0000-0000-0000000000a1');
insert into public.partners (id, user_id, code, name, contact_email, rate) values
  ('10000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-0000000000b1', 'testb', 'Test Partner B', 'b@test.invalid', 0.2),
  ('10000000-0000-0000-0000-00000000000c', '00000000-0000-0000-0000-0000000000c1', 'testc', 'Test Partner C', 'c@test.invalid', 0.1);
delete from public.partner_terms;   -- scratch DB only

do $$
declare
  admin uuid := '00000000-0000-0000-0000-0000000000a1'; ub uuid := '00000000-0000-0000-0000-0000000000b1'; uc uuid := '00000000-0000-0000-0000-0000000000c1';
  pb uuid := '10000000-0000-0000-0000-00000000000b'; pc uuid := '10000000-0000-0000-0000-00000000000c';
  r jsonb; t1 uuid; t2 uuid; t3 uuid; n int;
begin
  -- no agreement published yet
  perform test_h.ok(public.partner_agreement_status(pb) = 'not_accepted', 'no published agreement -> not_accepted');
  perform test_h.ok(public.partner_has_accepted_current_terms(pb) = false, 'gate is closed with no agreement');

  -- only an admin may publish
  set local role authenticated; perform test_h.as_user(ub);
  r := public.admin_publish_agreement(null, 'v1', 'Agreement', 'text', null);
  perform test_h.ok(r->>'error' = 'admin_only', 'partner cannot publish an agreement');
  perform test_h.as_user(admin);
  r := public.admin_publish_agreement(null, 'v1', 'Agreement', 'Version one text', null);
  perform test_h.ok((r->>'ok')::boolean, 'admin publishes the standard agreement v1'); t1 := (r->>'terms_id')::uuid;
  r := public.admin_publish_agreement(null, 'v1', 'Agreement', 'dup', null);
  perform test_h.ok(r->>'error' = 'version_exists', 'duplicate version label is refused');

  -- partner side: checkbox required, request details captured
  perform test_h.as_user(ub);
  perform set_config('request.headers', '{"x-forwarded-for":"203.0.113.9, 10.0.0.1","user-agent":"TestAgent/1.0"}', true);
  r := public.confirm_agreement(t1, false, 'Test Signer');
  perform test_h.ok(r->>'error' = 'confirmation_required', 'unticked confirmation is refused');
  perform test_h.ok(public.partner_agreement_status(pb) = 'not_accepted', 'still not_accepted after refused confirmation');
  r := public.confirm_agreement(t1, true, '');
  perform test_h.ok(r->>'error' = 'full_name_required', 'a typed name is required');
  r := public.confirm_agreement(t1, true, 'Ben');
  perform test_h.ok(r->>'error' = 'full_name_required', 'a single word is not a full name');
  r := public.confirm_agreement(t1, true, '   ');
  perform test_h.ok(r->>'error' = 'full_name_required', 'blank name refused');
  r := public.confirm_agreement(t1, true, '  Ben   Test-Signer ');
  perform test_h.ok((r->>'ok')::boolean and r->>'status' = 'partner_confirmed', 'partner confirms -> partner_confirmed');
  perform test_h.ok(public.partner_has_accepted_current_terms(pb) = false, 'gate still closed with only the partner confirmed');
  r := public.confirm_agreement(t1, true, 'Test Signer');
  perform test_h.ok((r->>'already')::boolean, 'confirming twice is harmless (no duplicate row)');
  reset role;
  select count(*) into n from public.agreement_confirmations where partner_id = pb and terms_id = t1 and party = 'partner'
     and ip_address = '203.0.113.9' and user_agent = 'TestAgent/1.0' and statement = 'I confirm that I have signed this agreement' and confirmed_by = ub;
  perform test_h.ok(n = 1, 'IP (first address), user agent, user and the ticked statement are recorded');

  -- a partner cannot confirm for Union Vault; only an admin can
  set local role authenticated; perform test_h.as_user(ub);
  r := public.admin_confirm_agreement(pb, t1, true, 'Test Signer');
  perform test_h.ok(r->>'error' = 'admin_only', 'partner cannot confirm on behalf of Union Vault');
  perform test_h.as_user(admin);
  r := public.admin_confirm_agreement(pb, t1, false, 'Test Signer');
  perform test_h.ok(r->>'error' = 'confirmation_required', 'Union Vault confirmation also needs the tick');
  r := public.admin_confirm_agreement(pb, t1, true, 'Test Signer');
  perform test_h.ok(r->>'status' = 'active', 'both confirmed -> active');
  reset role;
  perform test_h.ok(public.partner_has_accepted_current_terms(pb), 'gate opens when active');
  perform test_h.ok(public.partner_agreement_started_at(pb) is not null, 'Start Date is set when the agreement becomes active');
  perform test_h.ok(public.partner_agreement_status(pc) = 'not_accepted', 'other partner unaffected');

  -- payouts are blocked until active (B active, C not)
  set local role authenticated; perform test_h.as_user(admin);
  r := public.affiliate_create_payout(pc, date '2026-07-01');
  perform test_h.ok(r->>'status' = 'terms_not_accepted', 'payout for a partner without an active agreement is blocked');
  r := public.affiliate_create_payout(pb, date '2026-07-01');
  perform test_h.ok(r->>'status' <> 'terms_not_accepted', 'payout is not blocked by the gate once active (nothing_due here)');
  reset role;

  -- append-only
  begin update public.agreement_confirmations set ip_address = 'x'; perform test_h.ok(false, 'update should have failed');
  exception when sqlstate 'P0001' then perform test_h.ok(true, 'confirmations cannot be updated (even by the table owner)'); end;
  begin delete from public.agreement_confirmations; perform test_h.ok(false, 'delete should have failed');
  exception when sqlstate 'P0001' then perform test_h.ok(true, 'confirmations cannot be deleted'); end;
  begin truncate public.agreement_confirmations; perform test_h.ok(false, 'truncate should have failed');
  exception when sqlstate 'P0001' then perform test_h.ok(true, 'confirmations cannot be truncated'); end;
  begin update public.audit_log set action = 'x'; perform test_h.ok(false, 'audit update should have failed');
  exception when sqlstate 'P0001' then perform test_h.ok(true, 'audit log cannot be changed'); end;
  set local role authenticated; perform test_h.as_user(admin);
  begin insert into public.agreement_confirmations (partner_id, terms_id, party, statement) values (pc, t1, 'partner', 'forged'); perform test_h.ok(false, 'direct insert should have failed');
  exception when insufficient_privilege then perform test_h.ok(true, 'clients cannot insert confirmations directly (not even an admin)'); end;
  reset role;

  -- re-acceptance after a new version
  set local role authenticated; perform test_h.as_user(admin);
  r := public.admin_publish_agreement(null, 'v2', 'Agreement', 'Version two text', null); t2 := (r->>'terms_id')::uuid;
  reset role;
  perform test_h.ok(public.partner_agreement_status(pb) = 'not_accepted', 'new version published -> partner must re-accept');
  perform test_h.ok(public.partner_has_accepted_current_terms(pb) = false, 'payout gate closes again on a new version');
  set local role authenticated; perform test_h.as_user(ub);
  r := public.confirm_agreement(t1, true, 'Test Signer');
  perform test_h.ok(r->>'error' = 'not_current_version', 'confirming the old version is refused');
  r := public.confirm_agreement(t2, true, 'Test Signer');
  perform test_h.ok(r->>'status' = 'partner_confirmed', 'partner re-confirms v2');
  perform test_h.as_user(admin);
  perform test_h.ok(public.admin_confirm_agreement(pb, t2, true, 'Test Signer')->>'status' = 'active', 'Union Vault re-confirms v2 -> active again');
  reset role;
  select count(*) into n from public.agreement_confirmations where partner_id = pb; perform test_h.ok(n = 4, 'history keeps all four confirmations (v1 and v2)');

  -- a future-dated version is not current yet; a partner-specific version beats the standard one
  set local role authenticated; perform test_h.as_user(admin);
  r := public.admin_publish_agreement(null, 'v3-future', 'Agreement', 'later', current_date + 30);
  reset role;
  perform test_h.ok(public.partner_agreement_status(pb) = 'active', 'future-dated version does not change the current status');
  set local role authenticated; perform test_h.as_user(admin);
  r := public.admin_publish_agreement(pb, 'b-special', 'Special', 'Partner B text', null); t3 := (r->>'terms_id')::uuid;
  reset role;
  perform test_h.ok(public.current_terms_id(pb) = t3 and public.current_terms_id(pc) = t2, 'partner-specific agreement takes priority; others keep the standard one');

  -- row-level security: partners see only their own confirmations; admin sees all
  set local role authenticated; perform test_h.as_user(uc);
  select count(*) into n from public.agreement_confirmations; perform test_h.ok(n = 0, 'partner C cannot see partner B''s confirmations');
  select count(*) into n from public.audit_log; perform test_h.ok(n = 0, 'partner cannot read the audit log');
  perform test_h.as_user(ub);
  select count(*) into n from public.agreement_confirmations where partner_id = pc; perform test_h.ok(n = 0, 'partner B cannot see partner C''s rows');
  select count(*) into n from public.agreement_confirmations; perform test_h.ok(n = 4, 'partner B sees its own rows');
  perform test_h.as_user(admin);
  select count(*) into n from public.audit_log where action like 'agreement.%'; perform test_h.ok(n >= 6, 'admin can read the audit log of confirmations and publications');
  perform test_h.ok(not exists (select 1 from public.audit_log where detail::text ~* '@|email'), 'audit log holds no personal information');
  reset role;
  reset role;
  perform test_h.ok(exists (select 1 from public.agreement_confirmations where partner_id = pb and party = 'partner' and signed_name = 'Ben Test-Signer'), 'signed name is stored (tidied) on the record');
  raise notice 'ALL STEP 1 TESTS PASSED';
end $$;
rollback;
