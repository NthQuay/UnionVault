-- Payment details. Fake data only, rolled back. Needs migrations through 20261218.
begin;
create schema test_h; grant usage on schema test_h to public;
create function test_h.ok(cond boolean, msg text) returns void language plpgsql as $$
begin if cond is not true then raise exception 'FAIL: %', msg; else raise notice 'ok - %', msg; end if; end $$;
create function test_h.as_user(u uuid) returns void language plpgsql as $$ begin perform set_config('request.jwt.claim.sub', coalesce(u::text, ''), true); end $$;
insert into auth.users (id, email, created_at) values
  ('00000000-0000-0000-0000-0000000000a1', 'admin@test.invalid', now()), ('00000000-0000-0000-0000-0000000000b1', 'pb@test.invalid', now()),
  ('00000000-0000-0000-0000-0000000000c1', 'pc@test.invalid', now());
insert into public.app_admins (user_id) values ('00000000-0000-0000-0000-0000000000a1');
insert into public.partners (id, user_id, code, name, rate, vendor_id) values
  ('10000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-0000000000b1', 'testb', 'Test Partner B', 0.2, 'testb'),
  ('10000000-0000-0000-0000-00000000000c', '00000000-0000-0000-0000-0000000000c1', 'testc', 'Test Partner C', 0.2, 'testc');
delete from public.partner_terms;
do $$
declare admin uuid := '00000000-0000-0000-0000-0000000000a1'; t uuid;
begin
  set local role authenticated; perform test_h.as_user(admin);
  t := ((public.admin_publish_agreement(null, 'v1', 'Agreement', 'text', null))->>'terms_id')::uuid;
  perform test_h.as_user('00000000-0000-0000-0000-0000000000b1'); perform public.confirm_agreement(t, true, 'Test Signer');
  perform test_h.as_user(admin); perform public.admin_confirm_agreement('10000000-0000-0000-0000-00000000000b', t, true, 'Test Signer');
  reset role;
end $$;

do $$
declare r jsonb; admin uuid := '00000000-0000-0000-0000-0000000000a1'; b uuid := '00000000-0000-0000-0000-0000000000b1'; c uuid := '00000000-0000-0000-0000-0000000000c1'; pb uuid := '10000000-0000-0000-0000-00000000000b';
begin
  set local role authenticated;
  perform test_h.as_user(admin);
  perform test_h.ok(public.admin_save_uv_details('Union Vault Pty Ltd', '012345', '12345678', 'pay@test.invalid')->>'ok' = 'true', 'admin saves Union Vault details');
  perform test_h.ok(public.admin_save_uv_details('X', '012345', '12345678', null)->>'error' = 'bad_name', 'short name rejected');
  perform test_h.ok(public.admin_save_uv_details('Union Vault', '1234', '12345678', null)->>'error' = 'bad_bsb', 'bad BSB rejected');
  perform test_h.ok(public.admin_save_uv_details('Union Vault', '012345', 'abc', null)->>'error' = 'bad_account', 'bad account rejected');
  perform test_h.ok(public.payment_details_view(null)->'uv'->>'bsb' = '012-345', 'BSB normalised');
  perform test_h.ok((public.payment_details_view(null)->'uv'->>'changed')::boolean = false, 'first entry is not flagged as a change');
  perform test_h.as_user(b);
  r := public.payment_details_view();
  perform test_h.ok(r->'uv'->>'account_number' = '12345678', 'signed partner sees Union Vault details');
  perform test_h.ok(public.save_my_payment_details('Test Partner B', '062-000', '555 5555')->>'ok' = 'true', 'partner saves own details');
  perform test_h.ok(public.payment_details_view()->'partner'->>'account_number' = '5555555', 'partner reads own details');
  perform test_h.as_user(c);
  r := public.payment_details_view();
  perform test_h.ok(r->'uv' = 'null'::jsonb and r->'partner' = 'null'::jsonb, 'partner without a signed agreement sees nothing');
  perform test_h.ok(public.save_my_payment_details('Test Partner C', '062000', '5551111')->>'ok' = 'true', 'unsigned partner can still enter their own details');
  perform test_h.ok(public.admin_save_uv_details('Evil', '062000', '5551111', null)->>'error' = 'admin_only', 'partner cannot save Union Vault details');
  perform test_h.as_user(admin);
  perform test_h.ok(public.payment_details_view(pb)->'partner'->>'bsb' = '062-000', 'admin reads a partner''s details');
  perform test_h.ok(public.bank_change_notice() = jsonb_build_object('to', '[]'::jsonb), 'no notice for an unchanged first entry');
  -- change
  perform public.admin_save_uv_details('Union Vault Pty Ltd', '012345', '87654321', 'pay@test.invalid');
  perform test_h.ok((public.payment_details_view(null)->'uv'->>'changed')::boolean, 'a changed detail is flagged');
  r := public.bank_change_notice();
  perform test_h.ok(r->>'by' = 'uv' and jsonb_array_length(r->'to') = 1 and r->'to'->>0 = 'pb@test.invalid', 'notice goes to the signed partner only, by Union Vault');
  perform test_h.ok(not (r::text like '%87654321%'), 'notice never carries account numbers');
  perform test_h.ok(public.bank_change_notice() = jsonb_build_object('to', '[]'::jsonb), 'a change is only announced once');
  perform test_h.ok(public.admin_save_uv_details('Union Vault Pty Ltd', '012-345', '87654321', 'pay@test.invalid')->>'unchanged' = 'true', 'saving identical details is a no-op');
  perform test_h.as_user(b);
  perform public.save_my_payment_details('Test Partner B', '062000', '5559999');
  r := public.bank_change_notice();
  perform test_h.ok(r->>'by' = 'partner' and r->'to'->>0 = 'admin@test.invalid', 'partner change notifies the admins');
  reset role;
  perform test_h.ok((select count(*) from public.audit_log where action = 'payment_details.changed') = 5, 'audit rows written');
  perform test_h.ok(not exists (select 1 from public.audit_log where detail::text like '%5559999%' or detail::text like '%87654321%'), 'audit never holds account numbers');
  set local role anon;
  begin perform 1 from public.payment_details; perform test_h.ok(false, 'anon read'); exception when insufficient_privilege then perform test_h.ok(true, 'anon cannot read the table'); end;
  reset role;
end $$;
rollback;
