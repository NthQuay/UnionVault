-- Step 2: statements are hidden until the agreement is active; audit trail for rate changes, payouts and exports.
-- Commission keeps accruing as 'pending' regardless (nothing is voided); only payouts and statements are gated.
-- Depends on 20261206_agreements.sql (partner_has_accepted_current_terms = status 'active', audit_write, audit_log).

-- ── 1. statements: a partner sees none until its agreement is active ──────────────────────────────────────────────
create or replace function public.partner_statements()
returns table (period_start date, period_end date, earned_cents bigint, paid boolean, paid_at timestamptz, reference text)
language sql stable security definer set search_path = public as $$
  select ce.period_start, (ce.period_start + interval '3 months' - interval '1 day')::date,
         sum(ce.commission_cents)::bigint,
         coalesce(bool_and(ce.status = 'paid'), false),
         max(po.paid_at), max(po.reference)
  from public.commission_entries ce
  join public.partners p on p.id = ce.partner_id and p.user_id = auth.uid()
  left join public.payouts po on po.id = ce.payout_id
  where public.partner_has_accepted_current_terms(p.id)
  group by ce.period_start
  order by ce.period_start desc;
$$;

create or replace function public.partner_statement_lines(p_period date)
returns table (occurred_at timestamptz, anon_id text, kind text, plan_months int, paid_cents bigint, commission_cents bigint, status text)
language sql stable security definer set search_path = public as $$
  with mine as (select p.id from public.partners p where p.user_id = auth.uid() and public.partner_has_accepted_current_terms(p.id)),
  money as (
    select ce.occurred_at, ce.referral_id,
      case when ce.kind = 'reversal' then 'reversal'
           when row_number() over (partition by ce.referral_id order by ce.occurred_at) = 1 and ce.kind = 'payment' then 'first'
           else 'renewal' end as kind,
      ce.plan_months, ce.gross_cents - ce.tax_cents as paid_cents, ce.commission_cents, ce.status, ce.period_start
    from public.commission_entries ce where ce.partner_id in (select id from mine)),
  events as (
    select e.occurred_at, e.referral_id, e.kind, e.plan_months, 0::bigint as paid_cents, 0::bigint as commission_cents, ''::text as status,
           public.affiliate_quarter_start(e.occurred_at) as period_start
    from public.referral_events e join public.referrals r on r.id = e.referral_id
    where r.partner_id in (select id from mine) and e.kind <> 'payment')
  select u.occurred_at, substr(md5(coalesce(r.user_id, r.id)::text), 1, 8), u.kind, u.plan_months, u.paid_cents, u.commission_cents, u.status
  from (select * from money union all select * from events) u
  join public.referrals r on r.id = u.referral_id
  where u.period_start = p_period
  order by u.occurred_at;
$$;

-- ── 2. audit: rate / terms changes on a partner ───────────────────────────────────────────────────────────────────
create or replace function public.audit_partner_change() returns trigger language plpgsql security definer set search_path = public as $$
declare changed jsonb := '{}'::jsonb;
begin
  if tg_op = 'INSERT' then
    perform public.audit_write('partner.created', new.id, jsonb_build_object('code', new.code, 'rate', new.rate, 'basis', new.basis));
    return new;
  end if;
  if new.rate is distinct from old.rate then changed := changed || jsonb_build_object('rate', jsonb_build_array(old.rate, new.rate)); end if;
  if new.basis is distinct from old.basis then changed := changed || jsonb_build_object('basis', jsonb_build_array(old.basis, new.basis)); end if;
  if new.attribution_days is distinct from old.attribution_days then changed := changed || jsonb_build_object('attribution_days', jsonb_build_array(old.attribution_days, new.attribution_days)); end if;
  if new.commission_months is distinct from old.commission_months then changed := changed || jsonb_build_object('commission_months', jsonb_build_array(old.commission_months, new.commission_months)); end if;
  if new.active is distinct from old.active then changed := changed || jsonb_build_object('active', jsonb_build_array(old.active, new.active)); end if;
  if new.click_list_enabled is distinct from old.click_list_enabled then changed := changed || jsonb_build_object('click_list_enabled', jsonb_build_array(old.click_list_enabled, new.click_list_enabled)); end if;
  if new.referral_enabled is distinct from old.referral_enabled then changed := changed || jsonb_build_object('referral_enabled', jsonb_build_array(old.referral_enabled, new.referral_enabled)); end if;
  if new.vendor_id is distinct from old.vendor_id then changed := changed || jsonb_build_object('vendor_id', jsonb_build_array(old.vendor_id, new.vendor_id)); end if;
  if changed <> '{}'::jsonb then perform public.audit_write('partner.terms_changed', new.id, changed); end if;
  return new;
end $$;
drop trigger if exists partners_audit on public.partners;
create trigger partners_audit after insert or update on public.partners for each row execute function public.audit_partner_change();

-- ── 3. audit: payouts (created, paid, cancelled), whichever code path does it ─────────────────────────────────────
create or replace function public.audit_payout_change() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    perform public.audit_write('payout.created', new.partner_id, jsonb_build_object('payout_id', new.id, 'period_start', new.period_start, 'total_cents', new.total_cents));
  elsif tg_op = 'UPDATE' and old.status <> 'paid' and new.status = 'paid' then
    perform public.audit_write('payout.paid', new.partner_id, jsonb_build_object('payout_id', new.id, 'total_cents', new.total_cents,
            'has_receipt', new.receipt_path is not null, 'has_reference', new.reference is not null));
  elsif tg_op = 'DELETE' then
    perform public.audit_write('payout.cancelled', old.partner_id, jsonb_build_object('payout_id', old.id, 'total_cents', old.total_cents));
    return old;
  end if;
  return new;
end $$;
drop trigger if exists payouts_audit on public.payouts;
create trigger payouts_audit after insert or update or delete on public.payouts for each row execute function public.audit_payout_change();

-- ── 4. audit: exports ─────────────────────────────────────────────────────────────────────────────────────────────
-- The browser builds CSV files from data it has already loaded, so it reports each download here.
create or replace function public.log_export(p_kind text, p_partner uuid, p_rows int) returns void
language plpgsql security definer set search_path = public as $$
declare pid uuid;
begin
  if p_kind not in ('click_list_csv', 'statement_csv', 'booking_report_csv', 'settlement_csv') then return; end if;
  if public.is_admin() then pid := p_partner;
  else select id into pid from public.partners where user_id = auth.uid(); end if;     -- a partner can only log its own
  if pid is null then return; end if;
  perform public.audit_write('export.' || p_kind, pid, jsonb_build_object('rows', greatest(coalesce(p_rows, 0), 0)));
end $$;
revoke all on function public.log_export(text, uuid, int) from public, anon;
grant execute on function public.log_export(text, uuid, int) to authenticated;

-- the admin referral export (names and emails) now logs every use
create or replace function public.admin_vendor_referral_export(vendor text, from_ts timestamptz, to_ts timestamptz)
returns table (clicked_at timestamptz, link text, partner1 text, partner2 text, email text)
language plpgsql volatile security definer set search_path to 'public' as $$
begin
  if not public.is_admin() then return; end if;
  perform public.audit_write('export.admin_referral_export', null, jsonb_build_object('vendor', vendor, 'from', from_ts, 'to', to_ts));
  return query
  select c.clicked_at, c.link,
    nullif(trim(ev.data->>'partner1'), ''), nullif(trim(ev.data->>'partner2'), ''),
    coalesce(nullif(trim(st.data->>'userEmail'), ''), (select u.email from auth.users u where u.id = c.user_id))
  from public.vendor_clicks c
  left join public.planner_data ev on ev.user_id = c.user_id and ev.section = 'event'
  left join public.planner_data st on st.user_id = c.user_id and st.section = 'settings'
  where c.vendor_id = vendor and c.clicked_at >= from_ts and c.clicked_at < to_ts and not c.is_bot and c.user_id is not null
  order by c.clicked_at desc;
end $$;
revoke all on function public.admin_vendor_referral_export(text, timestamptz, timestamptz) from public, anon;
grant execute on function public.admin_vendor_referral_export(text, timestamptz, timestamptz) to authenticated;

-- ── 5. admin: read the audit trail ────────────────────────────────────────────────────────────────────────────────
create or replace function public.admin_audit_log(p_limit int default 200) returns table (at timestamptz, action text, partner_name text, detail jsonb)
language sql stable security definer set search_path = public as $$
  select a.at, a.action, p.name, a.detail from public.audit_log a left join public.partners p on p.id = a.partner_id
  where public.is_admin() order by a.id desc limit least(greatest(p_limit, 1), 1000);
$$;
revoke all on function public.admin_audit_log(int) from public, anon;
grant execute on function public.admin_audit_log(int) to authenticated;
