-- Ending the agreement (clauses 11.2, 11.4, 11.5): on the end date SC's access to the WHOLE Vendor Portal ends, including the Click List and its CSV.
-- Until the end date SC keeps full access (including through the 30-day notice period) so it can report bookings and confirm Deposits.
-- Nothing is deleted or de-identified: UV keeps every Click, booking, statement and file; they just stop being readable by SC.
-- UV (admins) keeps full access, so the final statement and final invoice are still issued, emailed (SC can no longer log in), and settled.

create or replace function public.partner_portal_ended(p_partner uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select p_partner is not null and public.partner_agreement_status(p_partner) = 'ended';
$$;
revoke all on function public.partner_portal_ended(uuid) from public, anon;
grant execute on function public.partner_portal_ended(uuid) to authenticated;

-- the partner's vendor id disappears once ended: this closes the listing editor, click counts and recent clicks, which all go through it
create or replace function public.my_vendor_id() returns text language sql stable security definer set search_path = public as $$
  select p.vendor_id from public.partners p where p.user_id = auth.uid() and p.active and not public.partner_portal_ended(p.id);
$$;

-- Click List and bookings: open only while the agreement is running (it used to stay open for the final settlement)
create or replace function public.vendor_click_list_access() returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select p.click_list_enabled and p.active and p.vendor_id is not null and public.partner_agreement_live(p.id)
                     from public.partners p where p.user_id = auth.uid()), false);
$$;

do $$
declare src text; fn text; spec text[]; i int;
  -- function signature, text to find, replacement
  edits text[][] := array[
    array['public.partner_referrals()', 'where r.status = ''attributed''', 'where not public.partner_portal_ended(p.id) and r.status = ''attributed'''],
    array['public.partner_statement_lines(date)', 'public.partner_has_accepted_current_terms(p.id)', 'public.partner_agreement_live(p.id)'],
    array['public.partner_statements()', 'public.partner_has_accepted_current_terms(p.id)', 'public.partner_agreement_live(p.id)'],
    array['public.vendor_statements()', 'public.partner_has_accepted_current_terms(p.id)', 'public.partner_agreement_live(p.id)'],
    array['public.payment_details_view(uuid)', 'public.partner_has_accepted_current_terms(me)', 'public.partner_agreement_live(me)'],
    array['public.record_statement_payment(uuid,date,text,text)', 'or s.payer <> ''sc'')', 'or s.payer <> ''sc'' or public.partner_portal_ended(me))'],
    array['public.record_sc_invoice(uuid,text)', 'if me is distinct from s.partner_id then', 'if me is distinct from s.partner_id or public.partner_portal_ended(me) then'],
    array['public.save_my_payment_details(text,text,text)', 'return public._save_payment_details(', 'if public.partner_portal_ended(me) then return jsonb_build_object(''error'', ''portal_closed''); end if;
  return public._save_payment_details('],
    array['public.partner_summary()', 'if not found then return null; end if;', 'if not found then return null; end if;
  if public.partner_portal_ended(v_partner.id) then return jsonb_build_object(''name'', v_partner.name, ''ended'', true, ''end_date'', v_partner.agreement_end_date); end if;'],
    array['public.my_agreement()', 'pid := p.id;', 'pid := p.id;
  if public.partner_portal_ended(pid) then return jsonb_build_object(''status'', ''ended'', ''end_date'', p.agreement_end_date, ''notice_given_at'', p.notice_given_at, ''notice_given_by'', p.notice_given_by, ''terms'', null); end if;']
  ];
begin
  for i in 1 .. array_length(edits, 1) loop
    fn := edits[i][1];
    select pg_get_functiondef(fn::regprocedure) into src;
    if position(edits[i][2] in src) = 0 then raise exception 'pattern not found in %', fn; end if;
    if src like '%partner_portal_ended%' or (position('partner_agreement_live(' in src) > 0 and fn not like '%record%') then
      -- already patched (the migration is safe to run twice)
      continue;
    end if;
    execute replace(src, edits[i][2], edits[i][3]);
  end loop;
end $$;

-- direct table reads: no money tables, statements or receipts for an ended partner
drop policy if exists ce_read_own on public.commission_entries;
create policy ce_read_own on public.commission_entries for select using (public.is_admin() or (partner_id in (select id from public.partners where user_id = auth.uid()) and not public.partner_portal_ended(partner_id)));
drop policy if exists payouts_read_own on public.payouts;
create policy payouts_read_own on public.payouts for select using (public.is_admin() or (partner_id in (select id from public.partners where user_id = auth.uid()) and not public.partner_portal_ended(partner_id)));
drop policy if exists statements_read on public.statements;
create policy statements_read on public.statements for select using (public.is_admin() or (partner_id in (select id from public.partners where user_id = auth.uid()) and public.partner_agreement_live(partner_id)));
drop policy if exists "Partners manage own statement receipts" on storage.objects;
create policy "Partners manage own statement receipts" on storage.objects for all
  using (bucket_id = 'statement-receipts' and (storage.foldername(name))[1] in (select p.id::text from public.partners p where p.user_id = auth.uid() and not public.partner_portal_ended(p.id)))
  with check (bucket_id = 'statement-receipts' and (storage.foldername(name))[1] in (select p.id::text from public.partners p where p.user_id = auth.uid() and not public.partner_portal_ended(p.id)));

-- the statement email now carries everything (SC cannot log in to read it): the lines, and the invoice details
create or replace function public.statement_for_email(p_statement uuid) returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('id', s.id, 'partner_id', s.partner_id, 'partner_name', p.name, 'kind', s.kind, 'period_start', s.period_start, 'period_end', s.period_end,
         'referral_cents', s.referral_cents, 'booking_cents', s.booking_cents, 'adjustment_cents', s.adjustment_cents, 'net_cents', s.net_cents, 'payer', s.payer,
         'status', s.status, 'due_date', s.due_date, 'issued_at', s.issued_at, 'email_sent_at', s.email_sent_at, 'user_id', p.user_id, 'invoice_no', s.invoice_no, 'invoice_cents', s.invoice_cents,
         'invoice_from', s.invoice_from, 'invoice_to', s.invoice_to, 'lines', s.lines, 'portal_ended', public.partner_portal_ended(p.id),
         'to_email', coalesce((select c.signed_details->>'notice_email' from public.agreement_confirmations c where c.partner_id = p.id and c.party = 'partner' and c.signed_details is not null
                               order by c.confirmed_at desc limit 1), p.contact_email),
         'uv_details', (select jsonb_build_object('account_name', d.account_name, 'bsb', d.bsb, 'account_number', d.account_number, 'payid', d.payid) from public.payment_details d where d.owner = 'uv'))
    from public.statements s join public.partners p on p.id = s.partner_id where s.id = p_statement;
$$;
revoke all on function public.statement_for_email(uuid) from public, anon, authenticated;
grant execute on function public.statement_for_email(uuid) to service_role;

-- invoice reminders tell an ended partner to email its invoice (it has no portal)
drop function if exists public.sc_invoice_reminders_due();
create function public.sc_invoice_reminders_due()
returns table (statement_id uuid, partner_id uuid, partner_name text, contact_email text, user_id uuid, kind text, period_start date, period_end date, referral_cents bigint, issued_at timestamptz, portal_ended boolean)
language sql stable security definer set search_path = public as $$
  select s.id, p.id, p.name, p.contact_email, p.user_id, s.kind, s.period_start, s.period_end, s.referral_cents, s.issued_at, public.partner_portal_ended(p.id)
  from public.statements s join public.partners p on p.id = s.partner_id
  where s.status <> 'void' and s.payer = 'uv' and s.referral_cents > 0 and s.sc_invoice_received_at is null and s.sc_invoice_reminded_at is null
    and (s.issued_at at time zone 'Australia/Brisbane')::date + 14 < (now() at time zone 'Australia/Brisbane')::date
  order by s.issued_at;
$$;
revoke all on function public.sc_invoice_reminders_due() from public, anon, authenticated;
grant execute on function public.sc_invoice_reminders_due() to service_role;
