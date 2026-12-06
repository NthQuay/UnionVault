-- Six-month review reminder (clause 11.1). Fake data only, rolled back. Needs migrations through 20261222.
begin;
create schema test_h; grant usage on schema test_h to public;
create function test_h.ok(cond boolean, msg text) returns void language plpgsql as $$
begin if cond is not true then raise exception 'FAIL: %', msg; else raise notice 'ok - %', msg; end if; end $$;
insert into auth.users (id, email, created_at) values ('00000000-0000-0000-0000-0000000000a1', 'admin@test.invalid', now()), ('00000000-0000-0000-0000-0000000000b1', 'pb@test.invalid', now());
insert into public.app_admins (user_id) values ('00000000-0000-0000-0000-0000000000a1');
insert into public.partners (id, user_id, code, name, rate, vendor_id) values ('10000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-0000000000b1', 'testb', 'Test Partner B', 0.2, 'testb');
delete from public.partner_terms;
insert into public.partner_terms (id, version, title, body_md, effective_from) values ('20000000-0000-0000-0000-000000000001', 'v1', 'A', 'text', '2026-01-01');
insert into public.agreement_confirmations (partner_id, terms_id, party, statement, signed_name, confirmed_at) values
  ('10000000-0000-0000-0000-00000000000b', '20000000-0000-0000-0000-000000000001', 'partner', 's', 'x', '2026-02-10'),
  ('10000000-0000-0000-0000-00000000000b', '20000000-0000-0000-0000-000000000001', 'union_vault', 's', 'x', '2026-02-10');

do $$
declare n int; r record;
begin
  perform test_h.ok((select count(*) from public.agreement_review_due('2026-08-09')) = 0, 'not due the day before the six-month date');
  select * into r from public.agreement_review_due('2026-08-10');
  perform test_h.ok(r.name = 'Test Partner B' and r.started_on = '2026-02-10' and r.review_on = '2026-08-10', 'due on the six-month date, with the right dates');
  perform test_h.ok((select count(*) from public.agreement_review_due('2026-12-01')) = 1, 'still listed later until it has been reminded (catches a missed day)');
  perform public.mark_agreement_review_reminded('10000000-0000-0000-0000-00000000000b');
  perform test_h.ok((select count(*) from public.agreement_review_due('2026-12-01')) = 0, 'reminded only once');
  update public.partners set review_reminded_at = null, agreement_end_date = '2026-07-01' where id = '10000000-0000-0000-0000-00000000000b';
  perform test_h.ok((select count(*) from public.agreement_review_due('2026-12-01')) = 0, 'not listed once the agreement has ended');
  perform test_h.ok(has_function_privilege('authenticated', 'public.agreement_review_due(date)', 'execute') = false, 'not callable by signed-in users');
  perform test_h.ok(has_function_privilege('anon', 'public.mark_agreement_review_reminded(uuid)', 'execute') = false, 'marking is not callable by anon');
  perform test_h.ok(public.review_reminder_secret_ok('') = false, 'an empty secret is refused');
end $$;
rollback;
