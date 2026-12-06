-- Void and reissue a statement (clause 8.4(e)): fixes a mistake in an issued statement/invoice that has NOT been paid.
-- The old statement is kept on record, marked "void" with the reason and who replaced it, and its invoice number is never reused.
-- Everything it had claimed (ledger rows, bookings, cancellations) is released and the statement is calculated again and issued as a new one
-- with a new invoice number, all in one step. A paid statement cannot be voided (a mistake after payment is adjusted in the next statement, clause 8.3).
alter table public.statements drop constraint if exists statements_status_check;
alter table public.statements add constraint statements_status_check check (status in ('issued', 'paid', 'settled', 'void'));
alter table public.statements add column if not exists voided_at timestamptz;
alter table public.statements add column if not exists voided_by uuid;
alter table public.statements add column if not exists void_reason text;
alter table public.statements add column if not exists replaced_by uuid;

-- a voided statement no longer holds its period: only one live statement per partner, period and kind
alter table public.statements drop constraint if exists statements_partner_id_period_start_kind_key;
create unique index if not exists statements_one_live_per_period on public.statements (partner_id, period_start, kind) where status <> 'void';

-- the "already issued" and "ready to issue" checks ignore voided statements
do $$
declare src text; fn text;
begin
  foreach fn in array array['public._statement_calc(uuid,date,boolean)', 'public.admin_statements_due()', 'public._statements_due_all()'] loop
    select pg_get_functiondef(fn::regprocedure) into src;
    if src not like '%status <> ''void''%' then
      src := replace(src, 'where partner_id = p_partner and period_start = pstart and kind =', 'where partner_id = p_partner and status <> ''void'' and period_start = pstart and kind =');
      src := replace(src, 's.period_start = qs.q and s.kind in', 's.status <> ''void'' and s.period_start = qs.q and s.kind in');
      src := replace(src, 'where s.partner_id = p.id and s.kind = ''final''', 'where s.partner_id = p.id and s.status <> ''void'' and s.kind = ''final''');
      execute src;
    end if;
  end loop;
end $$;

-- the money and invoice columns stay frozen (the existing guard); status, void and payment fields may change
create or replace function public.admin_void_reissue_statement(p_statement uuid, p_reason text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s public.statements; why text := btrim(coalesce(p_reason, '')); r jsonb; nid uuid;
begin
  if not public.is_admin() then return jsonb_build_object('error', 'admin_only'); end if;
  select * into s from public.statements where id = p_statement for update;
  if s.id is null then return jsonb_build_object('error', 'not_found'); end if;
  if s.status = 'void' then return jsonb_build_object('error', 'already_void'); end if;
  if s.status = 'paid' then return jsonb_build_object('error', 'already_paid'); end if;
  if char_length(why) < 5 or char_length(why) > 500 then return jsonb_build_object('error', 'reason_required'); end if;
  -- release what the old statement claimed
  update public.commission_entries set statement_id = null where statement_id = s.id and payout_id is null;
  update public.vendor_bookings set adjusted_in = null where adjusted_in = s.id;
  update public.vendor_bookings set statement_id = null where statement_id = s.id;
  update public.statements set status = 'void', voided_at = now(), voided_by = auth.uid(), void_reason = why where id = s.id;
  -- calculate it again and issue the replacement
  r := public.admin_issue_statement(s.partner_id, s.period_start, s.kind = 'final');
  if r->>'error' is not null then raise exception 'reissue_failed: %', r->>'error' using errcode = 'P0001'; end if;
  nid := (r->>'statement_id')::uuid;
  update public.statements set replaced_by = nid where id = s.id;
  perform public.audit_write('statement.voided', s.partner_id, jsonb_build_object('statement_id', s.id, 'replaced_by', nid, 'invoice_no', s.invoice_no, 'reason', why));
  return jsonb_build_object('ok', true, 'statement_id', nid, 'voided', s.id);
end $$;
revoke all on function public.admin_void_reissue_statement(uuid, text) from public, anon;
grant execute on function public.admin_void_reissue_statement(uuid, text) to authenticated;

-- admin and partner lists carry the void fields
drop function if exists public.admin_statements();
create or replace function public.admin_statements() returns table (id uuid, partner_id uuid, partner_name text, kind text, period_start date, period_end date,
  referral_cents bigint, booking_cents bigint, adjustment_cents bigint, net_cents bigint, payer text, status text, issued_at timestamptz, due_date date,
  paid_date date, payment_reference text, receipt_path text, payment_recorded_by text, email_sent_at timestamptz, lines jsonb, invoice_no text, invoice_cents bigint, invoice_from jsonb, invoice_to jsonb,
  void_reason text, voided_at timestamptz)
language sql stable security definer set search_path = public as $$
  select s.id, s.partner_id, p.name, s.kind, s.period_start, s.period_end, s.referral_cents, s.booking_cents, s.adjustment_cents, s.net_cents, s.payer, s.status,
         s.issued_at, s.due_date, s.paid_date, s.payment_reference, s.receipt_path, s.payment_recorded_by, s.email_sent_at, s.lines, s.invoice_no, s.invoice_cents, s.invoice_from, s.invoice_to,
         s.void_reason, s.voided_at
    from public.statements s join public.partners p on p.id = s.partner_id where public.is_admin() order by s.issued_at desc, s.period_start desc;
$$;
drop function if exists public.vendor_statements();
create or replace function public.vendor_statements() returns table (id uuid, kind text, period_start date, period_end date,
  referral_cents bigint, booking_cents bigint, adjustment_cents bigint, net_cents bigint, payer text, status text, issued_at timestamptz, due_date date,
  paid_date date, payment_reference text, receipt_path text, payment_recorded_by text, lines jsonb, partner_id uuid, invoice_no text, invoice_cents bigint, invoice_from jsonb, invoice_to jsonb,
  void_reason text, voided_at timestamptz)
language sql stable security definer set search_path = public as $$
  select s.id, s.kind, s.period_start, s.period_end, s.referral_cents, s.booking_cents, s.adjustment_cents, s.net_cents, s.payer, s.status, s.issued_at, s.due_date,
         s.paid_date, s.payment_reference, s.receipt_path, s.payment_recorded_by, s.lines, s.partner_id, s.invoice_no, s.invoice_cents, s.invoice_from, s.invoice_to,
         s.void_reason, s.voided_at
    from public.statements s join public.partners p on p.id = s.partner_id
   where p.user_id = auth.uid() and public.partner_has_accepted_current_terms(p.id) order by s.issued_at desc, s.period_start desc;
$$;
revoke all on function public.admin_statements(), public.vendor_statements() from public, anon;
grant execute on function public.admin_statements(), public.vendor_statements() to authenticated;
