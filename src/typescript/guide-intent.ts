import { SCREEN_MODE, TRUST } from './constants'
import { log } from './protocol'
import type { TrustLevel } from './trust'

export type GuideIntent = 'show' | 'act' | 'unclear'

const clauses = /[,;.!?\n]+|\b(?:and|but)\b/g
const filler = /^(?:(?:um+|uh+|hey zen|please|well)\s+)+/
const correction = /^(?:actually|instead|on second thought)\s*\b/
const showStart =
	/^(?:(?:can|could|would) you\s+)?(?:just\s+)?(?:where(?:'s| is| are| do i| can i)|how (?:do|can) i|show me|which\s+(?:one|button|control|setting|switch|toggle)|find the)\b/
const actStart = /^(?:(?:can|could|would) you\s+|you\s+)?(?:please\s+)?(?:just\s+)?(?:turn (?:on|off)|change|set|click|do it)\b/
const openStart = /^(?:(?:can|could|would) you\s+|you\s+)?(?:please\s+)?(?:just\s+)?open\b/

/** Match the start of each clause ("turn on" inside "how do I turn on" is part of a question). Mirrors Swift. */
export function classifyGuideIntent({ text, trust }: { text: string; trust?: TrustLevel }): GuideIntent {
	if (trust === 'readOnly') return 'show'
	const said = text.toLowerCase().replaceAll('’', "'")
	const found = new Set<GuideIntent>()
	let start = 0
	const read = (raw: string, joinsWithAnd: boolean) => {
		const clause = raw.trim().replace(filler, '')
		const corrected = clause.replace(correction, '').trim()
		const rest = corrected.replace(filler, '')
		const intent = showStart.test(rest) ? 'show' : actStart.test(rest) || (joinsWithAnd && openStart.test(rest)) ? 'act' : null
		if (intent == null) return
		if (corrected !== clause) found.clear()
		found.add(intent)
	}
	for (const match of said.matchAll(clauses)) {
		read(said.slice(start, match.index), match[0] === 'and')
		start = match.index + match[0].length
	}
	read(said.slice(start), false)
	return found.size === 1 ? (found.values().next().value ?? 'unclear') : 'unclear'
}

export const GUIDE_INTENT_LINES: Record<GuideIntent, string> = {
	show: "Intent: show (point, don't act)",
	act: 'Intent: act',
	unclear: 'Intent: unclear (ask "Want me to do it, or show you?")',
}

export const GUIDE_INTENT_PROMPT =
	"For a screen request, follow its Intent line. For show, use point_at and explain where to click; don't act on the " +
	"screen. Prefer a number from ui_elements or a marked screenshot. Use screenshot coordinates when there is no " +
	'accessibility target. If more than one control fits, ask which one. For act, do what the user asked, subject to ' +
	'their trust settings. For an unclear screen request, ask "Want me to do it, or show you?" before acting or pointing. ' +
	'For System Settings, open_settings_pane first, then point_at. For a menu command, list with scope menu and point at the item. ' +
	'For a task of several steps, call guide_steps with the plan, then point_at each step as you get there, re-reading the screen each time; if the app looks different, adapt. ' +
	'Answer ordinary questions normally.'

/**
 * The note that goes before a request (SHOW-ME-PLAN §1): its Intent line when it clearly asks to be shown or to have
 * something done. Unclear requests get none, so "what time is it" isn't met with "do it, or show you?"; the system
 * prompt says to ask when a screen request is unclear. With "Just show me" on, anything that asks to act is shown.
 */
export function guideNotes({ text, screen, trust }: { text: string; screen: 'auto' | 'off'; trust?: TrustLevel }): string[] {
	if (screen === 'off') return []
	const intent = classifyGuideIntent({ text })
	if (intent === 'unclear') return []
	const shown = trust === 'readOnly' ? 'show' : intent
	return [`[Zen request guidance: ${GUIDE_INTENT_LINES[shown]}]`]
}

/** `guideNotes` for this brain's settings, with its log line. */
export function requestGuide(text: string): string[] {
	const notes = guideNotes({ text, screen: SCREEN_MODE, trust: TRUST })
	const [note] = notes
	if (note != null) log({ msg: `guide: intent ${note.includes('Intent: act') ? 'act' : 'show'}` })
	return notes
}

/** The system prompt's guidance on showing and doing, or nothing with screen access off. */
export function guidePrompt(): string {
	return SCREEN_MODE === 'off' ? '' : `\n\n${GUIDE_INTENT_PROMPT}\n\n`
}
