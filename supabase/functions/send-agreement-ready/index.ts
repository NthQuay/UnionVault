// Admin-only: emails an affiliate that their agreement is ready to review and sign in the vendor portal.
// The admin edits the greeting/intro text; everything else (logo, steps, button, footer) is fixed and built here from
// escaped plain text, never raw HTML from the client. Refuses once the partner has signed. Records the send time.
import { serve } from 'https://deno.land/std@0.168.0/http/server.ts'

const CORS = { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type' }
const J = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { ...CORS, 'Content-Type': 'application/json' } })
const esc = (s: string) => String(s ?? '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;')
const UUID = /^[0-9a-f-]{36}$/

serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response(null, { headers: CORS })
  const KEY = Deno.env.get('RESEND_API_KEY') ?? '', URL = Deno.env.get('SUPABASE_URL') ?? '', ANON = Deno.env.get('SUPABASE_ANON_KEY') ?? '', SVC = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? ''
  if (!KEY || !SVC) return J({ ok: false, error: 'Email service not configured' }, 503)
  const auth = req.headers.get('Authorization') ?? ''
  const ur = await fetch(`${URL}/auth/v1/user`, { headers: { Authorization: auth, apikey: req.headers.get('apikey') || ANON } })
  const user = ur.ok ? await ur.json() : null
  if (!user?.id) return J({ ok: false, error: 'Sign in first' }, 401)
  const isAdmin = await (await fetch(`${URL}/rest/v1/rpc/is_admin`, { method: 'POST', headers: { Authorization: auth, apikey: ANON, 'Content-Type': 'application/json' }, body: '{}' })).json().catch(() => false)
  if (isAdmin !== true) return J({ ok: false, error: 'Admin only' }, 403)

  let b: { partner_id?: string; first_name?: string; message?: string; cc_me?: boolean; preview?: boolean } = {}
  try { b = await req.json() } catch { return J({ ok: false, error: 'Bad request' }, 400) }
  const pid = String(b.partner_id || '')
  if (!UUID.test(pid)) return J({ ok: false, error: 'No partner' }, 400)
  const first = String(b.first_name ?? '').trim().slice(0, 60)
  const message = String(b.message ?? '').trim().slice(0, 2000)
  if (!message) return J({ ok: false, error: 'Message is empty' }, 422)

  const svc = (path: string, init: RequestInit = {}) => fetch(`${URL}${path}`, { ...init, headers: { apikey: SVC, Authorization: `Bearer ${SVC}`, 'Content-Type': 'application/json', ...(init.headers || {}) } })
  const p = (await (await svc(`/rest/v1/partners?id=eq.${pid}&select=id,name,user_id,contact_email`)).json())?.[0]
  if (!p) return J({ ok: false, error: 'No partner' }, 404)
  const tid = await (await svc('/rest/v1/rpc/current_terms_id', { method: 'POST', body: JSON.stringify({ p_partner: pid }) })).json()
  if (!tid || !UUID.test(String(tid))) return J({ ok: false, error: 'No agreement published' }, 409)
  const t = (await (await svc(`/rest/v1/partner_terms?id=eq.${tid}&select=id,version,title`)).json())?.[0]
  const signed = await (await svc(`/rest/v1/agreement_confirmations?terms_id=eq.${tid}&party=eq.partner&select=id`)).json()
  if (Array.isArray(signed) && signed.length) return J({ ok: false, error: 'Already signed' }, 409)

  let to: string = p.contact_email || ''
  if (!to && p.user_id) to = (await (await svc(`/auth/v1/admin/users/${p.user_id}`)).json())?.email || ''
  if (!to) return J({ ok: false, error: 'No email address for this partner' }, 422)
  const adminEmail: string = user.email || ''

  const title = String(t?.title || 'Affiliate Agreement')
  const greet = first ? `Hi ${first},` : 'Hi there,'
  const paras = message.split(/\n{2,}/).map((x) => `<p style="margin:0 0 14px">${esc(x).replace(/\n/g, '<br>')}</p>`).join('')
  const text = [`${greet}`, '', message, '', 'What to do:', '1. Sign in at https://vendors.unionvault.app', '2. Open Agreement and read it through', '3. Enter your business details, type your full name and tick the box to sign', '', 'Union Vault', '', `Agreement: ${title}, version ${t?.version}.`].join('\n')
  const html = `<div style="font-family:Arial,sans-serif;max-width:560px;margin:0 auto;padding:24px;color:#2a2620;font-size:15px;line-height:1.6">
    <div style="text-align:center"><img src="https://unionvault.app/assets/email-logo-black.png" alt="Union Vault" height="76" style="height:76px;width:auto;margin:0 auto 14px;display:block"></div>
    <h2 style="font-family:Georgia,serif;font-weight:normal;font-size:24px;margin:0 0 14px">Your ${esc(title.toLowerCase())} is ready</h2>
    <p style="margin:0 0 14px">${esc(greet)}</p>${paras}
    <div style="background:#f6f1e7;border-radius:10px;padding:14px 16px;margin:0 0 18px"><b>What to do</b><ol style="margin:6px 0 0;padding-left:20px"><li>Sign in at vendors.unionvault.app</li><li>Open <b>Agreement</b> and read it through</li><li>Enter your business details, type your full name and tick the box to sign</li></ol></div>
    <p style="text-align:center;margin:20px 0"><a href="https://vendors.unionvault.app" style="display:inline-block;background:#8a6a2c;color:#ffffff;text-decoration:none;font-weight:600;font-size:14px;padding:12px 28px;border-radius:8px">Open the vendor portal</a></p>
    <p style="margin:0 0 14px">Union Vault</p>
    <div style="font-size:12px;color:#8a8077;border-top:1px solid #e8dfcf;padding-top:12px;margin-top:20px">Agreement: ${esc(title)}, version ${esc(String(t?.version || ''))}. You can also sign in any time at <a href="https://vendors.unionvault.app" style="color:#8a6a2c">vendors.unionvault.app</a>.</div></div>`
  const subject = `Your Union Vault ${title.toLowerCase()} is ready to review`
  if (b.preview) return J({ ok: true, preview: true, html, subject, to, cc: b.cc_me ? adminEmail : '' })
  const r = await fetch('https://api.resend.com/emails', {
    method: 'POST', headers: { Authorization: `Bearer ${KEY}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ from: 'Union Vault <notices@unionvault.app>', to: [to], ...(b.cc_me && adminEmail ? { cc: [adminEmail] } : {}), ...(adminEmail ? { reply_to: adminEmail } : {}), subject, text, html }),
  })
  if (!r.ok) { console.error('Resend', r.status, await r.text()); return J({ ok: false, error: 'Send failed' }, 502) }
  const now = new Date().toISOString()
  await svc(`/rest/v1/partner_terms?id=eq.${tid}`, { method: 'PATCH', body: JSON.stringify({ affiliate_notified_at: now }) })
  await svc(`/rest/v1/partners?id=eq.${pid}`, { method: 'PATCH', body: JSON.stringify({ contact_first_name: first || null }) })
  await svc('/rest/v1/agreement_notifications', { method: 'POST', body: JSON.stringify({ partner_id: pid, terms_id: tid, version: t?.version, sent_to: to, sent_by: adminEmail || null, first_name: first || null, message, sent_at: now }) })
  return J({ ok: true, to, notified_at: now })
})
