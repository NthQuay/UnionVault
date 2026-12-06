-- Quarter-end reminder to the admin: statements ready to issue. Manual issuing stays; this only reminds.
-- Sent on the 1st day of each quarter (stage 1) and again on the 6th if anything is still not issued (stage 2).
-- Each stage is sent at most once per quarter (statement_reminders), and catches up if a day is missed (stage 1 up to the 5th, stage 2 up to the 14th).
create table if not exists public.statement_reminders (
  quarter_start date not null,          -- the finished quarter being reminded about
  stage         int  not null check (stage in (1, 2)),
  sent_at       timestamptz not null default now(),
  primary key (quarter_start, stage)
);
alter table public.statement_reminders enable row level security;   -- functions only
revoke all on public.statement_reminders from anon, authenticated;

-- same list as admin_statements_due(), without the admin check (only called by the reminder function below)
create or replace function public._statements_due_all() returns table (partner_id uuid, name text, period_start date, period_end date, kind text)
language sql stable security definer set search_path = public as $$
  with today as (select (now() at time zone 'Australia/Brisbane')::date d),
  qs as (
    select p.id pid, p.name, g::date q, (g + interval '3 months' - interval '1 day')::date qend
      from public.partners p cross join today t
      cross join lateral generate_series(date_trunc('quarter', (public.partner_agreement_started_at(p.id) at time zone 'Australia/Brisbane')::date),
                                         date_trunc('quarter', least(coalesce(p.agreement_end_date, t.d), t.d)), interval '3 months') g
     where public.partner_agreement_started_at(p.id) is not null)
  select qs.pid, qs.name, qs.q, qs.qend, 'quarter'::text from qs, today t
   where qs.qend < t.d and not exists (select 1 from public.statements s where s.partner_id = qs.pid and s.period_start = qs.q and s.kind in ('quarter', 'final'))
  union all
  select p.id, p.name, date_trunc('quarter', p.agreement_end_date)::date, p.agreement_end_date, 'final' from public.partners p, today t
   where p.agreement_end_date is not null and p.agreement_end_date < t.d and public.partner_has_accepted_current_terms(p.id)
     and not exists (select 1 from public.statements s where s.partner_id = p.id and s.kind = 'final')
  order by 3 desc, 2;
$$;
revoke all on function public._statements_due_all() from public, anon, authenticated;

-- what to send today, if anything. p_today is for tests only (the function passes nothing).
create or replace function public.statement_reminder_due(p_today date default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare today date := coalesce(p_today, (now() at time zone 'Australia/Brisbane')::date);
        cq date := date_trunc('quarter', today)::date;            -- current quarter start
        pq date := date_trunc('quarter', cq - 1)::date;           -- the quarter that just finished
        dq int := today - cq;                                      -- days into this quarter (0 = the 1st)
        stg int; items jsonb;
begin
  stg := case when dq <= 4 and not exists (select 1 from public.statement_reminders r where r.quarter_start = pq and r.stage = 1) then 1
              when dq between 5 and 13 and not exists (select 1 from public.statement_reminders r where r.quarter_start = pq and r.stage = 2) then 2 end;
  if stg is null then return jsonb_build_object('stage', null); end if;
  select coalesce(jsonb_agg(jsonb_build_object('name', d.name, 'kind', d.kind, 'period_start', d.period_start, 'period_end', d.period_end) order by d.name, d.period_start), '[]'::jsonb)
    into items from public._statements_due_all() d;
  return jsonb_build_object('stage', stg, 'quarter_start', pq, 'quarter_end', cq - 1, 'due_by', cq - 1 + 14, 'partners', items);
end $$;

create or replace function public.mark_statement_reminder(p_quarter date, p_stage int) returns void
language sql security definer set search_path = public as $$
  insert into public.statement_reminders (quarter_start, stage) values (p_quarter, p_stage) on conflict do nothing;
$$;
revoke all on function public.statement_reminder_due(date), public.mark_statement_reminder(date, int) from public, anon, authenticated;
grant execute on function public.statement_reminder_due(date), public.mark_statement_reminder(date, int) to service_role;

-- the schedule: daily 8:15am Brisbane (22:15 UTC the day before); the shared secret lives only in Vault
create or replace function public.statement_reminder_secret_ok(p_secret text) returns boolean
language sql stable security definer set search_path = public, vault as $$
  select coalesce(p_secret <> '' and exists (select 1 from vault.decrypted_secrets where name = 'statement_reminder_secret' and decrypted_secret = p_secret), false);
$$;
revoke all on function public.statement_reminder_secret_ok(text) from public, anon, authenticated;
grant execute on function public.statement_reminder_secret_ok(text) to service_role;

do $$
begin
  if not exists (select 1 from vault.secrets where name = 'statement_reminder_secret') then
    perform vault.create_secret(replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''), 'statement_reminder_secret');
  end if;
  if exists (select 1 from vault.secrets where name = 'statement_reminder_secret') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'statement-reminders';
    perform cron.schedule('statement-reminders', '15 22 * * *', $job$
      select net.http_post(
        url := 'https://hzafdlfprtzfxtyaebmc.supabase.co/functions/v1/statement-reminder',
        headers := jsonb_build_object('Content-Type', 'application/json',
                     'x-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'statement_reminder_secret')),
        body := '{}'::jsonb) $job$);
  else
    raise notice 'statement_reminder_secret not found in vault: schedule not created';
  end if;
end $$;
