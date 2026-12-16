// Your turn (FOUNDATION-PLAN §6). A task that needs the user (a sign-in, a verification code, a CAPTCHA, a payment, a
// permission it can't give itself) says what for with `needs_user`, and waits. The app shows a card with Open (the page
// or app where it's done) and Done, says it once, and shows it again, without saying it, after 15, 30 and 45 minutes.
// Done, a message to the task (saying "done" to Zen sends one), or Stop ends the wait. After an hour the task hears
// that the user didn't come back, and ends saying what's left.

/** Where Open on the card goes: a web page (named by its site on the card), or an app. */
export type Destination = { kind: 'page'; url: string; site: string } | { kind: 'app'; name: string }

/** Minutes after which the card is shown again, without being said. */
export const REMINDER_MINUTES = [15, 30, 45]
/** Minutes after which the task stops waiting. */
export const LIMIT_MINUTES = 60

/**
 * Where Open goes, from what the task asked: an http or https page (a bare site like "github.com" is one), or an app
 * by name. Never a file or another kind of link: those are refused, with why.
 */
export function destinationOf({ open }: { open: string | undefined }): { destination: Destination | null } | { refused: string } {
	const text = (open ?? '').trim()
	if (text === '') return { destination: null }
	const refused = `Open can be a web page (http or https) or an app, not "${text}". Call needs_user again with one of those, or without open.`
	if (text.endsWith('.app') && !text.includes('/')) return { destination: { kind: 'app', name: text.slice(0, -4) } }
	const isSite = /^[a-z0-9-]+(\.[a-z0-9-]+)+(:\d+)?([/?#]|$)/i.test(text)
	if (/^[a-z][a-z0-9+.-]*:/i.test(text) || isSite) {
		let url: URL
		try {
			url = new URL(isSite && !/^[a-z][a-z0-9+.-]*:\/\//i.test(text) ? `https://${text}` : text)
		} catch {
			return { refused }
		}
		if ((url.protocol !== 'http:' && url.protocol !== 'https:') || url.hostname === '') return { refused }
		if (url.username !== '' || url.password !== '') return { refused }
		return { destination: { kind: 'page', url: url.href, site: url.host.replace(/^www\./, '') } }
	}
	// A path is a file, however it's written.
	if (/[/\\~]/.test(text)) return { refused }
	return { destination: { kind: 'app', name: text } }
}

/** What the task hears when the wait ends. */
export const ANSWERS = {
	done: ({ what }: { what: string }) =>
		`The user pressed Done: they say they've done it ("${what}"). Check that it worked, then carry on.`,
	message: ({ text }: { text: string }) => `The user answered: "${text}". Carry on with that.`,
	timedOut: ({ what }: { what: string }) =>
		`The user didn't come back within an hour, so stop here. End with one or two short sentences saying what's left for them to do ("${what}"), so they can carry it on later.`,
	stopped: () => 'This task was stopped. Stop here.',
	already: ({ what }: { what: string }) =>
		`You're already waiting for the user ("${what}"). Wait for that answer before asking again.`,
} as const

/** Why a wait ended. */
export type EndReason = 'done' | 'message' | 'timedOut' | 'stopped'

type Wait = {
	id: string
	job: string
	what: string
	timers: ReturnType<typeof setTimeout>[]
	resolve: (text: string) => void
}

/** The tasks waiting for the user: one wait per task. */
export class YourTurn {
	private readonly waits = new Map<string, Wait>()

	constructor(
		private readonly options: {
			/** How long a minute is (shorter in tests). */
			minuteMs: number
			emit: (event: Record<string, unknown>) => void
			log: (msg: string) => void
			/** The task waits for the user, or no longer does: the board counts it like a card that's up. */
			onWaiting: (change: { job: string; isWaiting: boolean }) => void
		},
	) {}

	/** needs_user: the card goes up, and the user's answer (or the hour) comes back as what the task hears. */
	ask({
		job,
		name,
		what,
		destination,
	}: {
		job: string
		name: string
		what: string
		destination: Destination | null
	}): Promise<string> {
		const current = this.waits.get(job)
		if (current != null) return Promise.resolve(ANSWERS.already({ what: current.what }))
		const { minuteMs, emit, log, onWaiting } = this.options
		const id = crypto.randomUUID()
		return new Promise((resolve) => {
			const wait: Wait = { id, job, what, timers: [], resolve }
			this.waits.set(job, wait)
			const card = { type: 'yourTurn', id, job, name, what, ...(destination == null ? {} : { open: destination }) }
			emit({ ...card, isReminder: false, minutes: 0 })
			const where = destination == null ? '' : ` (open ${destination.kind === 'page' ? destination.site : destination.name})`
			log(`your turn: task ${job} waits for the user: ${what}${where}`)
			onWaiting({ job, isWaiting: true })
			for (const minutes of REMINDER_MINUTES) {
				const remind = () => {
					log(`your turn: task ${job} reminded after ${minutes} min`)
					emit({ ...card, isReminder: true, minutes })
				}
				wait.timers.push(setTimeout(remind, minutes * minuteMs))
			}
			const limit = () => this.end({ job, reason: 'timedOut', text: ANSWERS.timedOut({ what }) })
			wait.timers.push(setTimeout(limit, LIMIT_MINUTES * minuteMs))
		})
	}

	/** Done on the card: false when the task wasn't waiting. */
	done({ job }: { job: string }): boolean {
		const what = this.waitingFor({ job })
		return what != null && this.end({ job, reason: 'done', text: ANSWERS.done({ what }) })
	}

	/** A message to the task answers its wait with the user's words: false when it wasn't waiting. */
	message({ job, text }: { job: string; text: string }): boolean {
		return this.end({ job, reason: 'message', text: ANSWERS.message({ text }) })
	}

	/** The task was stopped, or its run ended: its wait ends with it. */
	stop({ job }: { job: string }) {
		this.end({ job, reason: 'stopped', text: ANSWERS.stopped() })
	}

	/** What the task waits for the user to do, if it does. */
	waitingFor({ job }: { job: string }): string | null {
		return this.waits.get(job)?.what ?? null
	}

	private end({ job, reason, text }: { job: string; reason: EndReason; text: string }): boolean {
		const wait = this.waits.get(job)
		if (wait == null) return false
		this.waits.delete(job)
		for (const timer of wait.timers) clearTimeout(timer)
		this.options.emit({ type: 'yourTurnEnded', id: wait.id, job, reason })
		this.options.log(`your turn: task ${job} ${reason === 'timedOut' ? `stopped waiting after ${LIMIT_MINUTES} min` : `ended: ${reason}`}`)
		this.options.onWaiting({ job, isWaiting: false })
		wait.resolve(text)
		return true
	}
}
