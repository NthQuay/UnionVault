-- Bank details for statement settlement. Union Vault and each partner keep their own; each edits only their own.
-- Never readable by anon. A partner sees Union Vault's details only once they have accepted the current agreement.
-- A change to details that were already set is flagged for 7 days ("confirm by phone before paying") and the other party is emailed.

create table if not exists public.payment_details (
  owner         text primary key check (owner = 'uv' or owner ~ '^[0-9a-f-]{36}$'),   -- 'uv' or the partner id
  account_name  text not null,
  bsb           text not null,
  account_number text not null,
  payid         text,
  updated_at    timestamptz not null default now(),
  updated_by    uuid,
  changed_at    timestamptz,       -- set only when previously saved details are replaced (first entry is not a "change")
  notified_at   timestamptz        -- the other party has been emailed about the latest change
);
alter table public.payment_details enable row level security;   -- no policies: functions only
revoke all on public.payment_details from anon, authenticated;

create or replace function public._save_payment_details(p_owner text, p_name text, p_bsb text, p_acct text, p_payid text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare n text := btrim(coalesce(p_name, '')); b text := regexp_replace(coalesce(p_bsb, ''), '[\s-]', '', 'g');
        a text := regexp_replace(coalesce(p_acct, ''), '[\s-]', '', 'g'); pid text := nullif(btrim(coalesce(p_payid, '')), ''); old public.payment_details; same boolean;
begin
  if char_length(n) < 2 or char_length(n) > 100 or n ~ '[<>]' then return jsonb_build_object('error', 'bad_name'); end if;
  if b !~ '^\d{6}$' then return jsonb_build_object('error', 'bad_bsb'); end if;
  if a !~ '^\d{5,9}$' then return jsonb_build_object('error', 'bad_account'); end if;
  if pid is not null and (char_length(pid) > 100 or pid ~ '[<>]') then return jsonb_build_object('error', 'bad_payid'); end if;
  b := substr(b, 1, 3) || '-' || substr(b, 4, 3);
  select * into old from public.payment_details where owner = p_owner for update;
  same := old.owner is not null and (old.account_name, old.bsb, old.account_number, old.payid) is not distinct from (n, b, a, pid);
  if same then return jsonb_build_object('ok', true, 'unchanged', true); end if;
  insert into public.payment_details (owner, account_name, bsb, account_number, payid, updated_by, changed_at, notified_at)
  values (p_owner, n, b, a, pid, auth.uid(), null, null)
  on conflict (owner) do update set account_name = n, bsb = b, account_number = a, payid = pid, updated_at = now(), updated_by = auth.uid(), changed_at = now(), notified_at = null;
  -- the audit log records that details changed, never the numbers
  perform public.audit_write('payment_details.changed', case when p_owner = 'uv' then null else p_owner::uuid end, jsonb_build_object('owner', case when p_owner = 'uv' then 'uv' else 'partner' end, 'first', old.owner is null));
  return jsonb_build_object('ok', true, 'first', old.owner is null);
end $$;
revoke all on function public._save_payment_details(text, text, text, text, text) from public, anon, authenticated;

create or replace function public.admin_save_uv_details(p_name text, p_bsb text, p_acct text, p_payid text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then return jsonb_build_object('error', 'admin_only'); end if;
  return public._save_payment_details('uv', p_name, p_bsb, p_acct, p_payid);
end $$;

create or replace function public.save_my_payment_details(p_name text, p_bsb text, p_acct text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me uuid;
begin
  select id into me from public.partners where user_id = auth.uid();
  if me is null then return jsonb_build_object('error', 'not_a_partner'); end if;
  return public._save_payment_details(me::text, p_name, p_bsb, p_acct, null);
end $$;

-- what the caller may see: { uv: {...}|null, partner: {...}|null }. changed = true for 7 days after an edit of details that were already set.
create or replace function public.payment_details_view(p_partner uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare adm boolean := public.is_admin(); me uuid; pid uuid; u public.payment_details; pd public.payment_details;
  f jsonb;
begin
  select id into me from public.partners where user_id = auth.uid();
  pid := case when adm then p_partner else me end;
  if not adm and (me is null or not public.partner_has_accepted_current_terms(me)) then
    return jsonb_build_object('uv', null, 'partner', null); end if;
  select * into u from public.payment_details where owner = 'uv';
  if pid is not null then select * into pd from public.payment_details where owner = pid::text; end if;
  return jsonb_build_object(
    'uv', case when u.owner is null then null else jsonb_build_object('account_name', u.account_name, 'bsb', u.bsb, 'account_number', u.account_number, 'payid', u.payid,
            'updated_at', u.updated_at, 'changed', u.changed_at is not null and u.changed_at > now() - interval '7 days', 'changed_at', u.changed_at) end,
    'partner', case when pd.owner is null then null else jsonb_build_object('account_name', pd.account_name, 'bsb', pd.bsb, 'account_number', pd.account_number,
            'updated_at', pd.updated_at, 'changed', pd.changed_at is not null and pd.changed_at > now() - interval '7 days', 'changed_at', pd.changed_at) end);
end $$;

-- who to tell about the caller's latest change (called by the bank-change-notify function with the caller's own JWT; marks it notified)
create or replace function public.bank_change_notice() returns jsonb
language plpgsql security definer set search_path = public as $$
declare adm boolean := public.is_admin(); me uuid; pd public.payment_details; res jsonb;
begin
  if adm then
    select * into pd from public.payment_details where owner = 'uv' for update;
    if pd.owner is null or pd.changed_at is null or pd.notified_at is not null then return jsonb_build_object('to', '[]'::jsonb); end if;
    res := jsonb_build_object('by', 'uv', 'changed_at', pd.changed_at, 'to', coalesce((
      select jsonb_agg(distinct coalesce((select c.signed_details->>'notice_email' from public.agreement_confirmations c where c.partner_id = p.id and c.party = 'partner'
                and c.signed_details is not null order by c.confirmed_at desc limit 1), p.contact_email, u.email))
        from public.partners p left join auth.users u on u.id = p.user_id where public.partner_has_accepted_current_terms(p.id)), '[]'::jsonb));
  else
    select id into me from public.partners where user_id = auth.uid();
    if me is null then return jsonb_build_object('to', '[]'::jsonb); end if;
    select * into pd from public.payment_details where owner = me::text for update;
    if pd.owner is null or pd.changed_at is null or pd.notified_at is not null then return jsonb_build_object('to', '[]'::jsonb); end if;
    res := jsonb_build_object('by', 'partner', 'partner_name', (select name from public.partners where id = me), 'changed_at', pd.changed_at,
      'to', coalesce((select jsonb_agg(u.email) from public.app_admins a join auth.users u on u.id = a.user_id), '[]'::jsonb));
  end if;
  update public.payment_details set notified_at = now() where owner = pd.owner;
  return res;
end $$;

revoke all on function public.admin_save_uv_details(text, text, text, text), public.save_my_payment_details(text, text, text), public.payment_details_view(uuid), public.bank_change_notice() from public, anon;
grant execute on function public.admin_save_uv_details(text, text, text, text), public.save_my_payment_details(text, text, text), public.payment_details_view(uuid), public.bank_change_notice() to authenticated;

-- the statement email also carries Union Vault's "pay to" block (only used when the partner owes)
create or replace function public.statement_for_email(p_statement uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('id', s.id, 'partner_id', s.partner_id, 'partner_name', p.name, 'kind', s.kind, 'period_start', s.period_start, 'period_end', s.period_end,
         'referral_cents', s.referral_cents, 'booking_cents', s.booking_cents, 'adjustment_cents', s.adjustment_cents, 'net_cents', s.net_cents, 'payer', s.payer,
         'status', s.status, 'due_date', s.due_date, 'email_sent_at', s.email_sent_at, 'user_id', p.user_id,
         'to_email', coalesce((select c.signed_details->>'notice_email' from public.agreement_confirmations c where c.partner_id = p.id and c.party = 'partner' and c.signed_details is not null
                               order by c.confirmed_at desc limit 1), p.contact_email),
         'uv_details', (select jsonb_build_object('account_name', d.account_name, 'bsb', d.bsb, 'account_number', d.account_number, 'payid', d.payid) from public.payment_details d where d.owner = 'uv'))
    from public.statements s join public.partners p on p.id = s.partner_id where s.id = p_statement;
$$;
revoke all on function public.statement_for_email(uuid) from public, anon, authenticated;
