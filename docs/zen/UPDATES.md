# Shipping fixes to every PixelZen user

Every running copy of PixelZen keeps itself up to date. You publish a release once; each Mac picks it up
within 6 hours (at once on its next launch), installs it while Zen is quiet, and relaunches. Users don't do
anything, and their permissions and settings carry over.

## How it works

1. **Feed.** `https://pixelzen.app/update.json` describes the newest release (copies up to 1.0.8 read
   `latest.json` instead: see "Developer ID switch" below):
   ```json
   { "version": "1.0.10", "build": 131, "url": "https://dl.pixelzen.app/PixelZen-1.0.10-131.dmg",
     "sha256": "…", "minimumSystemVersion": "14.0", "critical": false, "notarized": true, "notes": "What changed." }
   ```
2. **Check.** Zen reads the feed 10 s after launch and every 6 hours (`UpdateChecker`). Only a higher
   `build` counts. Settings → Account → Check for updates checks on demand.
3. **Download and verify** (`UpdateInstaller`). Each check refuses rather than guesses:
   - the DMG's SHA-256 must match the feed;
   - the app inside must be `com.pixelzen.app`, with the feed's build;
   - it must be signed by the same developer as the running app (its designated requirement: the same
     Developer ID team, or the same local signing certificate for beta builds), or by Zen's own Developer ID
     team (`Constants.developerTeamID`), which a copy on the local certificate also trusts;
   - notarized releases must also pass Gatekeeper.
4. **Install.** When it's ready, the notch says "PixelZen 1.0.1 is ready" with the notes, Restart / Later.
   With automatic updates on (Settings → General, default), it installs itself after Zen has been quiet
   for 2 minutes (nothing listening, working or open). A `critical` release installs after 1 quiet minute,
   even with automatic updates off. The app is swapped in place and relaunched; the notch then says
   "Zen updated · Now on version …".
5. **Fallback.** A copy that can't update itself (running from the DMG, a read-only folder, an unsigned dev
   build) shows a notification that opens the download instead.

Verified end to end on 2026-11-26: 1.0.0 (110) found 1.0.1 (111) on a local feed, downloaded, verified,
installed, relaunched, and kept every permission. An ad-hoc signed "update" was refused ("a different signer").

## Shipping a fix

```sh
./release.sh 1.0.2 122 "Fixes the mic warning button."              # notarized (needs Developer ID)
./release.sh 1.0.2 122 "Fixes the mic warning button." --critical   # a fix that shouldn't wait
./release.sh 1.0.2 122 "…" --beta                                   # local identity, for testers
./release.sh 1.0.2 122 "…" --beta --dry-run                         # build + DMG + feed only, uploads nothing
```

The script runs the tests, builds a universal app (Apple silicon + Intel), signs it with the Developer ID
certificate in the keychain and notarizes it (profile `zen-notary`), makes and notarizes the DMG, uploads it to
R2 as `PixelZen-<version>-<build>.dmg`, publishes `update.json` and points `pixelzen.app/download` (and every
buyer's personal `/dl/…` link) at the new DMG, then waits until the live feed shows it.

Rules:
- The build number only goes up. The script refuses a build that isn't above the published one.
- Before releasing: `./test.sh`, then the click self-test (`Scripts/click-test.sh`, see TESTING.md) on the
  build you're shipping.
- Beta builds update only copies signed with the same local identity (this Mac's "PixelZen Local
  Development" certificate). Once you switch to Developer ID, users of beta builds have to download the
  Developer ID version once; after that, updates are automatic again.

## Developer ID switch (once; done 2026-11-29: 1.0.9 (130) bridge, then 1.0.10 (131) notarized)

Copies up to 1.0.8 are signed with this Mac's self-made "PixelZen Local Development" certificate, and their
updater accepts only that certificate. So the move to notarized Developer ID builds takes one bridge release:

1. **Bridge (1.0.9):** `./release.sh 1.0.9 130 "…" --beta`. Signed with the local certificate, so every old copy
   takes it from `latest.json`. It reads `update.json` from then on and also trusts Zen's Developer ID team.
2. **Notarized (1.0.10 onward):** `./release.sh 1.0.10 131 "…"`. Published to `update.json` only;
   `latest.json` stays on the bridge, so a 1.0.8 copy opened months later still goes 1.0.8 → 1.0.9 → newest.
   Both can ship the same day: there's no window to wait out.
3. macOS ties privacy grants to the signer, so on the first launch under Developer ID Zen runs
   `tccutil reset All com.pixelzen.app` (`SignerChange`) and setup asks for Microphone, Accessibility and the
   rest again. It also forgets that folder access was asked: otherwise the launch check reads Desktop on the
   main thread, macOS's prompt (back after the reset) waits for an answer, and the watchdog restarts Zen in a
   loop. Verified 2026-11-29 by updating the published 1.0.9 to the published 1.0.10 on a Mac. Say so in 1.0.10's notes ("macOS asks for Zen's permissions once more").

After the first notarized release, `--beta` writes only `latest.json`: Developer ID copies never see it.

## One-time setup (done 2026-11-28: team D77677M767, profile zen-notary)

1. **Developer ID** (Apple Developer Program, Account Holder): a "Developer ID Application" certificate
   (G2 Sub-CA) in the login keychain, plus Apple's "Developer ID Certification Authority" G2 intermediate.
   `release.sh` finds the identity itself (or set `ZEN_SIGN_IDENTITY`), and refuses to ship if its team isn't
   `Constants.developerTeamID`. Keep a password-protected `.p12` export of the certificate and its key somewhere
   safe: a new Mac needs it, and Apple allows only a few Developer ID certificates per team.
2. **Notarization:** an app-specific password (account.apple.com → Sign-In and Security), stored once with
   ```sh
   xcrun notarytool store-credentials zen-notary --apple-id <id> --team-id <TEAMID> --password <app-specific>
   ```
   If Apple rejects it later (password revoked, Apple ID password changed), run that again.
3. **Cloudflare** (`wrangler login`, or `CLOUDFLARE_API_TOKEN`): the R2 bucket `zen-releases` on
   `dl.pixelzen.app` and the Pages project `pixelzen` on `pixelzen.app`.

Test a release locally without publishing anything: serve a folder with an `update.json` and the DMG
(`python3 -m http.server 8765`), then
`defaults write com.pixelzen.app ZenUpdateFeedURL http://127.0.0.1:8765/update.json` and relaunch
(`defaults delete com.pixelzen.app ZenUpdateFeedURL` afterwards). With dev hooks on, the actions
`checkForUpdates`, `installUpdate` and `updateState` drive it from a script.
