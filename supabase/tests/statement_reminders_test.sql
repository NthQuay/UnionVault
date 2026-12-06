-- Quarter-end statement reminders. Fake data only, rolled back. Needs migrations through 20261220.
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
declare r jsonb; today date := (now() at time zone 'Australia/Brisbane')::date; cq date := date_trunc('quarter', (now() at time zone 'Australia/Brisbane')::date)::date; pq date;
begin
  pq := date_trunc('quarter', cq - 1)::date;
  -- mid-quarter: nothing to do
  perform test_h.ok(public.statement_reminder_due(cq + 20)->>'stage' is null, 'no reminder mid-quarter');
  perform test_h.ok(public.statement_reminder_due(cq + 14)->>'stage' is null, 'no reminder after the 14th');
  -- day 1: stage 1 with the partner listed (agreement started in Q1 2026 so earlier quarters are unissued)
  r := public.statement_reminder_due(cq);
  perform test_h.ok((r->>'stage')::int = 1 and (r->>'quarter_start')::date = pq, 'stage 1 on the first day for the quarter that just ended');
  perform test_h.ok((r->>'due_by')::date = cq - 1 + 14, 'due by 14 days after quarter end');
  perform test_h.ok(r->'partners'->0->>'name' = 'Test Partner B', 'partner listed');
  perform test_h.ok((public.statement_reminder_due(cq + 4)->>'stage')::int = 1, 'stage 1 catches up until the 5th');
  perform test_h.ok((public.statement_reminder_due(cq + 5)->>'stage')::int = 2, 'stage 2 on the 6th');
  perform public.mark_statement_reminder(pq, 1);
  perform test_h.ok(public.statement_reminder_due(cq + 2)->>'stage' is null, 'stage 1 only once');
  perform test_h.ok((public.statement_reminder_due(cq + 5)->>'stage')::int = 2, 'stage 2 still due after stage 1');
  perform test_h.ok((public.statement_reminder_due(cq + 13)->>'stage')::int = 2, 'stage 2 catches up until the 14th');
  perform public.mark_statement_reminder(pq, 2);
  perform public.mark_statement_reminder(pq, 2);
  perform test_h.ok(public.statement_reminder_due(cq + 5)->>'stage' is null, 'stage 2 only once, marking twice is harmless');
  perform test_h.ok((select count(*) from public.statement_reminders where quarter_start = pq) = 2, 'one row per stage');
end $$;

-- nothing due after issuing: mark every due period as issued via fake statements
do $$
declare cq date := date_trunc('quarter', (now() at time zone 'Australia/Brisbane')::date)::date; d record; r jsonb;
begin
  delete from public.statement_reminders;
  for d in select * from public._statements_due_all() loop
    insert into public.statements (partner_id, kind, period_start, period_end, referral_cents, booking_cents, net_cents, payer, status, lines)
    values (d.partner_id, 'quarter', d.period_start, d.period_end, 0, 0, 0, 'none', 'settled', '[]');
  end loop;
  r := public.statement_reminder_due(cq);
  perform test_h.ok(r->>'stage' = '1' and jsonb_array_length(r->'partners') = 0, 'stage 1 day with nothing due returns an empty list (no email is sent)');
end $$;

do $$ begin
  set local role anon;
  begin perform public.statement_reminder_due(null); perform test_h.ok(false, 'anon call'); exception when insufficient_privilege then perform test_h.ok(true, 'anon cannot call the reminder function'); end;
  reset role;
  set local role authenticated;
  begin perform public.mark_statement_reminder(current_date, 1); perform test_h.ok(false, 'authenticated call'); exception when insufficient_privilege then perform test_h.ok(true, 'signed-in users cannot mark reminders'); end;
  reset role;
end $$;
rollback;
