// Emails the portal admin when the data safeguard raises an alert (a wipe detected by the daily check, or an
// overwrite blocked by the planner_data_shrink_guard trigger). Called by a database trigger (pg_net) with only
// the alert id; everything else is read from data_health_alerts, so the request carries no trust. Each alert is
// claimed once (emailed_at) so retries or replays cannot re-send. The recipient is fixed; it is never taken
// from the request. Account details (email, sign-up, last sign-in) are looked up ONLY for the flagged account.
import { serve } from 'https://deno.land/std@0.168.0/http/server.ts'
import { buildDataAlertEmail } from '../_shared/data-alert-email.ts'

const ADMIN_EMAIL = 'admin@unionvault.app'
const ok = () => new Response(JSON.stringify({ ok: true }), { headers: { 'Content-Type': 'application/json' } })

serve(async (req) => {
  const SB_URL = Deno.env.get('SUPABASE_URL') ?? ''
  const KEY = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? ''
  const RESEND = Deno.env.get('RESEND_API_KEY') ?? ''
  let id = 0
  try { id = Number((await req.json())?.id) } catch { /* ignore */ }
  if (!Number.isInteger(id) || id <= 0 || !KEY || !RESEND) return ok()

  const h = { apikey: KEY, Authorization: `Bearer ${KEY}`, 'Content-Type': 'application/json' }

  // claim: only the first caller gets the row back
  const c = await fetch(`${SB_URL}/rest/v1/data_health_alerts?id=eq.${id}&emailed_at=is.null`, {
    method: 'PATCH', headers: { ...h, Prefer: 'return=representation' }, body: JSON.stringify({ emailed_at: new Date().toISOString() }),
  })
  const rows = c.ok ? await c.json() : []
  const alert = rows?.[0]
  if (!alert) return ok()

  const release = () => fetch(`${SB_URL}/rest/v1/data_health_alerts?id=eq.${id}`, { method: 'PATCH', headers: h, body: JSON.stringify({ emailed_at: null }) })

  try {
    const test = alert.detail?.test === true
    let acct = { email: null as string | null, signedUp: null as string | null, lastSignIn: null as string | null, lastDataWrite: null as string | null, backups: null as number | null, oldestBackup: null as string | null }

    if (test) {
      // Example data only: a test alert never looks up any real account.
      acct = { email: 'jane@example.com', signedUp: '2026-11-08T00:00:00Z', lastSignIn: '2026-11-29T01:06:00Z', lastDataWrite: '2026-11-29T03:06:00Z', backups: 72, oldestBackup: '2026-11-03T00:00:00Z' }
    } else {
      const uid = String(alert.user_id)
      const u = await fetch(`${SB_URL}/auth/v1/admin/users/${encodeURIComponent(uid)}`, { headers: h })
      if (u.ok) {
        const user = await u.json()
        acct.email = user?.email ?? null
        acct.signedUp = user?.created_at ?? null
        acct.lastSignIn = user?.last_sign_in_at ?? null
      }
      const w = await fetch(`${SB_URL}/rest/v1/planner_data?user_id=eq.${encodeURIComponent(uid)}&select=updated_at&order=updated_at.desc&limit=1`, { headers: h })
      if (w.ok) acct.lastDataWrite = (await w.json())?.[0]?.updated_at ?? null
      const b = await fetch(`${SB_URL}/rest/v1/planner_backups?user_id=eq.${encodeURIComponent(uid)}&select=created_at&order=created_at.asc&limit=1`, { headers: { ...h, Prefer: 'count=exact' } })
      if (b.ok) {
        acct.oldestBackup = (await b.json())?.[0]?.created_at ?? null
        const range = b.headers.get('content-range') ?? ''
        const n = Number(range.split('/')[1])
        acct.backups = Number.isFinite(n) ? n : null
      }
    }

    const { subject, text, html } = buildDataAlertEmail(
      { id: alert.id, kind: alert.kind, detail: alert.detail, created_at: alert.created_at }, acct, { test })

    const r = await fetch('https://api.resend.com/emails', {
      method: 'POST', headers: { Authorization: `Bearer ${RESEND}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ from: 'Union Vault Alerts <alerts@unionvault.app>', to: [ADMIN_EMAIL], subject, text, html }),
    })
    if (!r.ok) {
      console.error('data alert email failed', r.status, await r.text())
      await release()   // so a later retry can send
    }
  } catch (e) {
    console.error('data alert notify error', e)
    await release()
  }
  return ok()
})
