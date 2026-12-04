-- Step 1: agreement versions, two-party confirmation (partner + Union Vault), append-only records, audit log.
-- Replaces partner_terms_acceptances. An agreement is ACTIVE for a partner only when BOTH parties have confirmed the
-- CURRENT version. Publishing a new version makes the partner not_accepted again until both re-confirm.
-- Existing payout / Click List / vendor-card gates already call partner_has_accepted_current_terms(), now = status 'active'.

-- ── versions: partner_terms (partner_id NULL = the standard agreement; a partner-specific row takes priority) ─────────
alter table public.partner_terms add column if not exists partner_id uuid references public.partners(id);
alter table public.partner_terms add column if not exists published_by uuid;
alter table public.partner_terms add column if not exists seq bigint generated always as identity;   -- publication order, so "newest" is never ambiguous

-- ── append-only record of every confirmation ──────────────────────────────────────────────────────────────────────
create table if not exists public.agreement_confirmations (
  id           uuid primary key default gen_random_uuid(),
  partner_id   uuid not null references public.partners(id),
  terms_id     uuid not null references public.partner_terms(id),
  party        text not null check (party in ('partner', 'union_vault')),
  confirmed_by uuid,                       -- auth user id (deliberately no foreign key: a record must survive anything)
  confirmed_at timestamptz not null default now(),
  ip_address   text,
  user_agent   text,
  statement    text not null,              -- the exact words that were ticked
  unique (partner_id, terms_id, party)
);

create table if not exists public.audit_log (
  id         bigint generated always as identity primary key,
  at         timestamptz not null default now(),
  actor      uuid,
  action     text not null,
  partner_id uuid,
  detail     jsonb not null default '{}'::jsonb      -- never personal information
);

create or replace function public.forbid_change() returns trigger language plpgsql as $$
begin raise exception '% is append-only: rows cannot be changed or deleted', tg_table_name using errcode = 'P0001'; end $$;
drop trigger if exists agreement_confirmations_ro on public.agreement_confirmations;
create trigger agreement_confirmations_ro before update or delete on public.agreement_confirmations for each row execute function public.forbid_change();
drop trigger if exists agreement_confirmations_ro_t on public.agreement_confirmations;
create trigger agreement_confirmations_ro_t before truncate on public.agreement_confirmations for each statement execute function public.forbid_change();
drop trigger if exists audit_log_ro on public.audit_log;
create trigger audit_log_ro before update or delete on public.audit_log for each row execute function public.forbid_change();
drop trigger if exists audit_log_ro_t on public.audit_log;
create trigger audit_log_ro_t before truncate on public.audit_log for each statement execute function public.forbid_change();

-- carry over any earlier one-sided acceptances (none existed at the time of writing), then retire the old table
do $$ begin
  if to_regclass('public.partner_terms_acceptances') is not null then
    insert into public.agreement_confirmations (partner_id, terms_id, party, confirmed_by, confirmed_at, statement)
    select partner_id, terms_id, 'partner', accepted_by, accepted_at, 'Migrated from earlier acceptance'
    from public.partner_terms_acceptances on conflict do nothing;
    drop table public.partner_terms_acceptances;
  end if;
end $$;

alter table public.agreement_confirmations enable row level security;
alter table public.audit_log enable row level security;
revoke all on public.agreement_confirmations, public.audit_log from anon, authenticated;
grant select on public.agreement_confirmations to authenticated;
grant select on public.audit_log to authenticated;
drop policy if exists ac_read on public.agreement_confirmations;
create policy ac_read on public.agreement_confirmations for select to authenticated
  using (public.is_admin() or partner_id in (select id from public.partners where user_id = auth.uid()));
drop policy if exists al_read on public.audit_log;
create policy al_read on public.audit_log for select to authenticated using (public.is_admin());

-- internal helper (not callable by clients)
create or replace function public.audit_write(p_action text, p_partner uuid, p_detail jsonb default '{}'::jsonb)
returns void language sql security definer set search_path = public as $$
  insert into public.audit_log (actor, action, partner_id, detail) values (auth.uid(), p_action, p_partner, coalesce(p_detail, '{}'::jsonb));
$$;
revoke all on function public.audit_write(text, uuid, jsonb) from public, anon, authenticated;

-- ── which version is current, and the status ──────────────────────────────────────────────────────────────────────
create or replace function public.current_terms_id(p_partner uuid) returns uuid
language sql stable security definer set search_path = public as $$
  select t.id from public.partner_terms t
  where (t.partner_id = p_partner or t.partner_id is null) and t.effective_from <= (now() at time zone 'Australia/Brisbane')::date
  order by (t.partner_id is not null) desc, t.effective_from desc, t.seq desc limit 1;
$$;

create or replace function public.partner_agreement_status(p_partner uuid) returns text
language plpgsql stable security definer set search_path = public as $$
declare t uuid := public.current_terms_id(p_partner); p boolean; u boolean;
begin
  if t is null then return 'not_accepted'; end if;
  select coalesce(bool_or(party = 'partner'), false), coalesce(bool_or(party = 'union_vault'), false) into p, u
    from public.agreement_confirmations where partner_id = p_partner and terms_id = t;
  return case when p and u then 'active' when p then 'partner_confirmed' when u then 'union_vault_confirmed' else 'not_accepted' end;
end $$;

-- the agreement's Start Date: when the later of the two confirmations happened (null until active)
create or replace function public.partner_agreement_started_at(p_partner uuid) returns timestamptz
language sql stable security definer set search_path = public as $$
  select case when count(distinct party) = 2 then max(confirmed_at) end
  from public.agreement_confirmations where partner_id = p_partner and terms_id = public.current_terms_id(p_partner);
$$;

-- every existing gate (payouts, Click List, vendor-card note) goes through this name
create or replace function public.partner_has_accepted_current_terms(p_partner uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select public.partner_agreement_status(p_partner) = 'active';
$$;

-- ── partner and admin actions ─────────────────────────────────────────────────────────────────────────────────────
create or replace function public._req_header(p_name text) returns text language sql stable as $$
  select nullif((nullif(current_setting('request.headers', true), '')::json) ->> p_name, '');
$$;
create or replace function public._req_ip() returns text language sql stable as $$
  select nullif(btrim(split_part(coalesce(public._req_header('cf-connecting-ip'), public._req_header('x-forwarded-for'), public._req_header('x-real-ip'), ''), ',', 1)), '');
$$;
revoke all on function public._req_header(text), public._req_ip() from public, anon, authenticated;

create or replace function public.confirm_agreement(p_terms uuid, p_checked boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid uuid;
begin
  select id into pid from public.partners where user_id = auth.uid() and active;
  if pid is null then return jsonb_build_object('ok', false, 'error', 'not_a_partner'); end if;
  if not coalesce(p_checked, false) then return jsonb_build_object('ok', false, 'error', 'confirmation_required'); end if;
  if p_terms is distinct from public.current_terms_id(pid) then return jsonb_build_object('ok', false, 'error', 'not_current_version'); end if;
  insert into public.agreement_confirmations (partner_id, terms_id, party, confirmed_by, ip_address, user_agent, statement)
  values (pid, p_terms, 'partner', auth.uid(), public._req_ip(), left(public._req_header('user-agent'), 400), 'I confirm that I have signed this agreement')
  on conflict (partner_id, terms_id, party) do nothing;
  if not found then return jsonb_build_object('ok', true, 'already', true, 'status', public.partner_agreement_status(pid)); end if;
  perform public.audit_write('agreement.partner_confirmed', pid, jsonb_build_object('terms_id', p_terms));
  return jsonb_build_object('ok', true, 'status', public.partner_agreement_status(pid));
end $$;

create or replace function public.admin_confirm_agreement(p_partner uuid, p_terms uuid, p_checked boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then return jsonb_build_object('ok', false, 'error', 'admin_only'); end if;
  if not coalesce(p_checked, false) then return jsonb_build_object('ok', false, 'error', 'confirmation_required'); end if;
  if p_terms is distinct from public.current_terms_id(p_partner) then return jsonb_build_object('ok', false, 'error', 'not_current_version'); end if;
  insert into public.agreement_confirmations (partner_id, terms_id, party, confirmed_by, ip_address, user_agent, statement)
  values (p_partner, p_terms, 'union_vault', auth.uid(), public._req_ip(), left(public._req_header('user-agent'), 400), 'Union Vault confirms that it has signed this agreement')
  on conflict (partner_id, terms_id, party) do nothing;
  if not found then return jsonb_build_object('ok', true, 'already', true, 'status', public.partner_agreement_status(p_partner)); end if;
  perform public.audit_write('agreement.union_vault_confirmed', p_partner, jsonb_build_object('terms_id', p_terms));
  return jsonb_build_object('ok', true, 'status', public.partner_agreement_status(p_partner));
end $$;

-- publish a new version: for one partner, or (p_partner null) the standard version
create or replace function public.admin_publish_agreement(p_partner uuid, p_version text, p_title text, p_body_md text, p_effective_from date default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_id uuid;
begin
  if not public.is_admin() then return jsonb_build_object('ok', false, 'error', 'admin_only'); end if;
  if nullif(btrim(coalesce(p_version, '')), '') is null or nullif(btrim(coalesce(p_body_md, '')), '') is null then
    return jsonb_build_object('ok', false, 'error', 'version_and_text_required'); end if;
  if exists (select 1 from public.partner_terms where version = btrim(p_version)) then return jsonb_build_object('ok', false, 'error', 'version_exists'); end if;
  insert into public.partner_terms (partner_id, version, title, body_md, effective_from, published_by)
  values (p_partner, btrim(p_version), coalesce(nullif(btrim(p_title), ''), 'Partner agreement'), p_body_md,
          coalesce(p_effective_from, (now() at time zone 'Australia/Brisbane')::date), auth.uid())
  returning id into v_id;
  perform public.audit_write('agreement.published', p_partner, jsonb_build_object('terms_id', v_id, 'version', btrim(p_version)));
  return jsonb_build_object('ok', true, 'terms_id', v_id);
end $$;

-- the old one-click acceptance is retired (a ticked confirmation is now required)
create or replace function public.accept_terms(p_terms uuid) returns jsonb
language sql security definer set search_path = public as $$ select jsonb_build_object('ok', false, 'error', 'use_confirm_agreement'); $$;

-- ── what the portal reads ─────────────────────────────────────────────────────────────────────────────────────────
create or replace function public.my_agreement() returns jsonb language plpgsql stable security definer set search_path = public as $$
declare pid uuid; t public.partner_terms;
begin
  select id into pid from public.partners where user_id = auth.uid();
  if pid is null then return null; end if;
  select * into t from public.partner_terms where id = public.current_terms_id(pid);
  if not found then return jsonb_build_object('status', 'not_accepted', 'terms', null); end if;
  return jsonb_build_object('status', public.partner_agreement_status(pid), 'started_at', public.partner_agreement_started_at(pid),
    'terms', jsonb_build_object('id', t.id, 'version', t.version, 'title', t.title, 'body_md', t.body_md, 'effective_from', t.effective_from),
    'partner_confirmed_at', (select confirmed_at from public.agreement_confirmations where partner_id = pid and terms_id = t.id and party = 'partner'),
    'union_vault_confirmed_at', (select confirmed_at from public.agreement_confirmations where partner_id = pid and terms_id = t.id and party = 'union_vault'));
end $$;

create or replace function public.admin_agreements() returns table (partner_id uuid, name text, terms_id uuid, version text, status text, started_at timestamptz,
  partner_confirmed_at timestamptz, union_vault_confirmed_at timestamptz)
language sql stable security definer set search_path = public as $$
  select p.id, p.name, t.id, t.version, public.partner_agreement_status(p.id), public.partner_agreement_started_at(p.id),
         (select c.confirmed_at from public.agreement_confirmations c where c.partner_id = p.id and c.terms_id = t.id and c.party = 'partner'),
         (select c.confirmed_at from public.agreement_confirmations c where c.partner_id = p.id and c.terms_id = t.id and c.party = 'union_vault')
  from public.partners p left join public.partner_terms t on t.id = public.current_terms_id(p.id)
  where public.is_admin() order by p.name;
$$;

revoke all on function public.current_terms_id(uuid), public.partner_agreement_status(uuid), public.partner_agreement_started_at(uuid),
  public.confirm_agreement(uuid, boolean), public.admin_confirm_agreement(uuid, uuid, boolean),
  public.admin_publish_agreement(uuid, text, text, text, date), public.accept_terms(uuid), public.my_agreement(), public.admin_agreements() from public, anon;
grant execute on function public.confirm_agreement(uuid, boolean), public.admin_confirm_agreement(uuid, uuid, boolean),
  public.admin_publish_agreement(uuid, text, text, text, date), public.accept_terms(uuid), public.my_agreement(), public.admin_agreements(),
  public.partner_agreement_status(uuid) to authenticated;
