-- Daily deposit reminders: calls the send-deposit-reminders edge function at 8:07am Brisbane (22:07 UTC the day before).
-- The shared secret is generated here, lives only in Supabase Vault (name 'deposit_reminder_secret') and is never in this repo.
-- The edge function asks the database to check the secret (deposit_reminder_secret_ok), so it needs no copy of it.
create or replace function public.deposit_reminder_secret_ok(p_secret text) returns boolean
language sql stable security definer set search_path = public, vault as $$
  select coalesce(p_secret <> '' and exists (select 1 from vault.decrypted_secrets where name = 'deposit_reminder_secret' and decrypted_secret = p_secret), false);
$$;
revoke all on function public.deposit_reminder_secret_ok(text) from public, anon, authenticated;
grant execute on function public.deposit_reminder_secret_ok(text) to service_role;

do $$
begin
  if not exists (select 1 from vault.secrets where name = 'deposit_reminder_secret') then
    perform vault.create_secret(replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''), 'deposit_reminder_secret');
  end if;
  if exists (select 1 from vault.secrets where name = 'deposit_reminder_secret') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'deposit-reminders';
    perform cron.schedule('deposit-reminders', '7 22 * * *', $job$
      select net.http_post(
        url := 'https://hzafdlfprtzfxtyaebmc.supabase.co/functions/v1/send-deposit-reminders',
        headers := jsonb_build_object('Content-Type', 'application/json',
                     'x-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'deposit_reminder_secret')),
        body := '{}'::jsonb) $job$);
  else
    raise notice 'deposit_reminder_secret not found in vault: reminder schedule not created';
  end if;
end $$;
