// The statement email, built server-side from escaped plain text (never raw HTML from anywhere else).
export type Stmt = {
  partner_name: string; kind: 'quarter' | 'final'; period_start: string; period_end: string
  referral_cents: number; booking_cents: number; adjustment_cents: number; net_cents: number
  payer: 'uv' | 'sc' | 'none'; due_date: string | null
  invoice_no?: string | null; invoice_cents?: number | null
  uv_details?: { account_name: string; bsb: string; account_number: string; payid?: string | null } | null
}
export const payRef = (s: Stmt) => s.kind === 'final' ? `SCxUV-FINAL-${String(s.period_end).slice(0, 4)}` : `SCxUV-Q${Math.floor((Number(String(s.period_start).slice(5, 7)) - 1) / 3) + 1}-${String(s.period_start).slice(0, 4)}`
const esc = (s: string) => String(s ?? '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;')
export const money = (c: number) => (c < 0 ? '-' : '') + '$' + (Math.abs(c) / 100).toLocaleString('en-AU', { minimumFractionDigits: 2, maximumFractionDigits: 2 })
const day = (d: string) => new Date(String(d).slice(0, 10) + 'T00:00:00').toLocaleDateString('en-AU', { day: 'numeric', month: 'long', year: 'numeric' })
export const label = (s: Stmt) => s.kind === 'final'
  ? `Final statement to ${day(s.period_end)}`
  : `Statement for ${new Date(s.period_start.slice(0, 10) + 'T00:00:00').toLocaleDateString('en-AU', { month: 'short', year: 'numeric' })} to ${new Date(s.period_end.slice(0, 10) + 'T00:00:00').toLocaleDateString('en-AU', { month: 'short', year: 'numeric' })}`

export function statementEmail(s: Stmt) {
  const net = Math.abs(s.net_cents)
  const outcome = s.payer === 'uv' ? `Union Vault owes you ${money(net)}. Union Vault will pay it by bank transfer within 14 days of the later of the date of this statement and the day it receives your invoice for the Referral Commission, and will record the payment, with the bank receipt, in the Vendor Portal.`
    : s.payer === 'sc' ? `You owe Union Vault ${money(net)}. Please pay it by bank transfer by ${day(s.due_date!)}, then open the statement in the Vendor Portal and record the payment date and reference and upload the bank receipt.`
    : `Nothing is payable for this period.`
  const d = s.payer === 'sc' ? s.uv_details : null
  const payTo = d ? `Pay to: ${d.account_name} · BSB ${d.bsb} · Account ${d.account_number}${d.payid ? ' · PayID ' + d.payid : ''} · Reference ${payRef(s)}` : ''
  const rows: [string, string][] = [
    ['Referral Commission (Union Vault owes you)', money(s.referral_cents)],
    ['Booking Commission (you owe Union Vault)', '-' + money(s.booking_cents).replace('-', '')],
  ]
  if (s.adjustment_cents !== 0) rows.push(['Adjustment: bookings cancelled after an earlier statement', money(-s.adjustment_cents)])
  rows.push(['Net', (s.net_cents > 0 ? '' : s.net_cents < 0 ? '-' : '') + money(net).replace('-', '')])
  const inv = s.invoice_no && s.invoice_cents ? `Invoice ${s.invoice_no} from Union Vault for the ${money(s.invoice_cents)} Booking Commission is in the Vendor Portal under Statements (no GST: Union Vault is not registered for GST). It is settled by the offset above.` : ''
  const sendInv = s.payer === 'uv' && s.referral_cents > 0 ? `Please send your invoice for the ${money(s.referral_cents)} Referral Commission within 14 days of this statement: upload it on the statement in the Vendor Portal, or email it to Union Vault (a tax invoice if you are registered for GST). The Referral Commission is GST-inclusive: Union Vault pays that amount and does not add GST. Union Vault does not need to pay until it has your invoice, and will remind you if it has not arrived after 14 days.` : ''
  const subject = `${label(s)}: ${s.payer === 'none' ? 'nothing payable' : s.payer === 'uv' ? `Union Vault pays ${money(net)}` : `${money(net)} payable to Union Vault`}`
  const text = [
    `Hi ${s.partner_name},`, ``, `${label(s)} (all amounts in Australian dollars)`, ``,
    ...rows.map(([a, b]) => `${a}: ${b}`), ``, outcome, ...(payTo ? [``, payTo] : []), ...(inv ? [``, inv] : []), ...(sendInv ? [``, sendInv] : []), ``,
    `The full statement, with every line, is in the Vendor Portal under Statements: https://vendors.unionvault.app`, ``,
    `If anything looks wrong, reply to this email before paying.`, ``, `Union Vault`,
  ].join('\n')
  const html = `<div style="font-family:Arial,sans-serif;max-width:560px;margin:0 auto;padding:24px;color:#2a2620">
    <img src="https://unionvault.app/assets/email-logo-black.png" alt="Union Vault" width="255" style="display:block;width:255px;max-width:50%;height:auto;margin:0 auto 18px">
    <h2 style="font-family:Georgia,serif;font-weight:normal">${esc(label(s))}</h2>
    <p>Hi ${esc(s.partner_name)},</p>
    <table style="border-collapse:collapse;width:100%;font-size:14px">${rows.map(([a, b], i) => `<tr><td style="padding:8px 0;border-bottom:1px solid #e6dfd2${i === rows.length - 1 ? ';font-weight:bold' : ''}">${esc(a)}</td><td style="padding:8px 0;border-bottom:1px solid #e6dfd2;text-align:right${i === rows.length - 1 ? ';font-weight:bold' : ''}">${esc(b)}</td></tr>`).join('')}</table>
    <p style="font-size:16px;margin-top:16px"><b>${esc(outcome)}</b></p>
    ${payTo ? `<p style="background:#f3efe8;border-radius:8px;padding:10px 12px;font-size:14px">${esc(payTo)}</p>` : ''}${inv ? `<p style="font-size:14px">${esc(inv)}</p>` : ''}${sendInv ? `<p style="font-size:14px">${esc(sendInv)}</p>` : ''}<p style="font-size:13px;color:#6f675a">All amounts are in Australian dollars.</p>
    <p><a href="https://vendors.unionvault.app" style="display:inline-block;background:#b49a6e;color:#fff;text-decoration:none;padding:10px 18px;border-radius:8px">Open the statement</a></p>
    <p style="font-size:13px;color:#6f675a">If anything looks wrong, reply to this email before paying.</p></div>`
  return { subject, text, html }
}
