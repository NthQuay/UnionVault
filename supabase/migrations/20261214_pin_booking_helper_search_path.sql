-- Pin the search path on the two pure booking helper functions (security advisor).
alter function public.booking_quarter_for(date, timestamptz) set search_path = public;
alter function public.vendor_booking_commission(integer) set search_path = public;
