-- Admin vendor order. Fake data only, rolled back. Needs migrations through 20261223.
begin;
create schema test_h; grant usage on schema test_h to public;
create function test_h.ok(cond boolean, msg text) returns void language plpgsql as $$
begin if cond is not true then raise exception 'FAIL: %', msg; else raise notice 'ok - %', msg; end if; end $$;
insert into auth.users (id, email, created_at) values ('00000000-0000-0000-0000-0000000000a1', 'admin@test.invalid', now()), ('00000000-0000-0000-0000-0000000000b1', 'u@test.invalid', now());
insert into public.app_admins (user_id) values ('00000000-0000-0000-0000-0000000000a1');
delete from public.vendor_profiles where vendor_id in ('zt1', 'zt2', 'zt3');
insert into public.vendor_profiles (vendor_id, name, category, category_label, mono, published, sort_order) values
  ('zt1', 'Zed One', 'Celebrants', 'Celebrant', 'Z1', true, 10), ('zt2', 'Zed Two', 'Celebrants', 'Celebrant', 'Z2', true, 20), ('zt3', 'Zed Three', 'Photographers', 'Photographer', 'Z3', false, 30);
grant usage on schema auth to public;
do $$
declare r jsonb;
begin
  -- a signed-in non-admin is refused
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000b1', true); set local role authenticated;
  perform test_h.ok((select count(*) from public.admin_vendor_order()) = 0, 'non-admin sees no list');
  perform test_h.ok(public.admin_set_vendor_order(array['zt2','zt1','zt3'])->>'error' = 'not_allowed', 'non-admin cannot reorder');
  reset role;
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000a1', true); set local role authenticated;
  perform test_h.ok((select count(*) from public.admin_vendor_order() where vendor_id like 'zt%') = 3, 'admin sees every vendor, published or not');
  r := public.admin_set_vendor_order(array['zt3','zt1','zt2']);
  perform test_h.ok(r->>'ok' = 'true', 'admin can reorder');
  perform test_h.ok((select array_agg(vendor_id order by sort_order) from public.admin_vendor_order() where vendor_id like 'zt%') = array['zt3','zt1','zt2'], 'new order is saved');
  perform test_h.ok(public.admin_set_vendor_order(array['zt1','zt1'])->>'error' = 'bad_list', 'duplicates refused');
  perform test_h.ok(public.admin_set_vendor_order(array['nope'])->>'error' = 'bad_list', 'unknown vendor refused');
  perform test_h.ok(public.admin_set_vendor_order(array[]::text[])->>'error' = 'bad_list', 'empty list refused');
  reset role;
  perform test_h.ok(exists (select 1 from public.audit_log where action = 'directory.reorder'), 'reorder is audited');
  set local role anon;
  begin perform public.admin_vendor_order(); perform test_h.ok(false, 'anon call'); exception when insufficient_privilege then perform test_h.ok(true, 'anon cannot call'); end;
  reset role;
end $$;
rollback;
