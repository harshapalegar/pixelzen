# Accounts: sign in (Google or email) → Zen is ready

PixelZen is free and open source since 16 Dec 2026 (app 1.5). Signing in stays: it ties Macs to a person, so one
account can move Zen between Macs, turn it off on one it no longer has, and get the few emails it needs (a new Mac
signed in, every Mac in use). Before that it was a yearly subscription through Dodo Payments (1.4.0–1.4.2); git
history before this change has that design.

## Flow
1. The license window shows **Continue with Google** (`src/swift/license/account.swift`, `GoogleSignIn`) and "No
   Google? Sign in with your email". `ASWebAuthenticationSession` opens `/api/auth/google/start?device=…`; Google
   returns to `/api/auth/google/callback`, which finds or makes the account and sends `pixelzen://signed-in?code=…`.
   Email: `/api/auth/email/start` sends a link (single use, 15 min) and a 6-digit code (`/api/auth/email/code`, 5
   tries, bound to that Mac).
2. The app trades the code at `/api/auth/exchange` for a session (HMAC, bound to the Mac, 1 year).
3. `/api/account/entitlement` gives the account its plan the first time (`freeLicenseFor`: plan `free`, 10 Macs at
   once, `paid_until` = 2100-01-01) and activates this Mac on it: `{status: "active", key, token}`. The key is
   internal (never shown); the token is Ed25519-signed for this Mac.
4. From then on the Mac checks in daily at `/api/license/validate` and works 60 days offline.

One email = one account (`accounts.email` unique, migration 0011): Google and email sign-ins with the same address are
the same account (`accountFor`), and a license with that email links to it.

## Every Mac in use
With 10 Macs on the plan, entitlement answers 409 with the other Macs; the window lists them and "Move it to this Mac"
(`move: true`) frees the one seen longest ago (up to 3 moves a year per Mac slot; past that it answers 429 `too_many_moves`).

## Going free (migration 0012)
`UPDATE licenses SET plan = 'free', max_devices = MAX(max_devices, 10), paid_until = 4102444800, …, status = 'active'`.
Every existing plan (paid, granted, lapsed or refunded) became the free one, so older apps (1.4.x) keep working
without an update: their token check only reads the plan name. The billing tables (`orders`, `payments`,
`subscriptions`, `trial_devices`) stay as history; nothing writes to them. Dodo subscriptions had to be cancelled in
Dodo itself: with the webhook gone, nothing on our side stops a renewal.

## The sign-in prompt (signed out)
A Mac that's set up but not signed in keeps Zen in the notch, locked: no mic, no brain. The talk key, dictation, show,
the brush, every global shortcut and typed requests all answer with one notch prompt (`Controller.showSignInPrompt`,
10 s, a Sign in button). The key prompts once it's really pressed (held and let go, double-tapped, or the brush
shown), never for a quick tap or a chord like ⌥← or ⌥-click. The words come from `LicenseManager.nudge`:

| Who | Title | Button |
| --- | --- | --- |
| Never signed in, signed out, or the license stopped | Sign in to use Zen | Sign in |
| Turned off here from Settings, or removed from another Mac | PixelZen is off on this Mac | Turn on |

Tests: `tests/swift/sign-in-prompt-tests.swift`, the nudge tests in `license-tests.swift`, `browser-steps-tests.swift`
and `email-sign-in-tests.swift`. Renders: `PixelZen --render-hud <dir>` (`60-sign-in-*.png`).

## Setup (by hand)
- Google Cloud: OAuth client (Web application), redirect URI `https://pixelzen.app/api/auth/google/callback` (and the
  preview origin), consent screen with `openid email profile`. `GOOGLE_CLIENT_ID` in `wrangler.toml`,
  `wrangler pages secret put GOOGLE_CLIENT_SECRET --project-name pixelzen`.
- D1: `wrangler d1 migrations apply pixelzen-licensing --remote` (`Scripts/deploy-site.sh` does it).
- Signing: `LICENSE_SIGNING_KEY` (Pages secret) and its public half in `src/swift/license/license.swift`.

## Testing on the preview (branch `dodo-test`, DB `pixelzen-licensing-test`, `--env preview`)
- The preview signs tokens with its own test key, so a test sign-in never unlocks a real copy. A local build trusts it
  with `ZEN_LICENSE_PUBLIC_KEY=<test public key>`, plus `ZEN_SITE=https://dodo-test.pixelzen.pages.dev` and
  `ZEN_LICENSE_FILE=<scratch file>` (ZEN_DEV_HOOKS builds only).
- Sign in by email to `success@simulator.amazonses.com` and read the link from the mail Worker's D1 (`pixelzen-mail`,
  table `mails`). With curl, send JSON with `--data-binary @file`.
- The Google sign-in link lasts 10 minutes (`License.signInLifetime`, matching the server's `STATE_TTL`/`CODE_TTL`;
  a test checks they agree) and the window shows a countdown.
