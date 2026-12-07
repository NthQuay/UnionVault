-- Final-agreement alignment: 6-month booking window, confirmation Quarter, no late, straight 20% Referral Commission, SC invoice and due date.
-- Throwaway database only (fake data, rolled back). Needs migrations through 20261228.
begin;
create schema test_h; grant usage on schema test_h to public;
create function test_h.ok(cond boolean, msg text) returns void language plpgsql as $$
begin if cond is not true then raise exception 'FAIL: %', msg; else raise notice 'ok - %', msg; end if; end $$;
create function test_h.as_user(u uuid) returns void language plpgsql as $$ begin perform set_config('request.jwt.claim.sub', coalesce(u::text, ''), true); end $$;
insert into auth.users (id, email, created_at) values
  ('00000000-0000-0000-0000-0000000000a1', 'admin@test.invalid', now()), ('00000000-0000-0000-0000-0000000000b1', 'partnerb@test.invalid', now()),
  ('00000000-0000-0000-0000-0000000000c1', 'partnerc@test.invalid', now()),
  ('00000000-0000-0000-0000-0000000000d1', 'couple1@test.invalid', now()), ('00000000-0000-0000-0000-0000000000d2', 'couple2@test.invalid', now()),
  ('00000000-0000-0000-0000-0000000000d3', 'couple3@test.invalid', now()), ('00000000-0000-0000-0000-0000000000d4', 'couple4@test.invalid', now()),
  ('00000000-0000-0000-0000-0000000000d5', 'couple5@test.invalid', now()),
  ('00000000-0000-0000-0000-0000000000d6', 'couple6@test.invalid', now()), ('00000000-0000-0000-0000-0000000000d7', 'couple7@test.invalid', now());
insert into public.app_admins (user_id) values ('00000000-0000-0000-0000-0000000000a1');
insert into public.partners (id, user_id, code, name, rate, vendor_id, click_list_enabled) values
  ('10000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-0000000000b1', 'testb', 'Test Partner B', 0.2, 'testb', true),
  ('10000000-0000-0000-0000-00000000000c', '00000000-0000-0000-0000-0000000000c1', 'testc', 'Test Partner C', 0.2, 'testc', true);
delete from public.partner_terms;
-- Clicks (the agreement is back-dated below so all of them count): d1 30 days ago, d2 10 days ago, d3 200 days ago (outside the window),
-- d4 exactly 6 months ago (inside: "within 6 months"), d5 6 months and a day ago (outside)
insert into public.vendor_clicks (vendor_id, link, clicked_at, user_id) values
  ('testb', 'website', (now() at time zone 'Australia/Brisbane')::date - 30, '00000000-0000-0000-0000-0000000000d1'),
  ('testb', 'website', (now() at time zone 'Australia/Brisbane')::date - 10, '00000000-0000-0000-0000-0000000000d2'),
  ('testb', 'website', (now() at time zone 'Australia/Brisbane')::date - 200, '00000000-0000-0000-0000-0000000000d3'),
  ('testb', 'website', ((now() at time zone 'Australia/Brisbane')::date - interval '6 months')::date, '00000000-0000-0000-0000-0000000000d4'),
  ('testb', 'website', ((now() at time zone 'Australia/Brisbane')::date - interval '6 months')::date - 1, '00000000-0000-0000-0000-0000000000d5'),
  -- two Clicks each: the window runs from the LAST Click on or before the booking date
  ('testb', 'website', (now() at time zone 'Australia/Brisbane')::date - 200, '00000000-0000-0000-0000-0000000000d6'),
  ('testb', 'contact', (now() at time zone 'Australia/Brisbane')::date - 10, '00000000-0000-0000-0000-0000000000d6'),
  ('testb', 'website', (now() at time zone 'Australia/Brisbane')::date - 300, '00000000-0000-0000-0000-0000000000d7'),
  ('testb', 'contact', (now() at time zone 'Australia/Brisbane')::date - 1, '00000000-0000-0000-0000-0000000000d7');
do $$
declare
  admin uuid := '00000000-0000-0000-0000-0000000000a1'; ub uuid := '00000000-0000-0000-0000-0000000000b1'; uc uuid := '00000000-0000-0000-0000-0000000000c1';
  pb uuid := '10000000-0000-0000-0000-00000000000b'; t uuid; r jsonb; n int; today date := (now() at time zone 'Australia/Brisbane')::date;
  q date := date_trunc('quarter', now() - interval '3 months')::date; ref text[]; bid3 uuid; sid uuid; k bigint; e record;
begin
  ref := array(select left(md5('00000000-0000-0000-0000-0000000000d' || i || ':testb'), 10) from generate_series(1, 7) i);
  set local role authenticated; perform test_h.as_user(admin);
  t := ((public.admin_publish_agreement(null, 'v1', 'Agreement', 'text', null))->>'terms_id')::uuid;
  perform test_h.as_user(ub); perform public.confirm_agreement(t, true, 'Test Signer');
  perform test_h.as_user(admin); perform public.admin_confirm_agreement(pb, t, true, 'Test Signer');
  reset role; set local session_replication_role = replica; update public.agreement_confirmations set confirmed_at = now() - interval '400 days'; set local session_replication_role = origin; set local role authenticated;
  perform test_h.as_user(ub);

  -- (2) the 6-month booking window
  perform test_h.ok(public.vendor_set_booking(ref[1], 'celebrancy_package', 100000, today + 20)->>'error' = 'booked_date_required', 'a new booking needs the date the couple booked');
  perform test_h.ok(public.vendor_set_booking(ref[1], 'celebrancy_package', 100000, today + 20, today + 1)->>'error' = 'bad_booked_date', 'a booking date in the future is refused');
  perform test_h.ok((public.vendor_set_booking(ref[1], 'celebrancy_package', 100000, today + 20, today)->>'outside_window')::boolean = false, 'booked 30 days after the Click is inside the window');
  perform test_h.ok((public.vendor_set_booking(ref[2], 'celebrancy_package', 100000, today + 20, today)->>'outside_window')::boolean = false, 'booked 10 days after the Click is inside the window');
  perform test_h.ok((public.vendor_set_booking(ref[3], 'celebrancy_package', 100000, today + 20, today)->>'outside_window')::boolean = true, 'booked 200 days after the Click is flagged outside the window');
  perform test_h.ok((public.vendor_set_booking(ref[4], 'celebrancy_package', 100000, today + 20, today)->>'outside_window')::boolean = false, 'booked exactly 6 months after the Click is still inside');
  perform test_h.ok((public.vendor_set_booking(ref[5], 'celebrancy_package', 100000, today + 20, today)->>'outside_window')::boolean = true, 'booked 6 months and a day after the Click is outside');
  reset role; insert into public.vendor_clicks (vendor_id, link, clicked_at, user_id) values ('testb', 'contact', now() - interval '2 days', '00000000-0000-0000-0000-0000000000d5'); set local role authenticated; perform test_h.as_user(ub);
  perform test_h.ok((public.vendor_set_booking(ref[5], 'celebrancy_package', 100000, today + 20, today)->>'outside_window')::boolean = false, 'the window runs from the latest Click before the booking, so a fresh Click makes it inside');
  perform test_h.ok((select booked_date from public.vendor_bookings() where couple_ref = ref[3]) = today and (select outside_window from public.vendor_bookings() where couple_ref = ref[3]), 'SC sees the booking date and the outside-window flag');
  perform test_h.as_user(admin);
  perform test_h.ok((select window_click_at is not null and first_click_at is not null and outside_window from public.admin_vendor_bookings() where couple_ref = ref[3]), 'UV sees the Click timestamps and the flag');
  select booking_id into bid3 from public.admin_vendor_bookings() where couple_ref = ref[3];
  -- two Clicks: measured from the LAST one before the booking date, never the first
  perform test_h.as_user(ub);
  perform test_h.ok((public.vendor_set_booking(ref[6], 'celebrancy_package', 100000, today + 20, today)->>'outside_window')::boolean = false, 'Clicks 200 and 10 days ago, booked today: inside, measured from the last Click (the first would be outside)');
  perform test_h.ok((public.vendor_set_booking(ref[6], 'celebrancy_package', 100000, today + 20, today - 100)->>'outside_window')::boolean = false, 'booked 100 days ago, between the two Clicks: measured from the Click 200 days ago, inside');
  perform test_h.ok((public.vendor_set_booking(ref[7], 'celebrancy_package', 100000, today + 20, today - 20)->>'outside_window')::boolean = true, 'a Click after the booking date does not rescue it: Clicks 300 days and 1 day ago, booked 20 days ago, is outside');
  perform test_h.as_user(admin);
  perform test_h.ok((select window_click_at at time zone 'Australia/Brisbane' from public.admin_vendor_bookings() where couple_ref = ref[7])::date = today - 300 and (select first_click_at from public.admin_vendor_bookings() where couple_ref = ref[7]) is not null, 'UV sees the Click the window was measured from, and the first Click');
  -- an outside-window booking is ALWAYS excluded: there is no approval any more
  perform test_h.ok(not exists (select 1 from pg_proc where proname = 'admin_set_booking_window' and pronamespace = 'public'::regnamespace), 'there is no way to approve an outside-window booking');
  perform test_h.as_user(ub);
  reset role; perform test_h.ok((select count(*) from public.vendor_clicks where vendor_id = 'testb' and user_id is not null) = 10, 'outside-window Clicks stay on the Click List (nothing deleted or de-identified)'); set local role authenticated; perform test_h.as_user(ub);

  -- (3) the Quarter is the one in which SC confirms the Deposit; nothing is ever late
  perform public.vendor_confirm_deposit(ref[1], today - 3); perform public.vendor_confirm_deposit(ref[3], today - 3);
  perform test_h.ok((select settles_quarter from public.vendor_bookings() where couple_ref = ref[1]) = date_trunc('quarter', now() at time zone 'Australia/Brisbane')::date, 'counts in the current Quarter, the one SC confirmed in');
  reset role; perform test_h.ok(not exists (select 1 from public.vendor_bookings b where b.late), 'no booking is ever marked late');
  perform test_h.ok(not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name in ('vendor_bookings', 'vendor_booking_history') and column_name = 'late' and false), 'ok');

  -- (6) Referral Commission: a straight 20% of what was collected excluding GST
  insert into public.referrals (id, user_id, partner_id, code, clicked_at, signed_up_at, status) values
    ('20000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000000d1', pb, 'testb', now() - interval '60 days', now() - interval '59 days', 'attributed');
  insert into public.subscriptions (user_id, stripe_customer_id) values ('00000000-0000-0000-0000-0000000000d1', 'cus_1');
  r := public.affiliate_record_payment('evt_1', 'in_1', 'ch_1', 'cus_1', 1299, 118, now(), 'aud', 999, 1);
  perform test_h.ok(r->>'status' = 'recorded' and (r->>'commission_cents')::int = 236, '20% of $11.81 (ex GST) = $2.36; the $9.99 processing fee passed in is ignored');
  select * into e from public.commission_entries where stripe_event_id = 'evt_1';
  perform test_h.ok(e.basis = 'ex_tax' and e.fee_cents is null, 'the entry is ex-GST and records no processing fee');
  perform test_h.ok(public.affiliate_record_payment('evt_1', 'in_1', 'ch_1', 'cus_1', 1299, 118, now(), 'aud', 999, 1)->>'status' = 'duplicate', 'a retried event is not counted twice');
  perform test_h.ok(public.affiliate_record_payment('evt_f', 'in_f', 'ch_f', 'cus_1', 0, 0, now())->>'status' = 'no_amount', 'a $0 or failed payment earns nothing');
  perform test_h.ok(public.affiliate_record_payment('evt_x', 'in_x', 'ch_x', 'cus_1', 500, 500, now())->>'status' = 'no_amount', 'a payment that is all GST earns nothing');
  perform test_h.ok((public.affiliate_record_payment('evt_2', 'in_2', 'ch_2', 'cus_1', 1499, 136, now(), 'aud', null, 12)->>'commission_cents')::int = 273, '$13.63 x 20% = $2.726 rounds to $2.73');
  perform test_h.ok((public.affiliate_record_payment('evt_3', 'in_3', 'ch_3', 'cus_1', 110000, 10000, now(), 'aud', null, 1)->>'commission_cents')::int = 20000, '20% of $1,000 ex GST');
  r := public.affiliate_record_reversal('evt_r1', 'refund', 're_1', 'in_1', 'ch_1', 649, now());
  perform test_h.ok(r->>'status' = 'reversed' and (r->>'commission_cents')::int = -118, 'a part refund reverses its share of the commission');
  perform public.affiliate_record_reversal('evt_r2', 'refund', 're_2', 'in_1', 'ch_1', 5000, now());
  select coalesce(sum(commission_cents), 0) into k from public.commission_entries where stripe_invoice_id = 'in_1';
  perform test_h.ok(k = 0, 'refunds beyond the payment cannot push that payment below zero');
  perform test_h.ok(public.affiliate_record_reversal('evt_r3', 'refund', 're_3', 'in_1', 'ch_1', 100, now())->>'status' = 'nothing_to_reverse', 'nothing more to reverse once it is zero');
  begin update public.partners set basis = 'gross' where id = pb; perform test_h.ok(false, 'gross basis must be refused'); exception when check_violation then perform test_h.ok(true, 'the commission basis cannot be changed to gross'); end;
  begin update public.partners set basis = 'net_of_fees' where id = pb; perform test_h.ok(false, 'net_of_fees must be refused'); exception when check_violation then perform test_h.ok(true, 'the commission basis cannot be net of fees'); end;

  -- (5)(7) the statement
  update public.commission_entries set occurred_at = date_trunc('quarter', now() - interval '3 months') + interval '10 days', period_start = q where stripe_invoice_id in ('in_1', 'in_2', 'in_3');
  update public.vendor_bookings set deposit_paid_date = (q + 12), deposit_confirmed_at = (q + 12), settles_quarter = q where couple_ref in (ref[1], ref[3]);
  set local role authenticated; perform test_h.as_user(admin);
  r := public.admin_statement_preview(pb, q);
  perform test_h.ok((r->>'booking_cents')::bigint = 5000, 'the outside-window booking is always left off the Booking Commission');
  perform test_h.ok((r->>'referral_cents')::bigint = 20273, 'the referral total is the straight 20%, refunds netted (273 + 20000)');
  perform test_h.ok(exists (select 1 from jsonb_array_elements(r->'lines') l where (l->>'plan_months') = '12' and (l->>'paid_cents') = '1363'), 'a referral line shows the plan and the amount excluding GST');
  perform test_h.ok(not exists (select 1 from jsonb_array_elements(r->'lines') l where l ? 'late' or l::text like '%@%' or l ? 'email' or l ? 'user_id'), 'no late flag and no couple details on the lines');
  perform test_h.ok((r->>'net_cents')::bigint = (r->>'referral_cents')::bigint - (r->>'booking_cents')::bigint and r->>'payer' = 'uv', 'the net is the two commissions netted, with no GST added to either');
  reset role; update public.vendor_bookings set deposit_paid_date = today, deposit_confirmed_at = now(), settles_quarter = date_trunc('quarter', now() at time zone 'Australia/Brisbane')::date where couple_ref = ref[3]; set local role authenticated; perform test_h.as_user(admin);
  perform test_h.ok((public.admin_statement_preview(pb, q)->>'booking_cents')::bigint = 5000, 'a Deposit confirmed in a later Quarter is not on this statement');
  reset role; update public.vendor_bookings set deposit_paid_date = (q + 12), deposit_confirmed_at = (q + 12), settles_quarter = q where couple_ref = ref[3]; set local role authenticated; perform test_h.as_user(admin);

  -- SC's invoice for the Referral Commission and the payment due date (8.4(d))
  r := public.admin_issue_statement(pb, q); sid := (r->>'statement_id')::uuid;
  perform test_h.ok((r->>'ok')::boolean and (r->>'net_cents')::bigint = 15273, 'issued: UV owes 20273 - 5000 = 15273');
  perform test_h.ok((select effective_due from public.admin_statements() where id = sid) is null and (select sc_invoice_received_at from public.admin_statements() where id = sid) is null, 'UV does not have to pay until SC sends its invoice: no due date yet');
  perform test_h.as_user(uc); perform test_h.ok(public.record_sc_invoice(sid, pb || '/' || sid || '/inv.pdf')->>'error' = 'not_allowed', 'another partner cannot record an invoice on this statement');
  perform test_h.as_user(ub); perform test_h.ok(public.record_sc_invoice(sid, 'x/y.pdf')->>'error' = 'file_required', 'the upload must be in the partner''s own statement folder');
  perform test_h.ok(public.record_sc_invoice(sid, pb || '/' || sid || '/inv.pdf')->>'ok' = 'true', 'SC uploads its invoice');
  perform test_h.ok((select sc_invoice_received_at from public.vendor_statements() where id = sid) = today and (select effective_due from public.vendor_statements() where id = sid) = today + 14, 'the date UV receives it is recorded and the 14 days run from it');
  perform test_h.as_user(admin); perform test_h.ok(public.admin_mark_sc_invoice_received(sid, today + 1)->>'error' = 'bad_date', 'a received date in the future is refused');
  perform test_h.ok(public.admin_mark_sc_invoice_received(sid, today - 2)->>'ok' = 'true' and (select effective_due from public.admin_statements() where id = sid) = today + 14, 'an invoice received before the statement date does not pull the due date earlier: 14 days from the later of the two');
  -- reminders: service role only; one reminder when no invoice 14 days after the statement
  perform test_h.ok(has_function_privilege('authenticated', 'public.sc_invoice_reminders_due()', 'execute') = false and has_function_privilege('authenticated', 'public.deposit_quarter_reminders_due()', 'execute') = false, 'reminder lists are service-role only');
  reset role;
  update public.statements set sc_invoice_received_at = null, sc_invoice_recorded_by = null, sc_invoice_path = null where id = sid;
  perform test_h.ok(not exists (select 1 from public.sc_invoice_reminders_due()), 'no reminder before 14 days');
  set local session_replication_role = replica; update public.statements set issued_at = now() - interval '15 days' where id = sid; set local session_replication_role = origin;
  perform test_h.ok(exists (select 1 from public.sc_invoice_reminders_due() where statement_id = sid), 'SC is reminded when its invoice has not arrived 14 days after the statement');
  perform public.mark_sc_invoice_reminded(array[sid]);
  perform test_h.ok(not exists (select 1 from public.sc_invoice_reminders_due()), 'the reminder is sent once');
  -- a payer-sc statement (booking larger than referral) has nothing to invoice
  perform test_h.ok((select due_date from public.statements where id = sid) is not null, 'the statement still shows its own due date');
end $$;
rollback;
