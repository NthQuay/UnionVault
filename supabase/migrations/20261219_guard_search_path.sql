-- the two statement guard triggers pin their search_path (security advisor)
alter function public.statements_guard() set search_path = public;
alter function public.booking_settled_guard() set search_path = public;
