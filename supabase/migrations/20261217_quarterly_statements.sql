-- Quarterly statements and settlement (agreement clauses 7.2, 8, 11.4).
-- Per partner per finished Quarter: Referral Commission (UV owes the partner) against Booking Commission (the partner owes UV),
-- netted into one amount, one payer, a 14-day due date, and a record of payment (date, reference, bank receipt).
-- A final statement settles everything up to the end date when an agreement ends. Statements are frozen once issued
-- (the lines are a snapshot); later cancellations are adjusted in the next statement (clause 8.3).
-- Admin previews first (read-only), then issues; the portal emails the statement after issue.
-- Does not change the existing payouts flow (it stays for partners with no bookings); a ledger row or booking already on a statement is not picked up twice.

alter table public.commission_entries add column if not exists statement_id uuid;
alter table public.vendor_bookings add column if not exists statement_id uuid;
alter table public.vendor_bookings add column if not exists adjusted_in uuid;

create table if not exists public.statements (
  id                    uuid primary key default gen_random_uuid(),
  partner_id            uuid not null references public.partners(id),
  kind                  text not null default 'quarter' check (kind in ('quarter', 'final')),
  period_start          date not null,
  period_end            date not null,
  referral_cents        bigint not null,           -- UV owes the partner
  booking_cents         bigint not null,           -- partner owes UV (new bookings this statement)
  adjustment_cents      bigint not null default 0, -- negative: bookings cancelled after an earlier statement
  net_cents             bigint not null,           -- referral - booking - adjustment; > 0 UV pays, < 0 the partner pays
  payer                 text not null check (payer in ('uv', 'sc', 'none')),
  status                text not null check (status in ('issued', 'paid', 'settled')),
  issued_at             timestamptz not null default now(),
  issued_by             uuid,
  due_date              date,
  paid_date             date,
  payment_reference     text,
  receipt_path          text,
  payment_recorded_by   text check (payment_recorded_by in ('uv', 'sc')),
  payment_recorded_at   timestamptz,
  lines                 jsonb not null,
  email_sent_at         timestamptz,
  unique (partner_id, period_start, kind)
);
alter table public.statements enable row level security;
drop policy if exists statements_read on public.statements;
create policy statements_read on public.statements for select using (
  public.is_admin() or (partner_id in (select id from public.partners where user_id = auth.uid()) and public.partner_has_accepted_current_terms(partner_id)));
-- no insert/update/delete policies: only the functions below write

-- the money columns of an issued statement never change; only payment and email fields do
create or replace function public.statements_guard() returns trigger language plpgsql as $$
begin
  if tg_op = 'DELETE' then raise exception 'statements cannot be deleted' using errcode = 'P0001'; end if;
  if (new.partner_id, new.kind, new.period_start, new.period_end, new.referral_cents, new.booking_cents, new.adjustment_cents, new.net_cents, new.payer, new.issued_at, new.due_date, new.lines)
     is distinct from (old.partner_id, old.kind, old.period_start, old.period_end, old.referral_cents, old.booking_cents, old.adjustment_cents, old.net_cents, old.payer, old.issued_at, old.due_date, old.lines) then
    raise exception 'an issued statement cannot be changed' using errcode = 'P0001';
  end if;
  return new;
end $$;
drop trigger if exists statements_guard_t on public.statements;
create trigger statements_guard_t before update or delete on public.statements for each row execute function public.statements_guard();

-- a booking that is on a statement can only be cancelled (which becomes an adjustment); nothing else about it may change
create or replace function public.booking_settled_guard() returns trigger language plpgsql as $$
begin
  if old.statement_id is not null and
     (new.status, new.vendor_fee_cents, new.commission_cents, new.deposit_paid_date, new.settles_quarter, new.service)
       is distinct from (old.status, old.vendor_fee_cents, old.commission_cents, old.deposit_paid_date, old.settles_quarter, old.service)
     and not (old.status = 'active' and new.status = 'withdrawn' and (new.vendor_fee_cents, new.commission_cents, new.deposit_paid_date, new.settles_quarter, new.service)
              is not distinct from (old.vendor_fee_cents, old.commission_cents, old.deposit_paid_date, old.settles_quarter, old.service)) then
    raise exception 'booking_settled' using errcode = 'P0001';
  end if;
  return new;
end $$;
drop trigger if exists vendor_bookings_settled_t on public.vendor_bookings;
create trigger vendor_bookings_settled_t before update on public.vendor_bookings for each row execute function public.booking_settled_guard();

-- ── the calculation (read-only); preview and issue both use it ───────────────────────────────────────────────
create or replace function public._statement_calc(p_partner uuid, p_q date, p_final boolean) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare pt public.partners; pend date; pstart date; today date := (now() at time zone 'Australia/Brisbane')::date;
        ref bigint := 0; bk bigint := 0; adj bigint := 0; net bigint; lines jsonb; eids jsonb; bids jsonb; aids jsonb;
begin
  select * into pt from public.partners where id = p_partner;
  if pt.id is null then return jsonb_build_object('error', 'not_a_partner'); end if;
  if not public.partner_has_accepted_current_terms(p_partner) then return jsonb_build_object('error', 'terms_not_accepted'); end if;
  if p_final then
    if pt.agreement_end_date is null or pt.agreement_end_date >= today then return jsonb_build_object('error', 'agreement_not_ended'); end if;
    pend := pt.agreement_end_date; pstart := date_trunc('quarter', pend)::date;
  else
    if p_q is null or p_q <> date_trunc('quarter', p_q)::date then return jsonb_build_object('error', 'not_a_quarter_start'); end if;
    pstart := p_q; pend := (p_q + interval '3 months' - interval '1 day')::date;
    if pend >= today then return jsonb_build_object('error', 'quarter_not_finished'); end if;
  end if;
  if exists (select 1 from public.statements where partner_id = p_partner and period_start = pstart and kind = case when p_final then 'final' else 'quarter' end) then
    return jsonb_build_object('error', 'exists'); end if;

  select coalesce(jsonb_agg(jsonb_build_object('type', 'referral', 'at', ce.occurred_at, 'kind', ce.kind, 'commission_cents', ce.commission_cents) order by ce.occurred_at), '[]'::jsonb),
         coalesce(jsonb_agg(ce.id), '[]'::jsonb), coalesce(sum(ce.commission_cents), 0)
    into lines, eids, ref
    from public.commission_entries ce
   where ce.partner_id = p_partner and ce.payout_id is null and ce.statement_id is null and ce.status in ('pending', 'approved')
     and (p_final or ce.period_start <= pstart);
  declare bl jsonb; al jsonb; begin
    select coalesce(jsonb_agg(jsonb_build_object('type', 'booking', 'couple_ref', b.couple_ref, 'service', b.service, 'vendor_fee_cents', b.vendor_fee_cents,
             'commission_cents', b.commission_cents, 'deposit_paid_date', b.deposit_paid_date, 'late', b.late) order by b.deposit_paid_date), '[]'::jsonb),
           coalesce(jsonb_agg(b.id), '[]'::jsonb), coalesce(sum(b.commission_cents), 0)
      into bl, bids, bk
      from public.vendor_bookings b
     where b.partner_id = p_partner and b.status = 'active' and b.deposit_paid_date is not null and b.statement_id is null
       and (p_final or b.settles_quarter <= pstart);
    select coalesce(jsonb_agg(jsonb_build_object('type', 'adjustment', 'couple_ref', b.couple_ref, 'service', b.service, 'commission_cents', -b.commission_cents,
             'reason', 'Booking cancelled after an earlier statement') order by b.updated_at), '[]'::jsonb),
           coalesce(jsonb_agg(b.id), '[]'::jsonb), coalesce(-sum(b.commission_cents), 0)
      into al, aids, adj
      from public.vendor_bookings b
     where b.partner_id = p_partner and b.status = 'withdrawn' and b.statement_id is not null and b.adjusted_in is null;
    lines := lines || bl || al;
  end;
  net := ref - bk - adj;
  return jsonb_build_object('ok', true, 'partner_id', p_partner, 'partner_name', pt.name, 'kind', case when p_final then 'final' else 'quarter' end,
    'period_start', pstart, 'period_end', pend, 'referral_cents', ref, 'booking_cents', bk, 'adjustment_cents', adj, 'net_cents', net,
    'payer', case when net > 0 then 'uv' when net < 0 then 'sc' else 'none' end, 'lines', lines,
    'entry_ids', eids, 'booking_ids', bids, 'adjustment_ids', aids);
end $$;
revoke all on function public._statement_calc(uuid, date, boolean) from public, anon, authenticated;

create or replace function public.admin_statement_preview(p_partner uuid, p_q date, p_final boolean default false) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r jsonb;
begin
  if not public.is_admin() then return jsonb_build_object('error', 'admin_only'); end if;
  r := public._statement_calc(p_partner, p_q, coalesce(p_final, false));
  return r - 'entry_ids' - 'booking_ids' - 'adjustment_ids';
end $$;

create or replace function public.admin_issue_statement(p_partner uuid, p_q date, p_final boolean default false) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r jsonb; sid uuid; today date := (now() at time zone 'Australia/Brisbane')::date; net bigint;
begin
  if not public.is_admin() then return jsonb_build_object('error', 'admin_only'); end if;
  r := public._statement_calc(p_partner, p_q, coalesce(p_final, false));
  if r->>'error' is not null then return r; end if;
  net := (r->>'net_cents')::bigint;
  insert into public.statements (partner_id, kind, period_start, period_end, referral_cents, booking_cents, adjustment_cents, net_cents, payer, status, issued_by, due_date, lines)
  values (p_partner, r->>'kind', (r->>'period_start')::date, (r->>'period_end')::date, (r->>'referral_cents')::bigint, (r->>'booking_cents')::bigint,
          (r->>'adjustment_cents')::bigint, net, r->>'payer', case when net = 0 then 'settled' else 'issued' end, auth.uid(), case when net = 0 then null else today + 14 end, r->'lines')
  returning id into sid;
  update public.commission_entries set statement_id = sid, status = 'approved'
   where id in (select (jsonb_array_elements_text(r->'entry_ids'))::uuid) and statement_id is null;
  update public.vendor_bookings set statement_id = sid where id in (select (jsonb_array_elements_text(r->'booking_ids'))::uuid) and statement_id is null;
  update public.vendor_bookings set adjusted_in = sid where id in (select (jsonb_array_elements_text(r->'adjustment_ids'))::uuid) and adjusted_in is null;
  perform public.audit_write('statement.issued', p_partner, jsonb_build_object('statement_id', sid, 'kind', r->>'kind', 'period_start', r->>'period_start', 'net_cents', net, 'payer', r->>'payer'));
  return jsonb_build_object('ok', true, 'statement_id', sid, 'net_cents', net, 'payer', r->>'payer');
end $$;

-- ── what is due to be issued ─────────────────────────────────────────────────────────────────────────────────
create or replace function public.admin_statements_due() returns table (partner_id uuid, name text, period_start date, period_end date, kind text)
language sql stable security definer set search_path = public as $$
  with today as (select (now() at time zone 'Australia/Brisbane')::date d),
  qs as (
    select p.id pid, p.name, g::date q, (g + interval '3 months' - interval '1 day')::date qend
      from public.partners p cross join today t
      cross join lateral generate_series(date_trunc('quarter', (public.partner_agreement_started_at(p.id) at time zone 'Australia/Brisbane')::date),
                                         date_trunc('quarter', least(coalesce(p.agreement_end_date, t.d), t.d)), interval '3 months') g
     where public.is_admin() and public.partner_agreement_started_at(p.id) is not null)
  select qs.pid, qs.name, qs.q, qs.qend, 'quarter'::text from qs, today t
   where qs.qend < t.d and not exists (select 1 from public.statements s where s.partner_id = qs.pid and s.period_start = qs.q and s.kind in ('quarter', 'final'))
  union all
  select p.id, p.name, date_trunc('quarter', p.agreement_end_date)::date, p.agreement_end_date, 'final' from public.partners p, today t
   where public.is_admin() and p.agreement_end_date is not null and p.agreement_end_date < t.d and public.partner_has_accepted_current_terms(p.id)
     and not exists (select 1 from public.statements s where s.partner_id = p.id and s.kind = 'final')
  order by 3 desc, 2;
$$;

create or replace function public.admin_statements() returns table (id uuid, partner_id uuid, partner_name text, kind text, period_start date, period_end date,
  referral_cents bigint, booking_cents bigint, adjustment_cents bigint, net_cents bigint, payer text, status text, issued_at timestamptz, due_date date,
  paid_date date, payment_reference text, receipt_path text, payment_recorded_by text, email_sent_at timestamptz, lines jsonb)
language sql stable security definer set search_path = public as $$
  select s.id, s.partner_id, p.name, s.kind, s.period_start, s.period_end, s.referral_cents, s.booking_cents, s.adjustment_cents, s.net_cents, s.payer, s.status,
         s.issued_at, s.due_date, s.paid_date, s.payment_reference, s.receipt_path, s.payment_recorded_by, s.email_sent_at, s.lines
    from public.statements s join public.partners p on p.id = s.partner_id where public.is_admin() order by s.issued_at desc, s.period_start desc;
$$;

create or replace function public.vendor_statements() returns table (id uuid, kind text, period_start date, period_end date,
  referral_cents bigint, booking_cents bigint, adjustment_cents bigint, net_cents bigint, payer text, status text, issued_at timestamptz, due_date date,
  paid_date date, payment_reference text, receipt_path text, payment_recorded_by text, lines jsonb, partner_id uuid)
language sql stable security definer set search_path = public as $$
  select s.id, s.kind, s.period_start, s.period_end, s.referral_cents, s.booking_cents, s.adjustment_cents, s.net_cents, s.payer, s.status, s.issued_at, s.due_date,
         s.paid_date, s.payment_reference, s.receipt_path, s.payment_recorded_by, s.lines, s.partner_id
    from public.statements s join public.partners p on p.id = s.partner_id
   where p.user_id = auth.uid() and public.partner_has_accepted_current_terms(p.id) order by s.issued_at desc, s.period_start desc;
$$;

-- ── recording the payment: the paying party enters the date and reference and uploads the bank receipt ───────
insert into storage.buckets (id, name, public) values ('statement-receipts', 'statement-receipts', false) on conflict (id) do nothing;
drop policy if exists "Admins manage statement receipts" on storage.objects;
create policy "Admins manage statement receipts" on storage.objects for all to authenticated
  using (bucket_id = 'statement-receipts' and public.is_admin()) with check (bucket_id = 'statement-receipts' and public.is_admin());
drop policy if exists "Partners manage own statement receipts" on storage.objects;
create policy "Partners manage own statement receipts" on storage.objects for all to authenticated
  using (bucket_id = 'statement-receipts' and (storage.foldername(name))[1] in (select id::text from public.partners where user_id = auth.uid()))
  with check (bucket_id = 'statement-receipts' and (storage.foldername(name))[1] in (select id::text from public.partners where user_id = auth.uid()));

create or replace function public.record_statement_payment(p_statement uuid, p_paid date, p_reference text, p_receipt_path text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s public.statements; adm boolean := public.is_admin(); me uuid; ref text := btrim(coalesce(p_reference, ''));
        today date := (now() at time zone 'Australia/Brisbane')::date;
begin
  select * into s from public.statements where id = p_statement for update;
  if s.id is null then return jsonb_build_object('error', 'not_found'); end if;
  select id into me from public.partners where user_id = auth.uid();
  if not adm and (me is distinct from s.partner_id or s.payer <> 'sc') then return jsonb_build_object('error', 'not_allowed'); end if;
  if s.status <> 'issued' then return jsonb_build_object('error', 'not_payable'); end if;
  if p_paid is null or p_paid > today or p_paid < s.issued_at::date - 30 then return jsonb_build_object('error', 'bad_date'); end if;
  if char_length(ref) < 3 or char_length(ref) > 100 then return jsonb_build_object('error', 'reference_required'); end if;
  if p_receipt_path is null or p_receipt_path !~ ('^' || s.partner_id::text || '/' || s.id::text || '/[^/]{1,120}$') then
    return jsonb_build_object('error', 'receipt_required'); end if;
  update public.statements set status = 'paid', paid_date = p_paid, payment_reference = ref, receipt_path = p_receipt_path,
         payment_recorded_by = case when adm then 'uv' else 'sc' end, payment_recorded_at = now() where id = s.id;
  update public.commission_entries set status = 'paid' where statement_id = s.id;
  perform public.audit_write('statement.paid', s.partner_id, jsonb_build_object('statement_id', s.id, 'net_cents', s.net_cents, 'payer', s.payer, 'paid_date', p_paid, 'by', case when adm then 'uv' else 'sc' end));
  return jsonb_build_object('ok', true);
end $$;

-- ── the email function (service role) ────────────────────────────────────────────────────────────────────────
create or replace function public.statement_for_email(p_statement uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('id', s.id, 'partner_id', s.partner_id, 'partner_name', p.name, 'kind', s.kind, 'period_start', s.period_start, 'period_end', s.period_end,
         'referral_cents', s.referral_cents, 'booking_cents', s.booking_cents, 'adjustment_cents', s.adjustment_cents, 'net_cents', s.net_cents, 'payer', s.payer,
         'status', s.status, 'due_date', s.due_date, 'email_sent_at', s.email_sent_at, 'user_id', p.user_id,
         'to_email', coalesce((select c.signed_details->>'notice_email' from public.agreement_confirmations c where c.partner_id = p.id and c.party = 'partner' and c.signed_details is not null
                               order by c.confirmed_at desc limit 1), p.contact_email))
    from public.statements s join public.partners p on p.id = s.partner_id where s.id = p_statement;
$$;
create or replace function public.mark_statement_emailed(p_statement uuid) returns void
language sql security definer set search_path = public as $$
  update public.statements set email_sent_at = now() where id = p_statement and email_sent_at is null;
$$;
revoke all on function public.statement_for_email(uuid), public.mark_statement_emailed(uuid) from public, anon, authenticated;

revoke all on function public.admin_statement_preview(uuid, date, boolean), public.admin_issue_statement(uuid, date, boolean), public.admin_statements_due(), public.admin_statements(),
  public.vendor_statements(), public.record_statement_payment(uuid, date, text, text) from public, anon;
grant execute on function public.admin_statement_preview(uuid, date, boolean), public.admin_issue_statement(uuid, date, boolean), public.admin_statements_due(), public.admin_statements(),
  public.vendor_statements(), public.record_statement_payment(uuid, date, text, text) to authenticated;

-- the older referral-only payout must not pick up ledger rows that are already on a statement
do $$
declare src text;
begin
  select pg_get_functiondef('public.affiliate_create_payout(uuid,date)'::regprocedure) into src;
  if src not like '%statement_id is null%' then
    execute replace(src, 'payout_id is null and status in', 'payout_id is null and statement_id is null and status in');
  end if;
end $$;
