-- Typed-name signature: to confirm an agreement the signer ticks the box AND types their full name.
-- The name is stored on the (append-only) confirmation record with the date, time, IP and device.
-- The two-argument functions are replaced by three-argument ones; the portal must ship with this.
alter table public.agreement_confirmations add column if not exists signed_name text;

drop function if exists public.confirm_agreement(uuid, boolean);
drop function if exists public.admin_confirm_agreement(uuid, uuid, boolean);

create or replace function public.confirm_agreement(p_terms uuid, p_checked boolean, p_name text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid uuid; nm text := btrim(regexp_replace(coalesce(p_name, ''), '\s+', ' ', 'g'));
begin
  select id into pid from public.partners where user_id = auth.uid() and active;
  if pid is null then return jsonb_build_object('ok', false, 'error', 'not_a_partner'); end if;
  if not coalesce(p_checked, false) then return jsonb_build_object('ok', false, 'error', 'confirmation_required'); end if;
  if char_length(nm) < 3 or char_length(nm) > 120 or position(' ' in nm) = 0 then return jsonb_build_object('ok', false, 'error', 'full_name_required'); end if;
  if p_terms is distinct from public.current_terms_id(pid) then return jsonb_build_object('ok', false, 'error', 'not_current_version'); end if;
  insert into public.agreement_confirmations (partner_id, terms_id, party, confirmed_by, ip_address, user_agent, statement, signed_name)
  values (pid, p_terms, 'partner', auth.uid(), public._req_ip(), left(public._req_header('user-agent'), 400), 'I confirm that I have signed this agreement', nm)
  on conflict (partner_id, terms_id, party) do nothing;
  if not found then return jsonb_build_object('ok', true, 'already', true, 'status', public.partner_agreement_status(pid)); end if;
  perform public.audit_write('agreement.partner_confirmed', pid, jsonb_build_object('terms_id', p_terms, 'signed', true));
  return jsonb_build_object('ok', true, 'status', public.partner_agreement_status(pid));
end $$;

create or replace function public.admin_confirm_agreement(p_partner uuid, p_terms uuid, p_checked boolean, p_name text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare nm text := btrim(regexp_replace(coalesce(p_name, ''), '\s+', ' ', 'g'));
begin
  if not public.is_admin() then return jsonb_build_object('ok', false, 'error', 'admin_only'); end if;
  if not coalesce(p_checked, false) then return jsonb_build_object('ok', false, 'error', 'confirmation_required'); end if;
  if char_length(nm) < 3 or char_length(nm) > 120 or position(' ' in nm) = 0 then return jsonb_build_object('ok', false, 'error', 'full_name_required'); end if;
  if p_terms is distinct from public.current_terms_id(p_partner) then return jsonb_build_object('ok', false, 'error', 'not_current_version'); end if;
  insert into public.agreement_confirmations (partner_id, terms_id, party, confirmed_by, ip_address, user_agent, statement, signed_name)
  values (p_partner, p_terms, 'union_vault', auth.uid(), public._req_ip(), left(public._req_header('user-agent'), 400), 'Union Vault confirms that it has signed this agreement', nm)
  on conflict (partner_id, terms_id, party) do nothing;
  if not found then return jsonb_build_object('ok', true, 'already', true, 'status', public.partner_agreement_status(p_partner)); end if;
  perform public.audit_write('agreement.union_vault_confirmed', p_partner, jsonb_build_object('terms_id', p_terms, 'signed', true));
  return jsonb_build_object('ok', true, 'status', public.partner_agreement_status(p_partner));
end $$;

-- the signer's name is shown back to both sides on the agreement screens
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
    'partner_signed_name', (select signed_name from public.agreement_confirmations where partner_id = pid and terms_id = t.id and party = 'partner'),
    'union_vault_confirmed_at', (select confirmed_at from public.agreement_confirmations where partner_id = pid and terms_id = t.id and party = 'union_vault'),
    'union_vault_signed_name', (select signed_name from public.agreement_confirmations where partner_id = pid and terms_id = t.id and party = 'union_vault'));
end $$;

revoke all on function public.confirm_agreement(uuid, boolean, text), public.admin_confirm_agreement(uuid, uuid, boolean, text) from public, anon;
grant execute on function public.confirm_agreement(uuid, boolean, text), public.admin_confirm_agreement(uuid, uuid, boolean, text) to authenticated;
