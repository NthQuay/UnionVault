// Emails the written notice when either party ends a partner agreement (clause 11.2: 30 days, email is enough).
// Called by the vendor portal right after give_notice() succeeds. Signed-in users only; the function re-reads the notice
// from the database (service role) and checks the caller is the partner or an admin, so the text can't be forged.
import { serve } from 'https://deno.land/std@0.168.0/http/server.ts'

const CORS = { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type' }
const J = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { ...CORS, 'Content-Type': 'application/json' } })
const esc = (s: string) => String(s ?? '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;')
const fmt = (d: string) => new Date(d + 'T00:00:00').toLocaleDateString('en-AU', { day: 'numeric', month: 'long', year: 'numeric' })

serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response(null, { headers: CORS })
  const KEY = Deno.env.get('RESEND_API_KEY') ?? '', URL = Deno.env.get('SUPABASE_URL') ?? '', ANON = Deno.env.get('SUPABASE_ANON_KEY') ?? '', SVC = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? ''
  if (!KEY || !SVC) return J({ ok: false, error: 'Email service not configured' }, 503)
  const auth = req.headers.get('Authorization') ?? ''
  const ur = await fetch(`${URL}/auth/v1/user`, { headers: { Authorization: auth, apikey: req.headers.get('apikey') || ANON } })
  const user = ur.ok ? await ur.json() : null
  if (!user?.id) return J({ ok: false, error: 'Sign in first' }, 401)
  let body: { partner_id?: string } = {}
  try { body = await req.json() } catch { /* partner sends nothing */ }

  const svc = (path: string, init: RequestInit = {}) => fetch(`${URL}${path}`, { ...init, headers: { apikey: SVC, Authorization: `Bearer ${SVC}`, 'Content-Type': 'application/json', ...(init.headers || {}) } })
  const isAdmin = await (await fetch(`${URL}/rest/v1/rpc/is_admin`, { method: 'POST', headers: { Authorization: auth, apikey: ANON, 'Content-Type': 'application/json' }, body: '{}' })).json().catch(() => false) === true
  let pid = body.partner_id
  if (!isAdmin || !pid) {
    const pr = await (await svc(`/rest/v1/partners?user_id=eq.${user.id}&select=id`)).json()
    pid = pr?.[0]?.id
  }
  if (!pid || !/^[0-9a-f-]{36}$/.test(pid)) return J({ ok: false, error: 'No partner' }, 400)
  const n = await (await svc('/rest/v1/rpc/notice_for_email', { method: 'POST', body: JSON.stringify({ p_partner: pid }) })).json()
  if (!n || !n.end_date) return J({ ok: false, error: 'No notice has been given' }, 409)
  if (n.email_sent_at) return J({ ok: true, already: true })

  // recipients: the partner (contact email, else its login) and every admin
  let partnerEmail: string = n.contact_email || ''
  if (!partnerEmail && n.user_id) partnerEmail = (await (await svc(`/auth/v1/admin/users/${n.user_id}`)).json())?.email || ''
  const admins: { user_id: string }[] = await (await svc('/rest/v1/app_admins?select=user_id')).json()
  const adminEmails: string[] = []
  for (const a of admins || []) { const e = (await (await svc(`/auth/v1/admin/users/${a.user_id}`)).json())?.email; if (e) adminEmails.push(e) }

  const by = n.by === 'partner' ? n.name : 'Union Vault'
  const end = fmt(String(n.end_date).slice(0, 10)), given = new Date(n.given_at).toLocaleDateString('en-AU', { day: 'numeric', month: 'long', year: 'numeric' })
  const lines = [
    `Notice to end the partnership agreement between Union Vault and ${n.name}`,
    ``,
    `${by} gave written notice on ${given} to end the partnership agreement between Union Vault and ${n.name}, under the notice clause of that agreement (30 days' written notice, by email).`,
    ``,
    `The agreement ends on ${end}.`,
    ``,
    `Until then everything carries on as normal. From ${end}:`,
    `- no new referrals or Referral Commission are recorded;`,
    `- the featured partner label comes off the Recommended Vendors listing and no new couple details are shared;`,
    `- the final settlement for amounts owed up to the end date is worked out under the settlement clause. Statements and the Click List stay readable in the Vendor Portal until it is paid.`,
    ``,
    `You can sign in to the Vendor Portal at https://vendors.unionvault.app to see the notice.`,
    ``,
    `Union Vault`,
  ]
  const text = lines.join('\n')
  const html = `<div style="font-family:Arial,sans-serif;max-width:560px;margin:0 auto;padding:24px;color:#2a2620">
    <img src="https://unionvault.app/assets/email-logo-black.png" alt="Union Vault" height="28" style="margin-bottom:18px">
    <h2 style="font-family:Georgia,serif;font-weight:normal">Notice to end the partnership agreement</h2>
    <p>${esc(by)} gave written notice on <b>${esc(given)}</b> to end the partnership agreement between Union Vault and ${esc(n.name)}, under the notice clause of that agreement (30 days' written notice, by email).</p>
    <p style="font-size:18px">The agreement ends on <b>${esc(end)}</b>.</p>
    <p>Until then everything carries on as normal. From ${esc(end)}:</p>
    <ul><li>no new referrals or Referral Commission are recorded;</li><li>the featured partner label comes off the Recommended Vendors listing and no new couple details are shared;</li><li>the final settlement for amounts owed up to the end date is worked out under the settlement clause. Statements and the Click List stay readable in the Vendor Portal until it is paid.</li></ul>
    <p><a href="https://vendors.unionvault.app" style="color:#8a6a2c">Open the Vendor Portal</a></p></div>`
  const to = [...new Set([partnerEmail, ...adminEmails].filter(Boolean))]
  if (!to.length) return J({ ok: false, error: 'No recipient' }, 422)
  const r = await fetch('https://api.resend.com/emails', {
    method: 'POST', headers: { Authorization: `Bearer ${KEY}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ from: 'Union Vault <notices@unionvault.app>', to, reply_to: adminEmails[0], subject: `Notice to end the agreement with ${n.name}: ends ${end}`, text, html }),
  })
  if (!r.ok) { console.error('Resend', r.status, await r.text()); return J({ ok: false, error: 'Send failed' }, 502) }
  await svc(`/rest/v1/partners?id=eq.${pid}`, { method: 'PATCH', body: JSON.stringify({ notice_email_sent_at: new Date().toISOString() }) })
  return J({ ok: true })
})
