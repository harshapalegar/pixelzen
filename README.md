<p align="center">
  <img src="docs/zen/assets/pixelzen-icon.png" alt="PixelZen app icon: Zen, a blue cloud with eyes" width="160" height="160">
</p>

<h1 align="center">PixelZen</h1>

<p align="center">
  <strong>Hold ⌥. Zen does the rest.</strong><br>
  A free, open-source voice assistant that lives in your Mac's notch. Say what you need and Zen does the work on your
  Mac, using the Claude or ChatGPT plan you already have.
</p>

<p align="center">
  <a href="LICENSE"><img alt="License: AGPL-3.0" src="https://img.shields.io/badge/license-AGPL--3.0-blue.svg"></a>
  <img alt="Platform: macOS 14+" src="https://img.shields.io/badge/platform-macOS%2014%2B-black?logo=apple">
  <img alt="Apple silicon" src="https://img.shields.io/badge/chip-Apple%20silicon-black">
  <img alt="Voice: on-device" src="https://img.shields.io/badge/voice-on--device-blue">
  <img alt="Price: free" src="https://img.shields.io/badge/price-free-brightgreen">
</p>

<p align="center">
  <a href="https://pixelzen.app/download"><strong>Download</strong></a> ·
  <a href="https://pixelzen.app">Website</a> ·
  <a href="https://pixelzen.app/changelog/">Changelog</a> ·
  <a href="#how-it-works">How it works</a> ·
  <a href="#build-it-yourself">Build it yourself</a>
</p>

---

## What is PixelZen?

PixelZen puts an AI agent one key away. Hold **Option** (or say **"Hey Zen"**), speak, and let go. Zen, a little
pixel cloud, slides out of the notch, works through the task on your Mac (apps, files, the browser, your screen, the
shell) and tells you out loud when it's done.

It thinks with **your own Claude (Pro or Max) or ChatGPT (Plus or Pro)** sign-in, through Claude Code or Codex.
PixelZen never bills you for AI and never sees your conversations. Everything it hears is turned into text **on your
Mac** by open-source speech models, and everything it keeps (settings, memories, threads, history) stays in
`~/.pixelzen`.

PixelZen is **free for everyone** and **open source under the GNU AGPL v3**. Download it, sign in with Google or your email, and every
feature works.

## What Zen can do

| | |
|---|---|
| **Talk in the notch** | Hold ⌥ to talk, let go to send. Double-tap ⌥ for hands-free. Zen keeps listening after it answers, so you can just reply. On Macs without a notch it floats as a pill at the top of the screen. |
| **"Hey Zen"** | An optional wake word, heard on the Mac. Off until you turn it on. |
| **Do real work** | Opens and drives apps, finds and edits files, runs shell commands, works in Chrome, reads your screen, uses your MCP servers. |
| **Background tasks** | Long jobs run as tasks you can check on, message, stop, or continue after a restart. |
| **Show and draw** | Hover and say "this" to send what's under the pointer, or hold ⌥ and circle something. Zen can point and draw on your screen to show you where things are. |
| **Dictation anywhere** | Hold ⇧⌥ and talk into any text field. Say "make it shorter" or "more formal" right after and Zen rewrites it in place. |
| **Memory and threads** | "Zen, remember that I prefer Chrome." Every conversation is a thread you can go back to. |
| **Trust levels** | Full, Ask for risky things, or Read-only. Deleted files always go to the Trash. |
| **Desktop pet** | Optional: let Zen out to sit on your windows and talk in speech bubbles. |

## Requirements

- A Mac with **Apple silicon**, on **macOS 14 Sonoma** or later.
- **Claude Pro or Max** (through [Claude Code](https://claude.com/claude-code)) or **ChatGPT Plus or Pro** (through
  [Codex](https://openai.com/codex)). PixelZen's setup checks for them and signs you in.
- About 1 GB for the voice models, downloaded in the background on first launch.

## How it works

```
 ┌───────────────── your Mac ─────────────────────────────────────────────┐
 │                                                                        │
 │  PixelZen.app (Swift)                    zen-brain (Bun, TypeScript)   │
 │  ┌──────────────────────────┐  JSON     ┌──────────────────────────┐   │
 │  │ notch island + HUD       │  lines    │ Claude Agent SDK  ──────────────▶ Claude Code (your plan)
 │  │ keys: ⌥, ⇧⌥, "Hey Zen"   │ ◀──────▶  │ Codex app-server  ──────────────▶ Codex (your ChatGPT plan)
 │  │ mic → Parakeet / Apple   │ stdin/out │ tasks, threads, memory   │   │
 │  │ Kokoro voice, Silero VAD │           │ screen + app control     │   │
 │  │ echo cancelling (VQE)    │           │ MCP servers, approvals   │   │
 │  └──────────────────────────┘           └──────────────────────────┘   │
 │            │                                                           │
 │            ▼  ~/.pixelzen: config, memory, threads, tasks, logs        │
 └────────────┼───────────────────────────────────────────────────────────┘
              │ sign-in and a daily check-in only (no voice, no requests)
              ▼
   pixelzen.app (Cloudflare Pages Functions + D1)  ──▶  pixelzen-mail (sign-in emails)
```

### The app (`src/swift`)

A native AppKit + SwiftUI app (SwiftPM target `PixelZen`). It owns everything you see and hear:

- **`island/`, `notch/`, `hud/`**: the notch-shaped panel that grows out of the hardware notch, and the cards inside
  it (listening, working, a question, done).
- **`dictation/`, `shortcuts/`**: the global key monitor (hold ⌥, double-tap, ⇧⌥, ⌥⌘, ⌥⌃) and dictation into any
  app.
- **`speech-to-text/`**: [Parakeet TDT v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) on the Neural Engine
  through [FluidAudio](https://github.com/FluidInference/FluidAudio), with Apple's on-device recognizer while it
  downloads, and WhisperKit for other languages. The "Hey Zen" wake word is spotted from the same audio.
- **`text-to-speech/`**: [Kokoro-82M](https://huggingface.co/hexgrad/Kokoro-82M) for Zen's voice.
- **`audio/`**: mic capture, Silero VAD, ducking other audio while Zen talks, and LocalVQE echo cancelling so Zen
  doesn't hear itself (or your video) as you.
- **`brain/`**: starts `zen-brain`, speaks the JSON-lines protocol with it, and restarts it if it dies.
- **`control/`, `canvas/`**: the screen and app control Zen's tools use, and what Zen draws on screen.
- **`threads/`, `settings/`, `onboarding/`, `pet/`, `mascot/`**: the rest of the UI.
- **`license/`**: sign-in and the offline license check (below).

### The brain (`src/typescript`)

A Bun program compiled into a single executable, `zen-brain`, that ships inside the app. It receives what you said
and drives one of two engines behind the same interface:

- **Claude** through the Claude Agent SDK (Claude Code), or
- **ChatGPT** through the Codex app-server.

It runs background tasks (`tasks.ts`), keeps threads and memory, asks before risky steps (`approvals.ts`,
`trust.ts`), loads your MCP servers from `~/.pixelzen/mcp.json`, and controls the screen and apps through tools the
Swift side carries out. The protocol is documented at the top of
[`src/typescript/protocol.ts`](src/typescript/protocol.ts).

### Accounts and sign-in (`site/`, `src/swift/license`)

PixelZen is free, but you sign in, so one account can move Zen between your Macs and turn it off on one you no
longer have.

1. **Sign in** with Google or with your email (a link, or a 6-digit code typed into the app).
2. The app trades the one-time code for a **session**, then asks for this Mac's **entitlement**. The first time, your
   account gets its free plan (up to 10 Macs at once).
3. The answer carries an **Ed25519-signed token** for this Mac. The app verifies it offline with the public key built
   into it, checks in about once a day for a fresh one, and keeps working **60 days without a network**.

The server is a set of Cloudflare Pages Functions on a D1 database. It never sees your voice, your requests or your
files: only your email, a hash of each Mac's hardware id, and when each Mac last checked in. Details:
[site/README.md](site/README.md) and [docs/zen/ACCOUNTS.md](docs/zen/ACCOUNTS.md).

## Build it yourself

You need **Bun** and **Swift** (Xcode or the Command Line Tools) on an Apple silicon Mac.

```sh
git clone https://github.com/harshapalegar/pixelzen.git
cd pixelzen
./build.sh                    # brain + app → build/PixelZen.app
./build.sh --install --run    # …and copy it to /Applications and launch it
./test.sh                     # type check, TypeScript tests, API tests, Swift lint, Swift tests
```

The first build fetches pinned third-party sources (`Scripts/fetch-deps.sh`) and takes a few minutes.

Useful environment variables for local builds (release builds ignore them):

| Variable | What it does |
|---|---|
| `ZEN_LICENSE_BYPASS=1` | Skip sign-in entirely: handy while hacking on the app |
| `ZEN_SITE=https://…` | Point sign-in and check-ins at your own copy of the site |
| `ZEN_LICENSE_PUBLIC_KEY=…` | Trust tokens signed by your own key |
| `ZEN_LOCAL_IDENTITY=…` | Code-signing identity for local builds (default: a certificate named "PixelZen Local Development"), so macOS permissions survive rebuilds |
| `ZEN_UNIVERSAL=1` | Build arm64 + x86_64, as releases do |

macOS asks for the microphone, Accessibility (to press keys and click for you) and Screen Recording (to see what you
point at). A stable signing identity keeps those grants across rebuilds.

### Running your own server

The site and API deploy to Cloudflare Pages: create a D1 database, apply `site/migrations/`, generate an Ed25519 key
pair, set `LICENSE_SIGNING_KEY` and Google OAuth credentials, and build the app with your public key and `ZEN_SITE`.
Step by step in [site/README.md](site/README.md).

## Repository layout

```
src/swift/          the app (SwiftPM target PixelZen)
src/typescript/     the brain → zen-brain
tests/swift/        Swift Testing suites
site/               pixelzen.app: pages (generated by site/scripts/pages.py) and the account API
Scripts/            build, release, notarization and the live-app test harnesses (*-test.sh)
docs/zen/           the spec and design notes (start with SPEC.md)
assets/             entitlements; the icons and DMG artwork (all rights reserved, see NOTICE)
third_party/        licenses of what PixelZen is built on
```

The official site's mail service, owner dashboards and launch tooling aren't part of this repository; the sign-in
server in `site/` falls back to Cloudflare Email Sending without them.

Releases: `./release.sh <version> <build> "notes"` builds, signs, notarizes and publishes the DMG and the update feed
(needs a Developer ID and the Cloudflare credentials in `launch.env`, which is never committed). See
[RELEASE.md](RELEASE.md) and [docs/zen/UPDATES.md](docs/zen/UPDATES.md).

## Privacy

- Voice is heard and spoken **on your Mac**. Audio never leaves it.
- What you ask goes to the AI you signed in to (Claude or ChatGPT) under your own account and their terms, the same
  as if you typed it into Claude Code or Codex.
- Settings, memories, threads and history stay in `~/.pixelzen`. Delete the folder and they're gone.
- pixelzen.app knows your email and your Macs' hashed ids, nothing more. Full policy:
  [pixelzen.app/privacy](https://pixelzen.app/privacy/).

## Contributing

Issues and pull requests are welcome; read [CONTRIBUTING.md](CONTRIBUTING.md) first. Pull requests need the
[Contributor License Agreement](CLA.md), and everyone follows the [code of conduct](CODE_OF_CONDUCT.md).

Found a security problem? Please report it privately, as [SECURITY.md](SECURITY.md) explains, instead of opening a
public issue.

## Credits

PixelZen's agent core started as a fork of [Bol](https://agentbol.com) by Mehul Mohan (MIT, see
[third_party/BOL-LICENSE](third_party/BOL-LICENSE)). The speech models, libraries and fonts it uses, and their
licenses, are listed in [third_party/ACKNOWLEDGEMENTS.md](third_party/ACKNOWLEDGEMENTS.md); all of these notices ship
inside the app.

Claude is a trademark of Anthropic. ChatGPT and Codex are trademarks of OpenAI. PixelZen isn't affiliated with either.

## License

PixelZen is © 2026 Harsha Palegar and free software under the **GNU Affero General Public License v3.0 only**
([LICENSE](LICENSE)), with an additional permission and additional terms under section 7 in [NOTICE](NOTICE).

In short (this summary isn't the license):

- **You can** use, study, change and share PixelZen.
- **If you share it** (a changed app, a build, or a changed version others use over a network, such as a hosted copy
  of the sign-in server), you must offer your **complete source under the same license**, keep the notices and the
  "Based on PixelZen" attribution, and mark it as changed.
- **The name and mascot aren't part of the license.** Forks need their own name, icon and bundle identifier; see
  [TRADEMARKS.md](TRADEMARKS.md). The icons in `assets/icon` and the DMG artwork in `assets/dmg` are all rights
  reserved.
- **Claude Agent SDK exception:** Zen's brain may be linked with Anthropic's Claude Agent SDK, which isn't open source
  and stays under Anthropic's terms.
- **Contributions** need the [CLA](CLA.md). **Commercial licenses** (closed-source use): hello@pixelzen.app.

"PixelZen", "Zen" as the mascot's name and the PixelZen logos are trademarks of Harsha Palegar. Claude is a trademark
of Anthropic. ChatGPT and Codex are trademarks of OpenAI. PixelZen isn't affiliated with either.
