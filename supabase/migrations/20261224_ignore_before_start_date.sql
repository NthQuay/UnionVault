-- Clause 8.5: no Click, referral or commission counts before the Start Date (the day the second party signs).
-- Same functions as before, each with one added condition. Nothing already recorded is changed or deleted.

-- Click List: only clicks on or after the Start Date
create or replace function public.vendor_click_list(p_limit integer default 5000)
 returns table(clicked_at timestamp with time zone, link text, first_names text, wedding_date text, email_start text, couple_ref text)
 language sql stable security definer set search_path to 'public'
as $function$
  select c.clicked_at, c.link,
         nullif(concat_ws(' & ', nullif(split_part(btrim(coalesce(ev.data->>'partner1', '')), ' ', 1), ''),
                                 nullif(split_part(btrim(coalesce(ev.data->>'partner2', '')), ' ', 1), '')), ''),
         case when (ev.data->>'date') ~ '^\d{4}-\d{2}-\d{2}$' then ev.data->>'date' end,
         case when em.e is not null and position('@' in em.e) > 1 then split_part(em.e, '@', 1) || '@****' end,
         left(md5(c.user_id::text || ':' || c.vendor_id::text), 10)
  from public.partners p
  join public.vendor_clicks c on c.vendor_id = p.vendor_id
  left join public.planner_data ev on ev.user_id = c.user_id and ev.section = 'event'
  left join public.planner_data st on st.user_id = c.user_id and st.section = 'settings'
  left join lateral (select coalesce(nullif(btrim(st.data->>'userEmail'), ''), (select u.email from auth.users u where u.id = c.user_id)) as e) em on true
  where p.user_id = auth.uid() and public.vendor_click_list_access()
    and c.user_id is not null and not c.is_bot and (p.agreement_end_date is null or c.clicked_at < (p.agreement_end_date + 1))
    and c.clicked_at >= public.partner_agreement_started_at(p.id)
  order by c.clicked_at desc limit least(greatest(p_limit, 1), 5000);
$function$;

-- Booking reports: the couple must have clicked on or after the Start Date
create or replace function public.vendor_set_booking(p_couple_ref text, p_service text, p_fee_cents integer, p_deposit_due date)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare p public.partners; first_click timestamptz; b public.vendor_bookings; c integer; act text;
        today date := (now() at time zone 'Australia/Brisbane')::date;
begin
  if auth.uid() is null or not public.vendor_click_list_access() then return jsonb_build_object('error', 'not_allowed'); end if;
  select * into p from public.partners where user_id = auth.uid();
  if p_service not in ('celebrancy_package', 'standalone_mc') then return jsonb_build_object('error', 'bad_service'); end if;
  if p_fee_cents is null or p_fee_cents < 100 or p_fee_cents > 50000000 then return jsonb_build_object('error', 'bad_fee'); end if;
  if p_deposit_due is null or p_deposit_due < date '2020-01-01' or p_deposit_due > today + 1100 then return jsonb_build_object('error', 'bad_deposit_date'); end if;
  if p.agreement_end_date is not null and today >= p.agreement_end_date and p_deposit_due > p.agreement_end_date then
    return jsonb_build_object('error', 'after_end_date'); end if;
  select min(vc.clicked_at) into first_click from public.vendor_clicks vc
   where vc.vendor_id = p.vendor_id and vc.user_id is not null and not vc.is_bot
     and vc.clicked_at >= public.partner_agreement_started_at(p.id)
     and left(md5(vc.user_id::text || ':' || vc.vendor_id::text), 10) = p_couple_ref;
  if first_click is null then return jsonb_build_object('error', 'unknown_couple'); end if;
  c := public.vendor_booking_commission(p_fee_cents);
  select * into b from public.vendor_bookings where partner_id = p.id and couple_ref = p_couple_ref;
  if b.id is null then
    insert into public.vendor_bookings (partner_id, couple_ref, service, vendor_fee_cents, commission_cents, click_quarter, settles_quarter, late, deposit_due_date)
      values (p.id, p_couple_ref, p_service, p_fee_cents, c, date_trunc('quarter', first_click)::date, null, false, p_deposit_due) returning * into b;
    act := 'reported';
  else
    act := case when b.status = 'withdrawn' then 'reinstated' else 'edited' end;
    update public.vendor_bookings set service = p_service, vendor_fee_cents = p_fee_cents, commission_cents = c, status = 'active',
           deposit_due_date = p_deposit_due,
           deposit_reminded_at = case when p_deposit_due is distinct from b.deposit_due_date then null else b.deposit_reminded_at end,
           updated_at = now() where id = b.id returning * into b;
  end if;
  insert into public.vendor_booking_history (booking_id, actor, action, service, vendor_fee_cents, commission_cents, status, deposit_due_date, deposit_paid_date)
    values (b.id, auth.uid(), act, b.service, b.vendor_fee_cents, b.commission_cents, b.status, b.deposit_due_date, b.deposit_paid_date);
  perform public.audit_write('booking.' || act, p.id, jsonb_build_object('couple_ref', p_couple_ref, 'service', b.service,
          'fee_cents', b.vendor_fee_cents, 'commission_cents', b.commission_cents, 'deposit_due', b.deposit_due_date));
  return jsonb_build_object('ok', true, 'commission_cents', c, 'late', b.late, 'settles_quarter', b.settles_quarter);
end $function$;

-- Referral Commission: only for couples who signed up through the link on or after the Start Date
create or replace function public.affiliate_record_payment(p_event_id text, p_invoice_id text, p_charge_id text, p_customer_id text, p_gross_cents bigint, p_tax_cents bigint, p_occurred_at timestamp with time zone, p_currency text default 'aud'::text, p_fee_cents bigint default null::bigint, p_plan_months integer default null::integer)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare
  v_uid uuid; r public.referrals; pt public.partners; v_base bigint; v_comm bigint;
begin
  if p_event_id is null or p_invoice_id is null or p_customer_id is null then
    return jsonb_build_object('status', 'bad_input');
  end if;
  if coalesce(p_gross_cents, 0) <= 0 then return jsonb_build_object('status', 'no_amount'); end if;
  if exists (select 1 from public.commission_entries where stripe_event_id = p_event_id) then
    return jsonb_build_object('status', 'duplicate');
  end if;

  select s.user_id into v_uid from public.subscriptions s where s.stripe_customer_id = p_customer_id limit 1;
  if v_uid is null then return jsonb_build_object('status', 'no_user'); end if;
  select * into r from public.referrals where user_id = v_uid;
  if not found then return jsonb_build_object('status', 'not_referred'); end if;
  if r.status <> 'attributed' then return jsonb_build_object('status', 'excluded', 'why', r.status); end if;

  select * into pt from public.partners where id = r.partner_id;
  if not found or not pt.active then return jsonb_build_object('status', 'partner_inactive'); end if;
  if public.partner_agreement_started_at(pt.id) is null or r.signed_up_at < public.partner_agreement_started_at(pt.id) then return jsonb_build_object('status', 'before_start_date'); end if;
  if pt.agreement_end_date is not null and (p_occurred_at at time zone 'Australia/Brisbane')::date > pt.agreement_end_date then return jsonb_build_object('status', 'agreement_ended'); end if;
  if pt.rate is null then return jsonb_build_object('status', 'no_rate'); end if;
  if pt.commission_months is not null and p_occurred_at > r.signed_up_at + make_interval(months => pt.commission_months) then
    return jsonb_build_object('status', 'term_over');
  end if;

  v_base := case pt.basis
    when 'gross'  then p_gross_cents
    when 'ex_tax' then p_gross_cents - coalesce(p_tax_cents, 0)
    else p_gross_cents - coalesce(p_tax_cents, 0) - coalesce(p_fee_cents, 0) end;
  if pt.basis = 'net_of_fees' and p_fee_cents is null then return jsonb_build_object('status', 'fee_missing'); end if;
  if v_base <= 0 then return jsonb_build_object('status', 'no_amount'); end if;
  v_comm := round(v_base::numeric * pt.rate)::bigint;

  insert into public.commission_entries
    (partner_id, referral_id, kind, status, source, stripe_event_id, stripe_invoice_id, stripe_charge_id, currency,
     gross_cents, tax_cents, fee_cents, basis, rate, commission_cents, occurred_at, period_start, plan_months)
  values
    (pt.id, r.id, 'payment', 'pending', 'subscription', p_event_id, p_invoice_id, p_charge_id, coalesce(p_currency, 'aud'),
     p_gross_cents, coalesce(p_tax_cents, 0), p_fee_cents, pt.basis, pt.rate, v_comm, p_occurred_at,
     public.affiliate_quarter_start(p_occurred_at), p_plan_months)
  on conflict do nothing;
  if not found then return jsonb_build_object('status', 'duplicate'); end if;

  update public.referrals set stripe_customer_id = coalesce(stripe_customer_id, p_customer_id) where id = r.id;
  return jsonb_build_object('status', 'recorded', 'commission_cents', v_comm);
end $function$;

-- Sign-ups tab: only referrals from the Start Date onwards
create or replace function public.partner_referrals()
 returns table(anon_id text, signed_up_at timestamp with time zone, subscription_status text, plan_months integer, plan_amount_cents bigint, cancel_state text)
 language sql stable security definer set search_path to 'public'
as $function$
  select substr(md5(coalesce(r.user_id, r.id)::text), 1, 8), r.signed_up_at, coalesce(s.status, 'none'),
    lp.plan_months, lp.amount_cents,
    case lc.kind when 'cancel_requested' then 'requested' when 'cancelled' then 'ended' else null end
  from public.referrals r
  join public.partners p on p.id = r.partner_id and p.user_id = auth.uid()
  left join public.subscriptions s on s.user_id = r.user_id
  left join lateral (select e.plan_months, e.amount_cents from public.referral_events e
                      where e.referral_id = r.id and e.kind = 'payment' order by e.occurred_at desc limit 1) lp on true
  left join lateral (select e.kind from public.referral_events e
                      where e.referral_id = r.id and e.kind in ('cancel_requested', 'resumed', 'cancelled') order by e.occurred_at desc limit 1) lc on true
  where r.status = 'attributed' and r.signed_up_at >= public.partner_agreement_started_at(p.id)
  order by r.signed_up_at desc;
$function$;
