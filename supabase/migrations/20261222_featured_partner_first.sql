-- Clause 4.2: a partner with a live agreement is listed first in the Recommended Vendors directory (then by sort_order, name).
-- Same function as before; only the ordering changes. Once the agreement ends (clause 11.5) the partner drops back to normal order.
create or replace function public.recommended_vendors()
 returns jsonb language sql stable security definer set search_path to 'public'
as $function$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', v.vendor_id, 'name', v.name, 'cat', v.category, 'catLabel', v.category_label, 'tag', v.tag, 'mono', v.mono,
    'area', v.area, 'hours', v.hours, 'phone', v.phone, 'email', v.email, 'note', v.note, 'byline', v.byline,
    'bio', v.bio, 'logo', v.logo_path, 'photos', v.photos,
    'siteUrl', (select l.url from public.vendor_links l where l.vendor_id = v.vendor_id and l.active and l.link in ('website','book','instagram')
                order by case l.link when 'website' then 1 when 'book' then 2 else 3 end limit 1),
    'packages', case when v.packages_visible then (select coalesce(jsonb_agg(e), '[]'::jsonb) from jsonb_array_elements(v.packages) e where coalesce((e->>'visible')::boolean, true)) else '[]'::jsonb end,
    'rating', case when v.rating_score is null then null else jsonb_build_object('score', v.rating_score, 'count', v.rating_count, 'asOf', to_char(v.rating_as_of, 'YYYY-MM')) end,
    'links', (select coalesce(jsonb_object_agg(l.link, true), '{}'::jsonb) from public.vendor_links l where l.vendor_id = v.vendor_id and l.active),
    'sharesDetails', exists (select 1 from public.partners p where p.vendor_id = v.vendor_id and p.click_list_enabled and p.active
                              and public.partner_agreement_live(p.id))
  ) order by exists (select 1 from public.partners p2 where p2.vendor_id = v.vendor_id and p2.click_list_enabled and p2.active
                              and public.partner_agreement_live(p2.id)) desc, v.sort_order, v.name), '[]'::jsonb)
  from public.vendor_profiles v where v.published;
$function$;
