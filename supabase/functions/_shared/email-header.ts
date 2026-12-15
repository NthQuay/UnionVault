// Standard header for every Union Vault vendor/affiliate/admin email: the logo (76px high, centred)
// with the audience label ("Vendors" or "Admin") on a soft tinted tag tight underneath.
// Inline styles only (email clients), black logo (these emails are light-only).
export function uvHeader(role: 'Vendors' | 'Admin', opts: { bottom?: number } = {}): string {
  const tag = role === 'Admin'
    ? 'background:#2a2620;color:#ffffff'
    : 'background:#F1EADD;color:#8a6a2c'
  return `<div style="text-align:center;margin:0 0 ${opts.bottom ?? 18}px"><img src="https://unionvault.app/assets/email-logo-black.png" alt="Union Vault" height="76" style="height:76px;width:auto;display:block;margin:0 auto;border:0"><span style="display:inline-block;margin-top:0;${tag};border-radius:6px;padding:4px 11px;font:700 10px Helvetica,Arial,sans-serif;letter-spacing:.2em;text-transform:uppercase">${role}</span></div>`
}
