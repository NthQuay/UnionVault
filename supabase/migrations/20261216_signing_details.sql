-- Details a partner types in at signing (legal name, ABN, address, notice email). They are stored on the append-only
-- signature record and filled into the agreement wherever it carries {{vendor_legal_name}}, {{vendor_abn}},
-- {{vendor_address}} or {{vendor_notice_email}}. Locked once signed (a new version is needed to change them).
-- confirm_agreement gets a fourth argument (default null, so an older portal still works for agreements without tags).
alter table public.agreement_confirmations add column if not exists signed_details jsonb;

create or replace function public._abn_valid(p text) returns boolean language plpgsql immutable as $$
declare d text := regexp_replace(coalesce(p, ''), '\s', '', 'g'); w int[] := array[10,1,3,5,7,9,11,13,15,17,19]; s int := 0; i int;
begin
  if d !~ '^\d{11}$' then return false; end if;
  for i in 1..11 loop s := s + (substr(d, i, 1)::int - case when i = 1 then 1 else 0 end) * w[i]; end loop;
  return s % 89 = 0;
end $$;

drop function if exists public.confirm_agreement(uuid, boolean, text);
-- (helper is internal: not callable by anon or signed-in users directly)
create or replace function public.confirm_agreement(p_terms uuid, p_checked boolean, p_name text, p_details jsonb default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid uuid; nm text := btrim(regexp_replace(coalesce(p_name, ''), '\s+', ' ', 'g')); body text; needs boolean; det jsonb := null;
  ln text; ab text; ad text; em text;
begin
  select id into pid from public.partners where user_id = auth.uid() and active;
  if pid is null then return jsonb_build_object('ok', false, 'error', 'not_a_partner'); end if;
  if not coalesce(p_checked, false) then return jsonb_build_object('ok', false, 'error', 'confirmation_required'); end if;
  if char_length(nm) < 3 or char_length(nm) > 120 or position(' ' in nm) = 0 then return jsonb_build_object('ok', false, 'error', 'full_name_required'); end if;
  if p_terms is distinct from public.current_terms_id(pid) then return jsonb_build_object('ok', false, 'error', 'not_current_version'); end if;
  select body_md into body from public.partner_terms where id = p_terms;
  needs := body like '%{{vendor\_%';
  if needs then
    if p_details is null or jsonb_typeof(p_details) <> 'object' then return jsonb_build_object('ok', false, 'error', 'details_required'); end if;
    ln := btrim(regexp_replace(coalesce(p_details->>'legal_name', ''), '\s+', ' ', 'g'));
    ab := regexp_replace(coalesce(p_details->>'abn', ''), '\s', '', 'g');
    ad := btrim(regexp_replace(coalesce(p_details->>'address', ''), '\s+', ' ', 'g'));
    em := lower(btrim(coalesce(p_details->>'notice_email', '')));
    if char_length(ln) < 2 or char_length(ln) > 200 or ln ~ '[[:cntrl:]]' then return jsonb_build_object('ok', false, 'error', 'bad_legal_name'); end if;
    if not public._abn_valid(ab) then return jsonb_build_object('ok', false, 'error', 'bad_abn'); end if;
    if char_length(ad) < 6 or char_length(ad) > 300 or ad ~ '[[:cntrl:]]' then return jsonb_build_object('ok', false, 'error', 'bad_address'); end if;
    if char_length(em) > 200 or em !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then return jsonb_build_object('ok', false, 'error', 'bad_email'); end if;
    det := jsonb_build_object('legal_name', ln, 'abn', ab, 'address', ad, 'notice_email', em);
  end if;
  insert into public.agreement_confirmations (partner_id, terms_id, party, confirmed_by, ip_address, user_agent, statement, signed_name, signed_details)
  values (pid, p_terms, 'partner', auth.uid(), public._req_ip(), left(public._req_header('user-agent'), 400), 'I confirm that I have signed this agreement', nm, det)
  on conflict (partner_id, terms_id, party) do nothing;
  if not found then return jsonb_build_object('ok', true, 'already', true, 'status', public.partner_agreement_status(pid)); end if;
  perform public.audit_write('agreement.partner_confirmed', pid, jsonb_build_object('terms_id', p_terms, 'signed', true, 'details_recorded', det is not null));
  return jsonb_build_object('ok', true, 'status', public.partner_agreement_status(pid));
end $$;
revoke all on function public.confirm_agreement(uuid, boolean, text, jsonb) from public, anon;
grant execute on function public.confirm_agreement(uuid, boolean, text, jsonb) to authenticated;

-- the portal reads the signed details back
create or replace function public.my_agreement() returns jsonb language plpgsql stable security definer set search_path = public as $$
declare pid uuid; t public.partner_terms; p public.partners;
begin
  select * into p from public.partners where user_id = auth.uid();
  if p.id is null then return null; end if; pid := p.id;
  select * into t from public.partner_terms where id = public.current_terms_id(pid);
  if not found then return jsonb_build_object('status', 'not_accepted', 'terms', null); end if;
  return jsonb_build_object('status', public.partner_agreement_status(pid), 'started_at', public.partner_agreement_started_at(pid),
    'notice_given_at', p.notice_given_at, 'notice_given_by', p.notice_given_by, 'end_date', p.agreement_end_date,
    'terms', jsonb_build_object('id', t.id, 'version', t.version, 'title', t.title, 'body_md', t.body_md, 'effective_from', t.effective_from),
    'partner_confirmed_at', (select confirmed_at from public.agreement_confirmations where partner_id = pid and terms_id = t.id and party = 'partner'),
    'partner_signed_name', (select signed_name from public.agreement_confirmations where partner_id = pid and terms_id = t.id and party = 'partner'),
    'partner_details', (select signed_details from public.agreement_confirmations where partner_id = pid and terms_id = t.id and party = 'partner'),
    'union_vault_confirmed_at', (select confirmed_at from public.agreement_confirmations where partner_id = pid and terms_id = t.id and party = 'union_vault'),
    'union_vault_signed_name', (select signed_name from public.agreement_confirmations where partner_id = pid and terms_id = t.id and party = 'union_vault'));
end $$;

create or replace function public.admin_agreement_copy(p_partner uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare p public.partners; t public.partner_terms;
begin
  if not public.is_admin() then return jsonb_build_object('error', 'admin_only'); end if;
  select * into p from public.partners where id = p_partner;
  if p.id is null then return jsonb_build_object('error', 'not_a_partner'); end if;
  select * into t from public.partner_terms where id = public.current_terms_id(p.id);
  if not found then return jsonb_build_object('error', 'no_agreement', 'partner_name', p.name); end if;
  return jsonb_build_object('partner_id', p.id, 'partner_name', p.name, 'status', public.partner_agreement_status(p.id),
    'started_at', public.partner_agreement_started_at(p.id), 'end_date', p.agreement_end_date,
    'terms', jsonb_build_object('id', t.id, 'version', t.version, 'title', t.title, 'body_md', t.body_md, 'effective_from', t.effective_from),
    'partner_confirmed_at', (select confirmed_at from public.agreement_confirmations where partner_id = p.id and terms_id = t.id and party = 'partner'),
    'partner_signed_name', (select signed_name from public.agreement_confirmations where partner_id = p.id and terms_id = t.id and party = 'partner'),
    'partner_details', (select signed_details from public.agreement_confirmations where partner_id = p.id and terms_id = t.id and party = 'partner'),
    'union_vault_confirmed_at', (select confirmed_at from public.agreement_confirmations where partner_id = p.id and terms_id = t.id and party = 'union_vault'),
    'union_vault_signed_name', (select signed_name from public.agreement_confirmations where partner_id = p.id and terms_id = t.id and party = 'union_vault'));
end $$;

-- notices go to the notice email the partner gave at signing (falls back to the contact email)
create or replace function public.notice_for_email(p_partner uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('name', p.name,
         'contact_email', coalesce((select c.signed_details->>'notice_email' from public.agreement_confirmations c
                                    where c.partner_id = p.id and c.party = 'partner' and c.signed_details is not null
                                    order by c.confirmed_at desc limit 1), p.contact_email),
         'user_id', p.user_id, 'by', p.notice_given_by,
         'given_at', p.notice_given_at, 'end_date', p.agreement_end_date, 'email_sent_at', p.notice_email_sent_at)
  from public.partners p where p.id = p_partner and p.notice_given_at is not null;
$$;
revoke all on function public.notice_for_email(uuid) from public, anon, authenticated;

revoke all on function public._abn_valid(text) from public, anon, authenticated;
