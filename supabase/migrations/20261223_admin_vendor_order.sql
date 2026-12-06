-- Admin chooses the order vendors are listed in the Recommended Vendors directory (it sorts by sort_order, then name).
create or replace function public.admin_vendor_order()
returns table (vendor_id text, name text, category text, published boolean, sort_order int)
language sql stable security definer set search_path = public as $$
  select v.vendor_id, v.name, v.category, v.published, v.sort_order
  from public.vendor_profiles v where public.is_admin() order by v.sort_order, v.name;
$$;

-- p_ids is the full list in the wanted order; positions are saved as 10, 20, 30...
create or replace function public.admin_set_vendor_order(p_ids text[]) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then return jsonb_build_object('error', 'not_allowed'); end if;
  if p_ids is null or cardinality(p_ids) = 0 or cardinality(p_ids) <> (select count(distinct x) from unnest(p_ids) x)
     or exists (select 1 from unnest(p_ids) x where not exists (select 1 from public.vendor_profiles v where v.vendor_id = x)) then
    return jsonb_build_object('error', 'bad_list');
  end if;
  update public.vendor_profiles v set sort_order = o.pos * 10 from (select x, ord as pos from unnest(p_ids) with ordinality as t(x, ord)) o where v.vendor_id = o.x;
  perform public.audit_write('directory.reorder', null, jsonb_build_object('order', to_jsonb(p_ids)));
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.admin_vendor_order(), public.admin_set_vendor_order(text[]) from public, anon;
grant execute on function public.admin_vendor_order(), public.admin_set_vendor_order(text[]) to authenticated;
