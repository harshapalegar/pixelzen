// Tasks on Claude, through the real brain, the Agent SDK and Zen's PreToolUse hook (`checkTrust`), with
// Scripts/scripted-claude.ts standing in for Claude Code: no Claude, no network, no quota. Each turn makes the calls its
// `#script` lists. The test plays the app: it answers the confirm cards and Zen's screen actions.
import { afterEach, describe, expect, test } from 'bun:test'
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { createInterface } from 'node:readline'
import { Readable } from 'node:stream'
import { SKIPPED_BEFORE } from './approvals'
import { SKIPPED } from './trust'
import { ANSWERS, REMINDER_MINUTES } from './your-turn'

const SCRIPTED = resolve(import.meta.dir, '..', '..', 'Scripts', 'scripted-claude.ts')

type Event = Record<string, any>
type Trust = 'full' | 'askForRisky' | 'readOnly'

/** A Zen home of its own: the brain's files, Claude Code's (the stand-in's), a temp folder. Never the user's. */
async function makeHome(): Promise<string> {
	const home = await mkdtemp(join(tmpdir(), 'zen-claude-tasks-'))
	for (const folder of ['.pixelzen/threads', '.claude', 'bin', 'tmp', 'files', 'scripted']) {
		await mkdir(join(home, folder), { recursive: true })
	}
	await writeFile(join(home, 'bin', 'claude'), `#!/bin/sh\nexec "${process.execPath}" "${SCRIPTED}" "$@"\n`, { mode: 0o755 })
	return home
}

/**
 * The brain, as the app runs it: what it says is kept in order, Zen's screen actions are answered (`screen`), and each
 * confirm card by `isAllowed` (or left up, for null).
 */
class Brain {
	readonly events: Event[] = []
	readonly child: ReturnType<typeof Bun.spawn>
	screen: (action: Event) => string = () => 'Done.'
	isAllowed: ((card: Event) => boolean | null) | null = null

	constructor({ home, trust, env = {} }: { home: string; trust: Trust; env?: Record<string, string> }) {
		this.child = Bun.spawn([process.execPath, join(import.meta.dir, 'index.ts')], {
			env: {
				...env,
				PATH: process.env.PATH ?? '/usr/bin:/bin',
				HOME: home,
				TMPDIR: join(home, 'tmp'),
				ZEN_ENGINE: 'claude',
				ZEN_TRUST: trust,
				ZEN_SCREEN: 'auto',
				ZEN_CHROME: '0',
				ZEN_CLAUDE_PATH: join(home, 'bin', 'claude'),
				ZEN_CODEX_PATH: '/nonexistent/codex',
				// Claude Code's settings and login, in this home: never the user's.
				CLAUDE_CONFIG_DIR: join(home, '.claude'),
				ZEN_CWD: join(home, 'tmp'),
				ZEN_SCRIPTED_DIR: join(home, 'files'),
				ZEN_SCRIPTED_STATE: join(home, 'scripted'),
			},
			stdin: 'pipe',
			stdout: 'pipe',
			stderr: 'ignore',
		})
		void this.read()
	}

	private async read() {
		for await (const line of createInterface({ input: Readable.fromWeb(this.child.stdout as any) })) {
			let event: Event
			try {
				event = JSON.parse(line)
			} catch {
				continue
			}
			this.events.push(event)
			if (event.type === 'control') {
				const text = this.screen(event.action)
				this.send({ type: 'controlResult', id: event.id, text, isError: false, images: [] })
			}
			if (event.type === 'confirm') {
				const isAllowed = this.isAllowed?.(event) ?? null
				if (isAllowed != null) this.send({ type: 'confirmResult', id: event.id, isAllowed })
			}
		}
	}

	send(command: object) {
		try {
			const stdin = this.child.stdin as import('bun').FileSink
			stdin.write(JSON.stringify(command) + '\n')
			stdin.flush()
		} catch {}
	}

	async until<T>({ find, what, ms = 15_000 }: { find: () => T | null | undefined | false; what: string; ms?: number }) {
		const deadline = Date.now() + ms
		for (;;) {
			const found = find()
			if (found != null && found !== false) return found as T
			if (Date.now() > deadline) throw new Error(`timed out waiting for ${what}`)
			await Bun.sleep(20)
		}
	}

	event({ what, ms, match }: { what: string; ms?: number; match: (e: Event) => boolean }) {
		return this.until({ find: () => this.events.find(match), what, ms })
	}

	cards({ job }: { job: string | null }) {
		return this.events.filter((e) => e.type === 'confirm' && (e.job ?? null) === job)
	}

	logs({ has }: { has: string }) {
		return this.events.filter((e) => e.type === 'log' && String(e.msg).includes(has)).map((e) => String(e.msg))
	}

	async close() {
		try {
			;(this.child.stdin as import('bun').FileSink).end()
		} catch {}
		const exited = await Promise.race([this.child.exited.then(() => true), Bun.sleep(4000).then(() => false)])
		if (!exited) this.child.kill('SIGKILL')
		await this.child.exited
	}
}

/** What each call the stand-in made came to (calls.log), in order. */
async function calls({ home }: { home: string }): Promise<Event[]> {
	const text = await readFile(join(home, 'files', 'calls.log'), 'utf8').catch(() => '')
	return text
		.split('\n')
		.filter((line) => line !== '')
		.map((line) => JSON.parse(line))
}

/** A request whose turn follows `script` (see Scripts/scripted-claude.ts). */
const scripted = ({ text, script }: { text: string; script: object }) => `${text} #script ${JSON.stringify(script)}`

const bash = (command: string) => ({ tool: 'Bash', arguments: { command, description: command } })

/** The thread's request that starts a task, then says "On it.". */
const startTask = ({ seq, name, brief }: { seq: number; name: string; brief: string }) => ({
	type: 'say',
	seq,
	text: scripted({
		text: 'Do this in the background.',
		script: { calls: [{ tool: 'start_task', arguments: { name, brief } }], reply: 'On it.' },
	}),
})

const homes: string[] = []
const brains: Brain[] = []

async function start({ trust, env }: { trust: Trust; env?: Record<string, string> }) {
	const home = await makeHome()
	homes.push(home)
	const brain = new Brain({ home, trust, env })
	brains.push(brain)
	await brain.event({ what: 'ready', match: (e) => e.type === 'ready' })
	return { brain, home }
}

afterEach(async () => {
	await Promise.all(brains.splice(0).map((brain) => brain.close()))
	await Promise.all(homes.splice(0).map((home) => rm(home, { recursive: true, force: true })))
})

async function jobOf({ brain, name }: { brain: Brain; name: string }): Promise<string> {
	const event = await brain.event({ what: `task "${name}"`, match: (e) => e.type === 'task' && e.name === name })
	return String(event.job)
}

async function finished({ brain, job, text }: { brain: Brain; job: string; text: string }) {
	await brain.event({ what: `"${text}"`, match: (e) => e.type === 'result' && e.job === job && e.text === text })
	await brain.until({
		find: () => brain.events.filter((e) => e.type === 'task' && e.job === job).at(-1)?.status === 'done',
		what: 'done',
	})
}

const MAIL = `osascript -e 'tell application "Mail" to send outgoing message 1'`

// Approvals per task (FOUNDATION-PLAN §6).
describe('approvals on Claude', () => {
	test('a task asks once for each kind of action; its next run, another task and the conversation ask again', async () => {
		const { brain, home } = await start({ trust: 'askForRisky' })
		// Allow the Trash, Skip email.
		brain.isAllowed = (card) => !card.detail.includes('Mail')
		const brief = scripted({
			text: 'Tidy up and tell them.',
			script: { calls: [bash('rm a.txt'), bash('rm b.txt'), bash(MAIL), bash(`${MAIL} # again`), bash('rm c.txt')], reply: 'Tidied.' },
		})
		brain.send(startTask({ seq: 1, name: 'Tidy', brief }))
		const job = await jobOf({ brain, name: 'Tidy' })
		await finished({ brain, job, text: 'Tidied.' })

		expect(brain.cards({ job }).map((card) => [card.question, card.detail])).toEqual([
			['Move these to the Trash?', 'Zen asks before moving things to the Trash. Your answer counts for the rest of this task. rm a.txt'],
			['OK to go ahead?', `Zen asks before sending email. Your answer counts for the rest of this task. ${MAIL}`],
		])
		const made = (await calls({ home })).filter((call) => call.role === 'task')
		expect(made.map((call) => [call.args.command, call.isRefused])).toEqual([
			['rm a.txt', false],
			['rm b.txt', false],
			[MAIL, true],
			[`${MAIL} # again`, true],
			['rm c.txt', false],
		])
		expect(made[2]?.text).toBe(SKIPPED)
		expect(made[3]?.text).toBe(SKIPPED_BEFORE)
		expect(brain.logs({ has: 'trust: ' }).filter((line) => line.includes(job))).toEqual([
			`trust: Bash allowed by the user (task ${job}, moveToTrash, kept)`,
			`trust: Bash allowed: task ${job} already allowed moveToTrash`,
			`trust: Bash skipped by the user (task ${job}, email, kept)`,
			`trust: Bash skipped: task ${job} already skipped email`,
			`trust: Bash allowed: task ${job} already allowed moveToTrash`,
		])

		// Its next run (a follow-up once it's done) asks again.
		brain.send({ type: 'messageTask', job, text: scripted({ text: 'One more.', script: { calls: [bash('rm d.txt'), bash('rm e.txt')], reply: 'Also gone.' } }) })
		await finished({ brain, job, text: 'Also gone.' })
		expect(brain.cards({ job })).toHaveLength(3)

		// Another task asks for itself.
		brain.send(startTask({ seq: 2, name: 'Other', brief: scripted({ text: 'Clear.', script: { calls: [bash('rm z.txt')], reply: 'Cleared.' } }) }))
		const other = await jobOf({ brain, name: 'Other' })
		await finished({ brain, job: other, text: 'Cleared.' })
		expect(brain.cards({ job: other })).toHaveLength(1)

		// The conversation keeps nothing: each step asks, and its card is as it was.
		brain.send({ type: 'say', seq: 3, text: scripted({ text: 'Here.', script: { calls: [bash('rm x.txt'), bash('rm y.txt')], reply: 'Gone.' } }) })
		await brain.event({ what: 'the reply', match: (e) => e.type === 'result' && e.seq === 3 })
		expect(brain.cards({ job: null }).map((card) => card.detail)).toEqual([
			'Zen asks before moving things to the Trash. rm x.txt',
			'Zen asks before moving things to the Trash. rm y.txt',
		])
	}, 60_000)

	test('paying asks every time it is allowed, and a Skip to pay is the last', async () => {
		const { brain, home } = await start({ trust: 'askForRisky' })
		const answers = [true, true, false]
		brain.isAllowed = () => answers.shift() ?? false
		const brief = scripted({
			text: 'Order it.',
			script: { calls: [1, 2, 3, 4].map((n) => bash(`echo "place order ${n}"`)), reply: 'Ordered.' },
		})
		brain.send(startTask({ seq: 1, name: 'Order', brief }))
		const job = await jobOf({ brain, name: 'Order' })
		await finished({ brain, job, text: 'Ordered.' })
		const cards = brain.cards({ job })
		expect(cards).toHaveLength(3)
		// Starting it asked nothing: the task asks before it pays.
		expect(brain.cards({ job: null })).toEqual([])
		expect(cards[0]?.detail).toStartWith('Zen asks before paying for anything, every time. A Skip counts for the rest of this task.')
		const made = (await calls({ home })).filter((call) => call.role === 'task')
		expect(made.map((call) => call.isRefused)).toEqual([false, false, true, true])
		expect(made[3]?.text).toBe(SKIPPED_BEFORE)
	}, 60_000)

	test("a press you allowed reaches the app marked to be checked again; one that didn't ask doesn't", async () => {
		const { brain } = await start({ trust: 'askForRisky' })
		brain.isAllowed = () => true
		brain.screen = (action) =>
			action.name === 'ui_elements' ? 'Messages — "Ada" · \n[1] button "Play"\n[2] button "Send"' : 'Done.'
		const steps = [
			{ tool: 'ui_elements', arguments: {} },
			{ tool: 'press', arguments: { element: 1 } },
			{ tool: 'press', arguments: { element: 2 } },
			{ tool: 'type_into', arguments: { element: 1, text: 'hi' } },
		]
		brain.send(startTask({ seq: 1, name: 'Send', brief: scripted({ text: 'Send it.', script: { calls: steps, reply: 'Sent.' } }) }))
		const job = await jobOf({ brain, name: 'Send' })
		await finished({ brain, job, text: 'Sent.' })
		expect(brain.cards({ job }).map((card) => card.detail)).toEqual([
			'Zen asks before sending messages. Your answer counts for the rest of this task. Press button "Send" in Messages',
		])
		const acted = brain.events.filter((e) => e.type === 'control' && e.job === job && e.action.name !== 'ui_elements')
		expect(acted.map((e) => [e.action.name, e.action.element, e.action.approved ?? false])).toEqual([
			['press', 1, false],
			['press', 2, true],
			['type_into', 1, false],
		])
	}, 60_000)
})

/** The states a task went through, each once in a row. */
const statuses = ({ brain, job }: { brain: Brain; job: string }) =>
	brain.events
		.filter((e) => e.type === 'task' && e.job === job)
		.map((e) => e.status)
		.filter((status, i, all) => status !== all[i - 1])

const needsUser = (args: { what: string; open?: string }) => ({ tool: 'needs_user', arguments: args })

// Your turn (FOUNDATION-PLAN §6).
describe('your turn on Claude', () => {
	test('a task that needs the user waits for Done, says what for, and never asks a card for it', async () => {
		const { brain, home } = await start({ trust: 'askForRisky' })
		brain.isAllowed = () => true
		const what = 'Sign in to GitHub and pay the invoice'
		const brief = scripted({ text: 'Pay it.', script: { calls: [needsUser({ what, open: 'github.com/login' })], reply: 'Paid.' } })
		brain.send(startTask({ seq: 1, name: 'Invoice', brief }))
		const job = await jobOf({ brain, name: 'Invoice' })
		const card = await brain.event({ what: 'the card', match: (e) => e.type === 'yourTurn' && e.job === job })
		expect(card).toMatchObject({
			name: 'Invoice',
			what,
			open: { kind: 'page', url: 'https://github.com/login', site: 'github.com' },
			isReminder: false,
			minutes: 0,
		})
		await brain.until({ find: () => statuses({ brain, job }).at(-1) === 'waiting', what: 'waiting' })
		// The conversation knows what it waits for.
		const ask = scripted({ text: 'How is it going?', script: { calls: [{ tool: 'list_tasks', arguments: {} }], reply: 'Waiting on you.' } })
		brain.send({ type: 'say', seq: 2, text: ask })
		await brain.event({ what: 'the reply', match: (e) => e.type === 'result' && e.seq === 2 })
		const listed = (await calls({ home })).find((call) => call.role === 'thread' && call.tool === 'list_tasks')
		expect(listed?.text).toBe(`- Invoice: waiting for the user to do this: ${what}`)

		brain.send({ type: 'yourTurnDone', job })
		await finished({ brain, job, text: 'Paid.' })
		expect(brain.events.filter((e) => e.type === 'yourTurnEnded')).toEqual([
			{ type: 'yourTurnEnded', id: card.id, job, reason: 'done' },
		])
		const asked = (await calls({ home })).find((call) => call.role === 'task' && call.tool === 'needs_user')
		expect(asked).toMatchObject({ text: ANSWERS.done({ what }), isError: false, isRefused: false })
		expect(statuses({ brain, job })).toEqual(['running', 'waiting', 'running', 'done'])
		// "Pay" in what the user is asked to do is no payment: no card, for the task or the conversation.
		expect(brain.cards({ job })).toEqual([])
		expect(brain.cards({ job: null })).toEqual([])
		// Claude Code was told never to move a call to Zen's tools to the background (after 2 minutes it would, and the
		// task would carry on while it waited), in the conversation and in the task.
		const spawns = (await readFile(join(home, 'scripted', 'spawns.log'), 'utf8')).trim().split('\n')
		expect(spawns.map((line) => line.split(' ')[0]).sort()).toEqual(['task', 'thread'])
		expect(spawns.every((line) => line.endsWith(' awaited=zen'))).toBe(true)
	}, 60_000)

	test("a message to the task is the user's answer; Stop ends the wait with the task", async () => {
		const { brain, home } = await start({ trust: 'askForRisky' })
		const code = scripted({
			text: 'Log in.',
			script: { calls: [needsUser({ what: 'Read me the code on your phone', open: 'Messages' })], reply: 'Logged in.' },
		})
		brain.send(startTask({ seq: 1, name: 'Login', brief: code }))
		const job = await jobOf({ brain, name: 'Login' })
		const card = await brain.event({ what: 'the card', match: (e) => e.type === 'yourTurn' && e.job === job })
		expect(card.open).toEqual({ kind: 'app', name: 'Messages' })
		brain.send({ type: 'messageTask', job, text: 'It is 482913' })
		await finished({ brain, job, text: 'Logged in.' })
		expect(brain.events.find((e) => e.type === 'yourTurnEnded' && e.job === job)?.reason).toBe('message')
		const asked = (await calls({ home })).find((call) => call.role === 'task' && call.tool === 'needs_user')
		expect(asked?.text).toBe(ANSWERS.message({ text: 'It is 482913' }))

		const wall = scripted({ text: 'Get in.', script: { calls: [needsUser({ what: 'Solve the CAPTCHA' })], reply: 'In.' } })
		brain.send(startTask({ seq: 2, name: 'Wall', brief: wall }))
		const stuck = await jobOf({ brain, name: 'Wall' })
		const second = await brain.event({ what: 'its card', match: (e) => e.type === 'yourTurn' && e.job === stuck })
		expect('open' in second).toBe(false)
		brain.send({ type: 'stopTask', job: stuck })
		const ended = await brain.event({ what: 'the wait ended', match: (e) => e.type === 'yourTurnEnded' && e.job === stuck })
		expect(ended.reason).toBe('stopped')
		await brain.until({ find: () => statuses({ brain, job: stuck }).at(-1) === 'stopped', what: 'stopped' })
		// Done that comes too late does nothing.
		brain.send({ type: 'yourTurnDone', job: stuck })
		const late = `your turn: done for task ${stuck}, which wasn't waiting`
		await brain.event({ what: 'the late Done', match: (e) => e.type === 'log' && e.msg === late })
		expect(brain.events.filter((e) => e.type === 'yourTurnEnded' && e.job === stuck)).toHaveLength(1)
		// The message was the first task's answer, not a turn of its own.
		expect(brain.events.filter((e) => e.type === 'result' && e.job === job).map((e) => e.text)).toEqual(['Logged in.'])
		expect((await calls({ home })).filter((call) => call.role === 'task').map((call) => call.tool)).toEqual(['needs_user'])
	}, 60_000)

	test('the card comes back at 15, 30 and 45 minutes; after an hour the task stops waiting', async () => {
		const { brain, home } = await start({ trust: 'askForRisky', env: { ZEN_TEST_MINUTE_MS: '20' } })
		const what = 'Approve the sign-in on your phone'
		const brief = scripted({ text: 'Check the bank.', script: { calls: [needsUser({ what })], reply: 'Left for you.' } })
		brain.send(startTask({ seq: 1, name: 'Bank', brief }))
		const job = await jobOf({ brain, name: 'Bank' })
		await finished({ brain, job, text: 'Left for you.' })
		const cards = brain.events.filter((e) => e.type === 'yourTurn' && e.job === job)
		expect(cards.map((e) => [e.isReminder, e.minutes])).toEqual([[false, 0], ...REMINDER_MINUTES.map((m) => [true, m])])
		expect(new Set(cards.map((e) => e.id)).size).toBe(1)
		const ended = brain.events.find((e) => e.type === 'yourTurnEnded' && e.job === job)
		expect(ended).toMatchObject({ id: cards[0]?.id, reason: 'timedOut' })
		const asked = (await calls({ home })).find((call) => call.role === 'task' && call.tool === 'needs_user')
		expect(asked?.text).toBe(ANSWERS.timedOut({ what }))
		expect(statuses({ brain, job })).toEqual(['running', 'waiting', 'running', 'done'])
	}, 60_000)

	test('Open on a file or another kind of link is refused, and nothing waits', async () => {
		const { brain, home } = await start({ trust: 'askForRisky' })
		const steps = [
			needsUser({ what: 'Open the notes', open: '~/Desktop/notes.txt' }),
			needsUser({ what: 'Open it', open: 'file:///etc/hosts' }),
		]
		brain.send(startTask({ seq: 1, name: 'Files', brief: scripted({ text: 'Open.', script: { calls: steps, reply: 'Could not.' } }) }))
		const job = await jobOf({ brain, name: 'Files' })
		await finished({ brain, job, text: 'Could not.' })
		const asked = (await calls({ home })).filter((call) => call.role === 'task')
		expect(asked.map((call) => call.isError)).toEqual([true, true])
		expect(asked[0]?.text).toStartWith('Open can be a web page (http or https) or an app, not "~/Desktop/notes.txt".')
		expect(brain.events.filter((e) => e.type === 'yourTurn')).toEqual([])
		expect(statuses({ brain, job })).toEqual(['running', 'done'])
	}, 60_000)
})
