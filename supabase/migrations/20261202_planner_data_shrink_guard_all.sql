-- Extend the overwrite guard from website/inspo to the other hand-made sections.
-- Same rule as before (see 20261201 planner_data_shrink_guard): a save that would shrink a guarded section to
-- under half of a substantial existing copy is NOT applied (existing row kept, alert recorded) unless the request
-- carries x-uv-allow-shrink: 1. Sizes here are the length of the jsonb text, so the thresholds are a little larger
-- than the app's (JSON.stringify) ones; the 50% ratio is what matters.
-- Deliberately not guarded: seating assignments, small view settings, wishingwell (merged server-side).
create or replace function public.planner_data_shrink_guard()
returns trigger
language plpgsql
security definer
set search_path = public
as $function$
declare old_len int; new_len int; allow text; thr int;
begin
  thr := case new.section
    when 'website'   then 1500
    when 'inspo'     then 400
    when 'guests'    then 2200
    when 'budget'    then 1700
    when 'vendors'   then 1400
    when 'checklist' then 1700
    when 'tables'    then 900
    when 'timelines' then 1700
    else null end;
  if thr is null then return new; end if;

  old_len := length(old.data::text);
  new_len := length(new.data::text);
  if old_len < thr or new_len >= old_len * 0.5 then return new; end if;

  begin
    allow := (current_setting('request.headers', true)::json) ->> 'x-uv-allow-shrink';
  exception when others then
    allow := null;
  end;
  if allow = '1' then return new; end if;

  if not exists (
    select 1 from public.data_health_alerts a
     where a.user_id = old.user_id and a.kind = 'blocked_overwrite'
       and a.detail ->> 'section' = new.section
       and a.created_at > now() - interval '1 hour'
  ) then
    insert into public.data_health_alerts(user_id, kind, detail)
    values (old.user_id, 'blocked_overwrite',
            jsonb_build_object('section', new.section, 'old_len', old_len, 'new_len', new_len));
  end if;

  return old;
end;
$function$;
revoke all on function public.planner_data_shrink_guard() from public, anon, authenticated;
