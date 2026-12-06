// Daily deposit reminders for Booking Commission bookings. Called by a database schedule (pg_cron + pg_net) with a shared secret;
// nobody else can trigger it. For each vendor with deposits whose due date has passed (reminded the day after) and not yet been reminded, sends ONE email,
// then marks those bookings reminded so each deposit is reminded about once.
import { serve } from 'https://deno.land/std@0.168.0/http/server.ts'
import { depositReminder, type Due } from './template.ts'

const J = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { 'Content-Type': 'application/json' } })

serve(async (req) => {
  const KEY = Deno.env.get('RESEND_API_KEY') ?? '', SB = Deno.env.get('SUPABASE_URL') ?? '', SVC = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? ''
  if (!KEY || !SVC) return J({ ok: false, error: 'Not configured' }, 503)
  const dry = new URL(req.url).searchParams.get('dry') === '1'   // lists what would be sent, sends nothing, marks nothing

  const svc = (path: string, init: RequestInit = {}) => fetch(`${SB}${path}`, { ...init, headers: { apikey: SVC, Authorization: `Bearer ${SVC}`, 'Content-Type': 'application/json', ...(init.headers || {}) } })
  // the shared secret lives only in the database (Vault); the database checks it
  const okRes = await svc('/rest/v1/rpc/deposit_reminder_secret_ok', { method: 'POST', body: JSON.stringify({ p_secret: req.headers.get('x-cron-secret') ?? '' }) })
  if ((await okRes.json().catch(() => false)) !== true) return J({ ok: false, error: 'Forbidden' }, 403)
  const due: (Due & { booking_id: string; partner_id: string; partner_name: string; contact_email: string | null; user_id: string })[] = await (await svc('/rest/v1/rpc/deposit_reminders_due', { method: 'POST', body: '{}' })).json()
  if (!Array.isArray(due)) return J({ ok: false, error: 'Could not read reminders' }, 500)

  const byPartner = new Map<string, typeof due>()
  for (const r of due) byPartner.set(r.partner_id, [...(byPartner.get(r.partner_id) || []), r])
  const admins: { user_id: string }[] = await (await svc('/rest/v1/app_admins?select=user_id')).json()
  const adminEmail = admins?.[0] ? (await (await svc(`/auth/v1/admin/users/${admins[0].user_id}`)).json())?.email : undefined

  let sent = 0
  for (const [, rows] of byPartner) {
    const r0 = rows[0]
    let to = r0.contact_email || ''
    if (!to && r0.user_id) to = (await (await svc(`/auth/v1/admin/users/${r0.user_id}`)).json())?.email || ''
    if (!to) { console.error('No recipient for partner', r0.partner_id); continue }
    if (dry) { sent++; continue }
    const m = depositReminder(r0.partner_name, rows)
    const res = await fetch('https://api.resend.com/emails', {
      method: 'POST', headers: { Authorization: `Bearer ${KEY}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ from: 'Union Vault <reminders@unionvault.app>', to: [to], reply_to: adminEmail, subject: m.subject, text: m.text, html: m.html }),
    })
    if (!res.ok) { console.error('Resend', res.status, await res.text()); continue }     // not marked, so tomorrow's run tries again
    await svc('/rest/v1/rpc/mark_deposits_reminded', { method: 'POST', body: JSON.stringify({ p_booking_ids: rows.map(r => r.booking_id) }) })
    sent++
  }
  return J({ ok: true, vendors: byPartner.size, emails: sent, dry })
})
