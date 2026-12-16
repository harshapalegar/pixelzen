// Approvals per task (FOUNDATION-PLAN §6). Your answer on a task's confirm card, Allow or Skip, counts for that task and
// that kind of action until its run ends: a task that trashes 30 files asks once. The conversation, other tasks and the
// task's next run (a follow-up after it finished) ask again. Paying asks every time it's allowed; a task carried on
// after a cut-off asks before every risky step (it may have done it already); a card nobody answered isn't kept.
//
// Also the steps you allowed: a press or typing into a listed control, which the app checks again before doing it (the
// window may have changed while the card waited).

import { type CardAnswer, customPhrase, type Decision, type RiskyAction, type TrustSettings } from './trust'

/** What a card asks about, for keeping its answer: a risky action, one of your own phrases, or a ChatGPT command. */
export type ApprovalKind = RiskyAction | `custom:${string}` | 'command'

/** An answer that's kept: Allow or Skip. */
type Kept = Exclude<CardAnswer, 'unanswered'>

/**
 * The answer a call goes by: given on its card, or kept from an earlier one of the task's (`isKnown`). `isKept`: given
 * now, and kept for the rest of the task.
 */
export type Approval = { answer: CardAnswer; isKnown: boolean; isKept: boolean }

/** What the model hears when the task's earlier Skip covers what it asked. */
export const SKIPPED_BEFORE =
	"The user already tapped Skip for this kind of action in this task, so Zen didn't do it. Don't try it another way; " +
	'carry on without it, or say in one short sentence that you skipped it.'

const CUSTOM = 'custom:'

/** The kind of what `decide` asks about: its risky action, or the phrase of yours it has in it (as you wrote it). */
export function approvalKind({ decision }: { decision: Extract<Decision, { kind: 'ask' }> }): ApprovalKind {
	return decision.action ?? `${CUSTOM}${decision.phrase ?? ''}`
}

/** The risky action a kind is, or null: one of your phrases, or a plain command. */
export function riskyActionOf({ kind }: { kind: ApprovalKind }): RiskyAction | null {
	return kind === 'command' || kind.startsWith(CUSTOM) ? null : (kind as RiskyAction)
}

/** The phrase of yours a kind is, or undefined. */
export function phraseOf({ kind }: { kind: ApprovalKind }): string | undefined {
	return kind.startsWith(CUSTOM) ? kind.slice(CUSTOM.length) : undefined
}

/**
 * The kind of a command or file change Codex asks about: the risky thing it does, when that's one you're asked about
 * (or the task was cut off); else one of your phrases in it; else a plain command, whose answer covers the task's other
 * plain ones. A risky command is never covered by an answer about a plain one.
 */
export function commandKind({
	risky,
	text,
	settings,
	isResuming,
}: {
	risky: RiskyAction | null
	text: string
	settings: TrustSettings
	isResuming: boolean
}): ApprovalKind {
	if (risky != null && (isResuming || settings.alwaysAsk.includes(risky))) return risky
	const phrase = customPhrase({ text, settings })
	return phrase != null ? `${CUSTOM}${phrase}` : 'command'
}

/** Whether an answer counts for the rest of the task: not an unanswered card, an Allow to pay, or a carried-on task's. */
export function isKept({
	kind,
	answer,
	isResuming,
}: {
	kind: ApprovalKind
	answer: CardAnswer
	isResuming: boolean
}): boolean {
	if (answer === 'unanswered' || isResuming) return false
	return !(kind === 'payments' && answer === 'allowed')
}

/**
 * The log line for a call that asked, which a harness can wait for: `trust: Bash allowed by the user (task t1,
 * moveToTrash, kept)`, `trust: Bash skipped: task t1 already skipped moveToTrash`.
 */
export function trustLine({
	tool,
	job,
	kind,
	approval,
}: {
	tool: string
	job: string | null
	kind: ApprovalKind
	approval: Approval
}): string {
	const { answer, isKnown, isKept } = approval
	const verb = answer === 'allowed' ? 'allowed' : 'skipped'
	if (isKnown) return `trust: ${tool} ${verb}: task ${job} already ${verb} ${kind}`
	const who = answer === 'unanswered' ? 'as nobody answered' : 'by the user'
	return `trust: ${tool} ${verb} ${who}${job == null ? '' : ` (task ${job}, ${kind}${isKept ? ', kept' : ''})`}`
}

const SCREEN = 'mcp__zen__'

/**
 * A step the app checks again once it's allowed: a press or typing into a listed control, by its number (and what's
 * typed). Null for any other step, which has no listed control to check.
 */
export function checkedStep({ tool, args }: { tool: string; args: unknown }): string | null {
	const name = tool.startsWith(SCREEN) ? tool.slice(SCREEN.length) : tool
	if (name !== 'press' && name !== 'type_into') return null
	const given = (args ?? {}) as Record<string, unknown>
	const element = typeof given.element === 'string' ? Number(given.element.trim()) : given.element
	if (typeof element !== 'number' || !Number.isInteger(element)) return null
	return name === 'press' ? `press ${element}` : `type_into ${element} ${typeof given.text === 'string' ? given.text : ''}`
}

/** What each task answered, the cards up now, and the steps allowed but not yet done. */
export class TaskApprovals {
	/** An allowed step is carried out straight after its card; one that never was is let go of after this long. */
	static readonly STEP_MS = 60_000

	/** Per task, the answers kept, by kind. */
	private readonly kept = new Map<string, Map<ApprovalKind, Kept>>()
	/** The cards up now whose answer would be kept, by task and kind: another call of that kind waits for it. */
	private readonly asking = new Map<string, Promise<CardAnswer>>()
	/** Allowed steps not yet carried out, by task (or the conversation) and step: when each was allowed. */
	private readonly steps = new Map<string, number>()

	/** The answer this task already gave for this kind, if it's kept. */
	known({ job, kind }: { job: string; kind: ApprovalKind }): Kept | null {
		return this.kept.get(job)?.get(kind) ?? null
	}

	/**
	 * Whether a call that asks goes ahead: by the task's kept answer for its kind, or by its card (`show`). While a card
	 * of the same task and kind is up, another call waits for its answer rather than showing a second card. The
	 * conversation (`job` null) and a carried-on task always show the card and keep nothing.
	 */
	async approve({
		job,
		kind,
		isResuming,
		show,
	}: {
		job: string | null
		kind: ApprovalKind
		isResuming: boolean
		show: () => Promise<CardAnswer>
	}): Promise<Approval> {
		if (job == null || isResuming) return { answer: await show(), isKnown: false, isKept: false }
		const key = `${job}\n${kind}`
		for (;;) {
			const known = this.known({ job, kind })
			if (known != null) return { answer: known, isKnown: true, isKept: false }
			const up = this.asking.get(key)
			if (up == null) break
			// Nobody answered that one: nobody is there to answer this one either. An Allow to pay asks again.
			if ((await up) === 'unanswered') return { answer: 'unanswered', isKnown: false, isKept: false }
		}
		const card = show()
		this.asking.set(key, card)
		try {
			const answer = await card
			if (answer === 'unanswered' || !isKept({ kind, answer, isResuming })) return { answer, isKnown: false, isKept: false }
			const answers = this.kept.get(job) ?? new Map<ApprovalKind, Kept>()
			answers.set(kind, answer)
			this.kept.set(job, answers)
			return { answer, isKnown: false, isKept: true }
		} finally {
			if (this.asking.get(key) === card) this.asking.delete(key)
		}
	}

	/** The task's run ended (it finished, or was stopped): what it was told is forgotten, and its steps let go of. */
	forget({ job }: { job: string }) {
		this.kept.delete(job)
		for (const key of [...this.steps.keys()]) if (key.startsWith(`${job}\n`)) this.steps.delete(key)
	}

	/** A step was allowed (`checkedStep`): the call that carries it out is checked again by the app. */
	noteStep({ job, step, now }: { job: string | null; step: string; now: number }) {
		for (const [key, at] of [...this.steps]) if (now - at > TaskApprovals.STEP_MS) this.steps.delete(key)
		this.steps.set(`${job ?? ''}\n${step}`, now)
	}

	/** Whether this step was allowed lately; once only, as it's carried out now. */
	takeStep({ job, step, now }: { job: string | null; step: string; now: number }): boolean {
		const key = `${job ?? ''}\n${step}`
		const at = this.steps.get(key)
		this.steps.delete(key)
		return at != null && now - at <= TaskApprovals.STEP_MS
	}
}

/** The brain's own: Claude's trust check, ChatGPT's requests and the screen tools share it. */
export const approvals = new TaskApprovals()
