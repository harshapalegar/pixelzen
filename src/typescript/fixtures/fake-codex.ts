// A stand-in for `codex app-server`, for the brain's ChatGPT tests: threads and turns as Codex runs them (turns on
// several threads at once), each turn following a script in what it's asked, and everything Zen sends written to
// $FAKE_CODEX_LOG as JSON lines.
//
// A script is `#script {json}` in the request itself: the last part of a turn's text (Zen sends its notes ahead of it,
// and a note can quote an earlier request's script). A task carried on after a cut-off is sent a note that quotes its
// brief: the brief's `onResume` runs then. None: it just replies.
//   reply      the answer (default: "Done.")
//   steps      commands it runs, each an item started and completed ("echo step N")
//   stepMs     how long each takes (default 10)
//   calls      [{tool, arguments}]: Zen's tools it calls, in order (the answers are logged)
//   approve    [command]: approvals it asks for, before its steps (the decisions are logged)
//   hang       never ends until interrupted (or, with `untilSteered`, until a follow-up is steered in)
//   waitMs     a pause before it ends
//   fetch      a page it reads after its calls (Scripts/your-turn-test.ts): what the page says ends its reply
//   fail       the turn fails with this error
//   exit       the server dies mid-turn, after its steps
//   stray      it also asks something for a thread nobody has open (the answer is logged)
//   stubborn   it ignores interrupts
//   onResume   the script for a turn that carries the task on after a cut-off
// A thread whose id starts with "gone-" can't be resumed (its files were deleted).

import { appendFileSync } from 'node:fs'
import { createInterface } from 'node:readline'

type Script = {
	reply?: string
	steps?: number
	stepMs?: number
	calls?: { tool: string; arguments: unknown }[]
	approve?: string[]
	hang?: boolean
	untilSteered?: boolean
	waitMs?: number
	fetch?: string
	fail?: string
	exit?: boolean
	stray?: boolean
	stubborn?: boolean
	onResume?: Script
}

type Thread = { id: string; isTask: boolean; turn: Turn | null }
type Turn = {
	id: string
	threadId: string
	script: Script
	stopped: PromiseWithResolvers<'interrupted' | 'steered'>
	isInterrupted: boolean
	steered: string[]
}

const LOG = process.env.FAKE_CODEX_LOG
const record = (entry: Record<string, unknown>) => {
	if (LOG != null) appendFileSync(LOG, JSON.stringify({ at: Date.now(), pid: process.pid, ...entry }) + '\n')
}
const say = (msg: object) => process.stdout.write(JSON.stringify(msg) + '\n')
const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms))

const threads = new Map<string, Thread>()
let turns = 0
let requests = 0
const answers = new Map<string, (msg: any) => void>()

/** Asks Zen something (a tool call, an approval) and waits for its answer. */
function ask({ method, params }: { method: string; params: object }): Promise<any> {
	const id = `srv-${++requests}`
	return new Promise((resolve) => {
		answers.set(id, resolve)
		say({ id, method, params })
	})
}

/** The script a turn follows (see the top). */
export function scriptOf({ text }: { text: string }): Script {
	const script = lastScript({ text: text.split('\n\n').at(-1) ?? '' }) ?? {}
	const isCarriedOn = text.includes('[Zen restarted while you were working')
	return isCarriedOn && script.onResume != null ? script.onResume : script
}

/** The last `#script {…}` in `text` that reads as JSON. */
function lastScript({ text }: { text: string }): Script | null {
	const marks = [...text.matchAll(/#script /g)].map((m) => m.index! + '#script '.length)
	for (const start of marks.reverse()) {
		const json = balanced({ text, start })
		if (json == null) continue
		try {
			return JSON.parse(json) as Script
		} catch {}
	}
	return null
}

/** The JSON object starting at `start`, braces balanced (strings and their escapes skipped). */
function balanced({ text, start }: { text: string; start: number }): string | null {
	if (text[start] !== '{') return null
	let depth = 0
	let inString = false
	for (let i = start; i < text.length; i++) {
		const c = text[i]
		if (inString) {
			if (c === '\\') i++
			else if (c === '"') inString = false
			continue
		}
		if (c === '"') inString = true
		else if (c === '{') depth++
		else if (c === '}' && --depth === 0) return text.slice(start, i + 1)
	}
	return null
}

function ended({ thread, turn, status, error }: { thread: Thread; turn: Turn; status: string; error?: string }) {
	if (thread.turn === turn) thread.turn = null
	say({
		method: 'turn/completed',
		params: { threadId: thread.id, turn: { id: turn.id, status, error: error == null ? null : { message: error } } },
	})
	record({ kind: 'turnEnded', threadId: thread.id, turnId: turn.id, status })
}

async function play({ thread, turn }: { thread: Thread; turn: Turn }) {
	const { script } = turn
	const at = { threadId: thread.id, turnId: turn.id }
	for (const command of script.approve ?? []) {
		const itemId = `approve-${turn.id}-${command}`
		const answer = await ask({
			method: 'item/commandExecution/requestApproval',
			params: {
				...at,
				itemId,
				kind: 'command',
				startedAtMs: Date.now(),
				command: `/bin/zsh -lc '${command}'`,
				commandActions: [{ type: 'unknown', command }],
			},
		})
		record({ kind: 'approval', ...at, command, decision: answer.result?.decision ?? null, error: answer.error ?? null })
	}
	for (let n = 1; n <= (script.steps ?? 0); n++) {
		if (turn.isInterrupted) return ended({ thread, turn, status: 'interrupted' })
		const item = { type: 'commandExecution', id: `cmd-${turn.id}-${n}`, command: `/bin/zsh -lc 'echo step ${n}'` }
		say({ method: 'item/started', params: { ...at, item: { ...item, status: 'inProgress' } } })
		await sleep(script.stepMs ?? 10)
		say({
			method: 'item/completed',
			params: { ...at, item: { ...item, status: 'completed', aggregatedOutput: `step ${n}\n`, exitCode: 0 } },
		})
		record({ kind: 'step', ...at, step: n })
	}
	for (const [n, call] of (script.calls ?? []).entries()) {
		if (turn.isInterrupted) return ended({ thread, turn, status: 'interrupted' })
		const item = { type: 'dynamicToolCall', id: `call-${turn.id}-${n}`, tool: call.tool, arguments: call.arguments }
		say({ method: 'item/started', params: { ...at, item: { ...item, status: 'inProgress' } } })
		const answer = await ask({
			method: 'item/tool/call',
			params: { ...at, callId: item.id, namespace: null, tool: call.tool, arguments: call.arguments },
		})
		record({ kind: 'toolCall', ...at, tool: call.tool, result: answer.result ?? null, error: answer.error ?? null })
		const status = answer.error != null || answer.result?.success === false ? 'failed' : 'completed'
		say({ method: 'item/completed', params: { ...at, item: { ...item, status } } })
	}
	if (script.stray) {
		const answer = await ask({
			method: 'item/tool/call',
			params: { threadId: 'thread-nobody-has', turnId: 'x', callId: 'x', tool: 'remember', arguments: {} },
		})
		record({ kind: 'strayAnswer', ...at, result: answer.result ?? null, error: answer.error ?? null })
	}
	if (script.exit) {
		record({ kind: 'exit', ...at })
		process.exit(3)
	}
	if (script.fail != null) return ended({ thread, turn, status: 'failed', error: script.fail })
	if (script.hang) await turn.stopped.promise
	else if (script.waitMs != null) await Promise.race([sleep(script.waitMs), turn.stopped.promise])
	if (turn.isInterrupted) return ended({ thread, turn, status: 'interrupted' })
	const steered = turn.steered.length > 0 ? ` Also: ${turn.steered.join('; ')}.` : ''
	const fetched = script.fetch == null ? '' : ` ${await readPage({ url: script.fetch })}`
	const text = (script.reply ?? 'Done.') + fetched + steered
	const message = { type: 'agentMessage', id: `msg-${turn.id}`, phase: null }
	say({ method: 'item/started', params: { ...at, item: { ...message, text: '' } } })
	say({ method: 'item/agentMessage/delta', params: { ...at, itemId: message.id, delta: text } })
	say({ method: 'item/completed', params: { ...at, item: { ...message, text } } })
	ended({ thread, turn, status: 'completed' })
}

/** What a page says (its text, trimmed), or why it couldn't be read. */
export async function readPage({ url }: { url: string }): Promise<string> {
	try {
		const response = await fetch(url)
		return `${response.status}: ${(await response.text()).trim()}`
	} catch (error) {
		return `unreadable: ${error}`
	}
}

function threadOf({ id, isTask }: { id: string; isTask: boolean }): Thread {
	const thread = threads.get(id) ?? { id, isTask, turn: null }
	threads.set(id, thread)
	return thread
}

const isTaskThread = (params: any) => String(params.developerInstructions ?? '').includes('# You are a task')

async function handle(msg: any) {
	const { id, method, params } = msg
	const reply = (result: unknown) => say({ id, result })
	const refuse = (message: string) => say({ id, error: { code: -32600, message } })
	switch (method) {
		case 'initialize':
			return reply({ userAgent: 'fake-codex' })
		case 'account/read':
			return reply({ account: { type: 'chatgpt', planType: 'plus' } })
		case 'model/list':
			return reply({
				data: [
					{
						model: 'gpt-test',
						hidden: false,
						isDefault: true,
						supportedReasoningEfforts: [{ reasoningEffort: 'low' }, { reasoningEffort: 'medium' }],
					},
				],
				nextCursor: null,
			})
		case 'thread/start': {
			const thread = threadOf({ id: crypto.randomUUID(), isTask: isTaskThread(params) })
			const tools = (params.dynamicTools ?? []).map((t: any) => t.name)
			record({
				kind: 'thread/start',
				threadId: thread.id,
				isTask: thread.isTask,
				tools,
				approvalPolicy: params.approvalPolicy,
				sandbox: params.sandbox,
				ephemeral: params.ephemeral ?? false,
				instructions: String(params.developerInstructions ?? ''),
			})
			return reply({ thread: { id: thread.id, path: null }, model: 'gpt-test' })
		}
		case 'thread/resume': {
			const threadId = String(params.threadId)
			record({ kind: 'thread/resume', threadId, isTask: isTaskThread(params), approvalPolicy: params.approvalPolicy })
			if (threadId.startsWith('gone-')) return refuse(`thread not found: ${threadId}`)
			threadOf({ id: threadId, isTask: isTaskThread(params) })
			return reply({ thread: { id: threadId, path: null }, model: 'gpt-test' })
		}
		case 'turn/start': {
			const thread = threads.get(String(params.threadId))
			if (thread == null) return refuse(`thread not loaded: ${params.threadId}`)
			const text = (params.input ?? []).map((part: any) => String(part.text ?? '')).join('\n')
			const turn: Turn = {
				id: `turn-${process.pid}-${++turns}`,
				threadId: thread.id,
				script: scriptOf({ text }),
				stopped: Promise.withResolvers(),
				isInterrupted: false,
				steered: [],
			}
			record({
				kind: 'turn/start',
				threadId: thread.id,
				turnId: turn.id,
				isTask: thread.isTask,
				text,
				approvalPolicy: params.approvalPolicy ?? null,
				effort: params.effort ?? null,
				wasBusy: thread.turn != null,
			})
			thread.turn = turn
			reply({ turn: { id: turn.id, status: 'inProgress' } })
			say({ method: 'turn/started', params: { threadId: thread.id, turn: { id: turn.id, status: 'inProgress' } } })
			void play({ thread, turn })
			return
		}
		case 'turn/steer': {
			const thread = threads.get(String(params.threadId))
			const turn = thread?.turn
			const text = (params.input ?? []).map((part: any) => String(part.text ?? '')).join('\n')
			record({ kind: 'turn/steer', threadId: params.threadId, turnId: params.expectedTurnId, text, isTaken: turn?.id === params.expectedTurnId })
			if (turn == null || turn.id !== params.expectedTurnId) return refuse('no active turn to steer')
			turn.steered.push(text)
			if (turn.script.untilSteered) turn.stopped.resolve('steered')
			return reply({ turnId: turn.id })
		}
		case 'turn/interrupt': {
			const thread = threads.get(String(params.threadId))
			const turn = thread?.turn
			const isRunning = turn != null && turn.id === params.turnId
			record({ kind: 'turn/interrupt', threadId: params.threadId, turnId: params.turnId, isRunning })
			if (!isRunning) return refuse('no active turn')
			if (turn.script.stubborn) return reply({})
			turn.isInterrupted = true
			turn.stopped.resolve('interrupted')
			return reply({})
		}
		case 'thread/delete':
		case 'thread/revert':
		case 'thread/compact/start':
			record({ kind: method, threadId: params?.threadId })
			return reply({})
		default:
			return reply({})
	}
}

if (import.meta.main) {
	record({ kind: 'started' })
	for await (const line of createInterface({ input: process.stdin })) {
		let msg: any
		try {
			msg = JSON.parse(line)
		} catch {
			continue
		}
		if (msg.id != null && msg.method == null) {
			// Zen's answer to something the server asked.
			answers.get(String(msg.id))?.(msg)
			answers.delete(String(msg.id))
			continue
		}
		if (msg.id == null) continue // a notification (initialized)
		void handle(msg)
	}
	process.exit(0)
}
