// Who may use the mouse and keyboard (docs/zen/FOUNDATION-PLAN.md §4). One task at a time holds them; another task
// that wants them waits its turn, and gets them when the holder ends or has left them alone for IDLE_MS (an action
// under way, however long, isn't leaving them alone). Your own requests (the conversation) never wait: they take the
// screen from a task, which then waits until they're done with it.
//
// Pure: the caller says what time it is and acts on the answer (control.ts polls while a task waits).

/** The conversation's name here: you, talking to Zen. A task is named by its job id. */
export const CONVERSATION = ''

/** How long the holder can leave the mouse and keyboard alone before a task that waits may have them. */
export const IDLE_MS = 20_000

/**
 * How long no other task takes the screen after the user took it back from one. The next in line used to have it at once,
 * moved the pointer under the user's hand, and was paused as well (16 Dec 2026).
 */
export const HANDS_ON_MS = 15_000

export class ScreenLease {
	private holder: string | null = null
	private lastUsedAt = 0
	/** The holder's actions under way: while one is, the screen isn't left alone, however long it takes. */
	private acting = 0
	/** Tasks waiting for the screen, first come first served. */
	private readonly waiting: string[] = []
	/** The user has the mouse: until then, no task but the holder (whom the app refuses) is given the screen. */
	private handsOnUntil = 0

	constructor(private readonly idleMs = IDLE_MS) {}

	/** Who holds it (`CONVERSATION` for you), or null. */
	get owner(): string | null {
		return this.holder
	}

	/** The tasks waiting for it, in order. */
	get queue(): readonly string[] {
		return this.waiting
	}

	/**
	 * May `owner` use the mouse and keyboard now? Yes takes the screen for one action, until `used`; no puts a task in
	 * line, once. The conversation is never told no.
	 */
	request({ owner, now }: { owner: string; now: number }): boolean {
		const isIdle = this.holder != null && this.acting === 0 && now - this.lastUsedAt >= this.idleMs
		const isNext = this.waiting.length === 0 || this.waiting[0] === owner
		const mayTake =
			owner === CONVERSATION ||
			// The holder keeps it, unless it left it alone long enough for a task in line to have it.
			(this.holder === owner && !(isIdle && this.waiting.length > 0)) ||
			((this.holder == null || isIdle) && isNext && now >= this.handsOnUntil)
		if (!mayTake) {
			if (!this.waiting.includes(owner)) this.waiting.push(owner)
			return false
		}
		if (this.holder !== owner) this.acting = 0 // what the one before still has under way is no longer counted
		this.holder = owner
		this.acting += 1
		this.lastUsedAt = now
		this.drop({ owner })
		return true
	}

	/** The user took the mouse or keyboard back: they keep it a while, whoever is next in line. */
	userTook({ now }: { now: number }) {
		this.handsOnUntil = now + HANDS_ON_MS
	}

	/** The user told Zen to go on, or asked for something: the tasks may have the screen again. */
	userGaveBack() {
		this.handsOnUntil = 0
	}

	/** An action of `owner`'s that had the screen is over: the idle time counts from now. */
	used({ owner, now }: { owner: string; now: number }) {
		if (this.holder !== owner) return
		this.acting = Math.max(0, this.acting - 1)
		this.lastUsedAt = now
	}

	/** `owner` is done with the screen (its task ended or was stopped, your turn ended), or stopped waiting for it. */
	release({ owner }: { owner: string }) {
		if (this.holder === owner) {
			this.holder = null
			this.acting = 0
		}
		this.drop({ owner })
	}

	private drop({ owner }: { owner: string }) {
		const index = this.waiting.indexOf(owner)
		if (index >= 0) this.waiting.splice(index, 1)
	}
}
