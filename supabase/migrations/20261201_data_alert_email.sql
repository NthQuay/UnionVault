-- Email the portal admin whenever the data safeguard raises an alert.
-- data_health_alerts rows are created by public.data_health_check() (daily, pg_cron) and by the
-- planner_data_shrink_guard trigger. This adds an `emailed_at` claim column and an AFTER INSERT trigger that
-- calls the data-alert-notify edge function (pg_net) with ONLY the alert id — same pattern as
-- account_signup_logged -> account-activity-notify. The function reads everything else itself, claims the row
-- once, and sends to a fixed admin address.
alter table public.data_health_alerts add column if not exists emailed_at timestamptz;

create or replace function public.data_alert_logged()
returns trigger
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
begin
  begin
    perform net.http_post(
      url := 'https://hzafdlfprtzfxtyaebmc.supabase.co/functions/v1/data-alert-notify',
      headers := '{"Content-Type":"application/json"}'::jsonb,
      body := jsonb_build_object('id', new.id));
  exception when others then null;   -- never let an email problem block the alert or the save that raised it
  end;
  return new;
exception when others then
  return new;
end $function$;
revoke all on function public.data_alert_logged() from public, anon, authenticated;

drop trigger if exists data_alert_logged on public.data_health_alerts;
create trigger data_alert_logged after insert on public.data_health_alerts
  for each row execute function public.data_alert_logged();
