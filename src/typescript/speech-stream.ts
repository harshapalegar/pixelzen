// Streamed reply text, cut into sentences the app can start speaking before the reply is finished.
//
// A run of text is everything the model writes between two tool calls. A run followed by a tool call was narration
// ("Opening YouTube…"); the run after the last tool call is the answer. The app speaks sentences as they complete,
// so narration is heard as a progress line, at most one every NARRATION_GAP_MS. When the turn's result arrives,
// `unspoken` says what of it the app hasn't been given yet, so nothing is said twice.

import { oneParagraph } from './utils'

/** A narration line is spoken at most this often; runs closer together wait for the result. */
export const NARRATION_GAP_MS = 5000

/**
 * Where the reply's first clause ends: at a comma once there are enough words to say ("Flights to Bangalore start at
 * 4,200 rupees, …"), so Zen starts talking before a long first sentence is finished. Null if there's none yet.
 */
export function clauseEnd({ text }: { text: string }): number | null {
	const comma = /[,;:—–]\s+/g
	for (let match = comma.exec(text); match != null; match = comma.exec(text)) {
		const before = text.slice(0, match.index)
		if (before.trim().split(/\s+/).length >= MIN_CLAUSE_WORDS && before.length >= MIN_CLAUSE_CHARS) {
			return match.index + match[0].length
		}
	}
	return null
}
const MIN_CLAUSE_WORDS = 5
const MIN_CLAUSE_CHARS = 25

/** Where the first complete sentence in `text` ends (after its trailing space), or null if none has yet. */
export function sentenceEnd({ text }: { text: string }): number | null {
	// . ! ? … (closing quotes or brackets allowed) followed by whitespace, or a line break.
	const end = /[.!?…]+["'”’)\]]*\s+|\n+/g
	for (let match = end.exec(text); match != null; match = end.exec(text)) {
		const after = match.index + match[0].length
		if (match[0].includes('\n') || !isShortened({ text, stop: match.index, next: text[after] })) return after
	}
	return null
}

/**
 * The full stop at `stop` only shortens a word or numbers an item: "Rs. 4,200", "Dr. Rao" and "1. Open Settings" were
 * said in two pieces, with a pause between. `next`: what follows, if it has come yet.
 */
function isShortened({ text, stop, next }: { text: string; stop: number; next?: string }): boolean {
	const before = text.slice(0, stop + 1)
	if (/(?:^|\s|\()(?:e\.g|i\.e|vs|approx|Mr|Mrs|Ms|Dr|Prof|[A-Z])\.$/.test(before)) return true
	if (/(?:^|\n)\s*\d{1,2}\.$/.test(before)) return true
	// "No." and "Rs." on their own can end a sentence.
	return /(?:^|\s|\()(?:Rs|No|Nos)\.$/.test(before) && (next == null || /\d/.test(next))
}

function normalized({ text }: { text: string }): string {
	return text.replace(/\s+/g, ' ').trim()
}

export class SentenceStream {
	/** Streamed text not yet handed out (an unfinished sentence). */
	private pending = ''
	/** Text of the current run already handed out as sentences. */
	private given = ''
	/** The turn went to a task, or isn't for the user: nothing more is handed out. */
	private isHeld = false
	/** A run starting this soon after spoken narration waits (its text is kept, and handed out once it may). */
	private quietUntil = 0
	/** Anything was handed out this turn. */
	hasGiven = false

	constructor(private readonly now: () => number = Date.now) {}

	/** Adds streamed text; returns the sentences it completed. */
	push({ text }: { text: string }): string[] {
		this.pending += text
		if (this.isHeld || this.now() < this.quietUntil) return []
		const sentences: string[] = []
		for (;;) {
			// The very first piece may be a clause: the sooner Zen starts, the shorter the wait.
			const end =
				sentenceEnd({ text: this.pending }) ??
				(!this.hasGiven && sentences.length === 0 ? clauseEnd({ text: this.pending }) : null)
			if (end == null) break
			const raw = this.pending.slice(0, end)
			this.pending = this.pending.slice(end)
			this.given += raw
			const sentence = raw.trim()
			if (sentence !== '') sentences.push(sentence)
		}
		if (sentences.length > 0) this.hasGiven = true
		return sentences
	}

	/**
	 * A tool call started: the run so far was narration. The next run starts clean, and is held if this one was
	 * spoken less than NARRATION_GAP_MS ago.
	 */
	toolStarted() {
		if (this.given.trim() !== '') this.quietUntil = this.now() + NARRATION_GAP_MS
		this.given = ''
		this.pending = ''
	}

	/** Nothing more is handed out this turn (it went to a task, or isn't for the user). */
	hold() {
		this.isHeld = true
	}

	/** What of the turn's final answer hasn't been handed out: all of it, unless it continues the current run. */
	unspoken({ result }: { result: string }): string {
		const given = normalized({ text: this.given })
		const full = normalized({ text: result })
		if (given === '' || !full.startsWith(given)) return result
		return full.slice(given.length).trim()
	}

	/** A new turn. */
	reset() {
		this.pending = ''
		this.given = ''
		this.isHeld = false
		this.hasGiven = false
		this.quietUntil = 0
	}
}

/** Sent ahead of a request that cut Zen off mid-reply, so the model answers again with the change. */
export function interruptionNote({ heard, unheard }: { heard: string; unheard: string }): string {
	const said = heard.trim() === '' ? 'They heard none of it.' : `They heard: "${oneParagraph({ text: heard })}".`
	const rest = unheard.trim() === '' ? '' : ` They didn't hear: "${oneParagraph({ text: unheard })}".`
	return (
		`[The user cut you off while you were answering. ${said}${rest} Take what they say now as a correction or a ` +
		"new direction for that answer and give the updated answer. Don't apologize or repeat what they already heard.]"
	)
}

/** Sent ahead of words added while a request is still being worked on. */
export const STEER_NOTE = '[Added by the user while you were working on their last request: take it into account.]'

/**
 * Text meant for the user, without what only a chat window would render: Codex's `::name{…}` directives (its own
 * browser plugin's `::browser-complete{title="…"}` reached the voice), OpenAI's hidden citation markers, and a run of
 * source links at the end of a reply ("[Trip.com](https://…) · [ixigo](https://…)" was read out as "Trip.com ixigo").
 */
export function forTheUser({ text }: { text: string }): string {
	let t = text.replace(/\uE200[^\uE201]*\uE201/g, '').replace(/[\uE200-\uE2FF]/g, '')
	t = t.replace(/\bcite(?:turn\d+\w+?\d+)+/g, '')
	t = t.replace(/(^|\s)::[a-z][\w-]*\{[^}\n]*\}/g, '$1')
	const sources = /(?:\s*(?:(?:[·•,|;]|\bSources?:)\s*)?\[[^\]\n]+\]\([^)\s]+\))+\s*$/
	const trimmed = t.replace(sources, '')
	if (trimmed.trim() !== '') t = trimmed
	return t.replace(/[ \t]+\n/g, '\n').replace(/[ \t]{2,}/g, ' ').trim()
}

