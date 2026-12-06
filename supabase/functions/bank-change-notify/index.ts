// Emails the other party that bank details were changed. Never includes the details themselves.
// The caller's own JWT decides who they are and who is told (public.bank_change_notice), and a change is announced only once.
import { serve } from 'https://deno.land/std@0.168.0/http/server.ts'

const CORS = { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type' }
const J = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { ...CORS, 'Content-Type': 'application/json' } })
const esc = (s: string) => String(s ?? '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;')

serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response(null, { headers: CORS })
  const KEY = Deno.env.get('RESEND_API_KEY') ?? '', SB = Deno.env.get('SUPABASE_URL') ?? '', ANON = Deno.env.get('SUPABASE_ANON_KEY') ?? ''
  if (!KEY) return J({ ok: false, error: 'Email service not configured' }, 503)
  const auth = req.headers.get('Authorization') ?? ''
  const n = await (await fetch(`${SB}/rest/v1/rpc/bank_change_notice`, { method: 'POST', headers: { Authorization: auth, apikey: req.headers.get('apikey') || ANON, 'Content-Type': 'application/json' }, body: '{}' })).json().catch(() => null)
  const to: string[] = Array.isArray(n?.to) ? [...new Set<string>(n.to.filter((e: unknown) => typeof e === 'string' && e.includes('@')))] : []
  if (!n || !to.length) return J({ ok: true, sent: 0 })
  const who = n.by === 'uv' ? 'Union Vault' : String(n.partner_name || 'A partner')
  const when = new Date(n.changed_at).toLocaleDateString('en-AU', { day: 'numeric', month: 'long', year: 'numeric', timeZone: 'Australia/Brisbane' })
  const subject = `${who} changed its bank details`
  const line = `${who} changed the bank details it uses for statement payments on ${when}. For your protection the new details are not in this email. Before you pay anything to the changed account, please confirm the details by phone with ${n.by === 'uv' ? 'Union Vault' : who}. If you did not expect this change, reply to this email straight away.`
  const text = `Hi,\n\n${line}\n\nYou can see the details in the Vendor Portal under Statements: https://vendors.unionvault.app\n\nUnion Vault`
  const html = `<div style="font-family:Arial,sans-serif;max-width:560px;margin:0 auto;padding:24px;color:#2a2620"><img src="https://unionvault.app/assets/email-logo-black.png" alt="Union Vault" width="255" style="display:block;width:255px;max-width:50%;height:auto;margin:0 auto 18px"><h2 style="font-family:Georgia,serif;font-weight:normal">${esc(subject)}</h2><p>Hi,</p><p>${esc(line)}</p><p><a href="https://vendors.unionvault.app" style="display:inline-block;background:#b49a6e;color:#fff;text-decoration:none;padding:10px 18px;border-radius:8px">Open the Vendor Portal</a></p></div>`
  const r = await fetch('https://api.resend.com/emails', { method: 'POST', headers: { Authorization: `Bearer ${KEY}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ from: 'Union Vault <statements@unionvault.app>', to: [to[0]], bcc: [...to.slice(1), ...(n.by === 'partner' ? [] : ['admin@unionvault.app'])], reply_to: 'admin@unionvault.app', subject, text, html }) })
  if (!r.ok) { console.error('Resend', r.status, await r.text()); return J({ ok: false, error: 'Send failed' }, 502) }
  return J({ ok: true, sent: to.length })
})
