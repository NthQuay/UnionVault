-- admin_agreement_copy: admin sees text + signatures; partner and anon do not. Fake data, rolled back. Needs migrations through 20261215.
begin;
create schema test_h; grant usage on schema test_h to public;
create function test_h.ok(cond boolean, msg text) returns void language plpgsql as $$
begin if cond is not true then raise exception 'FAIL: %', msg; else raise notice 'ok - %', msg; end if; end $$;
create function test_h.as_user(u uuid) returns void language plpgsql as $$ begin perform set_config('request.jwt.claim.sub', coalesce(u::text, ''), true); end $$;
insert into auth.users (id, email, created_at) values
  ('00000000-0000-0000-0000-0000000000a1', 'admin@test.invalid', now()), ('00000000-0000-0000-0000-0000000000b1', 'partnerb@test.invalid', now());
insert into public.app_admins (user_id) values ('00000000-0000-0000-0000-0000000000a1');
insert into public.partners (id, user_id, code, name, rate, vendor_id) values
  ('10000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-0000000000b1', 'testb', 'Test Partner B', 0.2, 'testb');
delete from public.partner_terms;
insert into public.partner_terms (id, version, title, body_md, effective_from) values
  ('20000000-0000-0000-0000-000000000001', 'v-test', 'Test Agreement', '# Test' || E'\n\n| a | b |\n| - | - |\n| 1 | 2 |', current_date);
do $$
declare r jsonb;
begin
  perform test_h.as_user('00000000-0000-0000-0000-0000000000b1');
  r := public.admin_agreement_copy('10000000-0000-0000-0000-00000000000b');
  perform test_h.ok(r->>'error' = 'admin_only', 'a partner cannot read it');
  perform test_h.as_user(null);
  r := public.admin_agreement_copy('10000000-0000-0000-0000-00000000000b');
  perform test_h.ok(r->>'error' = 'admin_only', 'signed-out cannot read it');
  perform test_h.as_user('00000000-0000-0000-0000-0000000000b1');
  perform public.confirm_agreement('20000000-0000-0000-0000-000000000001', true, 'Pat Partner');
  perform test_h.as_user('00000000-0000-0000-0000-0000000000a1');
  r := public.admin_agreement_copy('10000000-0000-0000-0000-00000000000b');
  perform test_h.ok(r->>'partner_signed_name' = 'Pat Partner' and r->'terms'->>'body_md' like '%| a | b |%', 'admin sees text and partner signature');
  perform test_h.ok(r->>'union_vault_signed_name' is null and r->>'status' = 'partner_confirmed', 'UV not signed yet');
  perform public.admin_confirm_agreement('10000000-0000-0000-0000-00000000000b', '20000000-0000-0000-0000-000000000001', true, 'Una Vault');
  r := public.admin_agreement_copy('10000000-0000-0000-0000-00000000000b');
  perform test_h.ok(r->>'union_vault_signed_name' = 'Una Vault' and r->>'status' = 'active', 'both signed, active');
  r := public.admin_agreement_copy('10000000-0000-0000-0000-0000000000ff');
  perform test_h.ok(r->>'error' = 'not_a_partner', 'unknown partner');
end $$;
rollback;
