// Tasks on ChatGPT (FOUNDATION-PLAN §5, WP5): each on a Codex thread of its own on the brain's one app-server, what
// Codex asks routed by thread id only, and records, states, Stop and Continue as on Claude. The real brain, a stand-in
// app-server (fixtures/fake-codex.ts), and the test playing the app.
import { afterEach, describe, expect, test } from 'bun:test'
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { createInterface } from 'node:readline'
import { Readable } from 'node:stream'
import { isMissingThread, stepSummary } from './codex-task'
import { codexCard, requestOwner, riskyCodexAction, shellBody, transcriptTool } from './codex'
import { SCREEN_IS_YOURS } from './task-board'
import { ANSWERS, REMINDER_MINUTES } from './your-turn'

const FAKE = join(import.meta.dir, 'fixtures', 'fake-codex.ts')

type Event = Record<string, any>
type Trust = 'full' | 'askForRisky' | 'readOnly'

/** A Zen home of its own: the brain's files, the fake Codex and its log, a temp folder. Never the user's. */
async function makeHome(): Promise<string> {
	const home = await mkdtemp(join(tmpdir(), 'zen-codex-tasks-'))
	await mkdir(join(home, '.pixelzen', 'threads'), { recursive: true })
	await mkdir(join(home, 'tmp'), { recursive: true })
	await writeFile(join(home, 'codex'), `#!/bin/sh\nexec "${process.execPath}" "${FAKE}" "$@"\n`, { mode: 0o755 })
	return home
}

/**
 * The brain, as the app runs it: what it says is kept in order, and Zen's screen actions are answered (`screen`: as
 * done). Confirm cards are answered by the test, or as they come up by `isAllowed`.
 */
class Brain {
	readonly events: Event[] = []
	readonly child: ReturnType<typeof Bun.spawn>
	/** How long the app takes to do a screen action. */
	controlMs = 0
	screen: (action: Event) => string = () => 'Done.'
	/** Who has the mouse: while true the app refuses the screen, as after the user took it back. */
	isTakenOver = false
	isAllowed: ((card: Event) => boolean) | null = null

	constructor({ home, trust, env = {} }: { home: string; trust: Trust; env?: Record<string, string> }) {
		this.child = Bun.spawn([process.execPath, join(import.meta.dir, 'index.ts')], {
			env: {
				...process.env,
				...env,
				PATH: `${dirname(process.execPath)}:/usr/bin:/bin`,
				HOME: home,
				TMPDIR: join(home, 'tmp'),
				CODEX_HOME: join(home, '.codex'),
				ZEN_ENGINE: 'chatgpt',
				ZEN_TRUST: trust,
				ZEN_SCREEN: 'auto',
				ZEN_CLAUDE_PATH: '/usr/bin/false',
				ZEN_CODEX_PATH: join(home, 'codex'),
				ZEN_CWD: join(home, 'tmp'),
				FAKE_CODEX_LOG: join(home, 'codex.log'),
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
				const answer = this.isTakenOver
					? { type: 'controlResult', id: event.id, text: 'The user took the mouse back.', isError: true, images: [], isYielded: true }
					: { type: 'controlResult', id: event.id, text: this.screen(event.action), isError: false, images: [] }
				setTimeout(() => this.send(answer), this.controlMs)
			}
			if (event.type === 'confirm' && this.isAllowed != null) {
				this.send({ type: 'confirmResult', id: event.id, isAllowed: this.isAllowed(event) })
			}
		}
	}

	cards({ job }: { job: string | null }) {
		return this.events.filter((e) => e.type === 'confirm' && (e.job ?? null) === job)
	}

	send(command: object) {
		try {
			const stdin = this.child.stdin as import('bun').FileSink
			stdin.write(JSON.stringify(command) + '\n')
			stdin.flush()
		} catch {}
	}

	/** Waits for `find` to come true of what the brain has said (or of anything else). */
	async until<T>({ find, what, ms = 8000 }: { find: () => T | null | undefined | false; what: string; ms?: number }) {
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

	taskEvents({ job }: { job: string }) {
		return this.events.filter((e) => e.type === 'task' && e.job === job)
	}

	async close() {
		try {
			;(this.child.stdin as import('bun').FileSink).end()
		} catch {}
		const exited = await Promise.race([this.child.exited.then(() => true), Bun.sleep(4000).then(() => false)])
		if (!exited) this.child.kill('SIGKILL')
		await this.child.exited
	}

	/** Killed as a crash would (no chance to save anything), with its Codex. */
	async crash() {
		this.child.kill('SIGKILL')
		await this.child.exited
	}
}

/** What the fake Codex was sent, in order (every process of it in this home). */
async function codexLog({ home }: { home: string }): Promise<Event[]> {
	const text = await readFile(join(home, 'codex.log'), 'utf8').catch(() => '')
	return text
		.split('\n')
		.filter((line) => line !== '')
		.map((line) => JSON.parse(line))
}

async function savedTasks({ home }: { home: string }): Promise<Event[]> {
	const text = await readFile(join(home, '.pixelzen', 'tasks.jsonl'), 'utf8').catch(() => '')
	return text
		.split('\n')
		.filter((line) => line !== '')
		.map((line) => JSON.parse(line))
}

/** A request whose turn follows `script` (fixtures/fake-codex.ts). */
const scripted = ({ text, script }: { text: string; script: object }) => `${text} #script ${JSON.stringify(script)}`

/** The thread's request that starts tasks: one start_task call per brief, then "On it.". */
function startTasks({ seq, tasks }: { seq: number; tasks: { name: string; brief: string }[] }) {
	return {
		type: 'say',
		seq,
		text: scripted({
			text: 'Do these in the background.',
			script: { calls: tasks.map((task) => ({ tool: 'start_task', arguments: task })), reply: 'On it.' },
		}),
	}
}

const homes: string[] = []
const brains: Brain[] = []

async function start({ trust = 'full', home, env }: { trust?: Trust; home?: string; env?: Record<string, string> } = {}) {
	const dir = home ?? (await makeHome())
	if (home == null) homes.push(dir)
	const brain = new Brain({ home: dir, trust, env })
	brains.push(brain)
	await brain.event({ what: 'ready', match: (e) => e.type === 'ready' })
	return { brain, home: dir }
}

afterEach(async () => {
	await Promise.all(brains.splice(0).map((brain) => brain.close()))
	await Promise.all(homes.splice(0).map((home) => rm(home, { recursive: true, force: true })))
})

/** The job of the task named `name`, once the brain has said it's going. */
async function jobOf({ brain, name }: { brain: Brain; name: string }): Promise<string> {
	const event = await brain.event({ what: `task "${name}"`, match: (e) => e.type === 'task' && e.name === name })
	return String(event.job)
}

describe('tasks on ChatGPT', () => {
	test('a task the ChatGPT thread starts runs on a thread of its own and reports back as a Claude task does', async () => {
		const { brain, home } = await start()
		const brief = scripted({ text: 'Write three haikus.', script: { steps: 2, reply: 'Wrote three haikus.' } })
		brain.send(startTasks({ seq: 1, tasks: [{ name: 'Haikus', brief }] }))
		const handed = await brain.event({ what: 'the reply', match: (e) => e.type === 'result' && e.seq === 1 })
		expect(handed).toMatchObject({ text: 'On it.', isError: false, isDelegated: true })
		// Handed to a task: the reply is only "on it", shown, not said sentence by sentence.
		expect(brain.events.filter((e) => e.type === 'speak' && e.seq === 1)).toEqual([])
		const job = await jobOf({ brain, name: 'Haikus' })
		const result = await brain.event({ what: 'its result', match: (e) => e.type === 'result' && e.job === job })
		expect(result).toMatchObject({ text: 'Wrote three haikus.', isError: false })
		await brain.until({ find: () => brain.taskEvents({ job }).some((e) => e.status === 'done'), what: 'done' })
		const states = brain.taskEvents({ job })
		expect(states.every((e) => e.engine === 'chatgpt')).toBe(true)
		expect(states.map((e) => e.status).filter((s, i, all) => s !== all[i - 1])).toEqual(['running', 'done'])
		// Its steps, named as a Claude task's are: the card shows "echo step 1", not the shell Codex runs it in.
		const steps = brain.events.filter((e) => e.type === 'tool' && e.job === job)
		expect(steps.map((e) => [e.name, e.summary])).toEqual([
			['Bash', 'echo step 1'],
			['Bash', 'echo step 2'],
		])

		const log = await codexLog({ home })
		const started = log.filter((e) => e.kind === 'thread/start')
		const thread = started.find((e) => !e.isTask)!
		const own = started.find((e) => e.isTask)!
		expect(started).toHaveLength(2)
		expect(thread.tools).toEqual(expect.arrayContaining(['start_task', 'message_task', 'list_tasks', 'stop_task']))
		// A task does its own work: Zen's tools, none of the task tools.
		expect(own.tools).toEqual(expect.arrayContaining(['remember', 'left_click', 'screenshot']))
		expect(own.tools.some((name: string) => name.endsWith('_task') || name === 'list_tasks')).toBe(false)
		expect(own.instructions).toContain('You are Zen\'s task "Haikus"')
		expect(own.ephemeral).toBe(false) // kept, so a restart can carry it on
		const turns = log.filter((e) => e.kind === 'turn/start')
		expect(turns.find((e) => e.threadId === own.threadId)?.text).toBe(brief)

		// Saved as a Claude task is, with its engine; its thread is its session.
		const saved = await savedTasks({ home })
		expect(saved.find((line) => line.taskId === job && line.name != null)).toMatchObject({
			name: 'Haikus',
			engine: 'chatgpt',
			sessionId: own.threadId,
			threadId: thread.threadId,
			brief,
		})
		expect(saved.filter((line) => line.taskId === job && line.state != null).map((line) => line.state)).toEqual([
			'running',
			'done',
		])
		expect(saved.filter((line) => line.taskId === job && line.step != null).map((line) => line.summary)).toEqual([
			'echo step 1',
			'echo step 2',
		])
		// Its transcript is in the Threads window, but it never becomes the conversation.
		const transcript = await readFile(join(home, '.pixelzen', 'threads', `${own.threadId}.jsonl`), 'utf8')
		expect(transcript).toContain('Wrote three haikus.')
		expect((await readFile(join(home, '.pixelzen', 'session_id'), 'utf8')).trim()).toBe(thread.threadId)
		expect(await readFile(join(home, '.pixelzen', 'threads.jsonl'), 'utf8')).not.toContain(own.threadId)

		// The thread hears of the result with its next request.
		brain.send({ type: 'say', seq: 2, text: 'Thanks.' })
		await brain.event({ what: 'the next reply', match: (e) => e.type === 'result' && e.seq === 2 })
		const next = (await codexLog({ home })).filter((e) => e.kind === 'turn/start' && e.threadId === thread.threadId).at(-1)
		expect(next?.text).toContain('[Task "Haikus" finished')
	}, 30_000)

	test("what Codex asks goes to the conversation that has its thread, and nowhere for a thread nobody has", async () => {
		const { brain, home } = await start()
		const click = (x: number) => ({ tool: 'left_click', arguments: { coordinate: [x, x] } })
		brain.send(
			startTasks({
				seq: 1,
				tasks: [
					{ name: 'First', brief: scripted({ text: 'Click 11.', script: { calls: [click(11)], waitMs: 300 } }) },
					{ name: 'Second', brief: scripted({ text: 'Click 22.', script: { calls: [click(22)], stray: true } }) },
				],
			}),
		)
		const first = await jobOf({ brain, name: 'First' })
		const second = await jobOf({ brain, name: 'Second' })
		for (const job of [first, second]) {
			await brain.event({ what: `${job}'s result`, match: (e) => e.type === 'result' && e.job === job })
		}
		// Each task's click acted for that task: its own mouse and keyboard turn, its own Stop.
		const clicks = brain.events.filter((e) => e.type === 'control').map((e) => [e.job, e.action.coordinate[0]])
		expect(clicks).toEqual(expect.arrayContaining([[first, 11], [second, 22]]))
		expect(clicks).toHaveLength(2)
		const log = await codexLog({ home })
		const stray = log.find((e) => e.kind === 'strayAnswer')
		expect(stray?.result).toBeNull()
		expect(String(stray?.error?.message)).toContain('Nothing in Zen is waiting for this.')
		// The two ran at once: the second's turn started before the first's ended.
		const turnOf = (job: string) => {
			const thread = log.find((e) => e.kind === 'thread/start' && e.isTask && e.instructions.includes(job === first ? '"First"' : '"Second"'))
			return log.find((e) => e.kind === 'turn/start' && e.threadId === thread?.threadId)
		}
		const firstEnded = log.find((e) => e.kind === 'turnEnded' && e.turnId === turnOf(first)?.turnId)
		expect(turnOf(second)!.at).toBeLessThan(firstEnded!.at)
	}, 30_000)

	test('a follow-up joins the turn under way, and once the task is done it reopens the same thread', async () => {
		const { brain, home } = await start()
		const brief = scripted({ text: 'Write haikus.', script: { hang: true, untilSteered: true, reply: 'Wrote them.' } })
		brain.send(startTasks({ seq: 1, tasks: [{ name: 'Haikus', brief }] }))
		const job = await jobOf({ brain, name: 'Haikus' })
		await brain.until({
			find: () => brain.events.some((e) => e.type === 'task' && e.job === job && e.sessionId != null),
			what: 'its thread',
		})
		// Codex names the turn just after it starts: a follow-up sent then joins it.
		await Bun.sleep(150)
		brain.send({ type: 'messageTask', job, text: 'Make them about autumn.' })
		const result = await brain.event({ what: 'its result', match: (e) => e.type === 'result' && e.job === job })
		expect(result.text).toBe('Wrote them. Also: Make them about autumn..')
		await brain.until({ find: () => brain.taskEvents({ job }).some((e) => e.status === 'done'), what: 'done' })
		let log = await codexLog({ home })
		expect(log.filter((e) => e.kind === 'turn/steer').map((e) => [e.text, e.isTaken])).toEqual([
			['Make them about autumn.', true],
		])
		const threadId = log.find((e) => e.kind === 'thread/start' && e.isTask)!.threadId

		brain.send({ type: 'messageTask', job, text: scripted({ text: 'One more.', script: { reply: 'Added one.' } }) })
		const again = await brain.event({
			what: 'the second result',
			match: (e) => e.type === 'result' && e.job === job && e.text === 'Added one.',
		})
		expect(again.isError).toBe(false)
		await brain.until({ find: () => brain.taskEvents({ job }).filter((e) => e.status === 'done').length === 2, what: 'done again' })
		log = await codexLog({ home })
		expect(log.filter((e) => e.kind === 'thread/start' && e.isTask)).toHaveLength(1)
		expect(log.filter((e) => e.kind === 'thread/resume').map((e) => e.threadId)).toEqual([threadId])
		const turns = log.filter((e) => e.kind === 'turn/start' && e.isTask)
		expect(turns.map((e) => e.threadId)).toEqual([threadId, threadId])
		expect(turns.some((e) => e.wasBusy)).toBe(false)
	}, 30_000)

	/** A task refused the screen because the user took the mouse back, as far as its "paused". */
	async function pausedTask() {
		const { brain, home } = await start()
		brain.isTakenOver = true
		const script = { calls: [{ tool: 'ui_elements', arguments: {} }], reply: 'The history entry is still there.' }
		brain.send(startTasks({ seq: 1, tasks: [{ name: 'Song', brief: scripted({ text: 'Clear it.', script }) }] }))
		const job = await jobOf({ brain, name: 'Song' })
		await brain.until({ find: () => brain.taskEvents({ job }).some((e) => e.status === 'paused'), what: 'paused' })
		await brain.event({ what: 'its result', match: (e) => e.type === 'result' && e.job === job })
		return { brain, home, job }
	}

	test('a task the user took the mouse from ends paused, not done, and the app hears that before its words', async () => {
		const { brain, home, job } = await pausedTask()
		const paused = brain.events.findIndex((e) => e.type === 'task' && e.job === job && e.status === 'paused')
		const result = brain.events.findIndex((e) => e.type === 'result' && e.job === job)
		expect(paused).toBeLessThan(result)
		await Bun.sleep(150)
		expect(brain.taskEvents({ job }).filter((e) => e.status === 'done')).toEqual([])
		expect((await savedTasks({ home })).filter((e) => e.state != null).at(-1)?.state).toBe('paused')
	}, 30_000)

	test('told by the conversation to go on, a paused task gets the screen back and finishes', async () => {
		const { brain, home, job } = await pausedTask()
		brain.isTakenOver = false
		const script = { calls: [{ tool: 'ui_elements', arguments: {} }], reply: 'Cleared it.' }
		const text = scripted({ text: 'Take control and do it.', script })
		const before = brain.events.length
		brain.send({
			type: 'say',
			seq: 2,
			text: scripted({
				text: 'Sure, take control and do it.',
				script: { calls: [{ tool: 'message_task', arguments: { name: 'Song', text } }], reply: 'On it.' },
			}),
		})
		await brain.until({ find: () => brain.taskEvents({ job }).some((e) => e.status === 'done'), what: 'done' })
		const after = brain.events.slice(before)
		// The app lifts the takeover on this, so it has to come before the task asks for the screen.
		const carriedOn = after.findIndex((e) => e.type === 'task' && e.job === job && e.isCarriedOn === true)
		expect(carriedOn).toBeGreaterThanOrEqual(0)
		expect(carriedOn).toBeLessThan(after.findIndex((e) => e.type === 'control' && e.job === job))
		expect(after.filter((e) => e.type === 'task' && e.job === job && e.isCarriedOn === true)).toHaveLength(1)
		const turns = (await codexLog({ home })).filter((e) => e.kind === 'turn/start' && e.isTask)
		expect(turns.at(-1)!.text).toStartWith(SCREEN_IS_YOURS)
	}, 30_000)

	test("the model can't give a task the screen back by itself, only after the user says something", async () => {
		const { brain } = await start()
		brain.isTakenOver = true
		brain.controlMs = 600
		const task = { calls: [{ tool: 'ui_elements', arguments: {} }], reply: 'Not cleared yet.' }
		brain.send(startTasks({ seq: 1, tasks: [{ name: 'Song', brief: scripted({ text: 'Clear it.', script: task }) }] }))
		const job = await jobOf({ brain, name: 'Song' })
		// Asked before the mouse was taken back; the model gets to the task once it has been.
		const calls = [{ tool: 'message_task', arguments: { name: 'Song', text: 'Go on.' } }]
		brain.send({ type: 'say', seq: 2, text: scripted({ text: 'How is it going?', script: { steps: 150, calls, reply: 'Paused.' } }) })
		await brain.event({ what: 'the reply', match: (e) => e.type === 'result' && e.seq === 2 })
		expect(brain.taskEvents({ job }).at(-1)?.status).toBe('paused')
		expect(brain.taskEvents({ job }).filter((e) => e.isCarriedOn === true)).toHaveLength(1) // as it started
	}, 30_000)

	test('a paused task can be carried on from its card, or stopped', async () => {
		const { brain, job } = await pausedTask()
		brain.isTakenOver = false
		brain.send({ type: 'continueTask', job })
		await brain.until({ find: () => brain.taskEvents({ job }).some((e) => e.status === 'done'), what: 'done' })

		const other = await pausedTask()
		other.brain.send({ type: 'stopTask', job: other.job })
		await other.brain.until({
			find: () => other.brain.taskEvents({ job: other.job }).at(-1)?.status === 'stopped',
			what: 'stopped',
		})
	}, 30_000)

	test('the ChatGPT thread lists and stops its tasks, and is told what was wrong with a call that misses something', async () => {
		const { brain, home } = await start()
		const brief = scripted({ text: 'Take a while.', script: { hang: true } })
		brain.send(startTasks({ seq: 1, tasks: [{ name: 'Long one', brief }] }))
		const job = await jobOf({ brain, name: 'Long one' })
		await brain.event({ what: 'the reply', match: (e) => e.type === 'result' && e.seq === 1 })
		const calls = [
			{ tool: 'list_tasks', arguments: {} },
			{ tool: 'stop_task', arguments: { name: 'long ONE' } },
			{ tool: 'start_task', arguments: { name: 'No brief' } },
			{ tool: 'list_tasks', arguments: {} },
		]
		brain.send({ type: 'say', seq: 2, text: scripted({ text: 'How is it going? Stop it.', script: { calls, reply: 'Stopped it.' } }) })
		await brain.event({ what: 'the reply', match: (e) => e.type === 'result' && e.seq === 2 })
		const answers = (await codexLog({ home }))
			.filter((e) => e.kind === 'toolCall' && !e.tool.startsWith('left'))
			.slice(-4)
			.map((e) => [e.tool, e.result?.success, e.result?.contentItems?.[0]?.text])
		expect(answers[0]).toEqual(['list_tasks', true, '- Long one: running'])
		expect(answers[1]).toEqual(['stop_task', true, 'Stopped "Long one".'])
		expect(answers[2]![0]).toBe('start_task')
		expect(answers[2]![1]).toBe(false)
		expect(answers[2]![2]).toContain("start_task wasn't run: its arguments were wrong.")
		expect(answers[3]).toEqual(['list_tasks', true, '- Long one: stopped'])
		expect(brain.taskEvents({ job }).at(-1)?.status).toBe('stopped')
		expect(brain.events.filter((e) => e.type === 'task' && e.name === 'No brief')).toEqual([])
	}, 30_000)

	test('Stop ends a ChatGPT task at once: its turn is interrupted, and nothing it asks for afterwards is done', async () => {
		const { brain, home } = await start()
		brain.controlMs = 60
		const clicks = Array.from({ length: 30 }, (_, n) => ({ tool: 'left_click', arguments: { coordinate: [n, n] } }))
		brain.send(startTasks({ seq: 1, tasks: [{ name: 'Clicker', brief: scripted({ text: 'Click.', script: { calls: clicks } }) }] }))
		const job = await jobOf({ brain, name: 'Clicker' })
		await brain.until({
			find: () => brain.events.filter((e) => e.type === 'control' && e.job === job).length >= 3,
			what: 'three clicks',
		})
		brain.send({ type: 'stopTask', job })
		const stoppedAt = await brain.until({
			find: () => {
				const index = brain.events.findIndex((e) => e.type === 'task' && e.job === job && e.status === 'stopped')
				return index < 0 ? null : index + 1
			},
			what: 'stopped',
		})
		await Bun.sleep(1000)
		const after = brain.events.slice(stoppedAt)
		expect(after.filter((e) => e.type === 'control' && e.job === job)).toEqual([])
		expect(after.filter((e) => (e.type === 'result' || e.type === 'tool') && e.job === job)).toEqual([])
		expect(after.filter((e) => e.type === 'task' && e.job === job)).toEqual([])
		const log = await codexLog({ home })
		const interrupts = log.filter((e) => e.kind === 'turn/interrupt')
		expect(interrupts).toHaveLength(1)
		expect(interrupts[0]!.isRunning).toBe(true)
		expect(log.find((e) => e.kind === 'turnEnded' && e.turnId === interrupts[0]!.turnId)?.status).toBe('interrupted')
		// What it asked for after the Stop was refused, never run.
		const refused = log.filter((e) => e.kind === 'toolCall' && e.error != null)
		expect(refused.every((e) => String(e.error.message).includes('Nothing in Zen is waiting for this.'))).toBe(true)
		const saved = await savedTasks({ home })
		expect(saved.filter((line) => line.taskId === job && line.state != null).at(-1)?.state).toBe('stopped')
	}, 30_000)

	test('cut off by a crash, a ChatGPT task comes back interrupted; Continue carries it on in its own thread and asks before anything risky', async () => {
		const first = await start()
		const brief = scripted({
			text: 'Tidy the drafts.',
			script: { steps: 2, hang: true, onResume: { approve: ['ls -la', 'rm draft.txt'], steps: 1, reply: 'Carried on.' } },
		})
		first.brain.send(startTasks({ seq: 1, tasks: [{ name: 'Drafts', brief }] }))
		const job = await jobOf({ brain: first.brain, name: 'Drafts' })
		await first.brain.until({
			find: () => first.brain.events.filter((e) => e.type === 'tool' && e.job === job).length === 2,
			what: 'two steps',
		})
		await Bun.sleep(300) // saved
		await first.brain.crash()
		brains.splice(brains.indexOf(first.brain), 1)

		const { brain } = await start({ home: first.home })
		const cut = brain.taskEvents({ job }).at(-1)
		expect(cut).toMatchObject({ status: 'interrupted', engine: 'chatgpt', name: 'Drafts', step: 2 })
		expect(cut!.steps).toEqual([
			{ tool: 'Bash', summary: 'echo step 1' },
			{ tool: 'Bash', summary: 'echo step 2' },
		])
		const threadId = (await codexLog({ home: first.home })).find((e) => e.kind === 'thread/start' && e.isTask)!.threadId

		brain.send({ type: 'continueTask', job })
		const card = await brain.event({ what: 'the card', match: (e) => e.type === 'confirm' })
		expect(card.job).toBe(job)
		expect(card.detail).toContain('This task was cut off, so Zen asks before')
		expect(card.detail).toContain('rm draft.txt')
		await brain.until({ find: () => brain.taskEvents({ job }).at(-1)?.status === 'waiting', what: 'waiting' })
		brain.send({ type: 'confirmResult', id: card.id, isAllowed: true })
		const result = await brain.event({ what: 'its result', match: (e) => e.type === 'result' && e.job === job })
		expect(result).toMatchObject({ text: 'Carried on.', isError: false })
		await brain.until({ find: () => brain.taskEvents({ job }).at(-1)?.status === 'done', what: 'done' })
		expect(brain.events.filter((e) => e.type === 'confirm')).toHaveLength(1) // ls didn't ask

		const log = await codexLog({ home: first.home })
		// The new brain picks up the conversation's thread too; the task's own is resumed once, by Continue.
		const resumed = log.filter((e) => e.kind === 'thread/resume' && e.isTask)
		expect(resumed.map((e) => e.threadId)).toEqual([threadId])
		const carried = log.filter((e) => e.kind === 'turn/start' && e.threadId === threadId).at(-1)!
		expect(carried.approvalPolicy).toBe('untrusted') // full trust, carried on: Codex asks, Zen checks each step
		expect(carried.text).toContain('[Zen restarted while you were working on the task "Drafts"')
		expect(carried.text).toContain('1. echo step 1 (Bash)')
		expect(log.filter((e) => e.kind === 'approval').map((e) => [e.command, e.decision])).toEqual([
			['ls -la', 'accept'],
			['rm draft.txt', 'accept'],
		])

		// Done: what it's asked next is trusted again.
		brain.send({ type: 'messageTask', job, text: scripted({ text: 'Thanks.', script: { reply: 'Sure.' } }) })
		await brain.event({ what: 'the next result', match: (e) => e.type === 'result' && e.job === job && e.text === 'Sure.' })
		const next = (await codexLog({ home: first.home })).filter((e) => e.kind === 'turn/start' && e.threadId === threadId).at(-1)
		expect(next?.approvalPolicy).toBe('never')
	}, 40_000)

	test("a walkthrough's notes for a task that has ended are dropped quietly; a message from the person isn't", async () => {
		const home = await makeHome()
		homes.push(home)
		const { brain } = await start({ home })
		const event = {
			kind: 'stepChanged' as const, id: 'w1', job: 'gone-task', index: 2, total: 3, previousIndex: 1,
			caption: 'Click Storage', say: 'Now click Storage.', reread: false,
		}
		brain.send({ type: 'walkthroughEvent', event })
		brain.send({ type: 'walkthroughEvent', event: { ...event, kind: 'finished', index: 3, previousIndex: 2 } })
		brain.send({ type: 'messageTask', job: 'gone-task', text: 'Carry on.' })
		const gone = await brain.event({ what: 'the answer to the message', match: (e) => e.type === 'result' && e.isError })
		expect(gone.text).toBe("That task is gone, so I couldn't give it your message.")
		await Bun.sleep(200)
		expect(brain.events.filter((e) => e.type === 'result' && e.isError)).toHaveLength(1)
	}, 20_000)

	test("a task Claude ran is listed on ChatGPT and can be put away, not carried on, and the thread isn't told of it", async () => {
		const home = await makeHome()
		homes.push(home)
		const at = '2026-12-05T10:00:00.000Z'
		const lines = [
			{ taskId: 'tclaude1', name: 'Icon', sessionId: 'b1d1a8f0-0000-4000-8000-000000000001', threadId: null, at },
			{ taskId: 'tclaude1', state: 'running', step: 1, at },
		]
		await writeFile(join(home, '.pixelzen', 'tasks.jsonl'), lines.map((line) => JSON.stringify(line)).join('\n') + '\n')
		const { brain } = await start({ home })
		expect(brain.taskEvents({ job: 'tclaude1' }).at(-1)).toMatchObject({ status: 'interrupted', engine: 'claude' })
		brain.send({ type: 'continueTask', job: 'tclaude1' })
		const refused = await brain.event({ what: 'the refusal', match: (e) => e.type === 'result' && e.isError })
		expect(refused.text).toBe(
			'The task "Icon" runs on Claude, and Zen is on ChatGPT now. Switch to Claude in Settings → AI to carry it on.',
		)
		brain.send({ type: 'messageTask', job: 'tclaude1', text: 'Carry on.' })
		await brain.until({
			find: () => brain.events.filter((e) => e.type === 'result' && e.isError && e.text === refused.text).length === 2,
			what: 'the second refusal',
		})
		brain.send({ type: 'discardTask', job: 'tclaude1' })
		await brain.until({ find: () => brain.taskEvents({ job: 'tclaude1' }).at(-1)?.status === 'stopped', what: 'stopped' })
		expect((await savedTasks({ home })).at(-1)).toMatchObject({ taskId: 'tclaude1', state: 'stopped' })
		brain.send({ type: 'say', seq: 1, text: 'Hello.' })
		await brain.event({ what: 'the reply', match: (e) => e.type === 'result' && e.seq === 1 })
		const turn = (await codexLog({ home })).find((e) => e.kind === 'turn/start')
		expect(turn?.text).not.toContain('Zen restarted while the task')
		expect((await codexLog({ home })).some((e) => e.kind === 'thread/resume' || (e.kind === 'thread/start' && e.isTask))).toBe(false)
	}, 30_000)

	test('a task whose app-server stops under it fails, and says so; the thread goes on', async () => {
		const { brain } = await start()
		brain.send(startTasks({ seq: 1, tasks: [{ name: 'Doomed', brief: scripted({ text: 'Try.', script: { steps: 1, exit: true } }) }] }))
		const job = await jobOf({ brain, name: 'Doomed' })
		const result = await brain.event({ what: 'its result', match: (e) => e.type === 'result' && e.job === job })
		expect(result).toMatchObject({ text: 'Sorry, my connection to ChatGPT failed.', isError: true })
		await brain.until({ find: () => brain.taskEvents({ job }).at(-1)?.status === 'failed', what: 'failed' })
		brain.send({ type: 'say', seq: 2, text: 'Still there?' })
		const reply = await brain.event({ what: 'the reply', match: (e) => e.type === 'result' && e.seq === 2 })
		expect(reply).toMatchObject({ text: 'Done.', isError: false })
	}, 30_000)

	test("a task's cards are its own: it waits for you while one is up, and runs on once you answer", async () => {
		const { brain, home } = await start({ trust: 'askForRisky' })
		const brief = scripted({ text: 'Make a file.', script: { approve: ['touch a.txt'], reply: 'Made it.' } })
		brain.send(startTasks({ seq: 1, tasks: [{ name: 'Maker', brief }] }))
		const job = await jobOf({ brain, name: 'Maker' })
		const card = await brain.event({ what: 'the card', match: (e) => e.type === 'confirm' })
		expect(card).toMatchObject({ job, question: 'Allow this Codex action?' })
		await brain.until({ find: () => brain.taskEvents({ job }).at(-1)?.status === 'waiting', what: 'waiting' })
		brain.send({ type: 'confirmResult', id: card.id, isAllowed: true })
		await brain.event({ what: 'its result', match: (e) => e.type === 'result' && e.job === job && e.text === 'Made it.' })
		await brain.until({ find: () => brain.taskEvents({ job }).at(-1)?.status === 'done', what: 'done' })
		const statuses = brain.taskEvents({ job }).map((e) => e.status)
		expect(statuses.filter((s, i) => s !== statuses[i - 1])).toEqual(['running', 'waiting', 'running', 'done'])
		const log = await codexLog({ home })
		expect(log.find((e) => e.kind === 'approval')?.decision).toBe('accept')
		expect(log.find((e) => e.kind === 'turn/start' && e.isTask)?.approvalPolicy).toBe('untrusted')
	}, 30_000)

	// Approvals per task (FOUNDATION-PLAN §6).
	test('a ChatGPT task asks once for each kind of action; its next run, another task and the conversation ask again', async () => {
		const { brain, home } = await start({ trust: 'askForRisky' })
		brain.isAllowed = (card) => !card.detail.includes('rm ')
		const approve = ['touch a.txt', 'touch b.txt', 'rm c.txt', 'rm d.txt', 'touch e.txt']
		brain.send(startTasks({ seq: 1, tasks: [{ name: 'Tidy', brief: scripted({ text: 'Tidy up.', script: { approve, reply: 'Tidied.' } }) }] }))
		const job = await jobOf({ brain, name: 'Tidy' })
		const done = async ({ job, text }: { job: string; text: string }) => {
			await brain.event({ what: `"${text}"`, match: (e) => e.type === 'result' && e.job === job && e.text === text })
			await brain.until({ find: () => brain.taskEvents({ job }).at(-1)?.status === 'done', what: 'done' })
		}
		await done({ job, text: 'Tidied.' })
		expect(brain.cards({ job }).map((card) => [card.question, card.detail])).toEqual([
			['Allow this Codex action?', "Your answer counts for the rest of this task; Zen still asks before anything risky. /bin/zsh -lc 'touch a.txt'"],
			['Move these to the Trash?', "Zen asks before moving things to the Trash. Your answer counts for the rest of this task. /bin/zsh -lc 'rm c.txt'"],
		])
		const threadId = (await codexLog({ home })).find((e) => e.kind === 'thread/start' && e.isTask)!.threadId
		const decisions = async () =>
			(await codexLog({ home })).filter((e) => e.kind === 'approval' && e.threadId === threadId).map((e) => [e.command, e.decision])
		expect(await decisions()).toEqual([
			['touch a.txt', 'accept'],
			['touch b.txt', 'accept'],
			['rm c.txt', 'decline'],
			['rm d.txt', 'decline'],
			['touch e.txt', 'accept'],
		])
		expect(brain.events.filter((e) => e.type === 'log' && String(e.msg).startsWith('trust: ')).map((e) => e.msg)).toEqual([
			`trust: command allowed by the user (task ${job}, command, kept)`,
			`trust: command allowed: task ${job} already allowed command`,
			`trust: command skipped by the user (task ${job}, moveToTrash, kept)`,
			`trust: command skipped: task ${job} already skipped moveToTrash`,
			`trust: command allowed: task ${job} already allowed command`,
		])

		// Its next run (a follow-up once it's done) asks again.
		brain.send({ type: 'messageTask', job, text: scripted({ text: 'More.', script: { approve: ['touch f.txt', 'touch g.txt'], reply: 'More done.' } }) })
		await done({ job, text: 'More done.' })
		expect(brain.cards({ job })).toHaveLength(3)

		// Another task asks for itself.
		const other = scripted({ text: 'Make.', script: { approve: ['touch z.txt'], reply: 'Made.' } })
		brain.send(startTasks({ seq: 2, tasks: [{ name: 'Other', brief: other }] }))
		const otherJob = await jobOf({ brain, name: 'Other' })
		await done({ job: otherJob, text: 'Made.' })
		expect(brain.cards({ job: otherJob })).toHaveLength(1)

		// The conversation keeps nothing: each command asks, and its card is as it was.
		brain.send({ type: 'say', seq: 3, text: scripted({ text: 'Here.', script: { approve: ['touch x.txt', 'touch y.txt'], reply: 'Here too.' } }) })
		await brain.event({ what: 'the reply', match: (e) => e.type === 'result' && e.seq === 3 })
		expect(brain.cards({ job: null }).map((card) => [card.question, card.detail])).toEqual([
			['Allow this Codex action?', "/bin/zsh -lc 'touch x.txt'"],
			['Allow this Codex action?', "/bin/zsh -lc 'touch y.txt'"],
		])
	}, 40_000)

	test("a press you allowed reaches the app marked to be checked again; one that didn't ask doesn't", async () => {
		const { brain } = await start({ trust: 'askForRisky' })
		brain.isAllowed = () => true
		brain.screen = (action) =>
			action.name === 'ui_elements' ? 'Messages — "Ada" · \n[1] button "Play"\n[2] button "Send"' : 'Done.'
		const calls = [
			{ tool: 'ui_elements', arguments: {} },
			{ tool: 'press', arguments: { element: 1 } },
			{ tool: 'press', arguments: { element: 2 } },
			{ tool: 'type_into', arguments: { element: 1, text: 'hi' } },
		]
		brain.send(startTasks({ seq: 1, tasks: [{ name: 'Send', brief: scripted({ text: 'Send it.', script: { calls, reply: 'Sent.' } }) }] }))
		const job = await jobOf({ brain, name: 'Send' })
		await brain.event({ what: 'its result', match: (e) => e.type === 'result' && e.job === job && e.text === 'Sent.' })
		expect(brain.cards({ job }).map((card) => card.detail)).toEqual([
			'Zen asks before sending messages. Your answer counts for the rest of this task. Press button "Send" in Messages',
		])
		const acted = brain.events.filter((e) => e.type === 'control' && e.job === job && e.action.name !== 'ui_elements')
		expect(acted.map((e) => [e.action.name, e.action.element, e.action.approved ?? false])).toEqual([
			['press', 1, false],
			['press', 2, true],
			['type_into', 1, false],
		])
	}, 30_000)

	test("a stopped task's turn that goes on is interrupted again, and then Codex is restarted", async () => {
		const { brain, home } = await start()
		const brief = scripted({ text: 'Keep going.', script: { hang: true, stubborn: true } })
		brain.send(startTasks({ seq: 1, tasks: [{ name: 'Stubborn', brief }] }))
		const job = await jobOf({ brain, name: 'Stubborn' })
		await brain.until({
			find: () => brain.events.some((e) => e.type === 'task' && e.job === job && e.sessionId != null),
			what: 'its thread',
		})
		await Bun.sleep(200)
		brain.send({ type: 'stopTask', job })
		await brain.until({ find: () => brain.taskEvents({ job }).at(-1)?.status === 'stopped', what: 'stopped' })
		// Interrupted, then again 4 s on, then Codex is restarted 4 s after that.
		let log: Event[] = []
		const deadline = Date.now() + 15_000
		while (Date.now() < deadline) {
			log = await codexLog({ home })
			if (new Set(log.filter((e) => e.kind === 'started').map((e) => e.pid)).size === 2) break
			await Bun.sleep(100)
		}
		const interrupts = log.filter((e) => e.kind === 'turn/interrupt')
		expect(interrupts).toHaveLength(2)
		expect(interrupts[1]!.at - interrupts[0]!.at).toBeGreaterThanOrEqual(3500)
		// A new Codex took over: the conversation goes on.
		brain.send({ type: 'say', seq: 2, text: 'Hello.' })
		const reply = await brain.event({ what: 'the reply', match: (e) => e.type === 'result' && e.seq === 2 })
		expect(reply.isError).toBe(false)
		const pids = new Set((await codexLog({ home })).filter((e) => e.kind === 'started').map((e) => e.pid))
		expect(pids.size).toBe(2)
	}, 40_000)

	test("a task whose Codex thread is gone starts a new one when it's messaged, and saves it", async () => {
		const home = await makeHome()
		homes.push(home)
		const at = '2026-12-05T10:00:00.000Z'
		const lines = [
			{ taskId: 'tgone1', name: 'Lost', engine: 'chatgpt', sessionId: 'gone-0000', threadId: null, at, brief: 'Find it.' },
			{ taskId: 'tgone1', state: 'done', step: 0, at },
		]
		await writeFile(join(home, '.pixelzen', 'tasks.jsonl'), lines.map((line) => JSON.stringify(line)).join('\n') + '\n')
		const { brain } = await start({ home })
		brain.send({ type: 'messageTask', job: 'tgone1', text: scripted({ text: 'Again.', script: { reply: 'Found it.' } }) })
		await brain.event({ what: 'its result', match: (e) => e.type === 'result' && e.job === 'tgone1' && e.text === 'Found it.' })
		const log = await codexLog({ home })
		expect(log.filter((e) => e.kind === 'thread/resume').map((e) => e.threadId)).toEqual(['gone-0000'])
		const fresh = log.find((e) => e.kind === 'thread/start' && e.isTask)
		expect(fresh).toBeDefined()
		await brain.until({ find: () => brain.taskEvents({ job: 'tgone1' }).at(-1)?.status === 'done', what: 'done' })
		const records = (await savedTasks({ home })).filter((line) => line.taskId === 'tgone1' && line.name != null)
		expect(records.at(-1)).toMatchObject({ sessionId: fresh!.threadId, engine: 'chatgpt' })
	}, 30_000)
})

/** The states a task went through, each once in a row. */
const statuses = ({ brain, job }: { brain: Brain; job: string }) =>
	brain
		.taskEvents({ job })
		.map((e) => e.status)
		.filter((status, i, all) => status !== all[i - 1])

const needsUser = (args: { what: string; open?: string }) => ({ tool: 'needs_user', arguments: args })

/** What a tool call of Codex's came back with (its text, and whether it worked), in the order they were made. */
async function toolCalls({ home, tool }: { home: string; tool: string }) {
	return (await codexLog({ home }))
		.filter((e) => e.kind === 'toolCall' && e.tool === tool)
		.map((e) => ({ text: String(e.result?.contentItems?.[0]?.text ?? ''), isOK: e.result?.success === true }))
}

// Your turn (FOUNDATION-PLAN §6), as on Claude (claude-tasks.test.ts).
describe('your turn on ChatGPT', () => {
	test('a task that needs the user waits for Done, says what for, and never asks a card for it', async () => {
		const { brain, home } = await start({ trust: 'askForRisky' })
		brain.isAllowed = () => true
		const what = 'Sign in to GitHub and pay the invoice'
		const brief = scripted({ text: 'Pay it.', script: { calls: [needsUser({ what, open: 'https://github.com/login' })], reply: 'Paid.' } })
		brain.send(startTasks({ seq: 1, tasks: [{ name: 'Invoice', brief }] }))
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
		// Only a task has the tool, and is told when to use it.
		const started = (await codexLog({ home })).filter((e) => e.kind === 'thread/start')
		expect(started.map((e) => [e.isTask, e.tools.includes('needs_user')])).toEqual([
			[false, false],
			[true, true],
		])
		expect(started[1]?.instructions).toContain('# When only the user can do it')
		// The conversation knows what it waits for.
		const ask = scripted({ text: 'How is it going?', script: { calls: [{ tool: 'list_tasks', arguments: {} }], reply: 'Waiting.' } })
		brain.send({ type: 'say', seq: 2, text: ask })
		await brain.event({ what: 'the reply', match: (e) => e.type === 'result' && e.seq === 2 })
		expect(await toolCalls({ home, tool: 'list_tasks' })).toEqual([
			{ text: `- Invoice: waiting for the user to do this: ${what}`, isOK: true },
		])

		brain.send({ type: 'yourTurnDone', job })
		await brain.event({ what: 'its result', match: (e) => e.type === 'result' && e.job === job && e.text === 'Paid.' })
		await brain.until({ find: () => statuses({ brain, job }).at(-1) === 'done', what: 'done' })
		expect(brain.events.filter((e) => e.type === 'yourTurnEnded')).toEqual([
			{ type: 'yourTurnEnded', id: card.id, job, reason: 'done' },
		])
		expect(await toolCalls({ home, tool: 'needs_user' })).toEqual([{ text: ANSWERS.done({ what }), isOK: true }])
		expect(statuses({ brain, job })).toEqual(['running', 'waiting', 'running', 'done'])
		// "Pay" in what the user is asked to do is no payment: no card, for the task or the conversation.
		expect(brain.cards({ job })).toEqual([])
		expect(brain.cards({ job: null })).toEqual([])
	}, 30_000)

	test("a message to the task is the user's answer; Stop ends the wait with the task", async () => {
		const { brain, home } = await start({ trust: 'askForRisky' })
		const code = scripted({
			text: 'Log in.',
			script: { calls: [needsUser({ what: 'Read me the code on your phone', open: 'Messages' })], reply: 'Logged in.' },
		})
		brain.send(startTasks({ seq: 1, tasks: [{ name: 'Login', brief: code }] }))
		const job = await jobOf({ brain, name: 'Login' })
		const card = await brain.event({ what: 'the card', match: (e) => e.type === 'yourTurn' && e.job === job })
		expect(card.open).toEqual({ kind: 'app', name: 'Messages' })
		brain.send({ type: 'messageTask', job, text: 'It is 482913' })
		await brain.event({ what: 'its result', match: (e) => e.type === 'result' && e.job === job && e.text === 'Logged in.' })
		expect(brain.events.find((e) => e.type === 'yourTurnEnded' && e.job === job)?.reason).toBe('message')
		expect(await toolCalls({ home, tool: 'needs_user' })).toEqual([
			{ text: ANSWERS.message({ text: 'It is 482913' }), isOK: true },
		])
		// The answer went to the call that waited, not into the turn as a follow-up.
		const log = await codexLog({ home })
		expect(log.filter((e) => e.kind === 'turn/steer')).toEqual([])
		expect(log.filter((e) => e.kind === 'turn/start' && e.isTask)).toHaveLength(1)

		const wall = scripted({ text: 'Get in.', script: { calls: [needsUser({ what: 'Solve the CAPTCHA' })], reply: 'In.' } })
		brain.send(startTasks({ seq: 2, tasks: [{ name: 'Wall', brief: wall }] }))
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
		expect(brain.events.filter((e) => e.type === 'result' && e.job === stuck)).toEqual([])
	}, 30_000)

	test('the card comes back at 15, 30 and 45 minutes; after an hour the task stops waiting', async () => {
		const { brain, home } = await start({ trust: 'askForRisky', env: { ZEN_TEST_MINUTE_MS: '20' } })
		const what = 'Approve the sign-in on your phone'
		const brief = scripted({ text: 'Check the bank.', script: { calls: [needsUser({ what })], reply: 'Left for you.' } })
		brain.send(startTasks({ seq: 1, tasks: [{ name: 'Bank', brief }] }))
		const job = await jobOf({ brain, name: 'Bank' })
		await brain.event({ what: 'its result', match: (e) => e.type === 'result' && e.job === job && e.text === 'Left for you.' })
		const cards = brain.events.filter((e) => e.type === 'yourTurn' && e.job === job)
		expect(cards.map((e) => [e.isReminder, e.minutes])).toEqual([[false, 0], ...REMINDER_MINUTES.map((m) => [true, m])])
		expect(new Set(cards.map((e) => e.id)).size).toBe(1)
		const ended = brain.events.find((e) => e.type === 'yourTurnEnded' && e.job === job)
		expect(ended).toMatchObject({ id: cards[0]?.id, reason: 'timedOut' })
		expect(await toolCalls({ home, tool: 'needs_user' })).toEqual([{ text: ANSWERS.timedOut({ what }), isOK: true }])
	}, 30_000)

	test('Open on a file or another kind of link is refused, and nothing waits', async () => {
		const { brain, home } = await start({ trust: 'askForRisky' })
		const calls = [needsUser({ what: 'Open the notes', open: '~/Desktop/notes.txt' }), needsUser({ what: 'Open', open: 'file:///etc/hosts' })]
		brain.send(startTasks({ seq: 1, tasks: [{ name: 'Files', brief: scripted({ text: 'Open.', script: { calls, reply: 'Could not.' } }) }] }))
		const job = await jobOf({ brain, name: 'Files' })
		await brain.event({ what: 'its result', match: (e) => e.type === 'result' && e.job === job && e.text === 'Could not.' })
		const made = await toolCalls({ home, tool: 'needs_user' })
		expect(made.map((call) => call.isOK)).toEqual([false, false])
		expect(made[0]?.text).toStartWith('Open can be a web page (http or https) or an app, not "~/Desktop/notes.txt".')
		expect(brain.events.filter((e) => e.type === 'yourTurn')).toEqual([])
	}, 30_000)
})

describe('routing and the words on cards', () => {
	test('a request goes to the conversation that has its thread, never to another', () => {
		const thread = { threadId: 'a' as string | undefined, name: 'thread' }
		const task = { threadId: 'b' as string | undefined, name: 'task' }
		const closed = { threadId: undefined as string | undefined, name: 'closed' }
		const subscribers = [thread, task, closed]
		expect(requestOwner({ subscribers, params: { threadId: 'b' } })?.name).toBe('task')
		expect(requestOwner({ subscribers, params: { threadId: 'a' } })?.name).toBe('thread')
		expect(requestOwner({ subscribers, params: { conversationId: 'a' } })?.name).toBe('thread')
		// Nobody's thread, no thread at all: nobody answers (it used to be whoever subscribed last).
		expect(requestOwner({ subscribers, params: { threadId: 'c' } })).toBeNull()
		expect(requestOwner({ subscribers, params: {} })).toBeNull()
		expect(requestOwner({ subscribers, params: undefined })).toBeNull()
	})

	test("a command is read without the shell Codex wraps it in", () => {
		expect(shellBody({ command: "/bin/zsh -lc 'rm -rf ~/Desktop/old'" })).toBe('rm -rf ~/Desktop/old')
		expect(shellBody({ command: 'bash -lc "git push origin main"' })).toBe('git push origin main')
		expect(shellBody({ command: "/bin/zsh -lc 'echo '\\''hi'\\'''" })).toBe("echo 'hi'")
		expect(shellBody({ command: 'ls -la' })).toBe('ls -la')
		expect(shellBody({ command: '/bin/zsh -c ls' })).toBe('ls')
	})

	test('what a carried-on task asks to run is checked for anything risky, through the shell and in each part', () => {
		const files = [{ path: '/tmp/a', kind: 'update' as const }]
		expect(riskyCodexAction({ params: { command: "/bin/zsh -lc 'rm draft.txt'" }, files })).toBe('moveToTrash')
		expect(riskyCodexAction({ params: { command: "/bin/zsh -lc 'git push'" }, files })).toBe('gitPush')
		expect(riskyCodexAction({ params: { command: "/bin/zsh -lc 'ls -la'" }, files })).toBeNull()
		const hidden = { command: "/bin/zsh -lc 'cd x && echo ok'", commandActions: [{ type: 'unknown', command: 'sudo rm -rf /' }] }
		expect(riskyCodexAction({ params: hidden, files })).not.toBeNull()
		expect(riskyCodexAction({ params: {}, files: [{ path: '/tmp/a', kind: 'delete' }] })).toBe('moveToTrash')
		expect(riskyCodexAction({ params: {}, files })).toBeNull()
	})

	test("a task's card for what Codex asks says what its answer counts for; the conversation's is as it was", () => {
		const detail = "/bin/zsh -lc 'rm c.txt'"
		const card = (kind: Parameters<typeof codexCard>[0]['kind'], isTask = true, isResuming = false) =>
			codexCard({ kind, detail, isResuming, isTask })
		expect(card('command')).toEqual({
			question: 'Allow this Codex action?',
			detail: `Your answer counts for the rest of this task; Zen still asks before anything risky. ${detail}`,
		})
		expect(card('moveToTrash')).toEqual({
			question: 'Move these to the Trash?',
			detail: `Zen asks before moving things to the Trash. Your answer counts for the rest of this task. ${detail}`,
		})
		expect(card('custom:Invoice').detail).toBe(`Zen asks before anything with "Invoice". Your answer counts for the rest of this task. ${detail}`)
		expect(card('moveToTrash', false)).toEqual({ question: 'Allow this Codex action?', detail })
		expect(card('command', false)).toEqual({ question: 'Allow this Codex action?', detail })
		// Carried on after a cut-off: why it asks again, and nothing about keeping the answer.
		expect(card('moveToTrash', true, true).detail).toBe(
			`This task was cut off, so Zen asks before moving things to the Trash again: it may have happened already. ${detail}`,
		)
		expect(card('command', true, true)).toEqual({ question: 'OK to go ahead?', detail })
	})

	test("a task's steps read as a Claude task's do", () => {
		expect(stepSummary({ name: 'Bash', input: { command: "/bin/zsh -lc 'npm test'" } })).toBe('npm test')
		expect(stepSummary({ name: 'WebSearch', input: { query: 'haiku form' } })).toBe('haiku form')
		// A search has its words only once it's finished; another server's tool has the title the model gave it.
		const search = { type: 'webSearch', id: 's' }
		expect(stepSummary(transcriptTool({ item: search }))).toBe('')
		expect(stepSummary(transcriptTool({ item: { ...search, query: 'haiku form' } }))).toBe('haiku form')
		expect(stepSummary({ name: 'mcp__sheets__read', input: { title: 'Reading the sheet' } })).toBe('Reading the sheet')
		expect(stepSummary({ name: 'mcp__zen__open_application', input: { app: 'Notes' } })).toBe('Notes')
		expect(stepSummary({ name: 'mcp__zen__left_click', input: { coordinate: [1, 2] } })).toBe('')
	})

	test("a thread Codex no longer has is told from other failures", () => {
		expect(isMissingThread({ text: 'Error: thread not found: abc' })).toBe(true)
		expect(isMissingThread({ text: 'no rollout found for thread id abc' })).toBe(true)
		expect(isMissingThread({ text: 'Codex stopped before the request finished.' })).toBe(false)
	})
})

describe('the answer style on ChatGPT (memory.ts)', () => {
	test("goes with the instructions of the thread and of a task, and both have its tool", async () => {
		const home = await makeHome()
		homes.push(home)
		await mkdir(join(home, '.pixelzen', 'memory'), { recursive: true })
		await writeFile(
			join(home, '.pixelzen', 'memory', 'answer-style.md'),
			'---\nname: Answer style\ndescription: x\ntype: feedback\n---\n\nThe yes or no first, then one reason.\n',
		)
		const { brain } = await start({ home })
		const brief = scripted({ text: 'Write a haiku.', script: { steps: 1, reply: 'Wrote a haiku.' } })
		brain.send(startTasks({ seq: 1, tasks: [{ name: 'Haiku', brief }] }))
		const job = await jobOf({ brain, name: 'Haiku' })
		await brain.event({ what: 'its result', match: (e) => e.type === 'result' && e.job === job })
		const started = (await codexLog({ home })).filter((e) => e.kind === 'thread/start')
		expect(started.map((e) => Boolean(e.isTask)).sort()).toEqual([false, true])
		for (const thread of started) {
			expect(thread.instructions).toContain(
				"The user's answer style, which comes before the rules above on how long replies are and how they're worded:\nThe yes or no first, then one reason.",
			)
			expect(thread.tools).toContain('answer_style')
		}
	})
})
