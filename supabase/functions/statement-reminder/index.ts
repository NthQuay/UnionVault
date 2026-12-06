// Quarter-end reminder to the admin that statements are ready to issue. Called daily by a database schedule (pg_cron + pg_net)
// with a shared secret; nobody else can trigger it. The database decides whether today is a reminder day (statement_reminder_due)
// and records what was sent, so each stage goes out once per quarter (the first even when nothing is due, saying so). It only reminds: it never issues or sends a statement.
// ?dry=1 shows what would be sent, sends nothing, records nothing.
import { serve } from 'https://deno.land/std@0.168.0/http/server.ts'

const J = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { 'Content-Type': 'application/json' } })
const esc = (s: string) => String(s ?? '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;')
const D = (d: string) => new Date(String(d).slice(0, 10) + 'T00:00:00').toLocaleDateString('en-AU', { day: 'numeric', month: 'long', year: 'numeric' })
const Q = (d: string) => 'Q' + (Math.floor((Number(String(d).slice(5, 7)) - 1) / 3) + 1) + ' ' + String(d).slice(0, 4)
type Item = { name: string; kind: 'quarter' | 'final'; period_start: string; period_end: string }

export function reminderEmail(r: { stage: number; quarter_start: string; quarter_end: string; due_by: string; partners: Item[] }) {
  const q = Q(r.quarter_start), n = r.partners.length
  if (!n) {
    const msg = `The quarter ended on ${D(r.quarter_end)}. No partner has a statement to issue for it, so there is nothing for you to do.`
    return {
      subject: `No statements to issue: ${q}`,
      text: ['Hi,', '', msg, '', 'You will get a reminder like this at the end of every quarter, even when nothing is due.', '', 'Union Vault'].join('\n'),
      html: `<div style="font-family:Arial,sans-serif;max-width:560px;margin:0 auto;padding:24px;color:#2a2620">
    <img src="https://unionvault.app/assets/email-logo-black.png" alt="Union Vault" width="255" style="display:block;width:255px;max-width:50%;height:auto;margin:0 auto 18px">
    <h2 style="font-family:Georgia,serif;font-weight:normal">${esc(q)} has ended</h2><p>Hi,</p><p>${esc(msg)}</p>
    <p style="font-size:13px;color:#6f675a">You will get a reminder like this at the end of every quarter, even when nothing is due.</p></div>`,
    }
  }
  const label = (i: Item) => i.kind === 'final' ? 'Final statement to ' + D(i.period_end) : Q(i.period_start) + ' statement'
  const subject = (r.stage === 2 ? 'Reminder: statements still to issue: ' : 'Statements ready to issue: ') + q + ` (${n} ${n === 1 ? 'partner' : 'partners'})`
  const intro = r.stage === 2 ? `${q} ended on ${D(r.quarter_end)} and these statements are still not issued. Statements go out to partners within 14 days, so by ${D(r.due_by)}.`
    : `The quarter ended on ${D(r.quarter_end)}. These partners have a statement ready to issue. Statements go out to partners within 14 days, so by ${D(r.due_by)}.`
  const foot = r.stage === 2 ? 'This is the last reminder for this quarter. Nothing is issued or sent to partners automatically.'
    : `If any are still not issued on the 6th, you'll get one more reminder. Nothing is issued or sent to partners automatically.`
  const text = ['Hi,', '', intro, '', ...r.partners.map(i => `${i.name}: ${label(i)}`), '', 'Open the Statements tab, preview each one, issue it, then preview and send its email: https://vendors.unionvault.app', '', foot, '', 'Union Vault'].join('\n')
  const html = `<div style="font-family:Arial,sans-serif;max-width:560px;margin:0 auto;padding:24px;color:#2a2620">
    <img src="https://unionvault.app/assets/email-logo-black.png" alt="Union Vault" width="255" style="display:block;width:255px;max-width:50%;height:auto;margin:0 auto 18px">
    <h2 style="font-family:Georgia,serif;font-weight:normal">${esc(r.stage === 2 ? q + ' statements still to issue' : q + ' has ended')}</h2>
    <p>Hi,</p><p>${esc(intro)}</p>
    <table style="border-collapse:collapse;width:100%;font-size:14px">${r.partners.map(i => `<tr><td style="padding:8px 0;border-bottom:1px solid #e6dfd2"><b>${esc(i.name)}</b></td><td style="padding:8px 0;border-bottom:1px solid #e6dfd2;text-align:right">${esc(label(i))}</td></tr>`).join('')}</table>
    <p style="font-size:14px">Open the Statements tab, preview each one, issue it, then preview and send its email.</p>
    <p><a href="https://vendors.unionvault.app" style="display:inline-block;background:#b49a6e;color:#fff;text-decoration:none;padding:10px 18px;border-radius:8px">Open Statements</a></p>
    <p style="font-size:13px;color:#6f675a">${esc(foot)}</p></div>`
  return { subject, text, html }
}

serve(async (req) => {
  const KEY = Deno.env.get('RESEND_API_KEY') ?? '', SB = Deno.env.get('SUPABASE_URL') ?? '', SVC = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? ''
  if (!KEY || !SVC) return J({ ok: false, error: 'Not configured' }, 503)
  const dry = new URL(req.url).searchParams.get('dry') === '1'
  const svc = (path: string, body: unknown) => fetch(`${SB}${path}`, { method: 'POST', headers: { apikey: SVC, Authorization: `Bearer ${SVC}`, 'Content-Type': 'application/json' }, body: JSON.stringify(body) })
  const okRes = await svc('/rest/v1/rpc/statement_reminder_secret_ok', { p_secret: req.headers.get('x-cron-secret') ?? '' })
  if ((await okRes.json().catch(() => false)) !== true) return J({ ok: false, error: 'Forbidden' }, 403)
  const r = await (await svc('/rest/v1/rpc/statement_reminder_due', {})).json()
  if (!r || !r.stage) return J({ ok: true, sent: 0, reason: 'not a reminder day' })
  if (!Array.isArray(r.partners)) return J({ ok: false, error: 'Could not read reminders' }, 500)
  if (!r.partners.length && r.stage === 2) {   // the second reminder only goes out while something is still not issued
    if (!dry) await svc('/rest/v1/rpc/mark_statement_reminder', { p_quarter: r.quarter_start, p_stage: 2 })
    return J({ ok: true, sent: 0, reason: 'everything was issued' })
  }
  const mail = reminderEmail(r)
  if (dry) return J({ ok: true, dry: true, stage: r.stage, to: 'admin@unionvault.app', ...mail })
  const res = await fetch('https://api.resend.com/emails', { method: 'POST', headers: { Authorization: `Bearer ${KEY}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ from: 'Union Vault <statements@unionvault.app>', to: ['admin@unionvault.app'], subject: mail.subject, text: mail.text, html: mail.html }) })
  if (!res.ok) { console.error('Resend', res.status, await res.text()); return J({ ok: false, error: 'Send failed' }, 502) }
  await svc('/rest/v1/rpc/mark_statement_reminder', { p_quarter: r.quarter_start, p_stage: r.stage })
  return J({ ok: true, sent: 1, stage: r.stage })
})
