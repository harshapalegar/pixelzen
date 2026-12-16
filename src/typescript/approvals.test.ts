// Approvals per task (FOUNDATION-PLAN §6): one answer on a task's card is the last for that kind of action in that
// task, except paying and a carried-on task; the conversation, other tasks and the next run ask again.
import { describe, expect, test } from 'bun:test'
import {
	type Approval,
	approvalKind,
	checkedStep,
	commandKind,
	isKept,
	phraseOf,
	riskyActionOf,
	TaskApprovals,
	trustLine,
} from './approvals'
import { type CardAnswer, trustFromEnv } from './trust'

/** A card that's answered when the test says, counted. */
class Cards {
	shown = 0
	private answers: ((answer: CardAnswer) => void)[] = []

	show = () => {
		this.shown += 1
		return new Promise<CardAnswer>((resolve) => this.answers.push(resolve))
	}

	/** Answers the oldest card still up. */
	answer(answer: CardAnswer) {
		this.answers.shift()?.(answer)
	}
}

/** Cards answered straight away, counted. */
class Answered {
	shown = 0
	constructor(private readonly answer: CardAnswer) {}

	show = () => {
		this.shown += 1
		return Promise.resolve(this.answer)
	}
}
const answered = (answer: CardAnswer) => new Answered(answer)

describe('what kind of action a card asks about', () => {
	const settings = trustFromEnv({ env: { ZEN_TRUST_ASK: 'moveToTrash,payments', ZEN_TRUST_CUSTOM: '["Invoice"]' } })

	test("Zen's rules name it: a risky action, or one of your phrases as you wrote it", () => {
		expect(approvalKind({ decision: { kind: 'ask', action: 'moveToTrash' } })).toBe('moveToTrash')
		expect(approvalKind({ decision: { kind: 'ask', action: null, phrase: 'Invoice' } })).toBe('custom:Invoice')
		expect(riskyActionOf({ kind: 'moveToTrash' })).toBe('moveToTrash')
		expect(riskyActionOf({ kind: 'custom:Invoice' })).toBeNull()
		expect(riskyActionOf({ kind: 'command' })).toBeNull()
		expect(phraseOf({ kind: 'custom:Invoice' })).toBe('Invoice')
		expect(phraseOf({ kind: 'command' })).toBeUndefined()
	})

	test('a ChatGPT command is its risky action only when you are asked about it; a plain one never covers a risky one', () => {
		const kind = (risky: Parameters<typeof commandKind>[0]['risky'], text = 'ls', isResuming = false) =>
			commandKind({ risky, text, settings, isResuming })
		expect(kind('moveToTrash', 'rm a')).toBe('moveToTrash')
		expect(kind(null, 'touch a')).toBe('command')
		// Not on your list: as plain as any other command.
		expect(kind('sudo', 'sudo ls')).toBe('command')
		// Carried on after a cut-off, anything risky is its own kind.
		expect(kind('sudo', 'sudo ls', true)).toBe('sudo')
		expect(kind(null, 'open ~/invoice-12.pdf')).toBe('custom:Invoice')
	})

	test('what is kept: Allow and Skip, but not an Allow to pay, a carried-on task, or a card nobody answered', () => {
		expect(isKept({ kind: 'moveToTrash', answer: 'allowed', isResuming: false })).toBeTrue()
		expect(isKept({ kind: 'moveToTrash', answer: 'skipped', isResuming: false })).toBeTrue()
		expect(isKept({ kind: 'payments', answer: 'skipped', isResuming: false })).toBeTrue()
		expect(isKept({ kind: 'payments', answer: 'allowed', isResuming: false })).toBeFalse()
		expect(isKept({ kind: 'moveToTrash', answer: 'allowed', isResuming: true })).toBeFalse()
		expect(isKept({ kind: 'command', answer: 'unanswered', isResuming: false })).toBeFalse()
	})
})

describe('a task asks once for each kind of action', () => {
	const ask = ({
		approvals,
		job,
		kind = 'moveToTrash',
		isResuming = false,
		cards,
	}: {
		approvals: TaskApprovals
		job: string | null
		kind?: Parameters<TaskApprovals['approve']>[0]['kind']
		isResuming?: boolean
		cards: { show: () => Promise<CardAnswer> }
	}) => approvals.approve({ job, kind, isResuming, show: cards.show })

	test('an Allow, then a Skip, each count for the rest of the task, for that kind only', async () => {
		const approvals = new TaskApprovals()
		const allow = answered('allowed')
		expect(await ask({ approvals, job: 't1', cards: allow })).toEqual({ answer: 'allowed', isKnown: false, isKept: true })
		expect(await ask({ approvals, job: 't1', cards: allow })).toEqual({ answer: 'allowed', isKnown: true, isKept: false })
		expect(allow.shown).toBe(1)
		const skip = answered('skipped')
		expect(await ask({ approvals, job: 't1', kind: 'email', cards: skip })).toMatchObject({ answer: 'skipped', isKept: true })
		expect(await ask({ approvals, job: 't1', kind: 'email', cards: skip })).toMatchObject({ answer: 'skipped', isKnown: true })
		expect(skip.shown).toBe(1)
		expect(approvals.known({ job: 't1', kind: 'moveToTrash' })).toBe('allowed')
		expect(approvals.known({ job: 't1', kind: 'email' })).toBe('skipped')
		expect(approvals.known({ job: 't1', kind: 'sendMessages' })).toBeNull()
	})

	test('another task, another kind, and the conversation ask again', async () => {
		const approvals = new TaskApprovals()
		const cards = answered('allowed')
		await ask({ approvals, job: 't1', cards })
		await ask({ approvals, job: 't2', cards })
		await ask({ approvals, job: 't1', kind: 'custom:Invoice', cards })
		await ask({ approvals, job: null, cards })
		await ask({ approvals, job: null, cards })
		expect(cards.shown).toBe(5)
		expect(await ask({ approvals, job: 't2', cards })).toMatchObject({ isKnown: true })
	})

	test("the task's next run asks again: its answers go when its run ends", async () => {
		const approvals = new TaskApprovals()
		const cards = answered('skipped')
		await ask({ approvals, job: 't1', cards })
		await ask({ approvals, job: 't2', cards })
		approvals.forget({ job: 't1' })
		await ask({ approvals, job: 't1', cards })
		expect(cards.shown).toBe(3)
		expect(approvals.known({ job: 't2', kind: 'moveToTrash' })).toBe('skipped')
	})

	test('paying asks every time it is allowed, and a Skip to pay is kept', async () => {
		const approvals = new TaskApprovals()
		const allow = answered('allowed')
		await ask({ approvals, job: 't1', kind: 'payments', cards: allow })
		expect(await ask({ approvals, job: 't1', kind: 'payments', cards: allow })).toMatchObject({ isKnown: false })
		expect(allow.shown).toBe(2)
		const skip = answered('skipped')
		await ask({ approvals, job: 't1', kind: 'payments', cards: skip })
		expect(await ask({ approvals, job: 't1', kind: 'payments', cards: skip })).toMatchObject({ isKnown: true })
		expect(skip.shown).toBe(1)
	})

	test('a carried-on task asks before every risky step, and a card nobody answered is asked again', async () => {
		const approvals = new TaskApprovals()
		const allow = answered('allowed')
		await ask({ approvals, job: 't1', isResuming: true, cards: allow })
		await ask({ approvals, job: 't1', isResuming: true, cards: allow })
		expect(allow.shown).toBe(2)
		expect(approvals.known({ job: 't1', kind: 'moveToTrash' })).toBeNull()
		const nobody = answered('unanswered')
		expect(await ask({ approvals, job: 't2', cards: nobody })).toEqual({ answer: 'unanswered', isKnown: false, isKept: false })
		await ask({ approvals, job: 't2', cards: nobody })
		expect(nobody.shown).toBe(2)
	})

	test('calls of one kind made together show one card, and all go by its answer', async () => {
		const approvals = new TaskApprovals()
		const cards = new Cards()
		const calls = [1, 2, 3].map(() => ask({ approvals, job: 't1', cards }))
		const other = ask({ approvals, job: 't1', kind: 'email', cards })
		await Bun.sleep(1)
		expect(cards.shown).toBe(2)
		cards.answer('allowed')
		expect((await Promise.all(calls)).map((c) => c.answer)).toEqual(['allowed', 'allowed', 'allowed'])
		expect((await Promise.all(calls)).map((c) => c.isKnown)).toEqual([false, true, true])
		cards.answer('skipped')
		expect(await other).toMatchObject({ answer: 'skipped', isKnown: false })
	})

	test('nobody answered the card they waited for: none of them goes ahead, and no second card shows', async () => {
		const approvals = new TaskApprovals()
		const cards = new Cards()
		const calls = [1, 2].map(() => ask({ approvals, job: 't1', cards }))
		await Bun.sleep(1)
		cards.answer('unanswered')
		expect((await Promise.all(calls)).map((c) => c.answer)).toEqual(['unanswered', 'unanswered'])
		expect(cards.shown).toBe(1)
	})

	test('an Allow to pay covers only its own call: the one that waited shows its own card', async () => {
		const approvals = new TaskApprovals()
		const cards = new Cards()
		const first = ask({ approvals, job: 't1', kind: 'payments', cards })
		const second = ask({ approvals, job: 't1', kind: 'payments', cards })
		await Bun.sleep(1)
		expect(cards.shown).toBe(1)
		cards.answer('allowed')
		expect(await first).toMatchObject({ answer: 'allowed' })
		await Bun.sleep(1)
		expect(cards.shown).toBe(2)
		cards.answer('skipped')
		expect(await second).toMatchObject({ answer: 'skipped', isKnown: false })
	})

	test('the log line says who answered, and whether the task keeps it', () => {
		const line = (approval: Approval, job: string | null = 't1') => trustLine({ tool: 'Bash', job, kind: 'moveToTrash', approval })
		expect(line({ answer: 'allowed', isKnown: false, isKept: true })).toBe('trust: Bash allowed by the user (task t1, moveToTrash, kept)')
		expect(line({ answer: 'skipped', isKnown: true, isKept: false })).toBe('trust: Bash skipped: task t1 already skipped moveToTrash')
		expect(line({ answer: 'unanswered', isKnown: false, isKept: false })).toBe(
			'trust: Bash skipped as nobody answered (task t1, moveToTrash)',
		)
		expect(line({ answer: 'allowed', isKnown: false, isKept: false }, null)).toBe('trust: Bash allowed by the user')
	})
})

describe('steps you allowed are checked again', () => {
	test('a press or typing into a listed control, by number; nothing else', () => {
		expect(checkedStep({ tool: 'mcp__zen__press', args: { element: 12 } })).toBe('press 12')
		expect(checkedStep({ tool: 'press', args: { name: 'press', element: '12' } })).toBe('press 12')
		expect(checkedStep({ tool: 'mcp__zen__type_into', args: { element: 4, text: 'hi\n' } })).toBe('type_into 4 hi\n')
		expect(checkedStep({ tool: 'mcp__zen__type', args: { text: 'hi' } })).toBeNull()
		expect(checkedStep({ tool: 'mcp__zen__press', args: {} })).toBeNull()
		expect(checkedStep({ tool: 'mcp__zen__press', args: { element: 'two' } })).toBeNull()
		expect(checkedStep({ tool: 'Bash', args: { command: 'rm a' } })).toBeNull()
	})

	test('an allowed step is taken once, by its own task, and only soon after', () => {
		const approvals = new TaskApprovals()
		approvals.noteStep({ job: 't1', step: 'press 3', now: 1000 })
		expect(approvals.takeStep({ job: 't2', step: 'press 3', now: 1001 })).toBeFalse()
		expect(approvals.takeStep({ job: null, step: 'press 3', now: 1001 })).toBeFalse()
		expect(approvals.takeStep({ job: 't1', step: 'press 4', now: 1001 })).toBeFalse()
		expect(approvals.takeStep({ job: 't1', step: 'press 3', now: 1002 })).toBeTrue()
		expect(approvals.takeStep({ job: 't1', step: 'press 3', now: 1003 })).toBeFalse()
		approvals.noteStep({ job: null, step: 'press 5', now: 1000 })
		expect(approvals.takeStep({ job: null, step: 'press 5', now: 1000 + TaskApprovals.STEP_MS + 1 })).toBeFalse()
		approvals.noteStep({ job: 't1', step: 'press 6', now: 2000 })
		approvals.forget({ job: 't1' })
		expect(approvals.takeStep({ job: 't1', step: 'press 6', now: 2001 })).toBeFalse()
	})
})
