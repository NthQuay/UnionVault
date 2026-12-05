-- Details typed in at signing: validation, storage, read-back, notice email. Fake data, rolled back. Needs migrations through 20261216.
begin;
create schema test_h; grant usage on schema test_h to public;
create function test_h.ok(cond boolean, msg text) returns void language plpgsql as $$
begin if cond is not true then raise exception 'FAIL: %', msg; else raise notice 'ok - %', msg; end if; end $$;
create function test_h.as_user(u uuid) returns void language plpgsql as $$ begin perform set_config('request.jwt.claim.sub', coalesce(u::text, ''), true); end $$;
insert into auth.users (id, email, created_at) values
  ('00000000-0000-0000-0000-0000000000a1', 'admin@test.invalid', now()), ('00000000-0000-0000-0000-0000000000b1', 'partnerb@test.invalid', now()),
  ('00000000-0000-0000-0000-0000000000c1', 'partnerc@test.invalid', now());
insert into public.app_admins (user_id) values ('00000000-0000-0000-0000-0000000000a1');
insert into public.partners (id, user_id, code, name, rate, vendor_id, contact_email) values
  ('10000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-0000000000b1', 'testb', 'Test Partner B', 0.2, 'testb', 'login-b@test.invalid'),
  ('10000000-0000-0000-0000-00000000000c', '00000000-0000-0000-0000-0000000000c1', 'testc', 'Test Partner C', 0.2, 'testc', 'login-c@test.invalid');
delete from public.partner_terms;
insert into public.partner_terms (id, version, title, body_md, effective_from, partner_id) values
  ('20000000-0000-0000-0000-000000000001', 'tagged', 'Tagged', 'Between {{vendor_legal_name}} ABN {{vendor_abn}} of {{vendor_address}}, notices to {{vendor_notice_email}}.', current_date, '10000000-0000-0000-0000-00000000000b'),
  ('20000000-0000-0000-0000-000000000002', 'plain', 'Plain', 'No tags here.', current_date, '10000000-0000-0000-0000-00000000000c');
do $$
declare r jsonb; t1 uuid := '20000000-0000-0000-0000-000000000001'; t2 uuid := '20000000-0000-0000-0000-000000000002'; good jsonb;
begin
  perform test_h.ok(public._abn_valid('51 824 753 556') and not public._abn_valid('51 824 753 557') and not public._abn_valid('123'), 'ABN checksum');
  good := jsonb_build_object('legal_name', 'Storyline Ceremonies Pty Ltd', 'abn', '51 824 753 556', 'address', '1 Example St, Brisbane QLD 4000', 'notice_email', 'Ben@Example.com ');
  perform test_h.as_user('00000000-0000-0000-0000-0000000000b1');
  r := public.confirm_agreement(t1, true, 'Ben Example');
  perform test_h.ok(r->>'error' = 'details_required', 'tagged agreement needs the details');
  r := public.confirm_agreement(t1, true, 'Ben Example', good || '{"abn":"12345678901"}');
  perform test_h.ok(r->>'error' = 'bad_abn', 'bad ABN rejected');
  r := public.confirm_agreement(t1, true, 'Ben Example', good || '{"notice_email":"nope"}');
  perform test_h.ok(r->>'error' = 'bad_email', 'bad email rejected');
  r := public.confirm_agreement(t1, true, 'Ben Example', good || '{"address":"x"}');
  perform test_h.ok(r->>'error' = 'bad_address', 'short address rejected');
  r := public.confirm_agreement(t1, true, 'Ben Example', good || '{"legal_name":" "}');
  perform test_h.ok(r->>'error' = 'bad_legal_name', 'blank legal name rejected');
  perform test_h.ok(not exists (select 1 from public.agreement_confirmations where partner_id = '10000000-0000-0000-0000-00000000000b'), 'nothing stored by the rejected attempts');
  r := public.confirm_agreement(t1, true, 'Ben Example', good);
  perform test_h.ok((r->>'ok')::boolean, 'valid details accepted');
  r := public.my_agreement();
  perform test_h.ok(r->'partner_details'->>'abn' = '51824753556' and r->'partner_details'->>'notice_email' = 'ben@example.com' and r->'partner_details'->>'legal_name' = 'Storyline Ceremonies Pty Ltd', 'details normalised and read back');
  r := public.confirm_agreement(t1, true, 'Someone Else', good || '{"legal_name":"Changed Pty Ltd"}');
  perform test_h.ok((r->>'already')::boolean and (public.my_agreement()->'partner_details'->>'legal_name') = 'Storyline Ceremonies Pty Ltd', 'locked once signed');
  -- an untagged agreement needs no details
  perform test_h.as_user('00000000-0000-0000-0000-0000000000c1');
  r := public.confirm_agreement(t2, true, 'Cleo Partner');
  perform test_h.ok((r->>'ok')::boolean and public.my_agreement()->'partner_details' = 'null'::jsonb, 'untagged agreement signs without details');
  -- admin sees the details; notices go to the notice email
  perform test_h.as_user('00000000-0000-0000-0000-0000000000a1');
  perform test_h.ok(public.admin_agreement_copy('10000000-0000-0000-0000-00000000000b')->'partner_details'->>'address' = '1 Example St, Brisbane QLD 4000', 'admin sees the details');
  update public.partners set notice_given_at = now(), notice_given_by = 'partner', agreement_end_date = current_date + 30 where id in ('10000000-0000-0000-0000-00000000000b', '10000000-0000-0000-0000-00000000000c');
  perform test_h.ok(public.notice_for_email('10000000-0000-0000-0000-00000000000b')->>'contact_email' = 'ben@example.com', 'notice goes to the signed notice email');
  perform test_h.ok(public.notice_for_email('10000000-0000-0000-0000-00000000000c')->>'contact_email' = 'login-c@test.invalid', 'falls back to the contact email');
end $$;
rollback;
