// Daily reminders, called by a database schedule (pg_cron + pg_net) with a shared secret; nobody else can trigger it. Each is sent once:
//  1) the day after a deposit's due date, if SC has not confirmed it;  2) once after a Quarter ends, for deposits still not confirmed;
//  3) 14 days after a statement, if SC's invoice for the Referral Commission has not arrived. A reminder is marked only after Resend accepts the email.
import { serve } from 'https://deno.land/std@0.168.0/http/server.ts'
import { depositReminder, invoiceReminder, type Due, type InvDue } from './template.ts'

const J = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { 'Content-Type': 'application/json' } })

serve(async (req) => {
  const KEY = Deno.env.get('RESEND_API_KEY') ?? '', SB = Deno.env.get('SUPABASE_URL') ?? '', SVC = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? ''
  if (!KEY || !SVC) return J({ ok: false, error: 'Not configured' }, 503)
  const dry = new URL(req.url).searchParams.get('dry') === '1'   // lists what would be sent, sends nothing, marks nothing

  const svc = (path: string, init: RequestInit = {}) => fetch(`${SB}${path}`, { ...init, headers: { apikey: SVC, Authorization: `Bearer ${SVC}`, 'Content-Type': 'application/json', ...(init.headers || {}) } })
  // the shared secret lives only in the database (Vault); the database checks it
  const okRes = await svc('/rest/v1/rpc/deposit_reminder_secret_ok', { method: 'POST', body: JSON.stringify({ p_secret: req.headers.get('x-cron-secret') ?? '' }) })
  if ((await okRes.json().catch(() => false)) !== true) return J({ ok: false, error: 'Forbidden' }, 403)

  const admins: { user_id: string }[] = await (await svc('/rest/v1/app_admins?select=user_id')).json()
  const adminEmail = admins?.[0] ? (await (await svc(`/auth/v1/admin/users/${admins[0].user_id}`)).json())?.email : undefined
  let sent = 0, vendors = 0
  type P = { partner_id: string; partner_name: string; contact_email: string | null; user_id: string }
  // one email per partner per kind; marked only after Resend accepts it
  async function run<T extends P>(rows: T[], idKey: keyof T, build: (name: string, rows: T[]) => { subject: string; text: string; html: string }, markRpc: string, markArg: string) {
    const by = new Map<string, T[]>()
    for (const r of rows) by.set(r.partner_id, [...(by.get(r.partner_id) || []), r])
    vendors += by.size
    for (const [, rs] of by) {
      const r0 = rs[0]
      let to = r0.contact_email || ''
      if (!to && r0.user_id) to = (await (await svc(`/auth/v1/admin/users/${r0.user_id}`)).json())?.email || ''
      if (!to) { console.error('No recipient for partner', r0.partner_id); continue }
      if (dry) { sent++; continue }
      const m = build(r0.partner_name, rs)
      const res = await fetch('https://api.resend.com/emails', {
        method: 'POST', headers: { Authorization: `Bearer ${KEY}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ from: 'Union Vault <reminders@unionvault.app>', to: [to], reply_to: adminEmail, subject: m.subject, text: m.text, html: m.html }),
      })
      if (!res.ok) { console.error('Resend', res.status, await res.text()); continue }     // not marked, so tomorrow's run tries again
      await svc(`/rest/v1/rpc/${markRpc}`, { method: 'POST', body: JSON.stringify({ [markArg]: rs.map(r => r[idKey]) }) })
      sent++
    }
  }
  const list = async (fn: string) => { const a = await (await svc(`/rest/v1/rpc/${fn}`, { method: 'POST', body: '{}' })).json(); return Array.isArray(a) ? a : null }
  // (1) the day after a deposit's due date, once
  const due = await list('deposit_reminders_due') as (Due & P & { booking_id: string })[] | null
  if (!due) return J({ ok: false, error: 'Could not read reminders' }, 500)
  await run(due, 'booking_id', (n, rs) => depositReminder(n, rs), 'mark_deposits_reminded', 'p_booking_ids')
  // (2) once after a Quarter ends, for deposits still not confirmed
  const qdue = await list('deposit_quarter_reminders_due') as (Due & P & { booking_id: string })[] | null
  if (qdue) await run(qdue, 'booking_id', (n, rs) => depositReminder(n, rs, true), 'mark_deposits_quarter_reminded', 'p_booking_ids')
  // (3) SC's invoice for the Referral Commission has not arrived 14 days after the statement, once
  const idue = await list('sc_invoice_reminders_due') as (InvDue & P & { statement_id: string })[] | null
  if (idue) await run(idue, 'statement_id', (n, rs) => invoiceReminder(n, rs), 'mark_sc_invoice_reminded', 'p_statement_ids')
  return J({ ok: true, vendors, emails: sent, dry })
})
