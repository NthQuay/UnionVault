# UnionVault — standing facts for every Claude Code session

Read the latest `docs/sessions/HANDOFF_SESSION*.md` and `docs/CLAUDE_CODE_CONTEXT.md` for full context. The facts below are settled — do not ask the user about them again.

## Supabase (project `hzafdlfprtzfxtyaebmc`, ap-southeast-2)

- **`RESEND_API_KEY` edge function secret is SET** (since 24 Oct 2026, SHA256 digest starts `45658b6c3e93…`). Never ask the user for the Resend key. Never write its value into this repo — the repo is public.
- **`unionvault.app` is verified in Resend** (DNS done). Edge functions (source in `supabase/functions/`, all deployed):
  - `send-appointment-email` — from `<couple names> <appointments@unionvault.app>`, reply-to the couple, signed-in users only.
  - `send-guest-email` — save-the-dates/invites from `<couple names> <invites@unionvault.app>`, optional invitation attachment (own `photos` folder only), signed-in users only.
  - `rsvp-notify` — RSVP alerts to the couple (service role; called by public RSVP form, no sign-in).
  - All three send a branded HTML version (logo header, `assets/email-logo-black.png` / `-white.png`) built server-side from escaped plain text — never accept raw HTML from the client.
- **Public pages read via RPCs**: `public_wedding_extras(uid)` (guest names/groupings, meal settings, wishing well minus contributions) and `vendor_brief(token)`. Raw `guests`/`settings`/`families`/`wishingwell` rows must never be readable by `anon`.
- **Storage `photos` SELECT RLS policy EXISTS** ("Users can read own photos", plus "Users manage own photos …" SELECT/INSERT/UPDATE/DELETE). Parked item P2 is done.

## Conventions (short form)

- **Never touch any user account's data without the user's explicit permission first — not for reads, tests, simulations, restores or fixes.** This includes beta testers' and "test" accounts (an account that looks empty may be a real person's). Ask first, say which account and what you will do. Tests that need data use fake rows or a local mock, never a real account, even inside a rolled-back transaction. (The automatic daily `data_health_check()` job only reads sizes/counts and was approved; anything beyond that needs a fresh OK.)

- **GitHub repo is `NthQuay/UnionVault`** (the old `mandyjane/UnionVault` name only redirects). Start sessions with NthQuay/UnionVault as the source.
- No build step, no bundler. `index.html` is the app shell; CSS in `css/`, JS in `js/`, loaded via `<script>` tags. Branch `main` only; `git push -u origin main`.
- Bump `APP_BUILD` in `js/autocomplete.js` and `CACHE` in `sw.js` together on every app deploy (and `APP_BUILD_DATE`). Add new JS/CSS files to the `SHELL` array in `sw.js`.
- **Bump the build number right before merging into `main`, not while the branch is in progress.** Two feature branches that each bump it mid-development are a guaranteed merge conflict on those two lines (it has happened repeatedly with parallel sessions). Base the bump on whatever `main`'s build number actually is at merge time, as the last change before merging.
- **Build numbers: next deploy is `v616.01`, never more than 2 decimal places** (user's rule, from v515.114). Format `vNNN.NN`: `v616.01` → `v616.02` … `v616.99` → `v617.00` → `v617.01`. Same string in both places, e.g. `APP_BUILD='v616.01'`, `CACHE = 'union-vault-v616.01'`. (Older builds went to three decimals, e.g. v515.114; that is over.)
- Visual changes: light + dark preview first, wait for Accept / Reject / Adjust.
- **Colour pickers: never the native one.** The user hates the Android native colour dialog. `js/colorpicker.js` intercepts every `<input type="color">` and opens the app's own picker — keep it that way; don't add pickers that bypass it.

## Repo layout

- Root: only what the live site / Supabase needs (`index.html`, `features/`, `pricing/`, `contact/` (generated, see below), `app.html`, `maintenance.html`, `sw.js`, `robots.txt`, `sitemap.xml`, `manifest.webmanifest`, `CNAME`, `.nojekyll`, `og-image.png`, `assets/`, `css/`, `js/`, `icons/`, `logos/`, `supabase/`). Keep it that way.
- `uses/` — SEO landing pages (one per feature keyword, e.g. `uses/wedding-wishing-well-tracker/index.html`). Hub at `uses/index.html`. Pure HTML + CSS, no JS, not in sw.js SHELL cache.
- `.claude/skills/` — third-party agent skills added at the owner's request (web-design-guidelines, playwright-cli, image-to-code). See its README. Never put large assets in here: the site is published straight from the repo root.
- `docs/` — reference docs (`CLAUDE_CODE_CONTEXT.md`, changelog, decisions).
- `docs/sessions/` — per-session handoffs and new-session prompts. New handoffs go here, not at the root.
- `scripts/` — helper scripts.
- `scripts/landing-pages/` + `scripts/build-landing-pages.py` — the landing site has four URLs: `/` (Home, lives in `index.html`), `/features/`, `/pricing/`, `/contact/`. The last three are **generated** full copies of `index.html` showing one page each. Edit Home in `index.html` or a page in `scripts/landing-pages/<name>.html`, then run `python3 scripts/build-landing-pages.py` and commit the regenerated folders. Never hand-edit `features/`, `pricing/` or `contact/`.
