-- Clause 11.1: six months after the Start Date the parties review the partnership. Union Vault emails the admin once, on the day it falls due.
alter table public.partners add column if not exists review_reminded_at timestamptz;

-- agreements whose six-month review date has arrived (Brisbane date), still live, and not yet reminded
create or replace function public.agreement_review_due(p_today date default (now() at time zone 'Australia/Brisbane')::date)
returns table (partner_id uuid, name text, started_on date, review_on date)
language sql stable security definer set search_path = public as $$
  select p.id, p.name, (s.at at time zone 'Australia/Brisbane')::date, ((s.at at time zone 'Australia/Brisbane')::date + interval '6 months')::date
  from public.partners p
  cross join lateral (select public.partner_agreement_started_at(p.id) as at) s
  where s.at is not null and p.review_reminded_at is null and public.partner_agreement_live(p.id)
    and ((s.at at time zone 'Australia/Brisbane')::date + interval '6 months')::date <= p_today
  order by 4, 2;
$$;
create or replace function public.mark_agreement_review_reminded(p_partner uuid) returns void
language sql security definer set search_path = public as $$
  update public.partners set review_reminded_at = now() where id = p_partner;
$$;
revoke all on function public.agreement_review_due(date), public.mark_agreement_review_reminded(uuid) from public, anon, authenticated;
grant execute on function public.agreement_review_due(date), public.mark_agreement_review_reminded(uuid) to service_role;

-- the schedule: daily 8:20am Brisbane (22:20 UTC the day before); the shared secret lives only in Vault
create or replace function public.review_reminder_secret_ok(p_secret text) returns boolean
language sql stable security definer set search_path = public, vault as $$
  select coalesce(p_secret <> '' and exists (select 1 from vault.decrypted_secrets where name = 'review_reminder_secret' and decrypted_secret = p_secret), false);
$$;
revoke all on function public.review_reminder_secret_ok(text) from public, anon, authenticated;
grant execute on function public.review_reminder_secret_ok(text) to service_role;

do $$
begin
  if not exists (select 1 from vault.secrets where name = 'review_reminder_secret') then
    perform vault.create_secret(replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''), 'review_reminder_secret');
  end if;
  if exists (select 1 from vault.secrets where name = 'review_reminder_secret') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'agreement-review-reminders';
    perform cron.schedule('agreement-review-reminders', '20 22 * * *', $job$
      select net.http_post(
        url := 'https://hzafdlfprtzfxtyaebmc.supabase.co/functions/v1/agreement-review-reminder',
        headers := jsonb_build_object('Content-Type', 'application/json',
                     'x-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'review_reminder_secret')),
        body := '{}'::jsonb) $job$);
  else
    raise notice 'review_reminder_secret not found in vault: schedule not created';
  end if;
end $$;
