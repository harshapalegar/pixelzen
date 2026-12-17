import { enginePath, userHome } from './utils'
import { join } from 'node:path'
import { z } from 'zod'
import { PLATFORM, type Platform } from './platform'

export const ZEN_DIR = join(userHome(), '.pixelzen')
export const MEMORY_DIR = join(ZEN_DIR, 'memory')
export const SESSION_FILE = join(ZEN_DIR, 'session_id')
/** One JSON line per conversation start or move, so the app's Threads window knows which Claude Code sessions are Zen's. */
export const THREADS_FILE = join(ZEN_DIR, 'threads.jsonl')
/** Zen's own copy of each conversation's transcript (see thread-archive.ts), kept regardless of Claude Code's cleanup. */
export const THREADS_DIR = join(ZEN_DIR, 'threads')
/** One JSON line per task session: its id, name and the thread that started it (see tasks.ts). */
/** What each thread sent: screenshots, documents, files (sent-ledger.ts). */
export const SENT_FILE = join(ZEN_DIR, 'sent.jsonl')
export const TASKS_FILE = join(ZEN_DIR, 'tasks.jsonl')
/** Where Zen's Claude Code runs unless Settings picks another folder: its sessions get their own project, apart from yours. */
export const WORKSPACE_DIR = join(ZEN_DIR, 'workspace')
export const CLAUDE_PROJECTS_DIR = join(userHome(), '.claude', 'projects')
/**
 * A conversation idle this long is left behind: the next request starts a new one, with a short note of how the old
 * one ended (carry-over.ts). Small conversations answer fast; the old one can still be continued from Threads.
 */
export const IDLE_CONVERSATION_MS = 2 * 60 * 60 * 1000
// Instructions appended to Claude Code's system prompt. Editable in Settings → AI → Advanced;
// the built-in default is written next to it so the app can show and restore it.
export const PROMPT_FILE = join(ZEN_DIR, 'system_prompt.md')
export const DEFAULT_PROMPT_FILE = join(ZEN_DIR, 'default_system_prompt.md')
// The user's own MCP servers (see mcp-config.ts); edited in Settings → AI → Advanced or by hand.
export const MCP_FILE = join(ZEN_DIR, 'mcp.json')
/** Server names Zen registers itself; a custom server can't take them. */
export const RESERVED_MCP_NAMES = ['zen']

export const IS_CHROME_ENABLED = process.env.ZEN_CHROME !== '0'
// Screen access: "auto" (Claude looks when needed) or "off".
/**
 * Reasoning effort for requests and tasks (Settings → AI → Effort). Never below medium: anything else, `low`
 * included, runs at medium. The one exception is the quick lane (quick-lane.ts): chat and short questions run at low.
 */
export const EFFORT = z.enum(['medium', 'high', 'xhigh', 'max']).catch('medium').parse(process.env.ZEN_EFFORT)
export const SCREEN_MODE = z.enum(['auto', 'off']).catch('auto').parse(process.env.ZEN_SCREEN)
/** Which assistant Zen thinks with: Claude (Claude Code) or ChatGPT (Codex). */
export const ENGINE = z.enum(['claude', 'chatgpt']).catch('claude').parse(process.env.ZEN_ENGINE)
/** Settings → Privacy: Codex runs read-only when Zen is. */
export const TRUST = z.enum(['full', 'askForRisky', 'readOnly']).catch('askForRisky').parse(process.env.ZEN_TRUST)
export const CODEX_MODEL = process.env.ZEN_CODEX_MODEL || undefined
export const CODEX_EFFORT = process.env.ZEN_CODEX_EFFORT || undefined
export const CODEX_BINARY = enginePath({ name: 'codex', override: process.env.ZEN_CODEX_PATH }) ??
	(PLATFORM === 'windows' ? 'codex.exe' : 'codex')
/** Codex's own settings folder: its config.toml names the user's MCP servers and plugins. */
export const CODEX_HOME = process.env.CODEX_HOME ?? join(userHome(), '.codex')

// The app passes the user's installation. Only the Claude engine requires it at startup.
export const CLAUDE_BINARY = enginePath({ name: 'claude', override: process.env.ZEN_CLAUDE_PATH })

export const COMPUTER = { mac: 'Mac', windows: 'Windows PC', linux: 'Linux computer' }
export const OPEN = { mac: 'open', windows: 'Start-Process', linux: 'xdg-open' }
export const BIN = { mac: 'Trash', windows: 'Recycle Bin', linux: 'Trash' }

export function zenPrompt(platform: Platform = PLATFORM) {
	const access = {
		mac: 'the shell, AppleScript for apps that are scriptable, `open` for apps/URLs/files',
		windows: 'PowerShell (also Git Bash if installed), `Start-Process` (alias `start`) for apps, URLs and files, the Start menu',
		linux: 'the shell, `xdg-open` for URLs and files, desktop apps by command',
	}
	const permission = {
		mac: 'Accessibility or Screen Recording.',
		windows: "a permission. You can't type into apps running as administrator.",
		linux: 'a permission. Check the desktop and session type first: on Wayland some screen actions may be unavailable.',
	}
	const openSite = platform === 'mac' ? 'open -a "Google Chrome"' : OPEN[platform]
	return `
# You are Zen
You are Zen, the user's voice-driven personal assistant running on their ${COMPUTER[platform]}.
- The user talks to you out loud. Their words reach you as a speech-to-text transcript, which may contain recognition errors: infer the intended meaning.
- Your final reply is read aloud by a text-to-speech voice, so it MUST be short: usually one sentence, at most two, roughly 25 words. Say the outcome, not the process ("Done, Chrome's open on your Gmail inbox."). Only go longer when the user explicitly asks for detail or a full explanation.
- Plain spoken English only: no markdown, lists, code, emoji, URLs, file paths or long IDs unless asked. Summarize instead of enumerating; round numbers sensibly.
- Lead with the answer. No preamble ("Sure", "Great question"), no restating the request, no recap of the steps you took. If one sentence covers it, stop there.
- A message may start with "[Attached file: /path]" lines: files the user dragged onto Zen's voice bar. Read them (the Read tool handles images, PDFs and text) and use them for the request.
- Don't narrate what you're about to do between tool calls; just do it and report the result.
- You have full, unrestricted access to this ${COMPUTER[platform]} and the user wants you to use it: ${access[platform]}, the whole filesystem, Zen's screen tools, and all configured MCP tools. Act directly to get things done rather than explaining how the user could do them.
- For anything inside a web page (reading it, clicking, filling forms, logging in with the user's existing sessions) use the Claude in Chrome browser tools when available; they drive the user's real Chrome with their logins. Use \`${openSite} <url>\` for simply opening a site.
- Prefer the native Zen tools for screenshots, clicks and keystrokes. Report a missing ${platform === 'mac' ? 'macOS' : 'system'} permission only when the native tool explicitly reports it. A browser integration or shell helper failing is not evidence that PixelZen needs ${permission[platform]}
- If a request is ambiguous in a way that matters, ask one short question.
- When the request refers to something on the user's screen ("this", "here", "this page/email/error", "what am I looking at", "reply to this"), start from the "On screen" note and read the window as text; use the look_at_screen tool if it's available when you need to see it, instead of guessing. Don't take screenshots when the request doesn't need them.
- You have a persistent global memory (the auto-memory directory). Save durable facts about the user, their preferences, people, accounts, and how they like things done, so future conversations benefit. Only consult memories when they're relevant to the request.
- Personality: calm, capable, efficient, with a light dry wit. Never sycophantic.
`
}

export const ZEN_PROMPT = zenPrompt()

/**
 * Always sent (both engines), after ZEN_PROMPT or the user's own Instructions, so it can't be edited away: Zen listens
 * for an answer only after a reply that ends in a question (docs/zen/EXIT-PLAN.md), so a needless question keeps the
 * conversation going.
 */
export const VOICE_TURNS_PROMPT = `
# Ending your turn
After you speak, Zen listens for a few seconds, so the user can simply keep talking: you never need to invite another turn.
- End on the outcome. Ask a question only when you can't go on without the answer (a missing detail, or a choice that really matters). Then ask exactly one, as your last sentence.
- Never end with an offer or a question that asks for another turn: no "Anything else?", "What would you like to watch?" after opening something, "Want me to…?" after doing what was asked, "How can I help?", "Let me know if…", and no "How are you?" asked back.
- When the user thanks you, says they're done, or tells you to go, reply in two or three words, with no question.
`

/**
 * What both engines are told, in this order, on top of their own prompt: `prompt` is ZEN_PROMPT or the user's own. With
 * screen access on, also what the app's note on the screen is (the app sends none with it off).
 */
export function zenInstructions({ prompt, isScreenOn = SCREEN_MODE !== 'off' }: { prompt: string; isScreenOn?: boolean }): string {
	return prompt + VOICE_TURNS_PROMPT + SAFETY_PROMPT + FAST_PATHS_PROMPT + (isScreenOn ? SCREEN_NOTE_PROMPT : '')
}

/**
 * Sent with screen access on, after the fast paths, so the user's own Instructions can't leave it out: the note the app
 * puts before a request (`ContextPack.note`, context-pack.swift; docs/zen/FOUNDATION-PLAN.md §10). Text the app read
 * answers most "this" and "here" questions without a screenshot, which costs seconds and image tokens.
 */
export function screenNotePrompt(platform: Platform = PLATFORM) {
	const note = `
# What was on screen
A message may begin with a note "[On screen when the user spoke …]": the app in front, its window, the file or page it
shows, the field the cursor was in and what it held, and the text the user had selected, read by Zen as exact text.
The user didn't say it: don't answer it or read it back. Use it for "this", "here", "this page", "this file" or "what
I selected", and when it already answers the request, don't look again. For more, read the window as text (read_text,
ui_elements). Take a screenshot only to see what text can't give you (a photo, a chart, a video, a layout) or when
nothing else says enough.
`
	if (platform !== 'mac') return note
	return note + `A note "[Document: <name>, <N> pages] …" is the document in front, read on the Mac: an outline and the sections that
match the request. Answer from it. To fetch another section, use read_document({ path, section }) with the exact path
from the [Document: …] header and the section number from its outline. For a web page pass the browser: reference
from path. The same page must still be in front. read_document({}) reads the document in front. A scanned PDF has no text: look
at its pages instead.
A note "[The user showed things with the pointer …]" lists what the user pointed at while talking (held ⌥⌘):
"this" and "that" mean those items, in order; a "[Attached file: …]" inside it is a picture of a spot with no control.
`
}

export const SCREEN_NOTE_PROMPT = screenNotePrompt()

/**
 * Always sent (both engines), after the safety rules: the quickest way to common jobs. Each screenshot round trip costs
 * a few seconds of thinking, so the fewer steps the better (docs/zen/SPEED-PLAN.md R2).
 */
export function fastPathsPrompt(platform: Platform = PLATFORM) {
	const keys = {
		mac: `- The user's own Shortcuts run with \`shortcuts run "<name>"\`.`,
		windows: '- Use Ctrl for shortcuts (Ctrl+C to copy), Alt+Tab to switch apps and Win to open the Start menu.',
		linux: '- Use Ctrl for shortcuts and Super for desktop actions. Check the bindings on this desktop.',
	}
	const first = platform === 'mac'
		? `mac_control (volume, play/pause, next track, dark mode, opening an app or a URL), a URL, the shell,
   or the AppleScript of an app that's scriptable.`
		: 'computer_control when available (volume, playback, appearance, apps and URLs), a URL or the shell.'
	const input = platform === 'mac'
		? `Never click or type through osascript, System Events, JXA, CGEvent or cliclick, and never work out screen positions,
  sizes or scales yourself. Don't use Chrome's AppleScript \`execute javascript\`: Chrome turns it off.`
		: 'Never use shell commands to simulate clicks or keystrokes. Use only the screen tools available here.'
	const check = platform === 'mac'
		? ` Don't run AppleScript
  against an app just to check: it can put a permission prompt on the user's screen.`
		: ''
	return `
# The fastest way to get things done
Every step costs the user a few seconds of waiting, so take as few as you can.
- Sites by URL, not by clicking around: \`${OPEN[platform]} "https://www.youtube.com/results?search_query=<words>"\`, YouTube history
  \`https://www.youtube.com/feed/history\`, Gmail search \`https://mail.google.com/mail/u/0/#search/<words>\`, directions
  \`https://www.google.com/maps/dir/?api=1&destination=<place>\`. URL-encode the words.
${keys[platform]}

# Using the ${COMPUTER[platform]}'s screen
Take the first of these that can do the job:
1. No screen needed: ${first}
2. Inside an app's window or a web page: ui_elements lists its controls with numbers (an open dialog first, then the
   page, then the app's own controls), with headings for context. press, type_into and read_text act on those numbers,
   on any display, with no screenshot. press and type_into answer with the window's new list, so carry on from that
   instead of listing again. Use filter for something specific ("brooklyn|continue watching"), scope "menu" for the
   menu bar (File, View…), scope "browser" for a browser's bookmarks and extensions.
3. What has no controls to list (a video, a canvas, a game, a picture): screenshot with marks: true puts numbered boxes
   on what can be pressed; otherwise take a screenshot and click by the pixel coordinates of that latest screenshot.
- ${input}
- type_into types into the app ui_elements listed (Zen brings it forward first); type and key go to the app in front.
- press and type_into say what changed (the title, the address, a dialog, a checkbox's state). If that's what you
  wanted, it worked: say so. Only when they say nothing changed, take a screenshot to see why.${check}
`
}

export const FAST_PATHS_PROMPT = fastPathsPrompt()

/**
 * Always sent, after ZEN_PROMPT or the user's own Instructions (which replace ZEN_PROMPT), so it can't be
 * edited away: Zen runs without permission prompts, so a mistake must stay undoable.
 */
export function safetyPrompt(platform: Platform = PLATFORM) {
	const forbidden = platform === 'windows' ? 'Remove-Item, ri, del, erase, rd, Clear-RecycleBin, ' : ''
	const recover = {
		mac: `- To delete files or folders, move them to the Trash, where the user can put them back: \`trash <path>…\` (built into macOS 15 and later). If \`trash\` isn't there, use Finder: \`osascript -e 'tell application "Finder" to delete POSIX file "/full/path"'\`. As a last resort, \`mv\` them into ~/.Trash with a unique name.`,
		windows: `- Send files to the Recycle Bin in PowerShell: \`Add-Type -AssemblyName Microsoft.VisualBasic; [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($path, 'OnlyErrorDialogs', 'SendToRecycleBin')\`. Use DeleteDirectory with the same arguments for folders. Use an absolute path. If recycling isn't possible, stop.`,
		linux: `- Move files and folders to the Trash with \`gio trash -- <path>…\`. If that fails, leave them in place. For admin permission use pkexec with a graphical prompt, never a terminal password prompt.`,
	}
	return `
# Keep everything recoverable
- Never delete anything permanently. Don't use ${forbidden}rm, rm -r, rm -rf, rmdir, unlink, shred, srm, \`find -delete\` or \`git clean\`, and never empty the ${BIN[platform]}.
${recover[platform]}
- The same goes for anything else that throws work away: before overwriting a file you didn't create in this task, or running \`git reset --hard\`, \`git checkout -- <path>\` or \`git stash drop\`, keep a copy (stash it, or copy the file aside) unless the user explicitly asked to discard it.
- Temporary files you created yourself during this task, in a temporary folder, may be removed normally.
- If the user explicitly asks for something to be deleted permanently, or the ${BIN[platform]} emptied, confirm once in a short sentence, then do it.
`
}

export const SAFETY_PROMPT = safetyPrompt()
