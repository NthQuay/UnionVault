// Builds the admin "data alert" email (subject + plain text + branded HTML).
// Pure functions, no Deno APIs, so it can be unit-tested with fake data. Every dynamic value is escaped here —
// nothing from a database row is ever placed into the HTML unescaped.

export const LOGO_URL = 'https://unionvault.app/assets/email-logo-black.png'

export interface AlertRow { id: number; kind: string; detail: Record<string, any> | null; created_at: string }
export interface AccountInfo {
  email: string | null
  signedUp: string | null
  lastSignIn: string | null
  lastDataWrite: string | null
  backups: number | null
  oldestBackup: string | null
}

const esc = (s: unknown) =>
  String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c] as string))

const TZ = 'Australia/Brisbane'
const fmtDateTime = (iso: string | null) =>
  iso ? new Date(iso).toLocaleString('en-AU', { timeZone: TZ, day: 'numeric', month: 'short', year: 'numeric', hour: 'numeric', minute: '2-digit' }) : 'unknown'
const fmtDate = (iso: string | null) =>
  iso ? new Date(iso).toLocaleDateString('en-AU', { timeZone: TZ, day: 'numeric', month: 'short', year: 'numeric' }) : 'unknown'
const num = (n: unknown) => (typeof n === 'number' ? n.toLocaleString('en-AU') : '0')
const sectionLabel = (s: unknown) => (s === 'inspo' ? 'inspiration board' : s === 'website' ? 'website' : String(s ?? 'data'))

const HEADLINES: Record<string, string> = {
  inspo_emptied: 'Inspiration board emptied',
  inspo_items_zero: 'Vision board lost all its items',
  faq_zero: 'Website FAQ lost all its questions',
  website_shrunk: 'Website data shrank to under half its size',
}

export function buildDataAlertEmail(alert: AlertRow, acct: AccountInfo, opts: { test?: boolean } = {}) {
  const d = alert.detail || {}
  const blocked = alert.kind === 'blocked_overwrite'
  const headline = blocked
    ? `Overwrite blocked: ${sectionLabel(d.section)} data`
    : HEADLINES[alert.kind] || 'Saved data dropped sharply'
  const who = acct.email || 'unknown account'
  const subject = `${opts.test ? '[TEST] ' : ''}[Union Vault] ${blocked ? 'Overwrite blocked' : 'Data alert'}: ${headline.replace(/^Overwrite blocked: /, '')} (${who})`

  const intro = blocked
    ? 'The database stopped a save that would have shrunk this account\'s data to under half its size. The earlier copy was kept, so nothing was lost.'
    : 'The daily check compared this account with its own backups from the last 30 days and found something that looks like an accidental overwrite, not a normal edit.'

  const callout = blocked
    ? `The ${sectionLabel(d.section)} data was about to drop from ${num(d.old_len)} to ${num(d.new_len)} characters. That save was refused.`
    : `${headline}.${d.best_in_30d && d.now ? ` It held ${num(d.best_in_30d.items)} vision-board items and ${num(d.best_in_30d.faq)} FAQ questions in a recent backup; now ${num(d.now.items)} and ${num(d.now.faq)}.` : ''}`

  const rows: [string, string][] = [
    ['Account', who],
    ['Signed up', fmtDate(acct.signedUp)],
    ['Last signed in', fmtDateTime(acct.lastSignIn)],
    ['Last data change', fmtDateTime(acct.lastDataWrite)],
  ]
  if (blocked) {
    rows.push(['Section', sectionLabel(d.section)], ['Size', `${num(d.old_len)} → ${num(d.new_len)} characters (save refused)`])
  } else if (d.best_in_30d && d.now) {
    rows.push(
      ['Before (best in 30 days)', `${num(d.best_in_30d.items)} vision-board items · ${num(d.best_in_30d.faq)} FAQ questions · website ${num(d.best_in_30d.web)} characters`],
      ['Now', `${num(d.now.items)} vision-board items · ${num(d.now.faq)} FAQ questions · website ${num(d.now.web)} characters`],
    )
  }
  rows.push(
    ['Backups available', acct.backups == null ? 'unknown' : `${acct.backups}${acct.oldestBackup ? ` (oldest ${fmtDate(acct.oldestBackup)})` : ''}`],
    ['Detected', `${fmtDateTime(alert.created_at)} (Queensland time)`],
  )

  const steps = blocked
    ? ['No action is needed. The saved data is intact.',
       'If the account holder reports missing items anyway, check their Backups before they change anything else.',
       'A device that keeps retrying a blocked save may be running an old cached copy of the app. Ask them to close and reopen the planner on every device.']
    : ['Don\'t change anything on the account yet.',
       'Ask the account holder to close the planner on all devices, then open Backups and restore the newest snapshot from before the data dropped. Or ask your developer to restore just the affected sections.',
       'Old cached copies of the app on a device can push empty data back, so a full close and reopen on each device is part of the fix.']

  const footer = 'Sent by the data safeguard. Contains an account email address: please don\'t forward it. The same account isn\'t re-alerted for the same problem within ' + (blocked ? 'an hour' : '7 days') + '.'

  const text = [
    opts.test ? 'THIS IS A TEST EMAIL WITH EXAMPLE DATA.\n' : '',
    headline.toUpperCase(), '', intro, '', callout, '',
    ...rows.map(([k, v]) => `${k}: ${v}`), '',
    'What to do:', ...steps.map((s, i) => `${i + 1}. ${s}`), '',
    'Nothing has been changed or restored automatically.', '', footer,
  ].join('\n')

  const tr = rows.map(([k, v]) =>
    `<tr><td style="padding:9px 12px 9px 0;border-bottom:1px solid #E8E0D0;color:#7A7168;font-size:11px;letter-spacing:.12em;text-transform:uppercase;width:34%;vertical-align:top">${esc(k)}</td>` +
    `<td style="padding:9px 0;border-bottom:1px solid #E8E0D0;font-size:14px;color:#2B2622;vertical-align:top">${k === 'Account' ? `<strong>${esc(v)}</strong>` : esc(v)}</td></tr>`).join('')
  const li = steps.map((s) => `<li style="margin:5px 0">${esc(s)}</li>`).join('')

  const html = `<!doctype html><html><head><meta charset="utf-8"><meta name="color-scheme" content="light"><meta name="supported-color-schemes" content="light"></head>
<body style="margin:0;background:#EDE8DF;padding:24px 12px;font-family:Helvetica,Arial,sans-serif;color:#2B2622">
<div style="max-width:600px;margin:0 auto;background:#ffffff;border:1px solid #E8E0D0;border-radius:14px;overflow:hidden">
 ${opts.test ? '<div style="background:#B8965A;color:#fff;text-align:center;font-size:12px;letter-spacing:.14em;padding:6px">TEST EMAIL · EXAMPLE DATA</div>' : ''}
 <div style="text-align:center;padding:26px 20px 18px;border-bottom:1px solid #E8E0D0"><img src="${LOGO_URL}" alt="Union Vault" height="74" style="height:74px;width:auto"></div>
 <div style="padding:26px 30px 6px">
  <div style="font-size:10.5px;letter-spacing:.24em;text-transform:uppercase;color:${blocked ? '#8A6A2C' : '#B3452F'};font-weight:700;margin-bottom:8px">${blocked ? 'Overwrite blocked' : 'Data alert'}</div>
  <div style="font-family:Georgia,serif;font-size:25px;line-height:1.25;margin-bottom:10px">${esc(blocked ? 'A save that would have wiped data was refused' : 'An account\'s saved data has dropped sharply')}</div>
  <p style="font-size:14.5px;line-height:1.6;margin:0 0 14px">${esc(intro)}</p>
  <div style="background:${blocked ? '#F6F1E4' : '#FBEFEA'};border-left:3px solid ${blocked ? '#B8965A' : '#B3452F'};border-radius:8px;padding:12px 14px;margin:6px 0 18px;font-size:14px;line-height:1.55"><strong>${esc(headline)}.</strong> ${esc(callout.replace(headline + '.', '').trim())}</div>
  <table role="presentation" style="width:100%;border-collapse:collapse;margin:4px 0 20px">${tr}</table>
  <div style="background:#F8F5EF;border-radius:10px;padding:14px 16px;margin:0 0 18px;font-size:13.5px;line-height:1.55"><strong>What to do</strong><ol style="padding-left:18px;margin:8px 0 0">${li}</ol></div>
  <p style="font-size:13px;color:#7A7168;margin:0 0 20px">Nothing has been changed or restored automatically.</p>
 </div>
 <div style="padding:16px 30px 22px;border-top:1px solid #E8E0D0;font-size:11.5px;color:#7A7168;line-height:1.6">${esc(footer)}</div>
</div></body></html>`

  return { subject, text, html }
}
