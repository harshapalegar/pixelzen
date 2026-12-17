// The quick lane: chat and short questions get a reply at low effort, work keeps the effort set in Settings.
// A quick turn can still use tools; it only thinks less first. So when in doubt, it's work.

import { PLATFORM, type Platform } from './platform'

const SYSTEM_WORDS = {
	mac: new Set<string>(),
	windows: new Set(['explorer', 'taskbar', 'recycle', 'powershell', 'edge', 'win']),
	linux: new Set(['linux', 'gnome', 'kde', 'wayland', 'x11', 'systemd']),
}

/** Words that ask Zen to do something on the Mac or look at something: the request is work. */
const ACTION_WORDS = new Set(
	(
		'open close launch quit play pause skip send reply email mail message text call post tweet share upload ' +
		'download install uninstall find search look check show read summarize summarise move copy paste rename ' +
		'delete remove trash clean organize organise sort create make write draft edit change update fix build ' +
		'deploy run start stop restart schedule remind book buy order pay fill sign log click type scroll record ' +
		'screenshot save export import print set turn switch enable disable connect disconnect research compare ' +
		'analyze analyse plan list add go navigate visit watch listen convert translate'
	).split(' '),
)

/** Things only the Mac or the screen can answer. */
const COMPUTER_WORDS = new Set(
	(
		'this here screen page tab tabs window windows file files folder folders desktop downloads documents ' +
		'email emails inbox calendar meeting meetings chrome safari browser youtube spotify music finder app apps ' +
		'notes slack whatsapp twitter x github terminal code project repo mac computer battery wifi bluetooth volume ' +
		'brightness'
	).split(' '),
)

const MAX_QUICK_WORDS = 14

/** How the app's note on what was on screen begins (`ContextPack.opening`, context-pack.swift). */
export const SCREEN_NOTE_OPENING = '[On screen when the user spoke'

/**
 * The request without the app's note on what was on screen as the user spoke. The note comes with nearly every
 * request, so it says nothing about whether this one is chat or work. It's one paragraph (the app never puts a blank
 * line inside it), closed by "]" and a blank line.
 */
export function withoutScreenNote({ text }: { text: string }): string {
	if (!text.startsWith(SCREEN_NOTE_OPENING)) return text
	const end = text.indexOf(']\n\n')
	return end < 0 ? '' : text.slice(end + 3)
}

/** Chat or a short question that needs no work on the Mac. */
export function isQuickRequest({ text: message, platform = PLATFORM }: { text: string; platform?: Platform }): boolean {
	const text = withoutScreenNote({ text: message })
	// Attachments, or anything multi-line, is work.
	if (text.includes('[Attached file:') || text.includes('\n')) return false
	const words = text
		.toLowerCase()
		.replace(/[’']/g, "'")
		.split(/[^a-z0-9']+/)
		.filter((w) => w !== '')
	if (words.length === 0 || words.length > MAX_QUICK_WORDS) return false
	return !words.some((w) => ACTION_WORDS.has(w) || SYSTEM_WORDS[platform].has(w) || COMPUTER_WORDS.has(w.replace(/'s$/, '')))
}
