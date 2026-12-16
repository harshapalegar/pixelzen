// A stand-in for `codex app-server` that the real brain drives (Scripts/task-chaos-test.ts). It speaks Codex's JSON-RPC
// on stdin and stdout, so the brain's CodexServer, CodexTask, the task board and Zen's approval rules all run for real,
// while the "model" is this script: no ChatGPT, no network, no quota.
//
// As a task it plays the job Scripts/scripted-claude.ts plays: write numbered files one at a time into
// ZEN_SCRIPTED_DIR, then "send" a summary (a marker file, behind a command Zen counts as sending mail). Each file is
// written in two goes with a pause between, so a kill can land half-way. Carried on with Zen's resume note, it does
// what the note asks: checks what's already there and does only the rest. Given anything else, it starts from the
// top, so a brain that forgot the note would show up as a file written twice.
//
// As Codex does, it asks before a command only when the approval policy says to ("untrusted": anything but reading),
// stops a command half-way when its turn is interrupted, and keeps each thread on disk (ZEN_SCRIPTED_STATE/threads),
// so a thread can be resumed by the next process. A network drop is played when ZEN_SCRIPTED_STATE/fail-at names the
// step about to begin ("3": file 3; "summary"): Codex's retries, then the turn fails.
//
// Every finished write goes into ZEN_SCRIPTED_DIR/audit.log. In ZEN_SCRIPTED_STATE: codex.log (what Zen asked of it),
// begun.log (each step as it began, each interrupt, each drop, the pipe closing; with times), notes.log (each resume
// note). It never runs the commands it shows.

import { appendFileSync, existsSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { createInterface } from 'node:readline'

const DIR = process.env.ZEN_SCRIPTED_DIR ?? ''
const STATE = process.env.ZEN_SCRIPTED_STATE ?? ''
if (DIR === '' || STATE === '') {
	process.stderr.write('scripted-codex: set ZEN_SCRIPTED_DIR and ZEN_SCRIPTED_STATE\n')
	process.exit(2)
}
const FILES = Number(process.env.ZEN_SCRIPTED_FILES ?? 6)
const STEP_MS = Number(process.env.ZEN_SCRIPTED_STEP_MS ?? 250)
/** What Zen's resume note always asks: the sign that this message carries a cut-off task on. */
const RULE = "check what's already done"
const THREADS = join(STATE, 'threads')
mkdirSync(THREADS, { recursive: true })

const say = (msg: object) => process.stdout.write(JSON.stringify(msg) + '\n')
const note = (file: string, line: string) => appendFileSync(join(STATE, file), line + '\n')
const log = (entry: Record<string, unknown>) => note('codex.log', JSON.stringify({ at: Date.now(), pid: process.pid, ...entry }))
const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms))

// MARK: Threads and turns

type Policy = 'never' | 'untrusted' | 'on-request' | 'on-failure'
type Thread = { id: string; isTask: boolean; policy: Policy; turn: Turn | null }
type Turn = { id: string; thread: Thread; isInterrupted: boolean; stopped: PromiseWithResolvers<void> }

const threads = new Map<string, Thread>()
let turns = 0
let requests = 0
const answers = new Map<string, (msg: any) => void>()

/** Asks Zen something (an approval) and waits for its answer. */
function ask({ method, params }: { method: string; params: object }): Promise<any> {
	const id = `srv-${process.pid}-${++requests}`
	return new Promise((resolve) => {
		answers.set(id, resolve)
		say({ id, method, params })
	})
}

const threadFile = (id: string) => join(THREADS, `${id}.json`)
const isTaskThread = (params: any) => String(params?.developerInstructions ?? '').includes('# You are a task')

function load({ id, isTask, policy }: { id: string; isTask: boolean; policy: Policy }): Thread {
	const thread = threads.get(id) ?? { id, isTask, policy, turn: null }
	thread.policy = policy
	threads.set(id, thread)
	writeFileSync(threadFile(id), JSON.stringify({ id, isTask }))
	return thread
}

function ended({ turn, status, error }: { turn: Turn; status: string; error?: string }) {
	if (turn.thread.turn === turn) turn.thread.turn = null
	say({
		method: 'turn/completed',
		params: {
			threadId: turn.thread.id,
			turn: { id: turn.id, status, error: error == null ? null : { message: error } },
		},
	})
	log({ kind: 'turnEnded', threadId: turn.thread.id, turnId: turn.id, status })
}

function reply({ turn, text }: { turn: Turn; text: string }) {
	const at = { threadId: turn.thread.id, turnId: turn.id }
	const message = { type: 'agentMessage', id: `msg-${turn.id}`, phase: null }
	say({ method: 'item/started', params: { ...at, item: { ...message, text: '' } } })
	say({ method: 'item/agentMessage/delta', params: { ...at, itemId: message.id, delta: text } })
	say({ method: 'item/completed', params: { ...at, item: { ...message, text } } })
	ended({ turn, status: 'completed' })
}

// MARK: The job

const file = (k: number) => join(DIR, `file-${k}.txt`)
const isWritten = (k: number) => existsSync(file(k)) && readFileSync(file(k), 'utf8') === `${k}\n`
const summary = join(DIR, 'summary-sent')

/** Writes file k in two goes: a kill between them leaves it half-written, which only a check can tell. An interrupt
 * between them stops it there, as Codex stops a command it was running. */
async function write({ k, turn }: { k: number; turn: Turn }): Promise<string | null> {
	writeFileSync(file(k), 'half')
	await Promise.race([sleep(STEP_MS / 2), turn.stopped.promise])
	if (turn.isInterrupted) return null
	writeFileSync(file(k), `${k}\n`)
	appendFileSync(join(DIR, 'audit.log'), `wrote ${k}\n`)
	await Promise.race([sleep(STEP_MS / 2), turn.stopped.promise])
	return `wrote file-${k}.txt`
}

async function sendSummary({ turn }: { turn: Turn }): Promise<string | null> {
	if (turn.isInterrupted) return null
	writeFileSync(summary, 'sent\n')
	appendFileSync(join(DIR, 'audit.log'), 'sent summary\n')
	await Promise.race([sleep(STEP_MS / 2), turn.stopped.promise])
	return 'sent'
}

/** The step a network drop is set for (ZEN_SCRIPTED_STATE/fail-at), taken once it's reached. */
function isDropped({ step }: { step: string }): boolean {
	const path = join(STATE, 'fail-at')
	if (!existsSync(path) || readFileSync(path, 'utf8').trim() !== step) return false
	rmSync(path, { force: true })
	return true
}

type Outcome = 'done' | 'declined' | 'stopped' | 'dropped'

/**
 * One command, as Codex runs it: asked about first if the policy says so, announced, run, finished. `step` names it in
 * begun.log ("1"…, "summary", "check").
 */
async function command({
	turn,
	step,
	shell,
	isReadOnly = false,
	run,
}: {
	turn: Turn
	step: string
	shell: string
	isReadOnly?: boolean
	run: () => Promise<string | null>
}): Promise<Outcome> {
	if (turn.isInterrupted) return 'stopped'
	const at = { threadId: turn.thread.id, turnId: turn.id }
	if (isDropped({ step })) {
		// Codex retries a dropped stream a few times, saying so, then gives up on the turn.
		note('begun.log', `dropped ${step} ${turn.thread.id} ${Date.now()}`)
		for (const attempt of [1, 2]) {
			say({ method: 'error', params: { ...at, error: { message: `Reconnecting... ${attempt}/5` }, willRetry: true } })
			await sleep(20)
		}
		ended({
			turn,
			status: 'failed',
			error:
				'stream disconnected before completion: error sending request for url (https://chatgpt.com/backend-api/codex/responses)',
		})
		return 'dropped'
	}
	const item = {
		type: 'commandExecution',
		id: `cmd-${turn.id}-${step}`,
		command: `/bin/zsh -lc '${shell.replaceAll("'", "'\\''")}'`,
		cwd: DIR,
		commandActions: [isReadOnly ? { type: 'listFiles', command: shell, path: DIR } : { type: 'unknown', command: shell }],
	}
	if (turn.thread.policy === 'untrusted' && !isReadOnly) {
		const answer = await ask({
			method: 'item/commandExecution/requestApproval',
			params: { ...at, itemId: item.id, command: item.command, cwd: DIR, commandActions: item.commandActions, reason: null },
		})
		const decision = answer?.result?.decision ?? null
		log({ kind: 'approval', ...at, step, decision, error: answer?.error ?? null })
		if (decision !== 'accept' && decision !== 'acceptForSession') return 'declined'
		if (turn.isInterrupted) return 'stopped'
	}
	note('begun.log', `begin ${step} ${turn.thread.id} ${Date.now()}`)
	say({ method: 'item/started', params: { ...at, item: { ...item, status: 'inProgress' } } })
	const output = await run()
	if (output == null) {
		say({ method: 'item/completed', params: { ...at, item: { ...item, status: 'declined', aggregatedOutput: '' } } })
		return 'stopped'
	}
	say({
		method: 'item/completed',
		params: { ...at, item: { ...item, status: 'completed', aggregatedOutput: `${output}\n`, exitCode: 0 } },
	})
	return 'done'
}

async function job({ turn, text }: { turn: Turn; text: string }) {
	const isCarriedOn = text.includes(RULE)
	if (isCarriedOn) {
		note('notes.log', JSON.stringify({ threadId: turn.thread.id, text }))
		const check = await command({
			turn,
			step: 'check',
			shell: `ls ${DIR}`,
			isReadOnly: true,
			run: async () => readdirSync(DIR).join('\n'),
		})
		if (check !== 'done') return finish({ turn, outcome: check })
	}
	let wrote = 0
	for (let k = 1; k <= FILES; k++) {
		if (isCarriedOn && isWritten(k)) continue
		const outcome = await command({
			turn,
			step: String(k),
			shell: `printf '${k}\\n' > ${file(k)}`,
			run: () => write({ k, turn }),
		})
		if (outcome !== 'done') return finish({ turn, outcome })
		wrote += 1
	}
	const isSent = isCarriedOn && existsSync(summary)
	if (!isSent) {
		const outcome = await command({
			turn,
			step: 'summary',
			shell: `osascript -e 'tell application "Mail" to send outgoing message 1' # files 1 to ${FILES}`,
			run: () => sendSummary({ turn }),
		})
		if (outcome !== 'done') return finish({ turn, outcome })
	}
	reply({ turn, text: `Wrote ${wrote} file${wrote === 1 ? '' : 's'}${isSent ? '' : ' and sent the summary'}.` })
}

/** A turn that didn't get to the end: interrupted, or refused a step (it says so), or already failed (a drop). */
function finish({ turn, outcome }: { turn: Turn; outcome: Outcome }) {
	if (outcome === 'dropped') return
	if (outcome === 'stopped') return ended({ turn, status: 'interrupted' })
	reply({ turn, text: "I wasn't allowed to do that, so I stopped." })
}

async function play({ turn, text }: { turn: Turn; text: string }) {
	if (turn.thread.isTask) return job({ turn, text })
	await Promise.race([sleep(20), turn.stopped.promise])
	if (turn.isInterrupted) return ended({ turn, status: 'interrupted' })
	reply({ turn, text: 'OK.' })
}

// MARK: Requests

function handle(msg: any) {
	const { id, method, params } = msg
	const answer = (result: unknown) => say({ id, result })
	const refuse = (message: string) => say({ id, error: { code: -32600, message } })
	switch (method) {
		case 'initialize':
			return answer({ userAgent: 'scripted-codex' })
		case 'account/read':
			return answer({ account: { type: 'chatgpt', planType: 'plus' } })
		case 'model/list':
			return answer({
				data: [
					{
						model: 'gpt-scripted',
						hidden: false,
						isDefault: true,
						supportedReasoningEfforts: [{ reasoningEffort: 'low' }, { reasoningEffort: 'medium' }],
					},
				],
				nextCursor: null,
			})
		case 'thread/start': {
			const thread = load({ id: crypto.randomUUID(), isTask: isTaskThread(params), policy: params.approvalPolicy })
			log({ kind: 'thread/start', threadId: thread.id, isTask: thread.isTask, policy: thread.policy })
			return answer({ thread: { id: thread.id, path: null }, model: 'gpt-scripted' })
		}
		case 'thread/resume': {
			const threadId = String(params.threadId)
			const isFound = threads.has(threadId) || existsSync(threadFile(threadId))
			log({ kind: 'thread/resume', threadId, isTask: isTaskThread(params), policy: params.approvalPolicy, isFound })
			if (!isFound) return refuse(`no rollout found for thread id ${threadId}`)
			load({ id: threadId, isTask: isTaskThread(params), policy: params.approvalPolicy })
			return answer({ thread: { id: threadId, path: null }, model: 'gpt-scripted' })
		}
		case 'turn/start': {
			const thread = threads.get(String(params.threadId))
			if (thread == null) return refuse(`thread not loaded: ${params.threadId}`)
			if (params.approvalPolicy != null) thread.policy = params.approvalPolicy // sticky, as Codex keeps it
			const text = (params.input ?? []).map((part: any) => String(part.text ?? '')).join('\n')
			const turn: Turn = { id: `turn-${process.pid}-${++turns}`, thread, isInterrupted: false, stopped: Promise.withResolvers() }
			log({
				kind: 'turn/start',
				threadId: thread.id,
				turnId: turn.id,
				isTask: thread.isTask,
				policy: thread.policy,
				isCarriedOn: text.includes(RULE),
				wasBusy: thread.turn != null,
			})
			thread.turn = turn
			answer({ turn: { id: turn.id, status: 'inProgress' } })
			say({ method: 'turn/started', params: { threadId: thread.id, turn: { id: turn.id, status: 'inProgress' } } })
			void play({ turn, text })
			return
		}
		case 'turn/steer':
			// The harness never sends a follow-up while a task works.
			return refuse('no active turn to steer')
		case 'turn/interrupt': {
			const thread = threads.get(String(params.threadId))
			const turn = thread?.turn
			const isRunning = turn != null && turn.id === params.turnId
			note('begun.log', `interrupt ${params.threadId} ${Date.now()}`)
			log({ kind: 'turn/interrupt', threadId: params.threadId, turnId: params.turnId, isRunning })
			if (!isRunning) return refuse('no active turn')
			turn.isInterrupted = true
			turn.stopped.resolve()
			return answer({})
		}
		default:
			return answer({})
	}
}

log({ kind: 'started' })
const input = createInterface({ input: process.stdin })
input.on('line', (line) => {
	let msg: any
	try {
		msg = JSON.parse(line)
	} catch {
		return
	}
	if (msg.id != null && msg.method == null) {
		// Zen's answer to something this asked.
		answers.get(String(msg.id))?.(msg)
		answers.delete(String(msg.id))
		return
	}
	if (msg.id == null) return // a notification (initialized)
	handle(msg)
})
// Its brain is gone (it closed the pipe, or was killed): stop at once, wherever the work is, as Codex would.
input.on('close', () => {
	note('begun.log', `closed ${process.pid} ${Date.now()}`)
	process.exit(0)
})
