// Your turn (FOUNDATION-PLAN §6): where Open goes, and a task's wait for the user, on a short clock.
import { describe, expect, test } from 'bun:test'
import { ANSWERS, destinationOf, LIMIT_MINUTES, REMINDER_MINUTES, YourTurn } from './your-turn'

type Event = Record<string, any>

describe('where Open goes', () => {
	const page = (open: string) => destinationOf({ open })

	test('a web page, with or without https:// in front, is named by its site', () => {
		expect(page('github.com')).toEqual({ destination: { kind: 'page', url: 'https://github.com/', site: 'github.com' } })
		expect(page('github.com/login')).toEqual({
			destination: { kind: 'page', url: 'https://github.com/login', site: 'github.com' },
		})
		expect(page('https://www.amazon.com/gp/cart?ref=x')).toEqual({
			destination: { kind: 'page', url: 'https://www.amazon.com/gp/cart?ref=x', site: 'amazon.com' },
		})
		expect(page('  http://localhost:8123/sign-in  ')).toEqual({
			destination: { kind: 'page', url: 'http://localhost:8123/sign-in', site: 'localhost:8123' },
		})
		expect(page('accounts.google.com:443/signin')).toEqual({
			destination: { kind: 'page', url: 'https://accounts.google.com/signin', site: 'accounts.google.com' },
		})
	})

	test('an app, by name, with or without .app', () => {
		expect(page('Safari.app')).toEqual({ destination: { kind: 'app', name: 'Safari' } })
		expect(page('System Settings')).toEqual({ destination: { kind: 'app', name: 'System Settings' } })
		expect(page('1Password')).toEqual({ destination: { kind: 'app', name: '1Password' } })
		expect(page('Messages')).toEqual({ destination: { kind: 'app', name: 'Messages' } })
	})

	test('nothing given is no Open button', () => {
		expect(destinationOf({ open: undefined })).toEqual({ destination: null })
		expect(page('')).toEqual({ destination: null })
		expect(page('   ')).toEqual({ destination: null })
	})

	test('a file, a path, another kind of link or a page with a login in it is refused, saying what can be', () => {
		for (const open of [
			'file:///etc/passwd',
			'/Applications/Utilities/Terminal.app',
			'~/Downloads/invoice.pdf',
			'Desktop/notes.txt',
			'C:\\secret.txt',
			'javascript:alert(1)',
			'mailto:someone@example.com',
			'x-apple.systempreferences:com.apple.preference.security',
			'ftp://example.com/file',
			'https://user:secret@example.com/',
			'http://',
		]) {
			const given = page(open)
			expect('refused' in given ? given.refused : null).toBe(
				`Open can be a web page (http or https) or an app, not "${open}". Call needs_user again with one of those, or without open.`,
			)
		}
	})
})

/** A YourTurn whose minutes are `minuteMs` long, and all it said and did. */
function makeTurns({ minuteMs }: { minuteMs: number }) {
	const events: Event[] = []
	const logs: string[] = []
	const waiting: [string, boolean][] = []
	const turns = new YourTurn({
		minuteMs,
		emit: (event) => events.push(event),
		log: (msg) => logs.push(msg),
		onWaiting: ({ job, isWaiting }) => waiting.push([job, isWaiting]),
	})
	return { turns, events, logs, waiting }
}

const signIn = { kind: 'page' as const, url: 'https://github.com/login', site: 'github.com' }

describe('waiting for the user', () => {
	test('the card goes up once, Done ends the wait, and the task hears that the user says they did it', async () => {
		const { turns, events, logs, waiting } = makeTurns({ minuteMs: 60_000 })
		const answer = turns.ask({ job: 't1', name: 'Release', what: 'Sign in to GitHub', destination: signIn })
		expect(events).toHaveLength(1)
		const card = events[0]!
		expect(card).toMatchObject({
			type: 'yourTurn',
			job: 't1',
			name: 'Release',
			what: 'Sign in to GitHub',
			open: signIn,
			isReminder: false,
			minutes: 0,
		})
		expect(turns.waitingFor({ job: 't1' })).toBe('Sign in to GitHub')
		expect(waiting).toEqual([['t1', true]])
		expect(turns.done({ job: 't1' })).toBe(true)
		expect(await answer).toBe(ANSWERS.done({ what: 'Sign in to GitHub' }))
		expect(events[1]).toEqual({ type: 'yourTurnEnded', id: card.id, job: 't1', reason: 'done' })
		expect(waiting).toEqual([
			['t1', true],
			['t1', false],
		])
		expect(logs).toEqual(['your turn: task t1 waits for the user: Sign in to GitHub (open github.com)', 'your turn: task t1 ended: done'])
		// Pressed twice, or for a task that isn't waiting: nothing happens.
		expect(turns.done({ job: 't1' })).toBe(false)
		expect(turns.waitingFor({ job: 't1' })).toBeNull()
		expect(events).toHaveLength(2)
	})

	test('a card without Open has none; an app is named on it', async () => {
		const { turns, events } = makeTurns({ minuteMs: 60_000 })
		void turns.ask({ job: 't1', name: 'A', what: 'Solve the CAPTCHA', destination: null })
		void turns.ask({ job: 't2', name: 'B', what: 'Approve it', destination: { kind: 'app', name: 'Messages' } })
		expect('open' in events[0]!).toBe(false)
		expect(events[1]!.open).toEqual({ kind: 'app', name: 'Messages' })
		turns.stop({ job: 't1' })
		turns.stop({ job: 't2' })
	})

	test('a message to the task is its answer, word for word', async () => {
		const { turns, events } = makeTurns({ minuteMs: 60_000 })
		const answer = turns.ask({ job: 't1', name: 'Code', what: 'Read me the code', destination: null })
		expect(turns.message({ job: 't1', text: 'It is 482 913' })).toBe(true)
		expect(await answer).toBe(ANSWERS.message({ text: 'It is 482 913' }))
		expect(events.at(-1)).toMatchObject({ type: 'yourTurnEnded', reason: 'message' })
		// Not waiting any more: the next message is a message, not an answer.
		expect(turns.message({ job: 't1', text: 'And another thing' })).toBe(false)
	})

	test('stopping the task ends its wait, and no reminder comes after', async () => {
		const { turns, events, waiting } = makeTurns({ minuteMs: 2 })
		const answer = turns.ask({ job: 't1', name: 'Wall', what: 'Sign in', destination: null })
		turns.stop({ job: 't1' })
		expect(await answer).toBe(ANSWERS.stopped())
		await Bun.sleep(LIMIT_MINUTES * 2 + 60)
		expect(events.map((e) => [e.type, e.reason ?? e.minutes])).toEqual([
			['yourTurn', 0],
			['yourTurnEnded', 'stopped'],
		])
		expect(waiting.at(-1)).toEqual(['t1', false])
		// Stopping one that isn't waiting changes nothing.
		turns.stop({ job: 't1' })
		expect(events).toHaveLength(2)
	})

	test('it is shown again, unsaid, at 15, 30 and 45 minutes; after an hour the task stops waiting', async () => {
		const { turns, events, logs, waiting } = makeTurns({ minuteMs: 5 })
		const answer = await turns.ask({ job: 't1', name: 'Pay', what: 'Pay the invoice', destination: null })
		expect(answer).toBe(ANSWERS.timedOut({ what: 'Pay the invoice' }))
		const id = events[0]!.id
		expect(events.map((e) => [e.type, e.id, e.isReminder ?? null, e.minutes ?? e.reason])).toEqual([
			['yourTurn', id, false, 0],
			...REMINDER_MINUTES.map((minutes) => ['yourTurn', id, true, minutes]),
			['yourTurnEnded', id, null, 'timedOut'],
		])
		expect(logs.slice(1)).toEqual([
			'your turn: task t1 reminded after 15 min',
			'your turn: task t1 reminded after 30 min',
			'your turn: task t1 reminded after 45 min',
			'your turn: task t1 stopped waiting after 60 min',
		])
		expect(waiting).toEqual([
			['t1', true],
			['t1', false],
		])
		// Done after the hour is too late: nothing happens.
		expect(turns.done({ job: 't1' })).toBe(false)
	})

	test('a task waits for one thing at a time; tasks wait each for their own', async () => {
		const { turns, events } = makeTurns({ minuteMs: 60_000 })
		const first = turns.ask({ job: 't1', name: 'A', what: 'Sign in to GitHub', destination: null })
		expect(await turns.ask({ job: 't1', name: 'A', what: 'Sign in to Google', destination: null })).toBe(
			ANSWERS.already({ what: 'Sign in to GitHub' }),
		)
		const other = turns.ask({ job: 't2', name: 'B', what: 'Approve the payment', destination: null })
		expect(events.filter((e) => e.type === 'yourTurn').map((e) => e.job)).toEqual(['t1', 't2'])
		expect(events[0]!.id).not.toBe(events[1]!.id)
		turns.done({ job: 't2' })
		expect(await other).toBe(ANSWERS.done({ what: 'Approve the payment' }))
		expect(turns.waitingFor({ job: 't1' })).toBe('Sign in to GitHub')
		turns.message({ job: 't1', text: 'done' })
		expect(await first).toBe(ANSWERS.message({ text: 'done' }))
	})
})
