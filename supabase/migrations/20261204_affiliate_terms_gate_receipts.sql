-- Affiliate hardening: terms must be accepted before any payout; 10% / 30-day defaults (Storyline stays 20% / 90 days);
-- bank-transfer payouts are marked paid with a receipt attached as proof.

-- 1. Per-partner attribution window (NULL = use the global default, now 30 days).
alter table public.partners add column if not exists attribution_days int check (attribution_days is null or attribution_days between 1 and 730);
update public.affiliate_settings set attribution_window_days = 30, default_rate = 0.10 where id = 1;
alter table public.partners alter column rate set default 0.10;
update public.partners set rate = 0.20, basis = 'ex_tax', attribution_days = 90 where code = 'storyline';   -- agreed with Ben
update public.partners set rate = 0.10, basis = 'ex_tax' where rate is null;                                -- blanket 10% ex-GST

create or replace function public.claim_referral(p_code text, p_clicked_at timestamptz default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid     uuid := auth.uid();
  v_user    auth.users;
  v_partner public.partners;
  s         public.affiliate_settings;
  v_click   timestamptz;
  v_status  text := 'attributed';
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'error', 'not_signed_in'); end if;
  select * into s from public.affiliate_settings where id = 1;
  if exists (select 1 from public.referrals where user_id = v_uid) then
    return jsonb_build_object('ok', true, 'status', 'already_claimed');
  end if;
  select * into v_partner from public.partners where code = lower(btrim(coalesce(p_code, ''))) and active;
  if not found then return jsonb_build_object('ok', false, 'error', 'invalid_code'); end if;
  select * into v_user from auth.users where id = v_uid;
  if v_user.created_at < now() - make_interval(hours => s.new_account_window_hours) then
    return jsonb_build_object('ok', false, 'error', 'existing_account');
  end if;
  v_click := least(coalesce(p_clicked_at, v_user.created_at), now());
  if v_click > v_user.created_at + interval '10 minutes' then
    return jsonb_build_object('ok', false, 'error', 'existing_account');
  end if;
  if v_click < now() - make_interval(days => coalesce(v_partner.attribution_days, s.attribution_window_days)) then
    return jsonb_build_object('ok', false, 'error', 'expired');
  end if;
  if v_partner.user_id = v_uid or (v_partner.contact_email is not null and lower(v_user.email) = lower(v_partner.contact_email)) then
    v_status := 'excluded_self';
  end if;
  insert into public.referrals (user_id, partner_id, code, clicked_at, signed_up_at, status)
  values (v_uid, v_partner.id, v_partner.code, v_click, v_user.created_at, v_status)
  on conflict (user_id) do nothing;
  return jsonb_build_object('ok', true, 'status', v_status);
end $$;
revoke all on function public.claim_referral(text, timestamptz) from public, anon;
grant execute on function public.claim_referral(text, timestamptz) to authenticated;

-- 2. Has this partner accepted the latest published terms?
create or replace function public.partner_has_accepted_current_terms(p_partner uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.partner_terms_acceptances a
    where a.partner_id = p_partner
      and a.terms_id = (select id from public.partner_terms order by effective_from desc, created_at desc limit 1));
$$;
revoke all on function public.partner_has_accepted_current_terms(uuid) from public, anon;
grant execute on function public.partner_has_accepted_current_terms(uuid) to authenticated;

-- 3. No payout can be created until the partner has accepted the current terms.
do $$
declare src text;
begin
  select pg_get_functiondef('public.affiliate_create_payout(uuid,date)'::regprocedure) into src;
  if src not like '%terms_not_accepted%' then
    src := replace(src, E'  if v_total <= 0 then',
      E'  if not public.partner_has_accepted_current_terms(p_partner) then return jsonb_build_object(''status'', ''terms_not_accepted''); end if;\n  if v_total <= 0 then');
    execute src;
  end if;
end $$;

-- 4. Receipts: private bucket (admin only) + column; paying out requires the receipt and an accepted-terms partner.
alter table public.payouts add column if not exists receipt_path text;
insert into storage.buckets (id, name, public) values ('payout-receipts', 'payout-receipts', false) on conflict (id) do nothing;
drop policy if exists "Admins manage payout receipts" on storage.objects;
create policy "Admins manage payout receipts" on storage.objects for all to authenticated
  using (bucket_id = 'payout-receipts' and public.is_admin()) with check (bucket_id = 'payout-receipts' and public.is_admin());

drop function if exists public.affiliate_mark_payout_paid(uuid, text);
create or replace function public.affiliate_mark_payout_paid(p_payout uuid, p_reference text, p_receipt_path text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare po public.payouts;
begin
  if not public.is_admin() then return jsonb_build_object('status', 'admin_only'); end if;
  select * into po from public.payouts where id = p_payout for update;
  if not found then return jsonb_build_object('status', 'not_found'); end if;
  if po.status = 'paid' then return jsonb_build_object('status', 'already_paid'); end if;
  if not public.partner_has_accepted_current_terms(po.partner_id) then return jsonb_build_object('status', 'terms_not_accepted'); end if;
  if nullif(btrim(coalesce(p_receipt_path, '')), '') is null then return jsonb_build_object('status', 'receipt_required'); end if;
  update public.payouts set status = 'paid', paid_at = now(), reference = nullif(btrim(coalesce(p_reference, '')), ''),
         receipt_path = btrim(p_receipt_path) where id = po.id;
  update public.commission_entries set status = 'paid' where payout_id = po.id;
  return jsonb_build_object('status', 'paid');
end $$;
revoke all on function public.affiliate_mark_payout_paid(uuid, text, text) from public, anon;
grant execute on function public.affiliate_mark_payout_paid(uuid, text, text) to authenticated;

-- 5. Tidy: the admin export checks is_admin() itself, but anonymous callers should not be able to call it at all.
do $$ begin
  if to_regprocedure('public.admin_vendor_referral_export()') is not null then
    revoke execute on function public.admin_vendor_referral_export() from public, anon;
  end if;
end $$;
