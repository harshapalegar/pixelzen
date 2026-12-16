// What each thread sent (SHOW-ME-PLAN §L, the start of the 1.6 ledger): every screenshot, zoom, window shot, Show Zen
// picture, document and dropped file that went to the engine, one line each in ~/.pixelzen/sent.jsonl under the
// thread it went from. The app says what it sent (`sent` on controlResult, say and steer); the brain knows which
// thread that was. The Threads window lists a thread's lines, and deleting the thread removes them.

import { SENT_FILE } from './constants'
import { appendLines } from './files'
import { log, type SentItem } from './protocol'
import { sentSession } from './task-board'

/** One line of sent.jsonl. `job`: the task it went from, when it wasn't the conversation. */
export type SentLine = SentItem & { at: string; sessionId: string; job?: string }

type Pending = { items: SentItem[]; job: string | null; at: string; since: number }

/** How long items wait for a new conversation (or task) to get its id before they're dropped (and logged). */
export const PENDING_MS = 10 * 60 * 1000

/**
 * Files what was sent under its thread. `session` names the thread for the conversation (`job` null) or a task; null
 * while a new one hasn't got its id yet, and then the items wait for it, in order.
 */
export function makeSentLedger({
	session,
	file = SENT_FILE,
	now = () => Date.now(),
	write = ({ lines }: { lines: SentLine[] }) => appendLines({ file, lines }),
}: {
	session: ({ job }: { job: string | null }) => string | null
	file?: string
	now?: () => number
	write?: ({ lines }: { lines: SentLine[] }) => Promise<void>
}) {
	let pending: Pending[] = []
	let writing = Promise.resolve()
	let timer: ReturnType<typeof setInterval> | null = null

	function flush() {
		const lines: SentLine[] = []
		const waiting: Pending[] = []
		for (const entry of pending) {
			const sessionId = session({ job: entry.job })
			if (sessionId == null) {
				if (now() - entry.since < PENDING_MS) waiting.push(entry)
				else log({ msg: `sent: ${entry.items.length} item(s) dropped, no thread for ${entry.job ?? 'the conversation'}` })
				continue
			}
			for (const item of entry.items) {
				lines.push({ at: entry.at, sessionId, ...(entry.job == null ? {} : { job: entry.job }), ...item })
			}
		}
		pending = waiting
		if (pending.length === 0 && timer != null) {
			clearInterval(timer)
			timer = null
		}
		if (lines.length === 0) return writing
		writing = writing
			.then(() => write({ lines }))
			.catch((e) => log({ msg: `sent: couldn't note ${lines.length} item(s): ${e}` }))
		return writing
	}

	return {
		/** The app sent these for `job` (null: the conversation). Filed once its thread is known. */
		record({ items, job }: { items: SentItem[] | undefined; job: string | null }) {
			if (items == null || items.length === 0) return writing
			pending.push({ items, job, at: new Date(now()).toISOString(), since: now() })
			// After this tick: a request that starts a new conversation has replaced the old one by then.
			if (timer == null) {
				timer = setInterval(() => void flush(), 1000)
				timer.unref?.()
			}
			return new Promise<void>((resolve) => setTimeout(() => void flush().then(resolve), 0))
		},
		flush,
		/** Items still waiting for a thread (tests). */
		pendingCount: () => pending.reduce((sum, entry) => sum + entry.items.length, 0),
	}
}

/** The brain's ledger: the conversation's thread is the engine's current one, a task's is its own session. */
export const sentLedger = makeSentLedger({ session: ({ job }) => sentSession({ job }) })
