-- Deposit reminders go out the day AFTER the deposit due date (not the morning of it).
-- Same function as before with one change: due date < today (Brisbane) instead of <= today.
create or replace function public.deposit_reminders_due()
returns table (booking_id uuid, partner_id uuid, partner_name text, contact_email text, user_id uuid, couple_ref text, first_names text,
               service text, vendor_fee_cents integer, deposit_due_date date)
language sql stable security definer set search_path = public as $$
  select b.id, p.id, p.name, p.contact_email, p.user_id, b.couple_ref,
         (select nullif(concat_ws(' & ', nullif(split_part(btrim(coalesce(ev.data->>'partner1', '')), ' ', 1), ''),
                                         nullif(split_part(btrim(coalesce(ev.data->>'partner2', '')), ' ', 1), '')), '')
            from public.vendor_clicks c left join public.planner_data ev on ev.user_id = c.user_id and ev.section = 'event'
           where c.vendor_id = p.vendor_id and c.user_id is not null and left(md5(c.user_id::text || ':' || c.vendor_id::text), 10) = b.couple_ref limit 1),
         b.service, b.vendor_fee_cents, b.deposit_due_date
  from public.vendor_bookings b join public.partners p on p.id = b.partner_id
  where b.status = 'active' and b.deposit_paid_date is null and b.deposit_reminded_at is null
    and b.deposit_due_date < (now() at time zone 'Australia/Brisbane')::date
    and public.partner_agreement_live(p.id)
  order by p.id, b.deposit_due_date;
$$;
