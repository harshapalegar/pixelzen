// A task on ChatGPT: a Codex thread of its own on the brain's one app-server, beside the conversation's thread. The
// server runs turns on several threads at once, and every event and request names its thread: only this task's reach
// it (FOUNDATION-PLAN §5). What comes of it goes to the task board (task-board.ts), as a Claude task's does.

import {
	answerRequest,
	CODEX_TOOLS_PROMPT,
	codexServer,
	CodexTranscript,
	dynamicToolsFor,
	fileChanges,
	friendlyError,
	isSignedIn,
	modelChoice,
	SCREEN_TOOLS,
	shellBody,
	SIGN_IN,
	TOOL_ITEM_TYPES,
	transcriptTool,
	zenTools,
	type AnsweringTurn,
	type ServerInfo,
	type Subscriber,
	type ZenTool,
} from './codex'
import { CODEX_EFFORT, CODEX_MODEL, TRUST, WORKSPACE_DIR, ZEN_PROMPT, zenInstructions } from './constants'
import { answerStylePrompt, memoryPrompt } from './memory'
import { makeNeedsUserTool, NEEDS_USER_PROMPT } from './needs-user'
import { emit, log } from './protocol'
import {
	isResumingTask,
	taskFinished,
	taskReporting,
	taskSessionStarted,
	taskStepDone,
	type Task,
	type TaskOrigin,
	type TaskRun,
} from './task-board'
import { summarizeTool, taskPrompt } from './tasks'
import { endConfirms } from './trust'

/** A stopped turn Codex hasn't confirmed ending by then is interrupted again, and then Codex is restarted. */
const INTERRUPT_TIMEOUT_MS = 4000
/** What a task says when the app-server it runs on stops under it. */
export const CONNECTION_FAILED = 'Sorry, my connection to ChatGPT failed.'

/**
 * How Codex asks before acting: as for the thread (askForRisky asks for anything not known to be safe), except that a
 * task carried on after it was cut off asks at full trust too, so Zen can check each step for anything risky
 * (`answerRequest`). Set on every turn: Codex keeps a turn's policy for the turns after it.
 */
export function approvalPolicy({ isResuming }: { isResuming: boolean }): 'untrusted' | 'never' {
	if (TRUST === 'askForRisky') return 'untrusted'
	return TRUST === 'full' && isResuming ? 'untrusted' : 'never'
}

/** Codex no longer has the thread (its files were deleted): the task starts a new one. */
export function isMissingThread({ text }: { text: string }): boolean {
	return /not found|no rollout|no such|unknown thread|does not exist|doesn't exist|missing/i.test(text)
}

/** One turn of a task: what it was asked, and what came of it. */
type TaskTurn = AnsweringTurn & {
	id: string | null
	/** What it was asked: the text that started it, and follow-ups steered into it. */
	asked: string[]
	reply: string
	done: PromiseWithResolvers<string>
	/** Codex said it ended: a follow-up now starts a turn of its own. */
	hasEnded: boolean
	/** Items Codex marked as commentary: not the answer. */
	commentary: Set<string>
	/** Its tool calls under way, by item id: each is a step once it comes back. */
	steps: Map<string, { tool: string; summary: string }>
}

/**
 * Turns of tasks that were stopped, until Codex says they've ended. Stop means stop (FOUNDATION-PLAN §4): one that
 * goes on is interrupted again, and if it still goes on Codex is restarted. What they still send is nobody's: a task
 * opened again on the same thread doesn't take it for its own, and waits for them to end before it starts a turn.
 */
class StoppedTurns implements Subscriber {
	readonly threadId = undefined
	private readonly turns = new Map<string, { threadId: string; ended: PromiseWithResolvers<void> }>()

	constructor() {
		codexServer.subscribe(this)
	}

	add({ threadId, turnId }: { threadId: string; turnId: string }) {
		if (this.turns.has(turnId)) return
		this.turns.set(turnId, { threadId, ended: Promise.withResolvers<void>() })
		void this.interrupt({ threadId, turnId })
		const generation = codexServer.generation
		setTimeout(() => {
			if (!this.turns.has(turnId) || codexServer.generation !== generation) return
			log({ msg: `codex: a stopped task's turn ${turnId} is still going; interrupting it again` })
			void this.interrupt({ threadId, turnId })
			setTimeout(() => {
				if (!this.turns.has(turnId) || codexServer.generation !== generation) return
				log({ msg: `codex: a stopped task's turn ${turnId} won't stop; restarting Codex` })
				codexServer.restart()
			}, INTERRUPT_TIMEOUT_MS)
		}, INTERRUPT_TIMEOUT_MS)
	}

	/** A turn of a stopped task: nothing of it counts. */
	has({ turnId }: { turnId: string }): boolean {
		return this.turns.has(turnId)
	}

	/** Waits (a while, at most) for this thread's stopped turns to end. */
	async ended({ threadId }: { threadId: string }) {
		const waiting = [...this.turns.values()].filter((turn) => turn.threadId === threadId).map((turn) => turn.ended.promise)
		if (waiting.length === 0) return
		await Promise.race([Promise.all(waiting), Bun.sleep(2 * INTERRUPT_TIMEOUT_MS + 1000)])
	}

	private async interrupt({ threadId, turnId }: { threadId: string; turnId: string }) {
		try {
			await codexServer.rpc('turn/interrupt', { threadId, turnId })
		} catch (error) {
			// It isn't running (it ended just then, or with the server): nothing is left to stop.
			log({ msg: `codex: no turn ${turnId} to interrupt (${error})` })
			this.end({ turnId })
		}
	}

	private end({ turnId }: { turnId: string }) {
		const turn = this.turns.get(turnId)
		if (turn == null) return
		this.turns.delete(turnId)
		turn.ended.resolve()
	}

	notification(msg: any) {
		if (msg.method !== 'turn/completed') return
		const turnId = msg.params?.turn?.id
		if (typeof turnId !== 'string' || !this.turns.has(turnId)) return
		log({ msg: `codex: a stopped task's turn ${turnId} ended (${msg.params?.turn?.status})` })
		this.end({ turnId })
	}

	request(): Promise<any> {
		return Promise.reject(new Error('Stopped'))
	}

	serverExited() {
		for (const turnId of [...this.turns.keys()]) this.end({ turnId })
	}
}

let stoppedTurns: StoppedTurns | null = null
const stopped = () => (stoppedTurns ??= new StoppedTurns())

/** A task on its own Codex thread: its brief, follow-ups and the note that carries it on, each a turn there. */
export class CodexTask implements TaskRun, Subscriber {
	private readonly job: string
	private readonly name: string
	/** Zen's tools, the screen ones acting for this task (its mouse and keyboard turn, its Stop). */
	private readonly tools: ZenTool[]
	/** Its thread: the one it was in when it's reopened, else Codex's new one once it starts. */
	private thread: string | null
	/** The server generation its thread is loaded in (0: not loaded). */
	private loadedOn = 0
	private model = ''
	private transcript: CodexTranscript | null = null
	/** What's to be taken up next, each a turn of its own. */
	private queue: string[] = []
	private turn: TaskTurn | null = null
	private isDraining = false
	/** Follow-ups being added to the turn under way, not yet answered. */
	private steering = 0
	private steersSettled: PromiseWithResolvers<void> | null = null
	private isClosed = false
	private readonly unsubscribe: () => void

	constructor({ task, origin }: { task: Task; origin: TaskOrigin }) {
		this.job = task.id
		this.name = task.name
		this.thread = origin.kind === 'reopen' ? origin.sessionId : null
		// Zen's own tools, and needs_user for when only the user can do the next step (your-turn.ts).
		this.tools = [...zenTools({ job: task.id }), makeNeedsUserTool({ job: task.id })]
		this.unsubscribe = codexServer.subscribe(this)
	}

	/** Its thread while it's open: only then does what Codex asks for that thread come to it. */
	get threadId(): string | undefined {
		return this.isClosed ? undefined : (this.thread ?? undefined)
	}

	get isBusy(): boolean {
		return this.queue.length > 0 || this.steering > 0 || (this.turn != null && !this.turn.hasEnded)
	}

	/** Its brief, a follow-up, or the note that carries it on: added to the turn under way, or a turn of its own. */
	send({ text }: { text: string }) {
		if (this.isClosed) return
		const turn = this.turn
		if (turn != null && turn.id != null && !turn.hasEnded && !turn.isCancelled && this.thread != null) {
			this.steer({ turn, text })
			return
		}
		this.queue.push(text)
		if (!this.isDraining) void this.drain()
	}

	/** More for the turn under way, as the thread's `steer`: what it says from here on answers this too. */
	private steer({ turn, text }: { turn: TaskTurn; text: string }) {
		this.steering += 1
		this.steersSettled ??= Promise.withResolvers<void>()
		codexServer
			.rpc('turn/steer', { threadId: this.thread, input: [{ type: 'text', text }], expectedTurnId: turn.id })
			.then(
				() => {
					turn.asked.push(text)
					void this.transcript?.user({ text })
					log({ msg: `task ${this.job}: steered turn ${turn.id}` })
				},
				(error) => {
					if (this.isClosed) return
					// It ended just then: the follow-up is a turn of its own, not lost.
					log({ msg: `task ${this.job}: steer failed (${error}); it runs next` })
					this.queue.push(text)
				},
			)
			.finally(() => {
				this.steering -= 1
				if (this.steering > 0) return
				this.steersSettled?.resolve()
				this.steersSettled = null
				if (!this.isClosed && !this.isDraining && this.queue.length > 0) void this.drain()
			})
	}

	private async drain() {
		this.isDraining = true
		while (!this.isClosed) {
			const text = this.queue.shift()
			if (text == null) break
			let reply: { text: string; isError: boolean }
			try {
				reply = { text: (await this.run({ text })) || 'Done.', isError: false }
			} catch (error) {
				reply = { text: friendlyError({ text: String(error instanceof Error ? error.message : error) }), isError: true }
			}
			// A follow-up steered in as the turn ended may have been turned away: it's queued, and keeps the task open.
			while (this.steering > 0 && this.steersSettled != null) await this.steersSettled.promise
			if (this.isClosed) break
			const asked = this.turn?.asked ?? [text]
			this.turn = null
			taskReporting({ run: this, job: this.job, isError: reply.isError })
			emit({ type: 'result', text: reply.text, isError: reply.isError, job: this.job })
			if (!reply.isError) void this.transcript?.reply({ text: reply.text, model: this.model })
			log({ msg: `task ${this.job}: ${reply.isError ? 'failed' : 'answered'}: ${reply.text.slice(0, 160)}` })
			taskFinished({ run: this, job: this.job, text: reply.text, isError: reply.isError, request: asked.join('\n\n') })
		}
		this.isDraining = false
	}

	/** One turn: the thread loaded (started, or resumed in this server), then what it's asked, until Codex ends it. */
	private async run({ text }: { text: string }): Promise<string> {
		const info = await codexServer.ready()
		// The thread's request restarts the server to read a new sign-in; a task doesn't take the others down with it.
		if (!isSignedIn({ info })) throw new Error(SIGN_IN)
		await this.load({ info })
		const threadId = this.thread
		if (threadId == null || this.isClosed) throw new Error('Closed')
		// A turn of it that was stopped may still be ending: Codex takes one turn at a time on a thread.
		await stopped().ended({ threadId })
		if (this.isClosed) throw new Error('Closed')
		const turn: TaskTurn = {
			id: null,
			asked: [text],
			reply: '',
			done: Promise.withResolvers<string>(),
			hasEnded: false,
			isCancelled: false,
			usedScreen: false,
			files: new Map(),
			commentary: new Set(),
			steps: new Map(),
		}
		void turn.done.promise.catch(() => {})
		this.turn = turn
		void this.transcript?.user({ text })
		const isResuming = isResumingTask({ job: this.job })
		const { effort } = modelChoice(info.models, CODEX_MODEL, CODEX_MODEL ? CODEX_EFFORT : undefined)
		const plan = info.account?.account?.planType
		log({
			msg: `task ${this.job}: ChatGPT via Codex · ${this.model} · ${plan}${effort == null ? '' : ` · ${effort}`}${isResuming ? ' · carried on' : ''}`,
		})
		const started = await codexServer.rpc('turn/start', {
			threadId,
			input: [{ type: 'text', text }],
			approvalPolicy: approvalPolicy({ isResuming }),
			...(effort == null ? {} : { effort }),
		})
		turn.id ??= started?.turn?.id ?? null
		if (this.isClosed) {
			// Stopped while Codex started it: it's stopped now that it has a name.
			if (turn.id != null) stopped().add({ threadId, turnId: turn.id })
			throw new Error('Closed')
		}
		return turn.done.promise
	}

	/** Starts the task's thread, or resumes it in this server (after a restart, or when it's reopened). */
	private async load({ info }: { info: ServerInfo }) {
		if (this.thread != null && this.loadedOn === codexServer.generation) return
		const chosen = modelChoice(info.models, CODEX_MODEL, CODEX_MODEL ? CODEX_EFFORT : undefined)
		const generation = codexServer.generation
		const config = {
			model: chosen.model,
			modelProvider: 'openai',
			cwd: process.env.ZEN_CWD ?? WORKSPACE_DIR,
			approvalPolicy: approvalPolicy({ isResuming: false }),
			approvalsReviewer: 'user',
			sandbox: TRUST === 'full' ? 'danger-full-access' : 'read-only',
			developerInstructions:
				zenInstructions({ prompt: ZEN_PROMPT }) +
				(await answerStylePrompt()) +
				CODEX_TOOLS_PROMPT +
				(await memoryPrompt()) +
				taskPrompt({ name: this.name }) +
				NEEDS_USER_PROMPT,
		}
		let thread: any = null
		if (this.thread != null) {
			try {
				thread = await codexServer.rpc('thread/resume', { ...config, threadId: this.thread, excludeTurns: true })
			} catch (error) {
				if (!isMissingThread({ text: String(error) })) throw error
				// As a Claude task whose session is gone: it starts over, with what it's asked.
				log({ msg: `task ${this.job}: thread ${this.thread} is gone (${error}), starting a new one` })
				this.thread = null
			}
		}
		// Zen's own tools, without the task tools: a task does its own work.
		thread ??= await codexServer.rpc('thread/start', { ...config, dynamicTools: dynamicToolsFor({ tools: this.tools }) })
		const threadId = thread?.thread?.id ?? this.thread
		if (typeof threadId !== 'string' || threadId === '') throw new Error("Codex didn't start the task's thread.")
		const isNew = this.thread == null
		this.thread = threadId
		this.model = thread?.model ?? chosen.model ?? ''
		this.loadedOn = generation
		if (this.transcript?.threadId !== threadId) this.transcript = new CodexTranscript(threadId)
		// Saved with its record: a restart from here on finds it, and its Continue picks this thread up again.
		await taskSessionStarted({ taskId: this.job, sessionId: threadId })
		log({ msg: `task ${this.job}: thread ${threadId} ${isNew ? 'started' : 'resumed'}` })
	}

	// MARK: From the server

	notification(msg: any) {
		const params = msg.params ?? {}
		if (this.isClosed || this.thread == null || params.threadId !== this.thread) return
		const eventTurnId: string | null = params.turnId ?? params.turn?.id ?? null
		if (eventTurnId != null && stoppedTurns?.has({ turnId: eventTurnId })) return
		const turn = this.turn
		if (turn == null || turn.hasEnded) return
		if (eventTurnId != null && turn.id != null && eventTurnId !== turn.id) return
		const item = params.item
		switch (msg.method) {
			case 'turn/started':
				turn.id ??= eventTurnId
				return
			case 'item/started':
				if (item?.type === 'agentMessage' && item.phase === 'commentary') turn.commentary.add(String(item.id))
				if (item?.type === 'fileChange' && Array.isArray(item.changes)) {
					turn.files.set(String(item.id), fileChanges({ changes: item.changes }))
				}
				if (TOOL_ITEM_TYPES.has(item?.type)) {
					const { name, input } = transcriptTool({ item })
					const summary = stepSummary({ name, input })
					turn.steps.set(String(item.id), { tool: name, summary })
					if (item.type === 'dynamicToolCall' && SCREEN_TOOLS.has(String(item.tool))) turn.usedScreen = true
					// ChatGPT's own Computer Use plugin operating the screen: the app shows its glow, as for Zen's tools.
					if (item.type === 'mcpToolCall' && /computer|cua/i.test(String(item.server ?? ''))) {
						emit({ type: 'screen', reason: 'Using your screen', job: this.job })
					}
					emit({ type: 'tool', name, summary, job: this.job })
					void this.transcript?.toolStarted({ id: String(item.id ?? crypto.randomUUID()), name, input })
				}
				return
			case 'item/completed':
				if (item?.type === 'agentMessage' && item.phase !== 'commentary' && !turn.commentary.has(String(item.id))) {
					turn.reply = String(item.text ?? '')
				}
				if (TOOL_ITEM_TYPES.has(item?.type)) {
					const output = String(item.aggregatedOutput ?? item.result ?? item.status ?? '')
					const isError = item.status === 'failed' || item.status === 'declined'
					void this.transcript?.toolFinished({ id: String(item.id ?? ''), output, isError })
					const step = turn.steps.get(String(item.id))
					if (step != null) {
						turn.steps.delete(String(item.id))
						// A search starts without its words: they come with the finished item.
						const summary = step.summary === '' ? stepSummary(transcriptTool({ item })) : step.summary
						if (summary !== step.summary) emit({ type: 'tool', name: step.tool, summary, job: this.job })
						taskStepDone({ job: this.job, tool: step.tool, summary })
					}
				}
				return
			case 'turn/completed': {
				turn.hasEnded = true
				const status = params.turn?.status
				if (status === 'completed' || status === 'interrupted') turn.done.resolve(turn.reply)
				else turn.done.reject(new Error(params.turn?.error?.message ?? String(status)))
				return
			}
		}
	}

	serverExited() {
		this.loadedOn = 0
		const turn = this.turn
		if (turn == null || turn.hasEnded) return
		turn.hasEnded = true
		turn.done.reject(new Error(CONNECTION_FAILED))
	}

	async request(msg: any): Promise<any> {
		const turn = this.turn
		if (this.isClosed || turn == null || turn.isCancelled) throw new Error('Task stopped')
		const isResuming = isResumingTask({ job: this.job })
		return answerRequest({ msg, turn, job: this.job, tools: this.tools, isResuming, threadTool: null })
	}

	// MARK: Stopping

	/**
	 * Done with it (stopped, finished, or the brain is closing): its turn under way is interrupted, its cards end, and
	 * nothing it still sends counts.
	 */
	close() {
		if (this.isClosed) return
		this.isClosed = true
		this.queue = []
		endConfirms({ job: this.job }) // nothing is left to allow
		const turn = this.turn
		this.turn = null
		if (turn != null && !turn.hasEnded) {
			turn.isCancelled = true
			// One Codex hasn't named yet is stopped as soon as it has (`run`).
			if (turn.id != null && this.thread != null) stopped().add({ threadId: this.thread, turnId: turn.id })
		}
		turn?.done.reject(new Error('Closed'))
		this.steersSettled?.resolve()
		this.unsubscribe()
	}
}

/** A step's few words: a command without the shell Codex runs it in, the file, the search. */
export function stepSummary({ name, input }: { name: string; input: Record<string, unknown> }): string {
	if (name !== 'Bash' && name !== 'PowerShell') return summarizeTool({ name, input })
	return summarizeTool({ name, input: { command: shellBody({ command: String(input.command ?? '') }) } })
}
