-- Invoices from Union Vault to a partner (agreement clause 8.4(c)).
-- Every statement that includes a Booking Commission (booking + adjustment > 0) gets an invoice number and an invoice amount when it is issued.
-- UV is not registered for GST, so the invoice says "Invoice" with no GST. The invoice is drawn from the frozen statement, so it can never disagree with it.
-- (The partner's own invoice for the Referral Commission is the partner's to send, clause 8.4(d).)

create sequence if not exists public.statement_invoice_seq;
alter table public.statements add column if not exists invoice_no text unique;
alter table public.statements add column if not exists invoice_cents bigint;

-- statements issued before this migration get an invoice too (in issue order), so every statement is treated the same
do $$
declare r record;
begin
  for r in select id, booking_cents + adjustment_cents as amt from public.statements
            where invoice_no is null and booking_cents + adjustment_cents > 0 order by issued_at, id loop
    update public.statements set invoice_no = 'UV-' || lpad(nextval('public.statement_invoice_seq')::text, 4, '0'), invoice_cents = r.amt where id = r.id;
  end loop;
end $$;

create or replace function public.admin_issue_statement(p_partner uuid, p_q date, p_final boolean default false) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r jsonb; sid uuid; today date := (now() at time zone 'Australia/Brisbane')::date; net bigint; inv bigint;
begin
  if not public.is_admin() then return jsonb_build_object('error', 'admin_only'); end if;
  r := public._statement_calc(p_partner, p_q, coalesce(p_final, false));
  if r->>'error' is not null then return r; end if;
  net := (r->>'net_cents')::bigint;
  inv := (r->>'booking_cents')::bigint + (r->>'adjustment_cents')::bigint;
  insert into public.statements (partner_id, kind, period_start, period_end, referral_cents, booking_cents, adjustment_cents, net_cents, payer, status, issued_by, due_date, lines, invoice_no, invoice_cents)
  values (p_partner, r->>'kind', (r->>'period_start')::date, (r->>'period_end')::date, (r->>'referral_cents')::bigint, (r->>'booking_cents')::bigint,
          (r->>'adjustment_cents')::bigint, net, r->>'payer', case when net = 0 then 'settled' else 'issued' end, auth.uid(), case when net = 0 then null else today + 14 end, r->'lines',
          case when inv > 0 then 'UV-' || lpad(nextval('public.statement_invoice_seq')::text, 4, '0') end, case when inv > 0 then inv end)
  returning id into sid;
  update public.commission_entries set statement_id = sid, status = 'approved'
   where id in (select (jsonb_array_elements_text(r->'entry_ids'))::uuid) and statement_id is null;
  update public.vendor_bookings set statement_id = sid where id in (select (jsonb_array_elements_text(r->'booking_ids'))::uuid) and statement_id is null;
  update public.vendor_bookings set adjusted_in = sid where id in (select (jsonb_array_elements_text(r->'adjustment_ids'))::uuid) and adjusted_in is null;
  perform public.audit_write('statement.issued', p_partner, jsonb_build_object('statement_id', sid, 'kind', r->>'kind', 'period_start', r->>'period_start', 'net_cents', net, 'payer', r->>'payer'));
  return jsonb_build_object('ok', true, 'statement_id', sid, 'net_cents', net, 'payer', r->>'payer');
end $$;
revoke all on function public.admin_issue_statement(uuid, date, boolean) from public, anon;
grant execute on function public.admin_issue_statement(uuid, date, boolean) to authenticated;

drop function if exists public.admin_statements();
create or replace function public.admin_statements() returns table (id uuid, partner_id uuid, partner_name text, kind text, period_start date, period_end date,
  referral_cents bigint, booking_cents bigint, adjustment_cents bigint, net_cents bigint, payer text, status text, issued_at timestamptz, due_date date,
  paid_date date, payment_reference text, receipt_path text, payment_recorded_by text, email_sent_at timestamptz, lines jsonb, invoice_no text, invoice_cents bigint)
language sql stable security definer set search_path = public as $$
  select s.id, s.partner_id, p.name, s.kind, s.period_start, s.period_end, s.referral_cents, s.booking_cents, s.adjustment_cents, s.net_cents, s.payer, s.status,
         s.issued_at, s.due_date, s.paid_date, s.payment_reference, s.receipt_path, s.payment_recorded_by, s.email_sent_at, s.lines, s.invoice_no, s.invoice_cents
    from public.statements s join public.partners p on p.id = s.partner_id where public.is_admin() order by s.issued_at desc, s.period_start desc;
$$;

drop function if exists public.vendor_statements();
create or replace function public.vendor_statements() returns table (id uuid, kind text, period_start date, period_end date,
  referral_cents bigint, booking_cents bigint, adjustment_cents bigint, net_cents bigint, payer text, status text, issued_at timestamptz, due_date date,
  paid_date date, payment_reference text, receipt_path text, payment_recorded_by text, lines jsonb, partner_id uuid, invoice_no text, invoice_cents bigint)
language sql stable security definer set search_path = public as $$
  select s.id, s.kind, s.period_start, s.period_end, s.referral_cents, s.booking_cents, s.adjustment_cents, s.net_cents, s.payer, s.status, s.issued_at, s.due_date,
         s.paid_date, s.payment_reference, s.receipt_path, s.payment_recorded_by, s.lines, s.partner_id, s.invoice_no, s.invoice_cents
    from public.statements s join public.partners p on p.id = s.partner_id
   where p.user_id = auth.uid() and public.partner_has_accepted_current_terms(p.id) order by s.issued_at desc, s.period_start desc;
$$;
revoke all on function public.admin_statements(), public.vendor_statements() from public, anon;
grant execute on function public.admin_statements(), public.vendor_statements() to authenticated;

create or replace function public.statement_for_email(p_statement uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('id', s.id, 'partner_id', s.partner_id, 'partner_name', p.name, 'kind', s.kind, 'period_start', s.period_start, 'period_end', s.period_end,
         'referral_cents', s.referral_cents, 'booking_cents', s.booking_cents, 'adjustment_cents', s.adjustment_cents, 'net_cents', s.net_cents, 'payer', s.payer,
         'status', s.status, 'due_date', s.due_date, 'email_sent_at', s.email_sent_at, 'user_id', p.user_id, 'invoice_no', s.invoice_no, 'invoice_cents', s.invoice_cents,
         'to_email', coalesce((select c.signed_details->>'notice_email' from public.agreement_confirmations c where c.partner_id = p.id and c.party = 'partner' and c.signed_details is not null
                               order by c.confirmed_at desc limit 1), p.contact_email),
         'uv_details', (select jsonb_build_object('account_name', d.account_name, 'bsb', d.bsb, 'account_number', d.account_number, 'payid', d.payid) from public.payment_details d where d.owner = 'uv'))
    from public.statements s join public.partners p on p.id = s.partner_id where s.id = p_statement;
$$;
revoke all on function public.statement_for_email(uuid) from public, anon, authenticated;
