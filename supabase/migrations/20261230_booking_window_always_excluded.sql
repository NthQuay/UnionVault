-- Clause 6.1: the 6 months run from the couple's LAST recorded Click on SC's listing before the booking date SC reports (the code already used the
-- latest Click on or before that date, not the first). A booking made more than 6 months after it is flagged, shown to SC and UV, and ALWAYS
-- excluded from the Booking Commission: there is no approval route any more. Every Click stays in the Click List; no data is changed.

-- the statement leaves out every outside-window booking
do $$
declare src text;
begin
  select pg_get_functiondef('public._statement_calc(uuid,date,boolean)'::regprocedure) into src;
  if src like '%not b.outside_window or b.window_approved_at is not null%' then
    execute replace(src, '(not b.outside_window or b.window_approved_at is not null)', 'not b.outside_window');
  end if;
  select pg_get_functiondef('public._statement_calc(uuid,date,boolean)'::regprocedure) into src;
  if src like '%window_approved_at%' or src not like '%not b.outside_window%' then raise exception '_statement_calc was not rewritten'; end if;
end $$;

-- UV can no longer approve an outside-window booking
drop function if exists public.admin_set_booking_window(uuid, boolean);

-- bookings made before this change that were flagged and approved lose the approval flag (none exist yet; the columns stay for the record)
update public.vendor_bookings set window_approved_at = null, window_approved_by = null where window_approved_at is not null;
