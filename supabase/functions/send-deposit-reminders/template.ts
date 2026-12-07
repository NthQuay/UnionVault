// The deposit reminder email, built server-side from escaped plain text (never raw HTML from anywhere else).
export type Due = { first_names: string | null; service: string; vendor_fee_cents: number; deposit_due_date: string }

const esc = (s: string) => String(s ?? '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;')
const SERVICES: Record<string, string> = { celebrancy_package: 'Celebrancy package', standalone_mc: 'Stand-alone MC' }
const money = (c: number) => '$' + (c / 100).toLocaleString('en-AU', { minimumFractionDigits: 2, maximumFractionDigits: 2 })
const day = (d: string) => new Date(String(d).slice(0, 10) + 'T00:00:00').toLocaleDateString('en-AU', { day: 'numeric', month: 'long', year: 'numeric' })
const who = (r: Due) => r.first_names || 'A couple with no names entered'

export function depositReminder(partnerName: string, rows: Due[], quarterEnd = false) {
  const n = rows.length
  const subject = (quarterEnd ? 'A new Quarter has started: ' : '') + (n === 1 ? `Deposit to confirm: ${who(rows[0])}` : `${n} deposits to confirm`)
  const lines = rows.map(r => `${who(r)}: ${SERVICES[r.service] || r.service}, Booking Fee ${money(r.vendor_fee_cents)} ex GST, deposit due ${day(r.deposit_due_date)}`)
  const text = [
    `Hi ${partnerName},`, ``,
    n === 1 ? `The due date has passed for a deposit you reported in the Union Vault Vendor Portal, and it isn't marked as paid yet:` : `${n} deposits you reported in the Union Vault Vendor Portal have passed their due date and aren't marked as paid yet:`, ``,
    ...lines.map(l => `- ${l}`), ``,
    `Once a couple has paid, open the Click List, open the couple and tap "Deposit paid", then enter the date it was paid. The Booking Commission counts in the Quarter in which you confirm the deposit here.`,
    `If a booking has been cancelled, choose "Booking cancelled" under Edit.`,
    ...(quarterEnd ? [`A Quarter has just ended. A deposit counts in the Quarter in which you confirm it, so confirming it now counts in this Quarter. Nothing is late or penalised.`] : []), ``,
    `Open the Vendor Portal: https://vendors.unionvault.app`, ``, `Union Vault`,
  ].join('\n')
  const html = `<div style="font-family:Arial,sans-serif;max-width:560px;margin:0 auto;padding:24px;color:#2a2620">
    <img src="https://unionvault.app/assets/email-logo-black.png" alt="Union Vault" height="28" style="margin-bottom:18px">
    <h2 style="font-family:Georgia,serif;font-weight:normal">${n === 1 ? '1 deposit to confirm' : n + ' deposits to confirm'}</h2>
    <p>Hi ${esc(partnerName)},</p>
    <p>${n === 1 ? 'The due date has passed for a deposit you reported in the Vendor Portal, and it isn\'t marked as paid yet:' : n + ' deposits you reported in the Vendor Portal have passed their due date and aren\'t marked as paid yet:'}</p>
    <table style="border-collapse:collapse;width:100%;font-size:14px">${rows.map(r => `<tr><td style="padding:8px 0;border-bottom:1px solid #e6dfd2"><b>${esc(who(r))}</b><br><span style="color:#6f675a">${esc(SERVICES[r.service] || r.service)} · Booking Fee ${esc(money(r.vendor_fee_cents))} ex GST · due ${esc(day(r.deposit_due_date))}</span></td></tr>`).join('')}</table>
    <p>Once a couple has paid, open the Click List, open the couple and tap <b>Deposit paid</b>, then enter the date it was paid. The Booking Commission counts in the Quarter in which you confirm the deposit here.</p>
    <p>If a booking has been cancelled, choose <b>Booking cancelled</b> under Edit.</p>
    ${quarterEnd ? '<p>A Quarter has just ended. A deposit counts in the Quarter in which you confirm it, so confirming it now counts in this Quarter. Nothing is late or penalised.</p>' : ''}
    <p><a href="https://vendors.unionvault.app" style="display:inline-block;background:#b49a6e;color:#fff;text-decoration:none;padding:10px 18px;border-radius:8px">Open the Click List</a></p></div>`
  return { subject, text, html }
}

export type InvDue = { period_start: string; period_end: string; kind: string; referral_cents: number; portal_ended?: boolean }
export function invoiceReminder(partnerName: string, rows: InvDue[]) {
  const n = rows.length
  const how = rows.some(r => r.portal_ended) ? 'Please reply to this email with your invoice attached.' : 'Please upload your invoice on the statement in the Vendor Portal (or email it to Union Vault).'
  const subject = n === 1 ? 'Your Referral Commission invoice is due' : `${n} Referral Commission invoices are due`
  const lines = rows.map(r => `${day(r.period_start)} to ${day(r.period_end)}: Referral Commission ${money(r.referral_cents)}`)
  const text = [
    `Hi ${partnerName},`, ``,
    `Your statement was issued more than 14 days ago and Union Vault has not yet received your invoice for the Referral Commission${n === 1 ? '' : 's'}:`, ``,
    ...lines.map(l => `- ${l}`), ``,
    `${how} Union Vault does not need to pay until it has your invoice; once it has arrived, payment is due within 14 days.`, ``,
    `Open the Vendor Portal: https://vendors.unionvault.app`, ``, `Union Vault`,
  ].join('\n')
  const html = `<div style="font-family:Arial,sans-serif;max-width:560px;margin:0 auto;padding:24px;color:#2a2620">
    <img src="https://unionvault.app/assets/email-logo-black.png" alt="Union Vault" height="28" style="margin-bottom:18px">
    <h2 style="font-family:Georgia,serif;font-weight:normal">${esc(subject)}</h2>
    <p>Hi ${esc(partnerName)},</p>
    <p>Your statement was issued more than 14 days ago and Union Vault has not yet received your invoice for the Referral Commission:</p>
    <table style="border-collapse:collapse;width:100%;font-size:14px">${rows.map(r => `<tr><td style="padding:8px 0;border-bottom:1px solid #e6dfd2">${esc(day(r.period_start))} to ${esc(day(r.period_end))} · Referral Commission <b>${esc(money(r.referral_cents))}</b></td></tr>`).join('')}</table>
    <p>${how} Union Vault does not need to pay until it has your invoice; once it has arrived, payment is due within 14 days.</p>
    <p><a href="https://vendors.unionvault.app" style="display:inline-block;background:#b49a6e;color:#fff;text-decoration:none;padding:10px 18px;border-radius:8px">Open the Vendor Portal</a></p></div>`
  return { subject, text, html }
}
