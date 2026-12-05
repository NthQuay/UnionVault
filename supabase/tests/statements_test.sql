-- Quarterly statements and settlement. Fake data only, rolled back. Needs migrations through 20261217.
begin;
create schema test_h; grant usage on schema test_h to public;
create function test_h.ok(cond boolean, msg text) returns void language plpgsql as $$
begin if cond is not true then raise exception 'FAIL: %', msg; else raise notice 'ok - %', msg; end if; end $$;
create function test_h.as_user(u uuid) returns void language plpgsql as $$ begin perform set_config('request.jwt.claim.sub', coalesce(u::text, ''), true); end $$;
insert into auth.users (id, email, created_at) values
  ('00000000-0000-0000-0000-0000000000a1', 'admin@test.invalid', now()), ('00000000-0000-0000-0000-0000000000b1', 'pb@test.invalid', now()),
  ('00000000-0000-0000-0000-0000000000c1', 'pc@test.invalid', now()), ('00000000-0000-0000-0000-0000000000e1', 'pd@test.invalid', now()),
  ('00000000-0000-0000-0000-0000000000d1', 'couple1@test.invalid', now());
insert into public.app_admins (user_id) values ('00000000-0000-0000-0000-0000000000a1');
insert into public.partners (id, user_id, code, name, rate, vendor_id, click_list_enabled) values
  ('10000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-0000000000b1', 'testb', 'Test Partner B', 0.2, 'testb', true),
  ('10000000-0000-0000-0000-00000000000c', '00000000-0000-0000-0000-0000000000c1', 'testc', 'Test Partner C', 0.2, 'testc', true),
  ('10000000-0000-0000-0000-00000000000d', '00000000-0000-0000-0000-0000000000e1', 'testd', 'Test Partner D', 0.2, 'testd', true);
delete from public.partner_terms;
do $$
declare admin uuid := '00000000-0000-0000-0000-0000000000a1'; t uuid; p record;
begin
  set local role authenticated; perform test_h.as_user(admin);
  t := ((public.admin_publish_agreement(null, 'v1', 'Agreement', 'text', null))->>'terms_id')::uuid;
  for p in select * from (values ('00000000-0000-0000-0000-0000000000b1'::uuid, '10000000-0000-0000-0000-00000000000b'::uuid),
      ('00000000-0000-0000-0000-0000000000c1', '10000000-0000-0000-0000-00000000000c'), ('00000000-0000-0000-0000-0000000000e1', '10000000-0000-0000-0000-00000000000d')) v(u, pid) loop
    perform test_h.as_user(p.u); perform public.confirm_agreement(t, true, 'Test Signer');
    perform test_h.as_user(admin); perform public.admin_confirm_agreement(p.pid, t, true, 'Test Signer');
  end loop;
  reset role;
end $$;

-- data: q = last finished quarter, qq = the one before; D's agreement ended 5 days ago
insert into public.referrals (id, user_id, partner_id, code, signed_up_at) values
  ('30000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000000d1', '10000000-0000-0000-0000-00000000000b', 'testb', now() - interval '200 days');
insert into public.commission_entries (partner_id, referral_id, kind, status, stripe_event_id, gross_cents, basis, rate, commission_cents, occurred_at, period_start) values
  ('10000000-0000-0000-0000-00000000000b', '30000000-0000-0000-0000-000000000001', 'payment', 'pending', 'evt_t1', 100000, 'ex_tax', 0.2, 20000,
   date_trunc('quarter', now() - interval '3 months') + interval '10 days', date_trunc('quarter', now() - interval '3 months')::date);
insert into public.vendor_bookings (id, partner_id, couple_ref, service, vendor_fee_cents, commission_cents, click_quarter, settles_quarter, deposit_paid_date) values
  ('40000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-00000000000b', 'refb00001', 'celebrancy_package', 100000, 5000, date_trunc('quarter', now() - interval '3 months')::date,
     date_trunc('quarter', now() - interval '3 months')::date, (date_trunc('quarter', now() - interval '3 months') + interval '12 days')::date),
  ('40000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-00000000000c', 'refc00001', 'celebrancy_package', 1000000, 50000, date_trunc('quarter', now() - interval '3 months')::date,
     date_trunc('quarter', now() - interval '3 months')::date, (date_trunc('quarter', now() - interval '3 months') + interval '12 days')::date),
  ('40000000-0000-0000-0000-000000000003', '10000000-0000-0000-0000-00000000000d', 'refd00001', 'standalone_mc', 200000, 10000, date_trunc('quarter', now() - interval '3 months')::date,
     date_trunc('quarter', now() - interval '3 months')::date, (date_trunc('quarter', now() - interval '3 months') + interval '12 days')::date);
update public.partners set agreement_end_date = (now() at time zone 'Australia/Brisbane')::date - 5, notice_given_at = now() - interval '35 days', notice_given_by = 'partner'
  where id = '10000000-0000-0000-0000-00000000000d';

do $$
declare admin uuid := '00000000-0000-0000-0000-0000000000a1'; ub uuid := '00000000-0000-0000-0000-0000000000b1'; uc uuid := '00000000-0000-0000-0000-0000000000c1';
  pb uuid := '10000000-0000-0000-0000-00000000000b'; pc uuid := '10000000-0000-0000-0000-00000000000c'; pd uuid := '10000000-0000-0000-0000-00000000000d';
  q date := date_trunc('quarter', now() - interval '3 months')::date; qq date := date_trunc('quarter', now() - interval '6 months')::date; cur date := date_trunc('quarter', now())::date;
  r jsonb; sid uuid; sid_c uuid; n int; rec text; today date := (now() at time zone 'Australia/Brisbane')::date;
begin
  set local role authenticated;
  -- who can do what
  perform test_h.as_user(ub); perform test_h.ok(public.admin_statement_preview(pb, q)->>'error' = 'admin_only', 'a partner cannot preview');
  perform test_h.ok(public.admin_issue_statement(pb, q)->>'error' = 'admin_only', 'a partner cannot issue');
  perform test_h.as_user(admin);
  perform test_h.ok(public.admin_statement_preview(pb, cur)->>'error' = 'quarter_not_finished', 'the current quarter cannot be issued');
  perform test_h.ok(public.admin_statement_preview(pb, q + 1)->>'error' = 'not_a_quarter_start', 'must be a quarter start');
  perform test_h.ok(public.admin_statement_preview(pb, q, true)->>'error' = 'agreement_not_ended', 'no final statement while the agreement runs');

  -- B: referral 20000 against booking 5000: UV pays 15000
  r := public.admin_statement_preview(pb, q);
  perform test_h.ok((r->>'referral_cents')::bigint = 20000 and (r->>'booking_cents')::bigint = 5000 and (r->>'net_cents')::bigint = 15000 and r->>'payer' = 'uv', 'preview nets the two commissions: UV pays 15000');
  perform test_h.ok(jsonb_array_length(r->'lines') = 2 and r->'entry_ids' is null, 'preview shows the lines and no internal ids');
  perform test_h.ok(not exists (select 1 from public.statements), 'preview writes nothing');
  r := public.admin_issue_statement(pb, q); sid := (r->>'statement_id')::uuid;
  perform test_h.ok((r->>'ok')::boolean and (r->>'net_cents')::bigint = 15000, 'issued');
  perform test_h.ok((select due_date from public.statements where id = sid) = today + 14 and (select status from public.statements where id = sid) = 'issued', 'due 14 days after issue');
  perform test_h.ok(public.admin_issue_statement(pb, q)->>'error' = 'exists', 'cannot be issued twice');
  perform test_h.ok(public.admin_statement_preview(pb, q)->>'error' = 'exists', 'preview says it already exists');

  -- partner view and gate
  perform test_h.as_user(ub); select count(*) into n from public.vendor_statements(); perform test_h.ok(n = 1, 'partner sees own statement');
  perform test_h.as_user(uc); select count(*) into n from public.vendor_statements(); perform test_h.ok(n = 0, 'another partner sees none of it');
  select count(*) into n from public.statements; perform test_h.ok(n = 0, 'RLS: the other partner cannot read the table directly');

  -- paying: UV is the payer, so only admin records it
  perform test_h.as_user(ub);
  perform test_h.ok(public.record_statement_payment(sid, today, 'REF123', pb::text || '/' || sid::text || '/receipt-1.pdf')->>'error' = 'not_allowed', 'the receiving partner cannot record UV''s payment');
  perform test_h.as_user(admin);
  rec := pb::text || '/' || sid::text || '/receipt-1.pdf';
  perform test_h.ok(public.record_statement_payment(sid, today + 1, 'REF123', rec)->>'error' = 'bad_date', 'future payment date refused');
  perform test_h.ok(public.record_statement_payment(sid, today, 'x', rec)->>'error' = 'reference_required', 'reference required');
  perform test_h.ok(public.record_statement_payment(sid, today, 'REF123', null)->>'error' = 'receipt_required', 'receipt required');
  perform test_h.ok(public.record_statement_payment(sid, today, 'REF123', pc::text || '/' || sid::text || '/receipt-1.pdf')->>'error' = 'receipt_required', 'receipt must be in the partner''s own folder');
  perform test_h.ok((public.record_statement_payment(sid, today, 'REF123', rec)->>'ok')::boolean, 'payment recorded');
  perform test_h.ok((select status from public.statements where id = sid) = 'paid' and (select count(*) from public.commission_entries where statement_id = sid and status = 'paid') = 1, 'statement and ledger rows marked paid');
  perform test_h.ok(public.record_statement_payment(sid, today, 'REF123', rec)->>'error' = 'not_payable', 'cannot be paid twice');

  -- frozen: no write policy for signed-in users, and even the table owner cannot change an issued statement's money
  update public.statements set net_cents = 1 where id = sid;
  perform test_h.ok((select net_cents from public.statements where id = sid) = 15000, 'signed-in users cannot change a statement');
  reset role;
  begin update public.statements set net_cents = 1 where id = sid; perform test_h.ok(false, 'money columns are frozen');
  exception when others then perform test_h.ok(sqlerrm like '%cannot be changed%', 'money columns are frozen'); end;
  set local role authenticated; perform test_h.as_user(admin);

  perform test_h.ok(public.affiliate_create_payout(pb, q)->>'status' = 'nothing_due', 'the older payout does not pick up rows already on a statement');

  -- C: booking commission 50000, no referral income: C pays UV 50000
  r := public.admin_statement_preview(pc, q);
  perform test_h.ok((r->>'net_cents')::bigint = -50000 and r->>'payer' = 'sc', 'partner owes UV when booking commission is larger');
  sid_c := (public.admin_issue_statement(pc, q)->>'statement_id')::uuid;
  perform test_h.as_user(ub);
  perform test_h.ok(public.record_statement_payment(sid_c, today, 'REF999', pc::text || '/' || sid_c::text || '/r.pdf')->>'error' = 'not_allowed', 'another partner cannot record it');
  perform test_h.as_user(uc);
  perform test_h.ok(public.record_statement_payment(sid_c, today, 'REF999', pc::text || '/' || sid::text || '/receipt.pdf')->>'error' = 'receipt_required', 'a receipt filed under another statement is refused');
  perform test_h.ok((public.record_statement_payment(sid_c, today, 'REF999', pc::text || '/' || sid_c::text || '/receipt-1.pdf')->>'ok')::boolean, 'the paying partner records its own payment');
  perform test_h.ok((select payment_recorded_by from public.statements where id = sid_c) = 'sc', 'recorded by the partner');

  -- settled bookings are locked, but can be cancelled and then adjust the next statement
  reset role;
  begin update public.vendor_bookings set vendor_fee_cents = 90000, commission_cents = 4500 where id = '40000000-0000-0000-0000-000000000001';
    perform test_h.ok(false, 'a settled booking cannot be edited');
  exception when others then perform test_h.ok(sqlerrm = 'booking_settled', 'a settled booking cannot be edited'); end;
  update public.vendor_bookings set status = 'withdrawn' where id = '40000000-0000-0000-0000-000000000001';
  perform test_h.ok(true, 'a settled booking can be cancelled');
  set local role authenticated; perform test_h.as_user(admin);
  r := public.admin_statement_preview(pb, qq);
  perform test_h.ok((r->>'adjustment_cents')::bigint = -5000 and (r->>'net_cents')::bigint = 5000 and r->>'payer' = 'uv', 'the cancellation is adjusted in the next statement (UV owes 5000)');
  perform public.admin_issue_statement(pb, qq);
  reset role; perform test_h.ok((select count(*) from public.vendor_bookings where adjusted_in is not null) = 1, 'adjustment is marked so it is only counted once'); set local role authenticated; perform test_h.as_user(admin);
  r := public.admin_statement_preview(pb, date_trunc('quarter', now() - interval '9 months')::date);
  perform test_h.ok((r->>'adjustment_cents')::bigint = 0 and (r->>'net_cents')::bigint = 0, 'not adjusted a second time');
  r := public.admin_issue_statement(pb, date_trunc('quarter', now() - interval '9 months')::date);
  perform test_h.ok((r->>'ok')::boolean and (select status from public.admin_statements() where period_start = date_trunc('quarter', now() - interval '9 months')::date and partner_id = pb) = 'settled', 'a zero statement is issued as settled');

  -- final statement for an ended agreement
  select count(*) into n from public.admin_statements_due() where partner_id = pd and kind = 'final'; perform test_h.ok(n = 1, 'ended agreement shows a final statement as due');
  r := public.admin_statement_preview(pd, null, true);
  perform test_h.ok(r->>'kind' = 'final' and (r->>'booking_cents')::bigint = 10000 and r->>'payer' = 'sc', 'final statement settles the booking commission');
  perform public.admin_issue_statement(pd, null, true);
  select count(*) into n from public.admin_statements_due() where partner_id = pd and kind = 'final'; perform test_h.ok(n = 0, 'final statement no longer due once issued');
  perform test_h.as_user(null); perform test_h.ok(not exists (select 1 from public.vendor_statements()) and not exists (select 1 from public.admin_statements()), 'signed-out sees nothing');
  reset role;
end $$;
rollback;
