-- Business details on the invoice (clause 8.4(c)): who issues it (Union Vault's legal details) and who it is to (the partner's legal name, ABN and
-- address as typed at signing). Both are copied onto the statement when it is issued, so an invoice never changes afterwards.
create table if not exists public.uv_business_details (
  id int primary key check (id = 1), legal_name text not null, abn text not null, address text not null, email text not null);
alter table public.uv_business_details enable row level security;   -- no policies: read only through the invoice snapshot
revoke all on public.uv_business_details from anon, authenticated;
insert into public.uv_business_details (id, legal_name, abn, address, email)
values (1, 'NthQuay Pty Ltd', '31703678586', '14 Simpson Crt, Goodna QLD 4300', 'admin@unionvault.app') on conflict (id) do nothing;

alter table public.statements add column if not exists invoice_from jsonb;
alter table public.statements add column if not exists invoice_to jsonb;
update public.statements s set invoice_from = (select to_jsonb(b) - 'id' from public.uv_business_details b where b.id = 1),
  invoice_to = (select c.signed_details from public.agreement_confirmations c where c.partner_id = s.partner_id and c.party = 'partner' and c.signed_details is not null order by c.confirmed_at desc limit 1)
 where s.invoice_no is not null and s.invoice_from is null;

create or replace function public.admin_issue_statement(p_partner uuid, p_q date, p_final boolean default false) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r jsonb; sid uuid; today date := (now() at time zone 'Australia/Brisbane')::date; net bigint; inv bigint; frm jsonb; tod jsonb;
begin
  if not public.is_admin() then return jsonb_build_object('error', 'admin_only'); end if;
  r := public._statement_calc(p_partner, p_q, coalesce(p_final, false));
  if r->>'error' is not null then return r; end if;
  net := (r->>'net_cents')::bigint;
  inv := (r->>'booking_cents')::bigint + (r->>'adjustment_cents')::bigint;
  select to_jsonb(b) - 'id' into frm from public.uv_business_details b where b.id = 1;
  select c.signed_details into tod from public.agreement_confirmations c where c.partner_id = p_partner and c.party = 'partner' and c.signed_details is not null order by c.confirmed_at desc limit 1;
  insert into public.statements (partner_id, kind, period_start, period_end, referral_cents, booking_cents, adjustment_cents, net_cents, payer, status, issued_by, due_date, lines, invoice_no, invoice_cents, invoice_from, invoice_to)
  values (p_partner, r->>'kind', (r->>'period_start')::date, (r->>'period_end')::date, (r->>'referral_cents')::bigint, (r->>'booking_cents')::bigint,
          (r->>'adjustment_cents')::bigint, net, r->>'payer', case when net = 0 then 'settled' else 'issued' end, auth.uid(), case when net = 0 then null else today + 14 end, r->'lines',
          case when inv > 0 then 'UV-' || lpad(nextval('public.statement_invoice_seq')::text, 4, '0') end, case when inv > 0 then inv end, case when inv > 0 then frm end, case when inv > 0 then tod end)
  returning id into sid;
  update public.commission_entries set statement_id = sid, status = 'approved'
   where id in (select (jsonb_array_elements_text(r->'entry_ids'))::uuid) and statement_id is null;
  update public.vendor_bookings set statement_id = sid where id in (select (jsonb_array_elements_text(r->'booking_ids'))::uuid) and statement_id is null;
  update public.vendor_bookings set adjusted_in = sid where id in (select (jsonb_array_elements_text(r->'adjustment_ids'))::uuid) and adjusted_in is null;
  perform public.audit_write('statement.issued', p_partner, jsonb_build_object('statement_id', sid, 'kind', r->>'kind', 'period_start', r->>'period_start', 'net_cents', net, 'payer', r->>'payer'));
  return jsonb_build_object('ok', true, 'statement_id', sid, 'net_cents', net, 'payer', r->>'payer');
end $$;

drop function if exists public.admin_statements();
create or replace function public.admin_statements() returns table (id uuid, partner_id uuid, partner_name text, kind text, period_start date, period_end date,
  referral_cents bigint, booking_cents bigint, adjustment_cents bigint, net_cents bigint, payer text, status text, issued_at timestamptz, due_date date,
  paid_date date, payment_reference text, receipt_path text, payment_recorded_by text, email_sent_at timestamptz, lines jsonb, invoice_no text, invoice_cents bigint, invoice_from jsonb, invoice_to jsonb)
language sql stable security definer set search_path = public as $$
  select s.id, s.partner_id, p.name, s.kind, s.period_start, s.period_end, s.referral_cents, s.booking_cents, s.adjustment_cents, s.net_cents, s.payer, s.status,
         s.issued_at, s.due_date, s.paid_date, s.payment_reference, s.receipt_path, s.payment_recorded_by, s.email_sent_at, s.lines, s.invoice_no, s.invoice_cents, s.invoice_from, s.invoice_to
    from public.statements s join public.partners p on p.id = s.partner_id where public.is_admin() order by s.issued_at desc, s.period_start desc;
$$;

drop function if exists public.vendor_statements();
create or replace function public.vendor_statements() returns table (id uuid, kind text, period_start date, period_end date,
  referral_cents bigint, booking_cents bigint, adjustment_cents bigint, net_cents bigint, payer text, status text, issued_at timestamptz, due_date date,
  paid_date date, payment_reference text, receipt_path text, payment_recorded_by text, lines jsonb, partner_id uuid, invoice_no text, invoice_cents bigint, invoice_from jsonb, invoice_to jsonb)
language sql stable security definer set search_path = public as $$
  select s.id, s.kind, s.period_start, s.period_end, s.referral_cents, s.booking_cents, s.adjustment_cents, s.net_cents, s.payer, s.status, s.issued_at, s.due_date,
         s.paid_date, s.payment_reference, s.receipt_path, s.payment_recorded_by, s.lines, s.partner_id, s.invoice_no, s.invoice_cents, s.invoice_from, s.invoice_to
    from public.statements s join public.partners p on p.id = s.partner_id
   where p.user_id = auth.uid() and public.partner_has_accepted_current_terms(p.id) order by s.issued_at desc, s.period_start desc;
$$;
revoke all on function public.admin_issue_statement(uuid, date, boolean), public.admin_statements(), public.vendor_statements() from public, anon;
grant execute on function public.admin_issue_statement(uuid, date, boolean), public.admin_statements(), public.vendor_statements() to authenticated;
