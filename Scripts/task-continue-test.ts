// Scripts/task-test.sh, part 3: Continue and Discard on a cut-off task (docs/zen/FOUNDATION-PLAN.md §3), against the
// brain built into build/PixelZen.app. Each run has its own temporary HOME, where the brain finds a finished task,
// "Numbered files", and Scripts/scripted-claude.ts stands in for Claude Code (no Claude, no network, no quota).
//
// A run messages the task, which writes six numbered files one at a time and then "sends" a summary (a step Zen asks
// about once a task has been cut off). The brain is killed (kill -9) at a random moment, sometimes half-way through a
// file. The next brain must find the task cut off. Continue must carry it on in its own session, with the note of how far it
// got, and the task must end done with every file and the summary written exactly once; a summary sent after the
// restart must have asked first. Some runs are killed a second time while they carry on. Discard must leave the task
// stopped, with nothing more done.
//
// A resumed session's copy of its transcript and the Claude login (a claude-resume-* folder, here in the run's own
// temporary folder) must not outlive the brain: the next brain removes what a killed one left, and one that closes
// removes its own.
//
// Usage: bun Scripts/task-continue-test.ts [runs (10)] [discards (3)]   Prints ✔/✘ lines; exits 1 if any failed.
// ZEN_BRAIN: a brain to test other than the one in build/PixelZen.app (`bun build … --compile`).

import { existsSync, mkdirSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { foldTaskLines } from '../src/typescript/tasks'

const ROOT = resolve(import.meta.dir, '..')
const BRAIN = process.env.ZEN_BRAIN ?? join(ROOT, 'build/PixelZen.app/Contents/Resources/brain/zen-brain')
const SCRIPTED = join(ROOT, 'Scripts/scripted-claude.ts')
const RUNS = Number(process.argv[2] ?? 10)
const DISCARDS = Number(process.argv[3] ?? 3)
const FILES = 6
const STEP_MS = 250
const TASK = 'tscripted'
const NAME = 'Numbered files'
const WORK = join(tmpdir(), 'zen-task-continue-test')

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

class Brain {
	readonly events: Event[] = []
	private readonly process: ReturnType<typeof Bun.spawn>
	private isGone = false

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
				// Claude Code's settings and login, in this run's home: a resume copies the login from here into a temporary
				// folder. Without it, the SDK would copy the user's real login out of the keychain.
				CLAUDE_CONFIG_DIR: join(home, '.claude'),
				// Full access: whatever asks for Allow here asks because the task was cut off.
				ZEN_TRUST: 'full',
				ZEN_CWD: home,
				ZEN_SCRIPTED_DIR: dir,
				ZEN_SCRIPTED_STATE: state,
				ZEN_SCRIPTED_FILES: String(FILES),
				ZEN_SCRIPTED_STEP_MS: String(STEP_MS),
			},
			stdin: 'pipe',
			stdout: 'pipe',
			stderr: Bun.file(join(state, `brain-${Date.now()}.err`)),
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

	/** As a crash: no goodbye, the pipe left to close. */
	async kill() {
		this.isGone = true
		this.process.kill(9)
		await this.process.exited
	}

	/** As a quit: its input closes, and it ends by itself. */
	async close() {
		this.isGone = true
		;(this.process.stdin as import('bun').FileSink).end()
		const exited = await Promise.race([this.process.exited.then(() => true), Bun.sleep(5_000).then(() => false)])
		if (!exited) await this.kill()
	}
}

// MARK: A run

type Paths = { home: string; dir: string; state: string; file: string; archive: string }

/** The two lines of the task's first run, as Zen's archive kept them: what a resume hands Claude Code. */
const HISTORY = 2

function setUp({ name }: { name: string }): Paths {
	const home = join(WORK, name)
	const dir = join(home, 'files')
	const state = join(home, 'scripted')
	for (const folder of [join(home, '.pixelzen', 'threads'), join(home, '.claude'), join(home, 'bin'), join(home, 'tmp'), dir, state]) {
		mkdirSync(folder, { recursive: true })
	}
	writeFileSync(join(home, 'bin', 'claude'), `#!/bin/sh\nexec "${process.execPath}" "${SCRIPTED}" "$@"\n`, {
		mode: 0o755,
	})
	const file = join(home, '.pixelzen', 'tasks.jsonl')
	const sessionId = crypto.randomUUID()
	const brief = `Write files 1 to ${FILES} into ${dir}, one at a time, then send me a summary.`
	const lines = [
		{ taskId: TASK, name: NAME, sessionId, threadId: null, at: '2026-12-05T09:00:00.000Z', brief },
		{ taskId: TASK, state: 'done', at: '2026-12-05T09:05:00.000Z' },
	]
	writeFileSync(file, lines.map((line) => JSON.stringify(line) + '\n').join(''))
	const archive = join(home, '.pixelzen', 'threads', `${sessionId}.jsonl`)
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
	writeFileSync(archive, history.map((line) => JSON.stringify(line) + '\n').join(''))
	return { home, dir, state, file, archive }
}

const read = (path: string) => (existsSync(path) ? readFileSync(path, 'utf8') : '')
const lines = (path: string) => read(path).split('\n').filter((line) => line !== '')
const audit = (paths: Paths) => lines(join(paths.dir, 'audit.log'))
const spawns = (paths: Paths) => lines(join(paths.state, 'spawns.log'))
const sessionOf = (paths: Paths) => foldTaskLines({ text: read(paths.file) })[0]!.record.sessionId
/** The folders the SDK made to resume a session, with their copy of the transcript (and of the login, if any). */
const resumeFolders = (paths: Paths) =>
	readdirSync(join(paths.home, 'tmp')).filter((name) => name.startsWith('claude-resume-'))

/** Whether all of `names` are gone from the run's temporary folder within two seconds. */
async function gone({ paths, names }: { paths: Paths; names: string[] }): Promise<boolean> {
	const end = Date.now() + 2_000
	while (names.some((name) => existsSync(join(paths.home, 'tmp', name)))) {
		if (Date.now() > end) return false
		await Bun.sleep(20)
	}
	return true
}
const saved = (paths: Paths) => foldTaskLines({ text: read(paths.file) }).find((e) => e.record.taskId === TASK)!

/** The scripted Claude Codes still running for this run: the brain's death closes their input, and they stop. */
async function noneLeft(paths: Paths) {
	const pids = spawns(paths).map((line) => Number(line.match(/pid=(\d+)/)?.[1]))
	const end = Date.now() + 3_000
	while (pids.some((pid) => isRunning(pid))) {
		if (Date.now() > end) throw new Error(`scripted Claude Code still running: ${pids.filter(isRunning).join(', ')}`)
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
	const brain = new Brain(paths)
	await brain.until({ what: 'the brain to be ready', check: () => brain.events.some((e) => e.type === 'ready') })
	return brain
}

/** Messages the task, then kills the brain at a random moment while it works. Returns how far it had got. */
async function workThenCrash({ paths, brain }: { paths: Paths; brain: Brain }) {
	await brain.until({
		what: 'the first step',
		check: () => brain.events.some((e) => e.type === 'tool' && e.job === TASK),
	})
	// Up to the summary: the whole job takes FILES steps of STEP_MS, then half a step.
	const at = 20 + Math.floor(Math.random() * (FILES * STEP_MS))
	await Bun.sleep(at)
	if (brain.isDone()) return { at, isDoneFirst: true }
	await brain.kill()
	await noneLeft(paths)
	return { at, isDoneFirst: false }
}

async function continueRun({ run, isKilledTwice }: { run: number; isKilledTwice: boolean }) {
	const paths = setUp({ name: `continue-${run}` })
	const first = await start(paths)
	first.send({ type: 'messageTask', job: TASK, text: 'Write the numbered files and send the summary.' })
	const crash = await workThenCrash({ paths, brain: first })
	if (crash.isDoneFirst) {
		await first.close()
		return { skipped: true }
	}
	const beforeContinue = audit(paths)
	let beforeLast = beforeContinue
	const leftByKill = resumeFolders(paths)
	let brain = await start(paths)
	const isSwept = await gone({ paths, names: leftByKill })
	const cutOff = brain.tasks().find((e) => e.status === 'interrupted')
	brain.send({ type: 'continueTask', job: TASK })
	let crashes = 1
	if (isKilledTwice) {
		// Killed again while it carries on: the next Continue must still pick up where that one stopped.
		const again = await workThenCrash({ paths, brain })
		if (!again.isDoneFirst) {
			crashes += 1
			beforeLast = audit(paths)
			brain = await start(paths)
			brain.send({ type: 'continueTask', job: TASK })
		}
	}
	await brain.until({ what: 'the task to finish', check: () => brain.isDone() })
	const cards = brain.events.filter((e) => e.type === 'confirm')
	await brain.close()
	await noneLeft(paths)
	const leftAtEnd = resumeFolders(paths)

	const written = audit(paths)
	const sentByLast = written.slice(beforeLast.length).includes('sent summary')
	const files = Array.from({ length: FILES }, (_, i) => read(join(paths.dir, `file-${i + 1}.txt`)))
	const notes = lines(join(paths.state, 'notes.log')).map((line) => JSON.parse(line))
	const tasksSpawned = spawns(paths).filter((line) => line.startsWith('task '))
	const sessionId = sessionOf(paths)
	const entry = saved(paths)
	const label = `run ${run} (killed at ${crash.at} ms${crashes > 1 ? ', and again while carrying on' : ''})`
	const handed = tasksSpawned.map((line) => line.match(/history=(\d+)/)?.[1] ?? '?').join(' → ')
	console.log(`Continue, ${label}: ${beforeContinue.length} write(s) before the kill; history handed over: ${handed}`)
	check('the next brain found it cut off, with how far it got', cutOff != null && typeof cutOff.step === 'number', JSON.stringify(cutOff))
	check(
		'every file is there, whole',
		files.every((text, i) => text === `${i + 1}\n`),
		JSON.stringify(files),
	)
	const counts = new Map<string, number>()
	for (const line of written) counts.set(line, (counts.get(line) ?? 0) + 1)
	const twice = [...counts].filter(([, n]) => n > 1).map(([line, n]) => `${line} ×${n}`)
	check('nothing was written twice, and the summary went once', twice.length === 0 && counts.get('sent summary') === 1, twice.join(', '))
	check('it ended done, as saved', entry.state === 'done', entry.state)
	check(
		'each Continue carried it on in its own session, with its history',
		tasksSpawned.length === 1 + crashes &&
			tasksSpawned.every(
				(line) =>
					line.includes(` ${sessionId} resumed=${sessionId} `) &&
					Number(line.match(/history=(\d+)/)?.[1]) >= HISTORY,
			),
		tasksSpawned.join(' | '),
	)
	// A line a kill cut short is skipped, as the archive itself skips it.
	const handedCounts = tasksSpawned.map((line) => Number(line.match(/history=(\d+)/)?.[1]))
	check(
		'each resume after a kill was handed what the killed run had done',
		handedCounts.slice(1).every((n, i) => n > handedCounts[i]!),
		handedCounts.join(' → '),
	)
	const kept = lines(paths.archive).flatMap((line) => {
		try {
			return [JSON.parse(line)]
		} catch {
			return []
		}
	})
	const uuids = kept.map((entry) => entry.uuid)
	check(
		"Zen's archive kept the carried-on turn: the note and the last reply, each line once",
		kept.some((e) => e.type === 'user' && JSON.stringify(e.message).includes("check what's already done")) &&
			kept.at(-1)?.type === 'assistant' &&
			String(kept.at(-1)?.message?.content?.[0]?.text).startsWith('Wrote') &&
			new Set(uuids).size === uuids.length,
		`${kept.length} line(s)`,
	)
	check(
		"the copy of its transcript the killed brain left went as the next one started",
		leftByKill.length > 0 && isSwept,
		`${leftByKill.length} folder(s) left by the kill, ${isSwept ? 'gone' : 'still there'}`,
	)
	check('none is left once the last brain has closed', leftAtEnd.length === 0, leftAtEnd.join(', '))
	const lastNote = String(notes.at(-1)?.text ?? '')
	check(
		'it was sent the note: the goal, how far it got, and the rule',
		notes.length === crashes &&
			lastNote.includes(`The task: Write files 1 to ${FILES}`) &&
			(lastNote.includes("What you'd done") || lastNote.includes('None of your steps had finished')) &&
			lastNote.includes("check what's already done"),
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

async function discardRun({ run }: { run: number }) {
	const paths = setUp({ name: `discard-${run}` })
	const first = await start(paths)
	first.send({ type: 'messageTask', job: TASK, text: 'Write the numbered files and send the summary.' })
	const crash = await workThenCrash({ paths, brain: first })
	if (crash.isDoneFirst) {
		await first.close()
		return { skipped: true }
	}
	const beforeDiscard = audit(paths)
	const spawnedBefore = spawns(paths).length
	const brain = await start(paths)
	brain.send({ type: 'discardTask', job: TASK })
	await brain.until({ what: 'the task to stop', check: () => brain.tasks().some((e) => e.status === 'stopped') })
	brain.send({ type: 'continueTask', job: TASK }) // too late: it stays stopped
	await Bun.sleep(300)
	await brain.close()
	await noneLeft(paths)
	console.log(`Discard, run ${run} (killed at ${crash.at} ms): ${beforeDiscard.length} write(s) before the kill`)
	check('it was saved stopped', saved(paths).state === 'stopped', saved(paths).state)
	check(
		"no copy of a transcript is left once the brain has closed",
		resumeFolders(paths).length === 0,
		resumeFolders(paths).join(', '),
	)
	check('nothing more was done', audit(paths).length === beforeDiscard.length)
	check(
		'it was never carried on, not even by a Continue afterwards',
		spawns(paths).slice(spawnedBefore).every((line) => !line.startsWith('task ')),
		spawns(paths).slice(spawnedBefore).join(' | '),
	)
	return { skipped: false }
}

// MARK: Main

rmSync(WORK, { recursive: true, force: true })
mkdirSync(WORK, { recursive: true })
let done = 0
let attempt = 0
try {
	while (done < RUNS && attempt < RUNS * 3) {
		attempt += 1
		const result = await continueRun({ run: done + 1, isKilledTwice: (done + 1) % 4 === 0 })
		if (!result.skipped) done += 1
	}
	let discarded = 0
	attempt = 0
	while (discarded < DISCARDS && attempt < DISCARDS * 3) {
		attempt += 1
		const result = await discardRun({ run: discarded + 1 })
		if (!result.skipped) discarded += 1
	}
	if (done < RUNS || discarded < DISCARDS) fail(`only ${done} Continue and ${discarded} Discard run(s) were cut off in time`)
} catch (error) {
	fail('the harness', String(error))
}
console.log(failures === 0 ? `✔ All runs passed (${RUNS} Continue, ${DISCARDS} Discard)` : `✘ ${failures} check(s) failed`)
if (failures === 0) rmSync(WORK, { recursive: true, force: true })
else console.log(`  (left for a look: ${WORK})`)
process.exit(failures === 0 ? 0 : 1)
