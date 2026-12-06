// Clause 11.1: six months after a partner's Start Date, emails the admin that the partnership review is due. Called daily by a database
// schedule (pg_cron + pg_net) with a shared secret; nobody else can trigger it. The database decides what is due (agreement_review_due) and
// records what was sent, so each agreement is reminded about once. It only reminds: nothing is changed or sent to the partner.
// ?dry=1 shows what would be sent, sends nothing, records nothing.
import { serve } from 'https://deno.land/std@0.168.0/http/server.ts'

const J = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { 'Content-Type': 'application/json' } })
const esc = (s: string) => String(s ?? '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;')
const D = (d: string) => new Date(String(d).slice(0, 10) + 'T00:00:00').toLocaleDateString('en-AU', { day: 'numeric', month: 'long', year: 'numeric' })
type Due = { partner_id: string; name: string; started_on: string; review_on: string }

export function reviewEmail(r: Due) {
  const subject = `Six-month review due: ${r.name}`
  const line = `The partnership agreement with ${r.name} started on ${D(r.started_on)}. Under clause 11.1 the parties review how the partnership is working six months after the Start Date, which is now (${D(r.review_on)}). Any changes to the terms are made by written agreement, and email is enough.`
  const text = ['Hi,', '', line, '', 'Useful places to look in the Vendor Portal: Statements (what has been settled), Bookings (what has been reported) and the Click List counts on the Overview tab.', 'https://vendors.unionvault.app', '', 'This is the only reminder for this agreement.', '', 'Union Vault'].join('\n')
  const html = `<div style="font-family:Arial,sans-serif;max-width:560px;margin:0 auto;padding:24px;color:#2a2620">
    <img src="https://unionvault.app/assets/email-logo-black.png" alt="Union Vault" width="255" style="display:block;width:255px;max-width:50%;height:auto;margin:0 auto 18px">
    <h2 style="font-family:Georgia,serif;font-weight:normal">Six-month review: ${esc(r.name)}</h2><p>Hi,</p><p>${esc(line)}</p>
    <p style="font-size:14px">Useful places to look in the Vendor Portal: <b>Statements</b> (what has been settled), <b>Bookings</b> (what has been reported) and the Click List counts on the <b>Overview</b> tab.</p>
    <p><a href="https://vendors.unionvault.app" style="display:inline-block;background:#b49a6e;color:#fff;text-decoration:none;padding:10px 18px;border-radius:8px">Open the Vendor Portal</a></p>
    <p style="font-size:13px;color:#6f675a">This is the only reminder for this agreement.</p></div>`
  return { subject, text, html }
}

serve(async (req) => {
  const KEY = Deno.env.get('RESEND_API_KEY') ?? '', SB = Deno.env.get('SUPABASE_URL') ?? '', SVC = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? ''
  if (!KEY || !SVC) return J({ ok: false, error: 'Not configured' }, 503)
  const dry = new URL(req.url).searchParams.get('dry') === '1'
  const svc = (path: string, body: unknown) => fetch(`${SB}${path}`, { method: 'POST', headers: { apikey: SVC, Authorization: `Bearer ${SVC}`, 'Content-Type': 'application/json' }, body: JSON.stringify(body) })
  const okRes = await svc('/rest/v1/rpc/review_reminder_secret_ok', { p_secret: req.headers.get('x-cron-secret') ?? '' })
  if ((await okRes.json().catch(() => false)) !== true) return J({ ok: false, error: 'Forbidden' }, 403)
  const due = await (await svc('/rest/v1/rpc/agreement_review_due', {})).json()
  if (!Array.isArray(due)) return J({ ok: false, error: 'Could not read reminders' }, 500)
  let sent = 0
  for (const r of due as Due[]) {
    const mail = reviewEmail(r)
    if (dry) { sent++; continue }
    const res = await fetch('https://api.resend.com/emails', { method: 'POST', headers: { Authorization: `Bearer ${KEY}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ from: 'Union Vault <reminders@unionvault.app>', to: ['admin@unionvault.app'], subject: mail.subject, text: mail.text, html: mail.html }) })
    if (!res.ok) { console.error('Resend', res.status, await res.text()); continue }   // not marked, so tomorrow's run tries again
    await svc('/rest/v1/rpc/mark_agreement_review_reminded', { p_partner: r.partner_id })
    sent++
  }
  return J({ ok: true, due: due.length, sent, dry })
})
