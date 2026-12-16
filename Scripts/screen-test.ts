// Scripts/task-test.sh, part 4: Stop means stop, and one task at a time has the mouse and keyboard
// (docs/zen/FOUNDATION-PLAN.md §4), against the brain built into build/PixelZen.app. Scripts/scripted-claude.ts stands
// in for Claude Code (no Claude, no network, no quota) and uses the screen through Zen's own tools, as Claude Code
// does; this script plays the app: it notes each action the brain asks for and answers it. Nothing touches the screen.
//
// 1. Stop, again and again: a task clicks every 100 ms and is stopped at a random moment. Once the brain says it
//    stopped, nothing of the task's reaches the app. What came between Stop and that is counted: the app refuses
//    those (its ControlGate, tested in Swift and live in task-test.sh).
// 2. Two tasks type at once: their typing never interleaves. The second waits, its card says "Waiting for the screen",
//    and it goes on once the first is done.
// 3. Your own request while a task clicks: yours goes at once; the task waits until your turn ends, then finishes.
// 4. A task stopped while it waits for the screen never uses it; the one using it finishes.
//
// Usage: bun Scripts/screen-test.ts [stop runs (20)]   Prints ✔/✘ lines; exits 1 if any failed.
// ZEN_BRAIN: a brain to test other than the one in build/PixelZen.app (`bun build … --compile`).

import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'

const ROOT = resolve(import.meta.dir, '..')
const BRAIN = process.env.ZEN_BRAIN ?? join(ROOT, 'build/PixelZen.app/Contents/Resources/brain/zen-brain')
const SCRIPTED = join(ROOT, 'Scripts/scripted-claude.ts')
const RUNS = Number(process.argv[2] ?? 20)
/** How long the "app" takes over each action. */
const ACTION_MS = 30
const WORK = join(tmpdir(), 'zen-screen-test')
const REFUSAL = "This was stopped, so Zen didn't do it."
const WAIT = 'mcp__zen__wait_for_screen'

let failures = 0
const ok = (what: string) => console.log(`  ✔ ${what}`)
const fail = (what: string, detail = '') => {
	failures += 1
	console.log(`  ✘ ${what}${detail === '' ? '' : `: ${detail}`}`)
}
const check = (what: string, isTrue: boolean, detail = '') => (isTrue ? ok(what) : fail(what, detail))

if (!existsSync(BRAIN)) {
	console.log(`No brain at ${BRAIN}: run ./build.sh first`)
	process.exit(1)
}

// MARK: The tasks the brain finds

const STOPS = Array.from({ length: RUNS }, (_, i) => `tstop${String(i + 1).padStart(2, '0')}`)
const TYPISTS = ['ttypea', 'ttypeb']
const CLICKER = 'tclicker'
const HOLDER = 'tholder'
const WAITER = 'twaiter'

/** A home where the brain finds finished tasks to message: messaged, each runs again in its own session. */
function setUp(): { home: string; dir: string; state: string } {
	const home = join(WORK, 'home')
	const dir = join(home, 'files')
	const state = join(home, 'scripted')
	for (const folder of [join(home, '.pixelzen', 'threads'), join(home, '.claude'), join(home, 'bin'), join(home, 'tmp')]) {
		mkdirSync(folder, { recursive: true })
	}
	mkdirSync(dir, { recursive: true })
	mkdirSync(state, { recursive: true })
	writeFileSync(join(home, 'bin', 'claude'), `#!/bin/sh\nexec "${process.execPath}" "${SCRIPTED}" "$@"\n`, {
		mode: 0o755,
	})
	const lines: object[] = []
	for (const taskId of [...STOPS, ...TYPISTS, CLICKER, HOLDER, WAITER]) {
		const sessionId = crypto.randomUUID()
		const brief = 'Use the screen as you are told.'
		lines.push({ taskId, name: taskId, sessionId, threadId: null, at: '2026-12-05T09:00:00.000Z', brief })
		lines.push({ taskId, state: 'done', at: '2026-12-05T09:01:00.000Z' })
		const asked = crypto.randomUUID()
		const history = [
			{ type: 'user', uuid: asked, sessionId, timestamp: '2026-12-05T09:00:01.000Z', message: { role: 'user', content: brief } },
			{
				type: 'assistant',
				uuid: crypto.randomUUID(),
				parentUuid: asked,
				sessionId,
				timestamp: '2026-12-05T09:01:00.000Z',
				message: { role: 'assistant', content: [{ type: 'text', text: 'Done.' }] },
			},
		]
		writeFileSync(
			join(home, '.pixelzen', 'threads', `${sessionId}.jsonl`),
			history.map((line) => JSON.stringify(line) + '\n').join(''),
		)
	}
	writeFileSync(join(home, '.pixelzen', 'tasks.jsonl'), lines.map((line) => JSON.stringify(line) + '\n').join(''))
	return { home, dir, state }
}

// MARK: The brain, and the app it talks to

type Event = Record<string, any> & { at: number }

class Brain {
	readonly events: Event[] = []
	/** Tasks stopped "in the app": what they still ask for is refused, as the app's ControlGate does. */
	readonly stopped = new Set<string>()
	private readonly process: ReturnType<typeof Bun.spawn>

	constructor({ home, dir, state }: { home: string; dir: string; state: string }) {
		this.process = Bun.spawn([BRAIN], {
			env: {
				PATH: process.env.PATH ?? '/usr/bin:/bin',
				HOME: home,
				TMPDIR: join(home, 'tmp'),
				ZEN_ENGINE: 'claude',
				ZEN_CLAUDE_PATH: join(home, 'bin', 'claude'),
				ZEN_CODEX_PATH: '/nonexistent/codex',
				ZEN_CHROME: '0',
				// Claude Code's settings and login, in this run's home: a resume copies the login from here. Without it,
				// the SDK would copy the user's real login out of the keychain.
				CLAUDE_CONFIG_DIR: join(home, '.claude'),
				ZEN_TRUST: 'full',
				ZEN_CWD: home,
				ZEN_SCRIPTED_DIR: dir,
				ZEN_SCRIPTED_STATE: state,
			},
			stdin: 'pipe',
			stdout: 'pipe',
			stderr: Bun.file(join(state, 'brain.err')),
		})
		void this.read()
	}

	private async read() {
		const decoder = new TextDecoder()
		let buffer = ''
		for await (const chunk of this.process.stdout as ReadableStream<Uint8Array>) {
			buffer += decoder.decode(chunk, { stream: true })
			let newline: number
			while ((newline = buffer.indexOf('\n')) >= 0) {
				const line = buffer.slice(0, newline)
				buffer = buffer.slice(newline + 1)
				if (line.trim() === '') continue
				try {
					const event = { ...JSON.parse(line), at: Date.now() }
					this.events.push(event)
					if (event.type === 'control') this.act(event)
					if (event.type === 'confirm') this.send({ type: 'confirmResult', id: event.id, isAllowed: true })
				} catch {}
			}
		}
	}

	/** Does what the brain asks, as the app would: after a moment, or refused at once for a task stopped here. */
	private act(event: Event) {
		const isRefused = event.job != null && this.stopped.has(event.job)
		const answer = () =>
			this.send({
				type: 'controlResult',
				id: event.id,
				text: isRefused ? REFUSAL : 'Done.',
				isError: isRefused,
				images: [],
			})
		if (isRefused) answer()
		else setTimeout(answer, ACTION_MS)
	}

	send(command: object) {
		const stdin = this.process.stdin as import('bun').FileSink
		stdin.write(JSON.stringify(command) + '\n')
		stdin.flush()
	}

	async until({ what, check, ms = 20_000 }: { what: string; check: () => boolean; ms?: number }) {
		const end = Date.now() + ms
		while (!check()) {
			if (Date.now() > end) throw new Error(`timed out waiting for ${what}`)
			await Bun.sleep(10)
		}
	}

	/** Where in what the brain said the first event matching `match` is, or -1. */
	indexOf = (match: (e: Event) => boolean) => this.events.findIndex(match)
	controls = (job: string | null) =>
		this.events.filter((e) => e.type === 'control' && (job == null ? e.job == null : e.job === job))
	status = (job: string, status: string) => this.indexOf((e) => e.type === 'task' && e.job === job && e.status === status)
	waited = (job: string | null) =>
		this.events.some((e) => e.type === 'tool' && e.name === WAIT && (job == null ? e.job == null : e.job === job))

	async close() {
		;(this.process.stdin as import('bun').FileSink).end()
		const exited = await Promise.race([this.process.exited.then(() => true), Bun.sleep(5_000).then(() => false)])
		if (!exited) {
			this.process.kill(9)
			await this.process.exited
		}
	}
}

// MARK: 1. Stop

async function stops(brain: Brain) {
	let between = 0
	let late = 0
	let waits = 0
	const notes: string[] = []
	for (const job of STOPS) {
		brain.send({ type: 'messageTask', job, text: 'SCREEN click 60 every 100' })
		const clicks = 2 + Math.floor(Math.random() * 5)
		await brain.until({ what: `${clicks} clicks of ${job}`, check: () => brain.controls(job).length >= clicks })
		await Bun.sleep(Math.floor(Math.random() * 130))
		const stopAt = brain.events.length
		// As the app does: refused from now on in the app, and the brain told.
		brain.stopped.add(job)
		brain.send({ type: 'stopTask', job })
		await brain.until({ what: `${job} to stop`, check: () => brain.status(job, 'stopped') >= 0 })
		const stoppedAt = brain.status(job, 'stopped')
		// Whatever was on its way has time to show up.
		await Bun.sleep(600)
		const ofJob = (e: Event) => e.type === 'control' && e.job === job
		const after = brain.events.slice(stoppedAt).filter(ofJob).length
		const inBetween = brain.events.slice(stopAt, stoppedAt).filter(ofJob).length
		late += after
		between += inBetween
		if (brain.waited(job)) waits += 1
		notes.push(`${brain.controls(job).length}${inBetween > 0 ? `+${inBetween}` : ''}${after > 0 ? `!${after}` : ''}`)
	}
	console.log(`Stop, ${RUNS} runs (clicks before the stop${between > 0 ? ', +refused by the app' : ''}): ${notes.join(' ')}`)
	console.log(`  (${between} click(s) came between Stop and the brain stopping the task: the app refused them)`)
	check(`no click reached the app once the brain had stopped the task, in ${RUNS} runs`, late === 0, `${late} did`)
	check('none of them had to wait for the screen: a stopped task lets go of it', waits === 0, `${waits} waited`)
}

// MARK: 2. Two typists

async function typists(brain: Brain) {
	const [a, b] = TYPISTS as [string, string]
	brain.send({ type: 'messageTask', job: a, text: 'SCREEN type alpha 10 every 60' })
	brain.send({ type: 'messageTask', job: b, text: 'SCREEN type beta 10 every 60' })
	await brain.until({
		what: 'both typists to finish',
		check: () => brain.status(a, 'done') >= 0 && brain.status(b, 'done') >= 0,
		ms: 40_000,
	})
	const typed = brain.events.filter((e) => e.type === 'control' && e.action?.name === 'type' && TYPISTS.includes(e.job))
	const order = typed.map((e) => (e.job === a ? 'a' : 'b')).join('')
	const switches = [...order].filter((who, i) => i > 0 && who !== order[i - 1]).length
	console.log(`Two tasks typing at once: ${order}`)
	check('their typing never interleaved', switches === 1, `${switches} switches`)
	check(
		'each typed all of it, in order',
		[a, b].every((job) => {
			const texts = typed.filter((e) => e.job === job).map((e) => e.action.text)
			const word = job === a ? 'alpha' : 'beta'
			return texts.join('') === Array.from({ length: 10 }, (_, i) => `${word}${i + 1} `).join('')
		}),
	)
	const second = order.startsWith('a') ? b : a
	const first = second === a ? b : a
	check('the second waited, and its card said so', brain.waited(second) && !brain.waited(first))
	const firstDone = brain.status(first, 'done')
	const secondTyping = brain.indexOf((e) => e.type === 'control' && e.job === second && e.action?.name === 'type')
	check('it went on once the first was done', secondTyping > firstDone, `typed at ${secondTyping}, done at ${firstDone}`)
}

// MARK: 3. Your request first

async function yoursFirst(brain: Brain) {
	brain.send({ type: 'messageTask', job: CLICKER, text: 'SCREEN click 25 every 100' })
	await brain.until({ what: 'the task to click', check: () => brain.controls(CLICKER).length >= 3 })
	const saidAt = Date.now()
	brain.send({ type: 'say', text: 'SCREEN type now 4 every 50', seq: 1 })
	await brain.until({ what: 'your turn to end', check: () => brain.indexOf((e) => e.type === 'idle' && e.seq === 1) >= 0 })
	await brain.until({ what: 'the task to finish', check: () => brain.status(CLICKER, 'done') >= 0, ms: 30_000 })
	const yours = brain.controls(null)
	const firstYours = brain.indexOf((e) => e.type === 'control' && e.job == null)
	const idleAt = brain.indexOf((e) => e.type === 'idle' && e.seq === 1)
	const during = brain.events.slice(firstYours, idleAt).filter((e) => e.type === 'control' && e.job === CLICKER)
	console.log(
		`Your request while a task clicks: yours began ${yours[0] == null ? '-' : yours[0].at - saidAt} ms after you asked; ` +
			`the task clicked ${brain.controls(CLICKER).length} times`,
	)
	check('yours was done in full, and never waited', yours.length === 4 && !brain.waited(null), `${yours.length} typed`)
	check('the task did nothing while your turn ran', during.length === 0, `${during.length} clicks`)
	check(
		'the task waited (its card said so), then finished every click',
		brain.waited(CLICKER) && brain.controls(CLICKER).length === 25,
		`${brain.controls(CLICKER).length} clicks`,
	)
}

// MARK: 4. Stopped while it waits

async function stoppedWhileWaiting(brain: Brain) {
	brain.send({ type: 'messageTask', job: HOLDER, text: 'SCREEN click 15 every 100' })
	await brain.until({ what: 'the first task to click', check: () => brain.controls(HOLDER).length >= 2 })
	brain.send({ type: 'messageTask', job: WAITER, text: 'SCREEN type gamma 5 every 50' })
	await brain.until({ what: 'the second to wait for the screen', check: () => brain.waited(WAITER), ms: 5_000 }).catch(
		() => {},
	)
	brain.stopped.add(WAITER)
	brain.send({ type: 'stopTask', job: WAITER })
	await brain.until({ what: 'it to stop', check: () => brain.status(WAITER, 'stopped') >= 0 })
	await brain.until({ what: 'the first to finish', check: () => brain.status(HOLDER, 'done') >= 0, ms: 30_000 })
	await Bun.sleep(600)
	console.log(`A task stopped while it waited: it typed ${brain.controls(WAITER).length} times`)
	check('it waited for the screen, then never used it', brain.waited(WAITER) && brain.controls(WAITER).length === 0)
	check('the task using it finished every click', brain.controls(HOLDER).length === 15, `${brain.controls(HOLDER).length}`)
}

// MARK: Main

rmSync(WORK, { recursive: true, force: true })
mkdirSync(WORK, { recursive: true })
const paths = setUp()
const brain = new Brain(paths)
try {
	await brain.until({ what: 'the brain to be ready', check: () => brain.events.some((e) => e.type === 'ready') })
	await stops(brain)
	await typists(brain)
	await yoursFirst(brain)
	await stoppedWhileWaiting(brain)
} catch (error) {
	fail('the harness', String(error))
}
await brain.close()
const logged = existsSync(join(paths.dir, 'screen.log')) ? readFileSync(join(paths.dir, 'screen.log'), 'utf8') : ''
const noResult = logged.split('\n').filter((line) => line.includes('no result'))
check('every call reached Zen through the SDK', noResult.length === 0, noResult.slice(0, 2).join(' | '))
console.log(failures === 0 ? `✔ All screen checks passed (${RUNS} Stop runs)` : `✘ ${failures} check(s) failed`)
if (failures === 0) rmSync(WORK, { recursive: true, force: true })
else console.log(`  (left for a look: ${WORK})`)
process.exit(failures === 0 ? 0 : 1)
