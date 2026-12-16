// A conversation that went quiet is left behind, and the next request starts a new one: a small prompt answers fast,
// a day's worth of screenshots doesn't. The new one gets a short note of where the old one left off, so "the one
// you mentioned earlier" still makes sense. The old thread stays in the Threads window and can be continued.

import { readFile } from 'node:fs/promises'
import { join } from 'node:path'
import { THREADS_DIR } from './constants'
import { cut } from './utils'

export type Exchange = { request: string; reply: string }

/** How many of the last exchanges travel to the new conversation. */
export const CARRIED_EXCHANGES = 3
const MAX_CHARS = 300

function clipped({ text }: { text: string }): string {
	return cut({ text: text.replace(/\s+/g, ' ').trim(), max: MAX_CHARS })
}

/** How the notes begin that quoted whatever was said, blank lines and all, before notes were kept to a paragraph. */
const QUOTING = ['[Task "', '[The user cut you off', '[The user sent task "']

/** What the user said, without the notes Zen sends ahead of it ("[Task … finished]", attachments): a paragraph each. */
export function spoken({ text }: { text: string }): string {
	const parts = text.split('\n\n').filter((part) => part.trim() !== '')
	while (parts.length > 0 && parts[0]!.trimStart().startsWith('[')) {
		let end = -1
		if (QUOTING.some((start) => parts[0]!.trimStart().startsWith(start))) {
			end = closing({ parts })
			if (end < 0) end = parts.findIndex((part) => part.trimEnd().endsWith(']'))
		} else if (parts[0]!.trimEnd().endsWith(']')) end = 0
		if (end < 0) break // their own words
		parts.splice(0, end + 1)
	}
	return parts.join(' ').trim()
}

/** The paragraph that closes the bracket the first one opens, counting the ones it quotes ("see [1]"), or -1. */
function closing({ parts }: { parts: string[] }): number {
	let depth = 0
	return parts.findIndex((part) => {
		for (const c of part) depth += c === '[' ? 1 : c === ']' ? -1 : 0
		return depth === 0 && part.trimEnd().endsWith(']')
	})
}

/** The last exchanges of a transcript in Claude Code's shape (Zen writes ChatGPT's in the same one). */
export function exchangesOf({ text, count }: { text: string; count: number }): Exchange[] {
	const exchanges: Exchange[] = []
	for (const line of text.split('\n')) {
		if (line.trim() === '') continue
		let entry: any
		try {
			entry = JSON.parse(line)
		} catch {
			continue
		}
		// Claude Code's own lines: a compaction summary, a slash command Zen sent itself (/compact).
		if (entry?.isCompactSummary === true || entry?.isMeta === true) continue
		const content = entry?.message?.content
		if (entry?.type === 'user' && typeof content === 'string') {
			if (content.trimStart().startsWith('<')) continue
			const request = spoken({ text: content })
			if (request !== '') exchanges.push({ request, reply: '' })
		} else if (entry?.type === 'assistant' && Array.isArray(content) && exchanges.length > 0) {
			const texts = content.filter((b: any) => b?.type === 'text' && typeof b.text === 'string').map((b: any) => b.text)
			// The last text before the next request is the answer; earlier ones were narration.
			if (texts.length > 0) exchanges[exchanges.length - 1]!.reply = texts.join(' ')
		}
	}
	return exchanges.filter((e) => e.reply !== '').slice(-count)
}

export async function recentExchanges({ sessionId }: { sessionId: string }): Promise<Exchange[]> {
	if (!/^[A-Za-z0-9_-]{1,64}$/.test(sessionId)) return []
	const text = await readFile(join(THREADS_DIR, `${sessionId}.jsonl`), 'utf8').catch(() => '')
	return exchangesOf({ text, count: CARRIED_EXCHANGES })
}

/** The note sent ahead of the new conversation's first request, or null if there's nothing to carry. */
export function carryOverNote({ exchanges }: { exchanges: Exchange[] }): string | null {
	if (exchanges.length === 0) return null
	const lines = exchanges.map(
		(e) => `User: ${clipped({ text: e.request })}\nYou: ${clipped({ text: e.reply })}`,
	)
	return (
		'[This is a new conversation: the last one went quiet. How it ended, for context only; ' +
		"don't mention it unless the user refers to it:\n" +
		lines.join('\n') +
		']'
	)
}
