-- Daily deposit reminders: calls the send-deposit-reminders edge function at 8:07am Brisbane (22:07 UTC the day before).
-- The shared secret is NOT in this repo: it lives in Supabase Vault (name 'deposit_reminder_secret') and as the edge function secret
-- DEPOSIT_REMINDER_SECRET. If the vault secret is missing the job is not created.
do $$
begin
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
