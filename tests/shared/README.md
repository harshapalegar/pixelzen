# Shared test cases

Cross-platform test fixtures for PixelZen's pure logic. Both the Mac app (`src/swift`, tested by
`tests/swift/shared-cases-tests.swift`) and the Windows/Linux desktop app (`desktop/`, Rust) must pass every case that
applies to their platform.

Do not hand-edit `expected` values from guesswork: every `expected` value is produced by running the Swift
implementation. Cases where current Swift behaviour looks wrong are kept as Swift behaves and tagged with
`"note": "looks wrong: …"` so Rust matches Mac until both are intentionally fixed together.

> `mac-engine-surface.json` (and `trust-shell.json`, when present) are owned by other suites and do not use this
> envelope.

## Common file format

Every fixture file listed below is UTF-8 JSON with LF line endings and exactly three top-level keys:

```json
{
  "about": "Short description of the module and what is tested.",
  "source": "src/swift/path/to/file.swift",
  "cases": [
    {
      "name": "unique-case-name",
      "platforms": ["mac"],
      "note": "Optional note, e.g. 'looks wrong: ...'",
      "input": { "op": "..." },
      "expected": null
    }
  ]
}
```

Rules enforced by the strict loader (Rust test runners should enforce the same):

- Top-level keys must be exactly `about` (non-empty string), `source` (non-empty string), and `cases` (array).
- Each case object must have `name` (non-empty string, unique within the file), `input` (object), and `expected` (key
  must be present even when its value is `null`).
- Optional case keys:
  - `platforms`: non-empty array of unique strings from `["mac", "windows", "linux"]`. When omitted, the case applies
    on every platform. When present, runners on other platforms skip the case.
  - `note`: non-empty string explaining an edge case or flagging `"looks wrong: …"`.
- Unknown or missing keys anywhere in a file, case, `input`, or `expected` object must fail the test.

## Fixture schemas

### 1. `wake-phrase.json`

Source: `src/swift/app/wake-word.swift` (`WakePhrase`).

Recognises, locates, and strips "Hey Zen" (and common Parakeet mishearings) from transcripts. `soundSeconds` is the
speech duration in seconds (`shortSound = 0.75`).

| `input.op` | Required `input` fields (besides `op`) | `expected` type |
|---|---|---|
| `"match"` | `text: string`, `isRelaxed: bool` | `string \| null` — text after the wake phrase (`""` if nothing follows), or `null` if no match |
| `"wake"` | `text: string`, `isEnded: bool`, `isRelaxed: bool`, `soundSeconds: number \| null` | `string \| null` — `match`, else `""` when `isEnded && isSaidAlone`, else `null` |
| `"isPlain"` | `text: string` | `bool` — greeting + canonical name only (after optional fillers) |
| `"within"` | `words: string[]` | `{ "index": int, "rest": string } \| null` — 0-based index of the wake phrase in `words` and trimmed trailing text |
| `"isSaidAlone"` | `text: string`, `soundSeconds: number \| null` | `bool` |
| `"strip"` | `text: string` | `string` — request text with wake phrase removed (more lenient than `match`) |
| `"stripAfterTalk"` | `text: string` | `string` — strips a wake phrase appearing within the first 3 tokens, else falls back to `strip` |

### 2. `quick-commands.json`

Source: `src/swift/app/quick-commands.swift` (`QuickCommand`, `OwnReply`).

Offline command recognition (volume, media, dark mode, time, date, battery, lock screen, open site/app), politeness
stripping (`core`), and post-execution reply routing (`OwnReply`).

| `input.op` | Required `input` fields (besides `op`) | `expected` type |
|---|---|---|
| `"parse"` | `text: string`, `isAnswering: bool`, `isHandsFree: bool`, `apps: { [key: string]: string }` | `Command \| null` (`null` means send to the AI) |
| `"core"` | `text: string` | `string` — lowercased, punctuation-stripped text without leading/trailing politeness |
| `"ownReply"` | `reply: string \| null`, `wasStopped: bool`, `isFree: bool`, `isSilentMode: bool`, `isMuted: bool` | `OwnReply` |
| `"ownReplyNote"` | `said: string`, `reply: string` | `string` — note sent to the brain |

In `"parse"`, `apps` is the mock installed-app lookup table passed as `findApp`: given the candidate name (after
stripping leading `"the "`/`"my "` and trailing `" app"`/`" application"`), look up `apps[name]` exactly; if found, the
app's display `name` is the filename stem of the path (removing `.app` or any extension) and `path` is that exact path.

`Command` variants (tagged by `"kind"`):

- `{ "kind": "volume", "action": "up" | "down" | "mute" | "unmute" }`
- `{ "kind": "volume", "action": "to", "level": int }` (clamped to `0...100`)
- `{ "kind": "media", "action": "play" | "pause" | "next" | "previous" | "playPause" }`
- `{ "kind": "darkMode", "enabled": bool }` (Mac-only AppleScript cases carry `"platforms": ["mac"]`)
- `{ "kind": "openApp", "name": string, "path": string }`
- `{ "kind": "openSite", "name": string, "url": string }`
- `{ "kind": "time" }`
- `{ "kind": "date" }`
- `{ "kind": "battery" }`
- `{ "kind": "lockScreen" }`

`OwnReply` variants (tagged by `"kind"`):

- `{ "kind": "askEngine" }`
- `{ "kind": "nothing" }`
- `{ "kind": "say", "text": string }`
- `{ "kind": "show", "text": string }`
- `{ "kind": "muted", "text": string }`

### 3. `conversation-end.json`

Source: `src/swift/app/conversation-end.swift` (`Closer`, `FollowUp`).

Detects conversation closers ("thanks", "that's all", "bye", etc.), splits closers wrapping a request, picks Zen's
short closing reply, classifies non-Latin transcripts and hesitation noise, and decides follow-up listening.

`Part` values: `"ack"`, `"decline"`, `"dismiss"`, `"done"`, `"farewell"`, `"praise"`, `"rude"`, `"thanks"`.

| `input.op` | Required `input` fields (besides `op`) | `expected` type |
|---|---|---|
| `"read"` | `text: string`, `isAnswering: bool` | `Closing \| null` |
| `"reply"` | `parts: Part[]`, `said: string`, `variant: int`, `isWorking: bool` | `string \| null` |
| `"isOtherAlphabet"` | `text: string` | `bool` — has alphabetic scalars and none are Latin (`0x41..=0x24F`, `0x1E00..=0x1EFF`) |
| `"hasOtherAlphabet"` | `text: string` | `bool` — any alphabetic scalar `>= 0x370` outside `0x1D00..=0x214F` |
| `"isNoise"` | `text: string` | `bool` — non-empty letter tokens and all are hesitation disfluencies |
| `"followUp"` | `reply: string`, `mode: "always" \| "whenAsked" \| "never"` | `bool` |

`Closing` variants (tagged by `"kind"`):

- `{ "kind": "closer", "parts": Part[], "said": string }` (`parts` sorted lexicographically, unique)
- `{ "kind": "request", "text": string, "endsConversation": bool }`

### 4. `spoken-forms.json`

Source: `src/swift/text-to-speech/spoken-forms.swift` (`SpokenForms`) and
`src/swift/text-to-speech/text-to-speech.swift` (`SpeechText.cleaned`, `SpeechText.spoken`).

Converts written symbols, Indian numbering, currencies, ranges, URLs, file paths, durations, emoji, and Markdown into
plain spoken text for TTS.

| `input.op` | Required `input` fields (besides `op`) | `expected` type |
|---|---|---|
| `"spokenForms"` | `text: string` | `string` — `SpokenForms.of(text)` directly |
| `"cleaned"` | `text: string` | `string` — `SpeechText.cleaned(text:)` (strips Markdown/code, keeps written forms) |
| `"spoken"` | `text: string` | `string` — `SpeechText.spoken(text:)` (line-break period insertion -> `cleaned` -> `SpokenForms.of`) |

### 5. `reply-format.json`

Source: `src/swift/hud/reply-format.swift` (`ReplyFormat`).

Formats Markdown replies for display in the voice bar, splits paragraphs and list blocks, extracts plain copy text, and
strips unsafe link schemes.

| `input.op` | Required `input` fields (besides `op`) | `expected` type |
|---|---|---|
| `"display"` | `text: string` | `string` — normalized display text keeping inline Markdown |
| `"paragraphs"` | `display: string` | `string[]` — non-blank paragraphs split on `"\n\n"` |
| `"blocks"` | `paragraph: string` | `Block[]` |
| `"plain"` | `text: string` | `string` — plain text with inline Markdown removed |
| `"links"` | `paragraph: string` | `string[]` — surviving clickable link URLs after stripping schemes other than `http`, `https`, `mailto` |

`Block` variants (tagged by `"kind"`):

- `{ "kind": "text", "text": string }`
- `{ "kind": "item", "marker": string, "text": string, "level": int }`

### 6. `dictation-cleanup.json`

Source: `src/swift/dictation/dictation-cleanup.swift` (`DictationCleanup`).

Local dictation polish: standalone filler stripping, spoken `"new line"` / `"new paragraph"` conversion (disabled in
terminals), punctuation spacing, whole-word custom vocabulary (skipping URLs), and auto-spacing before continuation.

| `input.op` | Required `input` fields (besides `op`) | `expected` type |
|---|---|---|
| `"clean"` | `raw: string`, `isTerminal: bool`, `isSmartCleanupEnabled: bool`, `customWords: string[]` | `string` |
| `"withAutoSpace"` | `text: string`, `precedingCharacter: string \| null` (single Unicode grapheme when non-null) | `string` |

### 7. `setting-commands.json`

Source: `src/swift/app/setting-commands.swift` (`SettingCommand`, with speed steps from `VoiceSpeed`).

Offline voice commands for Zen's own settings: speaking pace, "Hey Zen" wake word toggle, timed or indefinite silent
mode, talking again, and timed pause.

`SettingCommand` variants (tagged by `"kind"`):

- `{ "kind": "pace", "pace": "slower" | "faster" | "usual" }`
- `{ "kind": "wake", "enabled": bool }`
- `{ "kind": "quiet", "minutes": number | null }` (`null` means until turned off)
- `{ "kind": "talkAgain" }`
- `{ "kind": "pause", "minutes": number }`

| `input.op` | Required `input` fields (besides `op`) | `expected` type |
|---|---|---|
| `"parse"` | `text: string`, `isAnswering: bool` | `SettingCommand \| null` |
| `"minutes"` | `said: string` | `number \| null` — parsed duration in minutes, capped at `720` (12 hours) |
| `"description"` | `command: SettingCommand` | `string` — log representation (e.g. `"quiet 90 min"`, `"quiet until turned off"`) |
| `"apply"` | `command: SettingCommand`, `speed: number`, `wakeEnabled: bool`, `wakeHasOffered: bool`, `isSilentMode: bool`, `hasSilentModeUntil: bool` | `ApplyResult` |

`ApplyResult`:

```json
{
  "speed": 1.15,
  "wakeEnabled": false,
  "wakeHasOffered": false,
  "isSilentMode": false,
  "silentModeDurationSeconds": null,
  "reply": "Okay, faster.",
  "replyPrefix": null
}
```

- `silentModeDurationSeconds` is the offset `silentModeUntil - now` in seconds when `silentModeUntil` is set, or `null`
  when unset.
- Exactly one of `reply` (exact string) or `replyPrefix` (prefix check for locale-formatted clock strings such as
  `"Quiet until "`) is non-null.
- `VoiceSpeed` steps are `[0.75, 0.85, 1.0, 1.15, 1.3, 1.5]`, clamped to `0.75..=1.5`, with `0.001` epsilon.

### 8. `return-key.json`

Source: `src/swift/app/return-key.swift` (`ReturnKey`).

Decides whether pressing Return answers a confirm card or sends a follow-up instead of going to the focused app.
All timestamps are seconds relative to an arbitrary fixed epoch; `null` represents `distantPast` (never occurred).
Constants: `waitSeconds = 120`, `readSeconds = 0.6`, `typingSeconds = 3`.

| `input.op` | Required `input` fields (besides `op`) | `expected` type |
|---|---|---|
| `"answersCard"` | `withZenAt: number[]`, `cardAt: number[]`, `handsOnAt: number`, `movedAt: number \| null`, `now: number` | `bool` — applies `wasWithZen` for each entry in `withZenAt` and `cardCameUp` for each entry in `cardAt`, in order |
| `"hasBeenRead"` | `cardAt: number \| null`, `now: number` | `bool` |
| `"sendsFollowUp"` | `startedAt: number`, `handsOnAt: number` | `bool` |

### 9. `unread-speech.json`

Source: `src/swift/app/unread-speech.swift` (`UnreadSpeech`, `LastWord`).

Ordered queue of spoken utterances awaiting transcription (`patience = 3.0` seconds) and microphone release tail
duration (`LastWord`: `seconds = 0.1`, `bluetoothSeconds = 0.25`).

| `input.op` | Required `input` fields (besides `op`) | `expected` type |
|---|---|---|
| `"sequence"` | `steps: Step[]` | `StepOutput[]` — one output for every `next`, `remove`, and `state` step, in order |
| `"lastWord"` | `isTalking: bool`, `isBluetooth: bool`, `isOnMic: bool` | `number` — tail duration in seconds |

`Step` variants (tagged by `"action"`):

- `{ "action": "add", "id": string }` (duplicate `id` is a no-op; preserves existing entry)
- `{ "action": "read", "id": string, "text": string, "at": number }` (seconds from fixed epoch; ignored if `id` not in queue)
- `{ "action": "next", "at": number }` -> emits `{ "kind": "next", "item": { "id": string, "text": string } | null }`
- `{ "action": "remove", "ids": string[] | null }` (`null` removes all) -> emits `{ "kind": "removed", "ids": string[] }`
- `{ "action": "state" }` -> emits `{ "kind": "state", "isEmpty": bool, "isHeldUp": bool, "utterances": string[] }`

### 10. `trust.json`

Source: `src/swift/core/trust.swift` (`TrustPolicy`, `TrustSettings`, `TrustLevel`, `RiskyAction`).

Cases shared between the Swift app and the TypeScript/Rust trust policy (excludes Mac-only screen-control state in
`trust.ts` and OS-specific shell lists in `trust-shell.json`).

- `TrustLevel`: `"full"`, `"askForRisky"`, `"readOnly"`
- `RiskyAction`: `"moveToTrash"`, `"sendMessages"`, `"email"`, `"payments"`, `"sudo"`, `"gitPush"`

| `input.op` | Required `input` fields (besides `op`) | `expected` type |
|---|---|---|
| `"classify"` | `tool: string`, `input: string` | `RiskyAction \| null` |
| `"isReadOnlyCommand"` | `command: string` | `bool` |
| `"decide"` | `tool: string`, `input: string`, `settings: { "level": TrustLevel, "alwaysAsk": RiskyAction[], "custom": string[] }` | `Decision` |
| `"decodeSettings"` | `json: string` | `{ "level": TrustLevel, "alwaysAsk": RiskyAction[], "custom": string[], "isAnswerByVoiceEnabled": bool, "neverLookAt": string[] }` |

`Decision` variants (tagged by `"kind"`):

- `{ "kind": "allow" }`
- `{ "kind": "ask", "action": RiskyAction | null }`
- `{ "kind": "deny", "reason": string }`
