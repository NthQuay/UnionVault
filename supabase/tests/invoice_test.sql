-- Invoices on statements (clause 8.4(c)). Fake data only, rolled back. Needs migrations through 20261225.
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
  pb uuid := '10000000-0000-0000-0000-00000000000b'; pc uuid := '10000000-0000-0000-0000-00000000000c';
  q date := date_trunc('quarter', now() - interval '3 months')::date; r jsonb; s record; n int; old_id uuid; old_no text;
begin
  set local role authenticated; perform test_h.as_user(admin);
  perform public.admin_issue_statement(pb, q); perform public.admin_issue_statement(pc, q);
  -- B: referral 200.00, booking 50.00 => UV pays 150.00, but B still gets an invoice for the 50.00 Booking Commission
  select * into s from public.admin_statements() where partner_id = pb;
  perform test_h.ok(s.payer = 'uv' and s.net_cents = 15000, 'B: Union Vault pays the net');
  perform test_h.ok(s.invoice_no ~ '^UV-\d{4}$' and s.invoice_cents = 5000, 'B: invoice for the 50.00 Booking Commission even though UV pays the net');
  select * into s from public.admin_statements() where partner_id = pc;
  perform test_h.ok(s.payer = 'sc' and s.invoice_cents = 50000 and s.invoice_no ~ '^UV-\d{4}$', 'C owes UV: invoice for 500.00');
  select count(distinct invoice_no) into n from public.admin_statements() where invoice_no is not null;
  perform test_h.ok(n = 2, 'invoice numbers are unique');
  -- the partner sees only their own invoice; nobody can change it
  perform test_h.as_user(uc);
  select * into s from public.vendor_statements();
  perform test_h.ok(s.invoice_cents = 50000 and s.partner_id = pc, 'C sees their own invoice figures');
  select count(*) into n from public.vendor_statements(); perform test_h.ok(n = 1, 'C sees only their statement');
  begin update public.statements set invoice_no = 'X'; perform test_h.ok(false, 'partner cannot edit'); exception when others then perform test_h.ok(true, 'partner cannot edit an invoice'); end;
  reset role;
  perform test_h.ok(public.statement_for_email((select id from public.statements where partner_id = pc))->>'invoice_no' ~ '^UV-', 'email data carries the invoice number');
  -- business details are copied onto the invoice when issued
  perform test_h.ok((select invoice_from->>'abn' from public.statements where partner_id = pc) = '31703678586', 'invoice carries Union Vault ABN');
  perform test_h.ok(public._abn_valid('31703678586'), 'the ABN is a valid ABN');
  perform test_h.ok((select invoice_to ->> 'abn' from public.statements where partner_id = pc) is null, 'no signing details in this fixture, so invoice_to is empty');
  -- void and reissue
  perform test_h.as_user(uc);
  perform test_h.ok(public.admin_void_reissue_statement((select id from public.statements where partner_id = pc and status = 'issued'), 'wrong figure')->>'error' = 'admin_only', 'a partner cannot void');
  perform test_h.as_user(admin);
  perform test_h.ok(public.admin_void_reissue_statement((select id from public.statements where partner_id = pc and status = 'issued'), 'no')->>'error' = 'reason_required', 'a reason is required');
  old_id := (select id from public.statements where partner_id = pc and status = 'issued'); old_no := (select invoice_no from public.statements where id = old_id);
  r := public.admin_void_reissue_statement(old_id, 'Booking fee was typed wrong');
  perform test_h.ok(r->>'ok' = 'true', 'void and reissue works');
  perform test_h.ok((select status from public.statements where id = old_id) = 'void' and (select replaced_by from public.statements where id = old_id) = (r->>'statement_id')::uuid, 'old statement is void and points to the new one');
  perform test_h.ok((select invoice_no from public.statements where id = (r->>'statement_id')::uuid) <> old_no, 'new invoice number, old one never reused');
  perform test_h.ok((select net_cents from public.statements where id = (r->>'statement_id')::uuid) = (select net_cents from public.statements where id = old_id), 'recalculated figures match when nothing changed');
  perform test_h.ok((select count(*) from public.statements where partner_id = pc and status <> 'void') = 1, 'only one live statement for the period');
  perform test_h.ok(public.admin_void_reissue_statement(old_id, 'again please')->>'error' = 'already_void', 'cannot void twice');
  perform test_h.ok((select count(*) from public.vendor_bookings where statement_id = (r->>'statement_id')::uuid) = 1, 'bookings re-attached to the new statement');
  -- a paid statement cannot be voided
  update public.statements set status = 'paid' where id = (r->>'statement_id')::uuid;
  perform test_h.ok(public.admin_void_reissue_statement((r->>'statement_id')::uuid, 'too late to change')->>'error' = 'already_paid', 'paid cannot be voided');
end $$;
rollback;
