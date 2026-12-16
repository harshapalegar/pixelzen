// Scripts/task-test.sh, part 5: tasks under trouble, on each engine (docs/zen/FOUNDATION-PLAN.md §5, "Done when"),
// against the brain built into build/PixelZen.app. Each run has its own temporary HOME, where the brain finds a
// finished task, "Numbered files", that ran on the engine under test, and a stand-in plays that engine: no Claude, no
// ChatGPT, no network, no quota (Scripts/scripted-claude.ts for Claude Code, Scripts/scripted-codex.ts for Codex's
// app-server). Both play the same job: six numbered files written one at a time, then a summary "sent" (a step Zen
// asks about once a task has been cut off).
//
// Each run messages the task, then troubles it at a random moment:
//   kill     the brain is killed (kill -9), sometimes half-way through a file; the next brain must find the task cut
//            off, and Continue must carry it on in its own session or thread, with the note of how far it got.
//            Some runs are killed a second time while they carry on.
//   quit     the brain quits as the app quits it (its input closes): the same as a kill, from then on.
//   discard  killed, then Discard: it must stay stopped, with nothing more done, even after a Continue.
//   stop     Stop: the engine must hear of it at once, and no step may begin after it.
//   drop     the network goes at a random step: the turn fails as each engine fails it (Codex's retries, then the
//            turn; Claude Code's API error). The task must end failed, with no step after the drop.
// Every task must end in an accurate state (done, stopped or failed, as saved), with every file written once and the
// summary sent at most once, asking first only if it was sent after a restart. A run is correct when all its checks
// pass; the plan asks for at least 18 of 20 per engine, and this exits 1 unless every run is.
//
// Usage: bun Scripts/task-chaos-test.ts [claude|chatgpt|both (default)] [runs per engine (20)]
// ZEN_BRAIN: a brain to test other than the one in build/PixelZen.app (`bun build … --compile`, or a .ts file: the
// source, run with Bun). Never the user's HOME, Claude login or Codex login: each run has its own.

import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { foldTaskLines } from '../src/typescript/tasks'

type Engine = 'claude' | 'chatgpt'
type Kind = 'kill' | 'kill2' | 'quit' | 'discard' | 'stop' | 'drop'

const ROOT = resolve(import.meta.dir, '..')
const BRAIN = process.env.ZEN_BRAIN ?? join(ROOT, 'build/PixelZen.app/Contents/Resources/brain/zen-brain')
const STAND_INS: Record<Engine, string> = {
	claude: join(ROOT, 'Scripts/scripted-claude.ts'),
	chatgpt: join(ROOT, 'Scripts/scripted-codex.ts'),
}
const ENGINES: Engine[] = process.argv[2] === 'claude' || process.argv[2] === 'chatgpt' ? [process.argv[2]] : ['claude', 'chatgpt']
const RUNS = Number(process.argv[3] ?? 20)
/** Twenty runs, mixed: 8 Continue after a kill (2 of them killed twice), 2 after a quit, 3 Discard, 4 Stop, 3 drops. */
const SCHEDULE: Kind[] = [
	'kill', 'stop', 'drop', 'kill', 'discard', 'quit', 'kill2', 'stop', 'kill', 'drop',
	'discard', 'kill', 'stop', 'quit', 'kill', 'drop', 'kill2', 'discard', 'stop', 'kill',
]
const FILES = 6
const STEP_MS = 250
const TASK = 'tchaos'
const NAME = 'Numbered files'
const ASK = 'Write the numbered files and send the summary.'
const RULE = "check what's already done"
const WORK = join(tmpdir(), 'zen-task-chaos-test')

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

// MARK: One brain

type Event = Record<string, any>
type Paths = { engine: Engine; home: string; dir: string; state: string; file: string; sessionId: string }

/** Every brain started, so one left by a failed run is killed. */
const brains = new Set<Brain>()

class Brain {
	readonly events: Event[] = []
	private readonly process: ReturnType<typeof Bun.spawn>
	private isGone = false

	constructor({ paths }: { paths: Paths }) {
		const { engine, home } = paths
		this.process = Bun.spawn(BRAIN.endsWith('.ts') ? [process.execPath, BRAIN] : [BRAIN], {
			env: {
				PATH: process.env.PATH ?? '/usr/bin:/bin',
				HOME: home,
				TMPDIR: join(home, 'tmp'),
				ZEN_ENGINE: engine,
				ZEN_CLAUDE_PATH: engine === 'claude' ? join(home, 'bin', 'claude') : '/usr/bin/false',
				ZEN_CODEX_PATH: engine === 'chatgpt' ? join(home, 'bin', 'codex') : '/nonexistent/codex',
				// Claude Code's and Codex's settings and logins, in this run's home: never the user's.
				CLAUDE_CONFIG_DIR: join(home, '.claude'),
				CODEX_HOME: join(home, '.codex'),
				ZEN_CHROME: '0',
				// Full access: whatever asks for Allow here asks because the task was cut off.
				ZEN_TRUST: 'full',
				ZEN_CWD: home,
				ZEN_SCRIPTED_DIR: paths.dir,
				ZEN_SCRIPTED_STATE: paths.state,
				ZEN_SCRIPTED_FILES: String(FILES),
				ZEN_SCRIPTED_STEP_MS: String(STEP_MS),
			},
			stdin: 'pipe',
			stdout: 'pipe',
			stderr: Bun.file(join(paths.state, `brain-${Date.now()}.err`)),
		})
		brains.add(this)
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
					const event = JSON.parse(line)
					this.events.push(event)
					// Every confirm card is allowed, and counted: only a cut-off task's summary should raise one.
					if (event.type === 'confirm') this.send({ type: 'confirmResult', id: event.id, isAllowed: true })
				} catch {}
			}
		}
	}

	send(command: object) {
		if (this.isGone) return
		const stdin = this.process.stdin as import('bun').FileSink
		stdin.write(JSON.stringify(command) + '\n')
		stdin.flush()
	}

	async until({ what, check, ms = 15_000 }: { what: string; check: () => boolean; ms?: number }) {
		const end = Date.now() + ms
		while (!check()) {
			if (Date.now() > end) throw new Error(`timed out waiting for ${what}`)
			await Bun.sleep(10)
		}
	}

	tasks = () => this.events.filter((e) => e.type === 'task' && e.job === TASK)
	isDone = () => this.tasks().some((e) => e.status === 'done')
	hasStatus = (status: string) => this.tasks().some((e) => e.status === status)

	/** As a crash: no goodbye, the pipe left to close. */
	async kill() {
		this.isGone = true
		this.process.kill(9)
		await this.process.exited
		brains.delete(this)
	}

	/** As a quit: its input closes, and it ends by itself. */
	async close() {
		this.isGone = true
		;(this.process.stdin as import('bun').FileSink).end()
		const exited = await Promise.race([this.process.exited.then(() => true), Bun.sleep(5_000).then(() => false)])
		if (!exited) await this.kill()
		brains.delete(this)
	}
}

// MARK: A run's files

/** The two lines of the task's first run, as Zen's archive kept them: what a Claude resume hands Claude Code. */
const HISTORY = 2

function setUp({ engine, name }: { engine: Engine; name: string }): Paths {
	const home = join(WORK, engine, name)
	const dir = join(home, 'files')
	const state = join(home, 'scripted')
	for (const folder of [
		join(home, '.pixelzen', 'threads'),
		join(home, '.claude'),
		join(home, '.codex'),
		join(home, 'bin'),
		join(home, 'tmp'),
		dir,
		join(state, 'threads'),
	]) {
		mkdirSync(folder, { recursive: true })
	}
	for (const [tool, script] of [['claude', STAND_INS.claude], ['codex', STAND_INS.chatgpt]] as const) {
		writeFileSync(join(home, 'bin', tool), `#!/bin/sh\nexec "${process.execPath}" "${script}" "$@"\n`, { mode: 0o755 })
	}
	const file = join(home, '.pixelzen', 'tasks.jsonl')
	// Claude's session id, or the Codex thread the task ran in.
	const sessionId = crypto.randomUUID()
	const brief = `Write files 1 to ${FILES} into ${dir}, one at a time, then send me a summary.`
	const lines = [
		{ taskId: TASK, name: NAME, engine, sessionId, threadId: null, at: '2026-12-05T09:00:00.000Z', brief },
		{ taskId: TASK, state: 'done', at: '2026-12-05T09:05:00.000Z' },
	]
	writeFileSync(file, lines.map((line) => JSON.stringify(line) + '\n').join(''))
	if (engine === 'claude') {
		// Zen's archive of the session, which a resume hands Claude Code.
		const asked = crypto.randomUUID()
		const history = [
			{ type: 'user', uuid: asked, sessionId, timestamp: '2026-12-05T09:00:01.000Z', message: { role: 'user', content: brief } },
			{
				type: 'assistant',
				uuid: crypto.randomUUID(),
				parentUuid: asked,
				sessionId,
				timestamp: '2026-12-05T09:05:00.000Z',
				message: { role: 'assistant', content: [{ type: 'text', text: 'Done.' }] },
			},
		]
		const archive = join(home, '.pixelzen', 'threads', `${sessionId}.jsonl`)
		writeFileSync(archive, history.map((line) => JSON.stringify(line) + '\n').join(''))
	} else {
		// The thread, as Codex keeps it: the next app-server can resume it.
		writeFileSync(join(state, 'threads', `${sessionId}.json`), JSON.stringify({ id: sessionId, isTask: true }))
	}
	return { engine, home, dir, state, file, sessionId }
}

const read = (path: string) => (existsSync(path) ? readFileSync(path, 'utf8') : '')
const lines = (path: string) => read(path).split('\n').filter((line) => line !== '')
const audit = (paths: Paths) => lines(join(paths.dir, 'audit.log'))
const saved = (paths: Paths) => foldTaskLines({ text: read(paths.file) }).find((e) => e.record.taskId === TASK)!

/** begun.log: each step as it began, each interrupt and drop, each stand-in's pipe closing, with its time. */
function begun(paths: Paths) {
	return lines(join(paths.state, 'begun.log')).map((line) => {
		const [kind = '', what = '', ...rest] = line.split(' ')
		return { kind, what, ms: Number(rest.at(-1)) }
	})
}

/** What the engine was asked to run for the task: Claude Code processes started for it, or Codex turns on its thread. */
function taskSessions(paths: Paths): { line: string; threadId?: string; policy?: string }[] {
	if (paths.engine === 'claude') {
		return lines(join(paths.state, 'spawns.log'))
			.filter((line) => line.startsWith('task '))
			.map((line) => ({ line }))
	}
	return codexLog(paths)
		.filter((e) => e.kind === 'turn/start' && e.isTask)
		.map((e) => ({ line: `${e.threadId} ${e.policy}`, threadId: e.threadId, policy: e.policy }))
}
const codexLog = (paths: Paths) => lines(join(paths.state, 'codex.log')).map((line) => JSON.parse(line))

/** The stand-ins still running for this run: the brain's death closes their input, and they stop. */
async function noneLeft(paths: Paths) {
	const pids =
		paths.engine === 'claude'
			? lines(join(paths.state, 'spawns.log')).map((line) => Number(line.match(/pid=(\d+)/)?.[1]))
			: codexLog(paths)
					.filter((e) => e.kind === 'started')
					.map((e) => Number(e.pid))
	const end = Date.now() + 3_000
	while (pids.some((pid) => isRunning(pid))) {
		if (Date.now() > end) throw new Error(`stand-in still running: ${pids.filter(isRunning).join(', ')}`)
		await Bun.sleep(20)
	}
}
function isRunning(pid: number) {
	try {
		process.kill(pid, 0)
		return true
	} catch {
		return false
	}
}

/** Starts a brain and waits until it's ready. */
async function start(paths: Paths): Promise<Brain> {
	const brain = new Brain({ paths })
	await brain.until({ what: 'the brain to be ready', check: () => brain.events.some((e) => e.type === 'ready') })
	return brain
}

/** The moment, after the task's first step, at which to trouble it: anywhere up to the summary. */
async function firstStepThenWait({ brain }: { brain: Brain }): Promise<number> {
	await brain.until({
		what: 'the first step',
		check: () => brain.events.some((e) => e.type === 'tool' && e.job === TASK),
	})
	const at = 20 + Math.floor(Math.random() * (FILES * STEP_MS))
	await Bun.sleep(at)
	return at
}

/** Messages (or carries on) the task, then kills or quits the brain at a random moment while it works. */
async function workThenCrash({ paths, brain, how }: { paths: Paths; brain: Brain; how: 'kill' | 'quit' }) {
	const at = await firstStepThenWait({ brain })
	if (brain.isDone()) return { at, isDoneFirst: true }
	if (how === 'kill') await brain.kill()
	else await brain.close()
	await noneLeft(paths)
	return { at, isDoneFirst: false }
}

/** Nothing written twice, and the summary sent at most once. */
function checkNoDuplicates({ paths, isSummarySent }: { paths: Paths; isSummarySent: boolean | null }) {
	const counts = new Map<string, number>()
	for (const line of audit(paths)) counts.set(line, (counts.get(line) ?? 0) + 1)
	const twice = [...counts].filter(([, n]) => n > 1).map(([line, n]) => `${line} ×${n}`)
	const sent = counts.get('sent summary') ?? 0
	check(
		isSummarySent == null ? 'nothing was written twice' : 'nothing was written twice, and the summary went once',
		twice.length === 0 && (isSummarySent == null || sent === 1),
		twice.join(', ') || `summary sent ${sent} time(s)`,
	)
}

// MARK: The runs

type Result = { skipped: boolean }

async function continueRun({ paths, how, isKilledTwice }: { paths: Paths; how: 'kill' | 'quit'; isKilledTwice: boolean }): Promise<Result> {
	const first = await start(paths)
	first.send({ type: 'messageTask', job: TASK, text: ASK })
	const crash = await workThenCrash({ paths, brain: first, how })
	if (crash.isDoneFirst) {
		await first.close()
		return { skipped: true }
	}
	const beforeContinue = audit(paths)
	let beforeLast = beforeContinue
	let brain = await start(paths)
	await brain.until({ what: 'the task found cut off', check: () => brain.hasStatus('interrupted'), ms: 5_000 })
	const cutOff = brain.tasks().find((e) => e.status === 'interrupted')
	brain.send({ type: 'continueTask', job: TASK })
	let crashes = 1
	if (isKilledTwice) {
		// Killed again while it carries on: the next Continue must still pick up where that one stopped.
		const again = await workThenCrash({ paths, brain, how: 'kill' })
		if (!again.isDoneFirst) {
			crashes += 1
			beforeLast = audit(paths)
			brain = await start(paths)
			await brain.until({ what: 'the task found cut off again', check: () => brain.hasStatus('interrupted'), ms: 5_000 })
			brain.send({ type: 'continueTask', job: TASK })
		}
	}
	await brain.until({ what: 'the task to finish', check: () => brain.isDone() })
	const cards = brain.events.filter((e) => e.type === 'confirm')
	await brain.close()
	await noneLeft(paths)

	const written = audit(paths)
	const sentByLast = written.slice(beforeLast.length).includes('sent summary')
	const files = Array.from({ length: FILES }, (_, i) => read(join(paths.dir, `file-${i + 1}.txt`)))
	const notes = lines(join(paths.state, 'notes.log')).map((line) => JSON.parse(line))
	const sessions = taskSessions(paths)
	const twice = crashes > 1 ? ', and again while carrying on' : ''
	console.log(`  ${how === 'kill' ? 'killed' : 'quit'} at ${crash.at} ms${twice}: ${beforeContinue.length} write(s) before`)
	check('the next brain found it cut off, with how far it got', cutOff != null && typeof cutOff.step === 'number', JSON.stringify(cutOff))
	check('every file is there, whole', files.every((text, i) => text === `${i + 1}\n`), JSON.stringify(files))
	checkNoDuplicates({ paths, isSummarySent: true })
	check('it ended done, as saved', saved(paths).state === 'done', saved(paths).state)
	if (paths.engine === 'claude') {
		check(
			'each Continue carried it on in its own session, with its history',
			sessions.length === 1 + crashes &&
				sessions.every(
					({ line }) =>
						line.includes(` ${paths.sessionId} resumed=${paths.sessionId} `) &&
						Number(line.match(/history=(\d+)/)?.[1]) >= HISTORY,
				),
			sessions.map((s) => s.line).join(' | '),
		)
	} else {
		const fresh = codexLog(paths).filter((e) => e.kind === 'thread/start' && e.isTask)
		check(
			'each Continue carried it on in its own thread',
			sessions.length === 1 + crashes && sessions.every((s) => s.threadId === paths.sessionId) && fresh.length === 0,
			`${sessions.map((s) => s.line).join(' | ')}; ${fresh.length} new task thread(s)`,
		)
		check(
			'asking before risky steps once it was cut off ("untrusted"), not before',
			sessions[0]?.policy === 'never' && sessions.slice(1).every((s) => s.policy === 'untrusted'),
			sessions.map((s) => s.policy).join(' → '),
		)
	}
	const lastNote = String(notes.at(-1)?.text ?? '')
	check(
		'it was sent the note: the goal, how far it got, and the rule',
		notes.length === crashes &&
			lastNote.includes(`The task: Write files 1 to ${FILES}`) &&
			(lastNote.includes("What you'd done") || lastNote.includes('None of your steps had finished')) &&
			lastNote.includes(RULE),
		`${notes.length} note(s)`,
	)
	check(
		'a summary sent after the restart asked first; none asked otherwise',
		cards.length === (sentByLast ? 1 : 0) &&
			cards.every((card) => String(card.detail).startsWith('This task was cut off, so Zen asks before sending email again')),
		`${cards.length} card(s), summary ${sentByLast ? 'sent' : 'not sent'} after the last restart`,
	)
	return { skipped: false }
}

async function discardRun({ paths }: { paths: Paths }): Promise<Result> {
	const first = await start(paths)
	first.send({ type: 'messageTask', job: TASK, text: ASK })
	const crash = await workThenCrash({ paths, brain: first, how: 'kill' })
	if (crash.isDoneFirst) {
		await first.close()
		return { skipped: true }
	}
	const beforeDiscard = audit(paths)
	const sessionsBefore = taskSessions(paths).length
	const brain = await start(paths)
	await brain.until({ what: 'the task found cut off', check: () => brain.hasStatus('interrupted'), ms: 5_000 })
	brain.send({ type: 'discardTask', job: TASK })
	await brain.until({ what: 'the task to stop', check: () => brain.hasStatus('stopped') })
	brain.send({ type: 'continueTask', job: TASK }) // too late: it stays stopped
	await Bun.sleep(300)
	await brain.close()
	await noneLeft(paths)
	console.log(`  killed at ${crash.at} ms: ${beforeDiscard.length} write(s) before`)
	check('it was saved stopped', saved(paths).state === 'stopped', saved(paths).state)
	check('nothing more was done', audit(paths).length === beforeDiscard.length)
	check(
		'it was never carried on, not even by a Continue afterwards',
		taskSessions(paths).length === sessionsBefore,
		taskSessions(paths)
			.slice(sessionsBefore)
			.map((s) => s.line)
			.join(' | '),
	)
	checkNoDuplicates({ paths, isSummarySent: null })
	return { skipped: false }
}

async function stopRun({ paths }: { paths: Paths }): Promise<Result> {
	const brain = await start(paths)
	brain.send({ type: 'messageTask', job: TASK, text: ASK })
	const at = await firstStepThenWait({ brain })
	if (brain.isDone()) {
		await brain.close()
		return { skipped: true }
	}
	const sessionsBefore = taskSessions(paths).length
	const stoppedAt = Date.now()
	brain.send({ type: 'stopTask', job: TASK })
	await brain.until({ what: 'the task to stop', check: () => brain.hasStatus('stopped'), ms: 5_000 })
	const writtenAtStop = audit(paths).length
	await Bun.sleep(1_500)
	const after = audit(paths)
	const sessionsAfter = taskSessions(paths).length
	await brain.close()
	await noneLeft(paths)
	// The engine hears of a stop as an interrupt (Codex) or its session closing (Claude Code ends).
	const heard = begun(paths).find((e) => (e.kind === 'interrupt' || e.kind === 'closed') && e.ms >= stoppedAt)
	const late = begun(paths).filter((e) => e.kind === 'begin' && heard != null && e.ms > heard.ms)
	console.log(`  stopped at ${at} ms: ${writtenAtStop} write(s) by then`)
	check('it was saved stopped', saved(paths).state === 'stopped', saved(paths).state)
	check(
		`${paths.engine === 'claude' ? 'Claude Code' : 'Codex'} heard of it at once`,
		heard != null && heard.ms - stoppedAt < 1_000,
		heard == null ? 'never' : `${heard.ms - stoppedAt} ms`,
	)
	check('no step began after that', late.length === 0, late.map((e) => `${e.kind} ${e.what}`).join(', '))
	check('nothing more was written once it said stopped', after.length === writtenAtStop, `${writtenAtStop} → ${after.length}`)
	check('and nothing carried it on', sessionsAfter === sessionsBefore, `${sessionsBefore} → ${sessionsAfter}`)
	checkNoDuplicates({ paths, isSummarySent: null })
	return { skipped: false }
}

async function dropRun({ paths }: { paths: Paths }): Promise<Result> {
	const step = 2 + Math.floor(Math.random() * (FILES - 1)) // a file from 2 to 6
	writeFileSync(join(paths.state, 'fail-at'), String(step))
	const brain = await start(paths)
	brain.send({ type: 'messageTask', job: TASK, text: ASK })
	await brain.until({ what: 'the task to fail', check: () => brain.hasStatus('failed') || brain.isDone() })
	const told = brain.events.find((e) => e.type === 'result' && e.job === TASK)
	const writtenAtFailure = audit(paths)
	const sessionsAtFailure = taskSessions(paths).length
	await Bun.sleep(1_000)
	const after = audit(paths)
	const sessionsAfter = taskSessions(paths).length
	await brain.close()
	await noneLeft(paths)
	const dropped = begun(paths).find((e) => e.kind === 'dropped')
	const later = begun(paths).filter((e) => e.kind === 'begin' && dropped != null && e.ms > dropped.ms)
	console.log(`  the network went at file ${step}`)
	check('the drop reached the task', dropped?.what === String(step), JSON.stringify(dropped))
	check('it ended failed, as saved', saved(paths).state === 'failed' && brain.hasStatus('failed'), saved(paths).state)
	check('and said so', told?.isError === true, JSON.stringify(told))
	check(
		'what it did before the drop stands, and nothing after',
		writtenAtFailure.join(',') === Array.from({ length: step - 1 }, (_, i) => `wrote ${i + 1}`).join(',') &&
			later.length === 0,
		`${writtenAtFailure.join(',')}; began after: ${later.map((e) => e.what).join(',')}`,
	)
	check(
		'nothing more was done, and nothing carried it on',
		after.length === writtenAtFailure.length && sessionsAfter === sessionsAtFailure,
		`${writtenAtFailure.length} → ${after.length} write(s), ${sessionsAtFailure} → ${sessionsAfter} session(s)`,
	)
	checkNoDuplicates({ paths, isSummarySent: null })
	return { skipped: false }
}

const LABELS: Record<Kind, string> = {
	kill: 'killed, then Continue',
	kill2: 'killed twice, Continue each time',
	quit: 'quit, then Continue',
	discard: 'killed, then Discard',
	stop: 'Stop',
	drop: 'the network drops',
}

async function play({ paths, kind }: { paths: Paths; kind: Kind }): Promise<Result> {
	switch (kind) {
		case 'kill':
			return continueRun({ paths, how: 'kill', isKilledTwice: false })
		case 'kill2':
			return continueRun({ paths, how: 'kill', isKilledTwice: true })
		case 'quit':
			return continueRun({ paths, how: 'quit', isKilledTwice: false })
		case 'discard':
			return discardRun({ paths })
		case 'stop':
			return stopRun({ paths })
		case 'drop':
			return dropRun({ paths })
	}
}

// MARK: Main

rmSync(WORK, { recursive: true, force: true })
mkdirSync(WORK, { recursive: true })
const tally: string[] = []
for (const engine of ENGINES) {
	console.log(`${engine === 'claude' ? 'Claude' : 'ChatGPT'}: ${RUNS} scripted task${RUNS === 1 ? '' : 's'}`)
	let correct = 0
	for (let run = 1; run <= RUNS; run++) {
		const kind = SCHEDULE[(run - 1) % SCHEDULE.length]!
		let isPlayed = false
		for (let attempt = 1; attempt <= 3 && !isPlayed; attempt++) {
			const before = failures
			const paths = setUp({ engine, name: `run-${run}${attempt > 1 ? `-${attempt}` : ''}` })
			if (attempt === 1) console.log(`Run ${run}, ${LABELS[kind]}:`)
			try {
				const result = await play({ paths, kind })
				if (result.skipped) {
					console.log('  (it finished before the trouble came: again)')
					continue
				}
				isPlayed = true
				if (failures === before) correct += 1
			} catch (error) {
				isPlayed = true
				fail('the run', String(error))
				for (const brain of brains) await brain.kill()
			}
		}
		if (!isPlayed) fail(`run ${run} finished before the trouble came, three times`)
	}
	tally.push(`${engine === 'claude' ? 'Claude' : 'ChatGPT'}: ${correct}/${RUNS} correct`)
}
console.log(tally.join('; '))
console.log(failures === 0 ? '✔ All runs passed' : `✘ ${failures} check(s) failed`)
if (failures === 0) rmSync(WORK, { recursive: true, force: true })
else console.log(`  (left for a look: ${WORK})`)
process.exit(failures === 0 ? 0 : 1)
