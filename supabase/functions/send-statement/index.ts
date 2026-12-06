// Emails an issued statement to the partner (notice email from signing, else contact email), with the admins on bcc.
// Admin only. { statement_id, resend: true } sends it again (the first-sent date is kept). { statement_id, dry_run: true } returns exactly what would be sent, without sending, so it can be previewed.
import { serve } from 'https://deno.land/std@0.168.0/http/server.ts'
import { statementEmail, type Stmt } from './template.ts'

const CORS = { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type' }
const J = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { ...CORS, 'Content-Type': 'application/json' } })

serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response(null, { headers: CORS })
  const KEY = Deno.env.get('RESEND_API_KEY') ?? '', SB = Deno.env.get('SUPABASE_URL') ?? '', ANON = Deno.env.get('SUPABASE_ANON_KEY') ?? '', SVC = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? ''
  if (!KEY || !SVC) return J({ ok: false, error: 'Email service not configured' }, 503)
  const auth = req.headers.get('Authorization') ?? ''
  const isAdmin = await (await fetch(`${SB}/rest/v1/rpc/is_admin`, { method: 'POST', headers: { Authorization: auth, apikey: req.headers.get('apikey') || ANON, 'Content-Type': 'application/json' }, body: '{}' })).json().catch(() => false)
  if (isAdmin !== true) return J({ ok: false, error: 'Admin only' }, 403)
  let body: { statement_id?: string; dry_run?: boolean; resend?: boolean } = {}
  try { body = await req.json() } catch { /* */ }
  const id = body.statement_id
  if (!id || !/^[0-9a-f-]{36}$/.test(id)) return J({ ok: false, error: 'No statement' }, 400)
  const svc = (path: string, init: RequestInit = {}) => fetch(`${SB}${path}`, { ...init, headers: { apikey: SVC, Authorization: `Bearer ${SVC}`, 'Content-Type': 'application/json', ...(init.headers || {}) } })
  const st = await (await svc('/rest/v1/rpc/statement_for_email', { method: 'POST', body: JSON.stringify({ p_statement: id }) })).json()
  if (!st || !st.id) return J({ ok: false, error: 'Statement not found' }, 404)

  const mail = statementEmail(st as Stmt)
  let to: string = st.to_email || ''
  if (!to && st.user_id) to = (await (await svc(`/auth/v1/admin/users/${st.user_id}`)).json())?.email || ''
  if (body.dry_run) return J({ ok: true, to, already_sent: !!st.email_sent_at, ...mail })
  if (st.email_sent_at && body.resend !== true) return J({ ok: true, already: true })
  if (!to) return J({ ok: false, error: 'No email address for this partner' }, 422)
  const admins: { user_id: string }[] = await (await svc('/rest/v1/app_admins?select=user_id')).json()
  const bcc: string[] = to.toLowerCase() === 'admin@unionvault.app' ? [] : ['admin@unionvault.app']
  for (const a of admins || []) { const e = (await (await svc(`/auth/v1/admin/users/${a.user_id}`)).json())?.email; if (e && e !== to && !bcc.includes(e)) bcc.push(e) }
  const r = await fetch('https://api.resend.com/emails', {
    method: 'POST', headers: { Authorization: `Bearer ${KEY}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ from: 'Union Vault <statements@unionvault.app>', to: [to], ...(bcc.length ? { bcc } : {}), reply_to: 'admin@unionvault.app', subject: mail.subject, text: mail.text, html: mail.html }),
  })
  if (!r.ok) { console.error('Resend', r.status, await r.text()); return J({ ok: false, error: 'Send failed' }, 502) }
  await svc('/rest/v1/rpc/mark_statement_emailed', { method: 'POST', body: JSON.stringify({ p_statement: id }) })
  return J({ ok: true })
})
