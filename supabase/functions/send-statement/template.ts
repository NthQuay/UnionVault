// The statement email, built server-side from escaped plain text (never raw HTML from anywhere else).
export type Stmt = {
  partner_name: string; kind: 'quarter' | 'final'; period_start: string; period_end: string
  referral_cents: number; booking_cents: number; adjustment_cents: number; net_cents: number
  payer: 'uv' | 'sc' | 'none'; due_date: string | null
  invoice_no?: string | null; invoice_cents?: number | null
  issued_at?: string | null; portal_ended?: boolean
  invoice_from?: { legal_name?: string; abn?: string; address?: string; email?: string } | null
  invoice_to?: { legal_name?: string; abn?: string; address?: string } | null
  lines?: Record<string, any>[] | null
  uv_details?: { account_name: string; bsb: string; account_number: string; payid?: string | null } | null
}
export const payRef = (s: Stmt) => s.kind === 'final' ? `SCxUV-FINAL-${String(s.period_end).slice(0, 4)}` : `SCxUV-Q${Math.floor((Number(String(s.period_start).slice(5, 7)) - 1) / 3) + 1}-${String(s.period_start).slice(0, 4)}`
const esc = (s: string) => String(s ?? '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;')
export const money = (c: number) => (c < 0 ? '-' : '') + '$' + (Math.abs(c) / 100).toLocaleString('en-AU', { minimumFractionDigits: 2, maximumFractionDigits: 2 })
const day = (d: string) => new Date(String(d).slice(0, 10) + 'T00:00:00').toLocaleDateString('en-AU', { day: 'numeric', month: 'long', year: 'numeric' })
export const label = (s: Stmt) => s.kind === 'final'
  ? `Final statement to ${day(s.period_end)}`
  : `Statement for ${new Date(s.period_start.slice(0, 10) + 'T00:00:00').toLocaleDateString('en-AU', { month: 'short', year: 'numeric' })} to ${new Date(s.period_end.slice(0, 10) + 'T00:00:00').toLocaleDateString('en-AU', { month: 'short', year: 'numeric' })}`

const SERVICES: Record<string, string> = { celebrancy_package: 'Celebrancy package', standalone_mc: 'Stand-alone MC' }
const planName = (m: number | null | undefined) => !m ? '' : m === 1 ? 'monthly plan' : m === 12 ? 'yearly plan' : `${m}-month plan`
// one plain line per statement line (no couple details beyond the reference SC already has on its Click List)
export function lineText(l: Record<string, any>): [string, string] {
  if (l.type === 'referral') return [`Referral Commission: ${l.kind === 'reversal' ? 'refund or reversal' : 'subscription'}, ${day(l.at)}${l.plan_months ? ', ' + planName(l.plan_months) : ''}${l.paid_cents != null ? ', ' + money(l.paid_cents) + ' ex GST' + (l.kind === 'reversal' ? ' refunded' : ' paid') : ''}`, money(l.commission_cents)]
  if (l.type === 'booking') return [`Booking Commission: ${SERVICES[l.service] || l.service}, couple ref ${l.couple_ref}, Booking Fee ${money(l.vendor_fee_cents)} ex GST, deposit paid ${l.deposit_paid_date ? day(l.deposit_paid_date) : ''}`, '-' + money(l.commission_cents).replace('-', '')]
  return [`Adjustment: ${SERVICES[l.service] || l.service || ''} ${l.reason || ''}`.trim(), money(-Number(l.commission_cents))]
}
// the invoice from UV, in full, for an SC that can no longer open the Vendor Portal
export function invoiceLines(s: Stmt): [string, string][] {
  if (!s.invoice_no || !s.invoice_cents) return []
  const f = s.invoice_from || {}, to = s.invoice_to || {}
  const out: [string, string][] = [
    [`Invoice ${s.invoice_no}${s.issued_at ? ', issued ' + day(s.issued_at) : ''}`, ''],
    [`From: ${f.legal_name || 'NthQuay Pty Ltd'}${f.abn ? ', ABN ' + f.abn : ''}${f.address ? ', ' + f.address : ''} (trading as Union Vault)`, ''],
    [`To: ${to.legal_name || s.partner_name}${to.abn ? ', ABN ' + to.abn : ''}${to.address ? ', ' + to.address : ''}`, ''],
  ]
  for (const l of s.lines || []) if (l.type === 'booking' || l.type === 'adjustment') { const [d, a] = lineText(l); out.push([d, a.replace(/^-/, '')]) }
  out.push(['Subtotal (no GST: Union Vault is not registered for GST)', money(s.invoice_cents)])
  out.push(['Less: Referral Commission owed to you, set off under clause 8.1', '-' + money(s.referral_cents).replace('-', '')])
  out.push(['Balance payable by you', money(Math.max(0, s.invoice_cents - s.referral_cents))])
  return out
}

export function statementEmail(s: Stmt) {
  const net = Math.abs(s.net_cents)
  const closed = !!s.portal_ended || s.kind === 'final'   // SC can no longer log in: everything is in the email
  const outcome = s.payer === 'uv' ? `Union Vault owes you ${money(net)}. Union Vault will pay it by bank transfer within 14 days of the later of the date of this statement and the day it receives your invoice for the Referral Commission, and will ${closed ? 'email you the payment details and bank receipt' : 'record the payment, with the bank receipt, in the Vendor Portal'}.`
    : s.payer === 'sc' ? `You owe Union Vault ${money(net)}. Please pay it by bank transfer by ${day(s.due_date!)}, ${closed ? 'then reply to this email with the payment date, the bank reference and the bank receipt.' : 'then open the statement in the Vendor Portal and record the payment date and reference and upload the bank receipt.'}`
    : `Nothing is payable for this period.`
  const d = s.payer === 'sc' ? s.uv_details : null
  const payTo = d ? `Pay to: ${d.account_name} · BSB ${d.bsb} · Account ${d.account_number}${d.payid ? ' · PayID ' + d.payid : ''} · Reference ${payRef(s)}` : ''
  const rows: [string, string][] = [
    ['Referral Commission (Union Vault owes you)', money(s.referral_cents)],
    ['Booking Commission (you owe Union Vault)', '-' + money(s.booking_cents).replace('-', '')],
  ]
  if (s.adjustment_cents !== 0) rows.push(['Adjustment: bookings cancelled after an earlier statement', money(-s.adjustment_cents)])
  rows.push(['Net', (s.net_cents > 0 ? '' : s.net_cents < 0 ? '-' : '') + money(net).replace('-', '')])
  const inv = s.invoice_no && s.invoice_cents ? `Invoice ${s.invoice_no} from Union Vault for the ${money(s.invoice_cents)} Booking Commission is ${closed ? 'set out below' : 'in the Vendor Portal under Statements'} (no GST: Union Vault is not registered for GST). It is settled by the offset above.` : ''
  const sendInv = s.payer === 'uv' && s.referral_cents > 0 ? `Please send your invoice for the ${money(s.referral_cents)} Referral Commission within 14 days of this statement: ${closed ? 'reply to this email with it attached' : 'upload it on the statement in the Vendor Portal, or email it to Union Vault'} (a tax invoice if you are registered for GST). The Referral Commission is GST-inclusive: Union Vault pays that amount and does not add GST. Union Vault does not need to pay until it has your invoice, and will remind you if it has not arrived after 14 days.` : ''
  const lt = (s.lines || []).map(lineText), il = closed ? invoiceLines(s) : []
  const tail = closed ? `Your access to the Vendor Portal ended on the end date of the agreement, so this email sets out the full statement and the invoice. Please keep it for your records.` : `The full statement, with every line, is in the Vendor Portal under Statements: https://vendors.unionvault.app`
  const subject = `${label(s)}: ${s.payer === 'none' ? 'nothing payable' : s.payer === 'uv' ? `Union Vault pays ${money(net)}` : `${money(net)} payable to Union Vault`}`
  const text = [
    `Hi ${s.partner_name},`, ``, `${label(s)} (all amounts in Australian dollars)`, ``,
    ...rows.map(([a, b]) => `${a}: ${b}`), ``, outcome, ...(payTo ? [``, payTo] : []), ...(inv ? [``, inv] : []), ...(sendInv ? [``, sendInv] : []), ``,
    ...(closed && lt.length ? [`Every line in this statement:`, ...lt.map(([a, b]) => `- ${a}: ${b}`), ``] : []),
    ...(il.length ? [`Invoice:`, ...il.map(([a, b]) => b ? `- ${a}: ${b}` : `- ${a}`), ``] : []),
    tail, ``,
    `If anything looks wrong, reply to this email before paying.`, ``, `Union Vault`,
  ].join('\n')
  const html = `<div style="font-family:Arial,sans-serif;max-width:560px;margin:0 auto;padding:24px;color:#2a2620">
    <img src="https://unionvault.app/assets/email-logo-black.png" alt="Union Vault" width="255" style="display:block;width:255px;max-width:50%;height:auto;margin:0 auto 18px">
    <h2 style="font-family:Georgia,serif;font-weight:normal">${esc(label(s))}</h2>
    <p>Hi ${esc(s.partner_name)},</p>
    <table style="border-collapse:collapse;width:100%;font-size:14px">${rows.map(([a, b], i) => `<tr><td style="padding:8px 0;border-bottom:1px solid #e6dfd2${i === rows.length - 1 ? ';font-weight:bold' : ''}">${esc(a)}</td><td style="padding:8px 0;border-bottom:1px solid #e6dfd2;text-align:right${i === rows.length - 1 ? ';font-weight:bold' : ''}">${esc(b)}</td></tr>`).join('')}</table>
    <p style="font-size:16px;margin-top:16px"><b>${esc(outcome)}</b></p>
    ${payTo ? `<p style="background:#f3efe8;border-radius:8px;padding:10px 12px;font-size:14px">${esc(payTo)}</p>` : ''}${inv ? `<p style="font-size:14px">${esc(inv)}</p>` : ''}${sendInv ? `<p style="font-size:14px">${esc(sendInv)}</p>` : ''}<p style="font-size:13px;color:#6f675a">All amounts are in Australian dollars.</p>
    ${closed && lt.length ? `<h3 style="font-family:Georgia,serif;font-weight:normal">Every line in this statement</h3><table style="border-collapse:collapse;width:100%;font-size:13px">${lt.map(([a, b]) => `<tr><td style="padding:6px 0;border-bottom:1px solid #e6dfd2">${esc(a)}</td><td style="padding:6px 0;border-bottom:1px solid #e6dfd2;text-align:right;white-space:nowrap">${esc(b)}</td></tr>`).join('')}</table>` : ''}
    ${il.length ? `<h3 style="font-family:Georgia,serif;font-weight:normal">Invoice ${esc(s.invoice_no || '')}</h3><table style="border-collapse:collapse;width:100%;font-size:13px">${il.map(([a, b]) => `<tr><td style="padding:6px 0;border-bottom:1px solid #e6dfd2">${esc(a)}</td><td style="padding:6px 0;border-bottom:1px solid #e6dfd2;text-align:right;white-space:nowrap">${esc(b)}</td></tr>`).join('')}</table>` : ''}
    ${closed ? `<p style="font-size:13px;color:#6f675a">${esc(tail)}</p>` : `<p><a href="https://vendors.unionvault.app" style="display:inline-block;background:#b49a6e;color:#fff;text-decoration:none;padding:10px 18px;border-radius:8px">Open the statement</a></p>`}
    <p style="font-size:13px;color:#6f675a">If anything looks wrong, reply to this email before paying.</p></div>`
  return { subject, text, html }
}
