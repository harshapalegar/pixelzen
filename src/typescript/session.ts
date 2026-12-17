// Claude Agent SDK sessions: the thread, one long-lived conversation with the user (resumed across
// restarts, left behind after two quiet hours), plus tasks: named sessions the thread starts for real work
// (see tasks.ts), each running on its own and messageable later. task-board.ts keeps the tasks; on Claude, each runs
// in a `Conversation` of its own.

import {
	query,
	type Query,
	type SDKControlInterruptResponse,
	type SDKUserMessage,
} from '@anthropic-ai/claude-agent-sdk'
import { CARRIED_EXCHANGES, carryOverNote, recentExchanges, spoken, type Exchange } from './carry-over'
import { readFile, writeFile } from 'node:fs/promises'
import {
	ZEN_PROMPT,
	CLAUDE_BINARY,
	EFFORT,
	IDLE_CONVERSATION_MS,
	IS_CHROME_ENABLED,
	MEMORY_DIR,
	PROMPT_FILE,
	SCREEN_MODE,
	SESSION_FILE,
	THREADS_FILE,
	WORKSPACE_DIR,
	zenInstructions,
} from './constants'
import { appendLines } from './files'
import { answerElicitation, signIn } from './mcp-sign-in'
import { answerStylePrompt } from './memory'
import { makeNeedsUserTool, NEEDS_USER_PROMPT } from './needs-user'
import {
	forgetThreadTasks,
	isResumingTask,
	openRuns,
	setTaskHost,
	taskFinished,
	taskReporting,
	taskSessionStarted,
	taskSettled,
	taskStepDone,
	threadHandlers,
	type TaskRun,
} from './task-board'
import { makeThreadTools, summarizeTool, TASK_HANDOFF_TOOLS, taskPrompt, THREAD_TASK_PROMPT } from './tasks'
import { lastActivity, makeThreadArchive, saveCurrentSession } from './thread-archive'

import { hasGuide, releaseScreen } from './control'
import { loadCustomServers, type CustomServers } from './mcp-config'
import { emit, log } from './protocol'
import { isQuickRequest } from './quick-lane'
import { makeZenTools } from './screen'
import { SentenceStream } from './speech-stream'
import { StepClock } from './step-clock'
import { approvalKind, approvals, checkedStep, SKIPPED_BEFORE, trustLine } from './approvals'
import {
	askCard,
	confirmTarget,
	confirmText,
	decide,
	describeInput,
	isChromeBlocked,
	endConfirms,
	SKIPPED,
	trustFromEnv,
} from './trust'
import { guidePrompt, requestGuide } from './guide-intent'
import { engineCommand, exhaustiveGuard, kindOf, oneParagraph } from './utils'

class InputQueue implements AsyncIterable<SDKUserMessage> {
	private items: SDKUserMessage[] = []
	private waiter: ((r: IteratorResult<SDKUserMessage>) => void) | null = null
	private isClosed = false
	push({ text, uuid }: { text: string; uuid?: Request['uuid'] }) {
		const msg: SDKUserMessage = {
			type: 'user',
			message: { role: 'user', content: text.toWellFormed() },
			parent_tool_use_id: null,
			...(uuid == null ? {} : { uuid }),
		}
		if (this.waiter != null) {
			const w = this.waiter
			this.waiter = null
			w({ value: msg, done: false })
		} else this.items.push(msg)
	}
	/** Takes back what nobody has read yet. */
	takeBack({ uuids }: { uuids: string[] }) {
		this.items = this.items.filter((m) => m.uuid == null || !uuids.includes(m.uuid))
	}
	close() {
		this.isClosed = true
		if (this.waiter != null) {
			const w = this.waiter
			this.waiter = null
			w({ value: undefined as any, done: true })
		}
	}
	[Symbol.asyncIterator](): AsyncIterator<SDKUserMessage> {
		return {
			next: () => {
				const item = this.items.shift()
				if (item != null) return Promise.resolve({ value: item, done: false })
				if (this.isClosed) return Promise.resolve({ value: undefined as any, done: true })
				return new Promise((resolve) => (this.waiter = resolve))
			},
		}
	}
}

/**
 * How a conversation starts: fresh, resuming the saved thread (unless it's been idle a day), continuing a
 * thread picked in the Threads window, or reopening a finished task's session to message it.
 */
type Origin =
	| { kind: 'fresh' }
	| { kind: 'resume' }
	| { kind: 'continue'; sessionId: string }
	| { kind: 'reopen'; sessionId: string }

/** Something asked of Claude Code and not answered yet. */
type Request = {
	/** Names it to Claude Code, which says by this name when it takes it up and what a reply answers. */
	uuid: ReturnType<typeof crypto.randomUUID>
	/** The app's number for it (0 for a task's). */
	seq: number
	/** What was asked, without what's sent ahead of it. */
	text: string
	/** Notes about background work, sent ahead of it. */
	context: string[]
	/** Handed to Claude Code; until then it waits for its effort to be set. */
	isSent: boolean
	/** Claude Code took it up: the turn under way answers it. */
	isStarted: boolean
	/** The user said stop: whatever comes of it is dropped. */
	isStopped: boolean
}

/** What the SDK's Query does beyond its typings (0.3.319). An older Claude Code ignores the option. */
type StopControls = {
	interrupt: (options: { cancelQueued: boolean }) => Promise<SDKControlInterruptResponse | undefined>
	cancelAsyncMessage: (uuid: string) => Promise<boolean>
}

/** Tools that hand the request to a task, as Claude Code names them: the thread's reply after them is just "on it". */
const HANDOFF_TOOLS = TASK_HANDOFF_TOOLS.map((name) => `mcp__zen__${name}`)

/** Mirrors every transcript to ~/.pixelzen/threads and resumes from there. */
const archive = makeThreadArchive()

/** One SDK query: the thread (`job` null), or a task (`job` is its task id). */
class Conversation implements TaskRun {
	input = new InputQueue()
	readonly job: string | null
	/** Set for a task: its name. */
	readonly taskName: string | null
	sessionId: string | null = null
	/** When the conversation last did anything (epoch ms), for the idle rule. */
	lastActivityAt = Date.now()
	/**
	 * What was asked and isn't answered yet, oldest first. Claude Code folds a request sent mid-turn into that turn, or
	 * answers it in one of its own, and a reply carries the number of what it answers: one that came after the next
	 * request was said used to pass for that one's. A task stays open while there are any.
	 */
	private waiting: Request[] = []
	/** Those the user stopped: a late result that names them is nobody's. */
	private readonly stoppedIds = new Set<string>()
	private query: Query | null = null
	private isClosed = false
	/** Zen's own tools, kept so the server set can be replaced live without recreating them. */
	private readonly zenTools: ReturnType<typeof makeZenTools>
	/** This Claude Code says which requests it takes up; older ones don't, and the latest is as good a guess as any. */
	private isTold = false
	/** Claude Code is in a turn, by its own account (`session_state_changed`). */
	private isRunning = false
	/** This turn handed work to a task, so its reply is only an acknowledgement. */
	private hasDelegated = false
	/** What the model has said since its last tool call this turn; together they are the answer. */
	private answerParts: string[] = []
	/** The latest request's sequence number, echoed in `idle` so the app can tell a stale one. */
	private seq = 0
	/** Whether this Claude Code reports session state; older ones don't, and a result then means idle. */
	private hasStateEvents = false
	/** An interrupt was sent: a failed result that answers nothing asked is the turn it stopped. */
	private isInterrupting = false
	/** Requests so far (it never goes down): tells whether one came in since a quiet moment. */
	private sent = 0
	/** Runs once Claude Code has stayed idle a moment, to settle requests it answered together (`settleWhenQuiet`). */
	private settleTimer: ReturnType<typeof setTimeout> | null = null
	/** Claude Code's own background tasks (long shell commands it moved aside) still running. */
	private liveTaskCount = 0
	/** A job's interim reply while its tasks still run ("still searching…"), delivered if nothing newer comes. */
	private heldResult: { text: string; isError: boolean; request: string | null } | null = null
	private heldTimer: ReturnType<typeof setTimeout> | null = null
	/** This turn's API call was rejected for auth (e.g. another Claude Code rotated the shared login). */
	private isAuthFailed = false
	/** Already restarted once for an auth failure; a second one is a real sign-out. */
	private hasRetriedAuth = false
	/** Tokens the next request re-sends (the last main-loop call's prompt + output). */
	private contextTokens = 0
	/** Fires just before the thread's prompt cache expires, to compact while it's still cheap. */
	private idleCompactTimer: ReturnType<typeof setTimeout> | null = null

	/** A `/compact` Zen sent itself is running: its result isn't an answer to anyone. */
	private isIdleCompacting = false
	/** The reply as it streams, cut into sentences the app speaks before it's finished (the thread only). */
	private readonly speech = new SentenceStream()
	/** This turn has told the app it started, and that the model began writing. */
	private hasStarted = false
	private hasText = false
	/** This turn runs at low effort (the quick lane); Settings' effort comes back after it. */
	private isLowEffort = false
	/** Requests go to Claude in order, each after its effort is set. */
	private sending: Promise<void> = Promise.resolve()
	/** The latest exchanges, carried into a new conversation when this one goes quiet. */
	recent: Exchange[] = []
	/** How the current request's time splits between thinking and tools. */
	private readonly clock = new StepClock()
	/** A task's tool calls on their way, by id: each is a step once it comes back. */
	private readonly stepsUnderWay = new Map<string, { tool: string; summary: string }>()

	constructor({ job, taskName }: { job: string | null; taskName: string | null }) {
		this.job = job
		this.taskName = taskName
		this.zenTools = makeZenTools({
			job,
			onScreen: ({ reason }) => this.emit({ type: 'screen', reason }),
			// Only the thread starts tasks; a task does its own work, and asks the user when only they can do a step.
			extraTools:
				taskName == null || job == null
					? makeThreadTools({
							handlers: threadHandlers,
							signIn: ({ server }) => {
								ensureSession()
								return foreground!.signIn({ server })
							},
						})
					: [makeNeedsUserTool({ job })],
		})
	}

	/** A task's brief, follow-up or carry-on note (task-board.ts). */
	send({ text }: { text: string }) {
		this.say({ text, context: [], seq: 0 })
	}

	/** `context` is sent ahead of the request (notes about background work) but isn't part of it. */
	say({ text, context, seq }: { text: string; context: string[]; seq: number }) {
		this.cancelIdleCompact()
		// The quick lane only when nothing else is running, so a turn in progress keeps its effort.
		const isQuick = this.job == null && !this.isBusy && isQuickRequest({ text })
		if (!this.isBusy) this.clock.start()
		this.seq = seq
		this.sent += 1
		const uuid = crypto.randomUUID()
		const request = { uuid, seq, text, context, isSent: false, isStarted: false, isStopped: false }
		this.waiting.push(request)
		this.sending = this.sending.then(async () => {
			// Each request sets the effort it needs: a quick turn that was stopped never put Settings' effort back.
			await this.setEffort({ isLow: isQuick })
			this.hand({ request })
		})
	}

	/** Hands a request to Claude Code, unless it was stopped while it waited. */
	private hand({ request }: { request: Request }) {
		if (request.isStopped || this.isClosed) return
		request.isSent = true
		this.input.push({ text: [...request.context, ...(hasGuide ? requestGuide(request.text) : []), request.text].join('\n\n'), uuid: request.uuid })
	}

	/** Low effort for a quick turn, or back to Settings' effort. A failure only costs speed. */
	private async setEffort({ isLow }: { isLow: boolean }) {
		if (this.isLowEffort === isLow || this.query == null) return
		try {
			await this.query.applyFlagSettings({ effortLevel: isLow ? 'low' : EFFORT })
			this.isLowEffort = isLow
		} catch (error) {
			log({ msg: `effort ${isLow ? 'low' : EFFORT} failed: ${error}` })
		}
	}

	/**
	 * Stops what's being worked on and everything said before the stop (`upTo`: only up to that request). Claude Code
	 * stops its turn, but went on with the requests queued behind it: after "Stop" it did those.
	 */
	async interrupt({ upTo = Infinity }: { upTo?: number } = {}) {
		if (!this.isBusy && (!this.isRunning || this.isIdleCompacting)) return
		const stopped = this.waiting.filter((r) => r.seq <= upTo)
		if (stopped.length === 0 && upTo !== Infinity) return // answered already: what runs now is something newer
		const isEverything = stopped.length === this.waiting.length
		for (const request of stopped) request.isStopped = true
		if (this.query == null) {
			// Still starting: Claude Code has heard of none of it.
			this.input.takeBack({ uuids: stopped.map((r) => r.uuid) })
			this.drop({ requests: stopped })
			this.reportStopped()
			return
		}
		this.drop({ requests: stopped.filter((r) => !r.isSent) })
		this.isInterrupting = true
		const controls = this.query as unknown as StopControls
		const receipt = await controls.interrupt({ cancelQueued: isEverything })
		const cancelled = new Set(receipt?.cancelled ?? [])
		for (const uuid of receipt?.still_queued ?? []) {
			if (!stopped.some((r) => r.uuid === uuid)) continue
			if (await controls.cancelAsyncMessage(uuid).catch(() => false)) cancelled.add(uuid)
		}
		this.drop({ requests: stopped.filter((r) => cancelled.has(r.uuid)) })
		// Nothing of it was under way: no result follows to say that it's stopped.
		if (this.isInterrupting && !this.isBusy && !this.isRunning) this.reportStopped()
	}

	/** Something asked isn't answered yet. */
	get isBusy(): boolean {
		return this.waiting.length > 0
	}

	/** They're answered, or never will be. */
	private drop({ requests }: { requests: Request[] }) {
		if (requests.length === 0) return
		this.waiting = this.waiting.filter((r) => !requests.includes(r))
		const stopped = requests.filter((r) => r.isStopped)
		for (const request of stopped) this.stoppedIds.add(request.uuid)
		while (this.stoppedIds.size > 200) this.stoppedIds.delete(this.stoppedIds.values().next().value!)
		// What they would have told Claude about background work goes with the next request.
		if (this.job == null) notes.unshift(...stopped.filter((r) => !r.isSent).flatMap((r) => r.context))
	}

	/** Claude Code took these up (it names them in what it sends). */
	private took({ uuids }: { uuids: (string | undefined)[] }) {
		for (const request of this.waiting) {
			if (request.isStarted || !uuids.includes(request.uuid)) continue
			this.isTold = true
			request.isStarted = true
			if (!this.hasStarted) continue
			// Folded into the turn under way: from here on it's this request's too.
			this.hasText = false
			if (!request.isStopped && this.job == null) emit({ type: 'started', seq: request.seq })
		}
	}

	/** What became of a request Claude Code has queued (`command_lifecycle`, which the SDK's types leave out). */
	private moved({ uuid, state }: { uuid: string; state: string }) {
		const request = this.waiting.find((r) => r.uuid === uuid)
		if (request == null) return
		this.isTold = true
		if (state === 'started') this.took({ uuids: [uuid] })
		// Never taken up, so no result comes for it. One that was gets its turn's.
		if (!['cancelled', 'discarded', 'refused'].includes(state) || request.isStarted) return
		this.drop({ requests: [request] })
		if (request.isStopped) return
		// Nobody asked for that: the user hears of it, and the turn under way goes on as it is.
		const text = "Claude didn't take that one. Please ask me again."
		if (this.job == null) emit({ type: 'result', text, isError: true, seq: request.seq })
		else if (!this.isBusy) taskFinished({ run: this, job: this.job, text, isError: true, request: request.text })
	}

	/** What the turn under way answers; empty in a turn Claude Code started itself (a background command that ended). */
	private get inTurn(): Request[] {
		return this.isTold ? this.waiting.filter((r) => r.isStarted) : this.waiting
	}

	/** What a result answers. `isKnown`: Claude Code said so. */
	private answered({ result }: { result: any }): { requests: Request[]; isKnown: boolean } {
		const uuids: unknown = result.user_message_uuids
		if (Array.isArray(uuids)) return { requests: this.waiting.filter((r) => uuids.includes(r.uuid)), isKnown: true }
		const uuid: unknown = result.user_message_uuid
		const requests = this.waiting.filter((r) => r.isStarted || r.uuid === uuid)
		if (requests.length > 0) return { requests, isKnown: true }
		// Claude Code failed before it took anything up: that's the answer to all it was given.
		const isStillborn = result.subtype !== 'success' && !(result.num_turns > 0) && !this.isInterrupting
		if (isStillborn) return { requests: this.waiting.filter((r) => r.isSent), isKnown: true }
		if (this.isTold || uuid != null) return { requests: [], isKnown: true }
		// An older one doesn't say. A turn that failed as it was being stopped is what the stop was for…
		const stopped = this.waiting.filter((r) => r.isStopped)
		if (this.isInterrupting && result.subtype !== 'success') return { requests: stopped.slice(0, 1), isKnown: false }
		// …and else it's the first that waits, or all of them where it doesn't even say when it's idle.
		const isCounted = this.hasStateEvents || this.job != null
		return { requests: isCounted ? this.waiting.slice(0, 1) : [...this.waiting], isKnown: false }
	}

	close() {
		this.isClosed = true
		endConfirms({ job: this.job }) // nothing is left to allow
		if (this.heldTimer != null) clearTimeout(this.heldTimer)
		this.cancelIdleCompact()
		this.cancelSettle()
		try {
			this.input.close()
			this.query?.close()
		} catch {}
	}

	/** Starts it. One that can't even start (Claude Code was removed) fails like any other: nobody heard of it before. */
	start({ origin }: { origin: Origin }) {
		void this.run({ origin }).catch((error) => this.failed({ error }))
	}

	/** Runs until closed. Every event carries the conversation's job at the moment it's sent. */
	private async run({ origin }: { origin: Origin }) {
		const [resume, prompt, custom, style] = await Promise.all([
			resumeId({ origin }),
			currentPrompt(),
			loadCustomServers(),
			answerStylePrompt(),
		])
		const append =
			zenInstructions({ prompt }) +
			(hasGuide ? guidePrompt() : '') +
			style +
			(this.taskName == null ? THREAD_TASK_PROMPT : taskPrompt({ name: this.taskName }) + NEEDS_USER_PROMPT)
		if (origin.kind === 'resume' && resume != null) {
			this.lastActivityAt = (await lastActivity({ sessionId: resume }))?.getTime() ?? Date.now()
		}
		if (this.isClosed) return
		const [executable, ...executableArgs] = engineCommand({ path: CLAUDE_BINARY ?? 'claude' })
		const q = query({
			prompt: this.input,
			options: {
				cwd: process.env.ZEN_CWD ?? WORKSPACE_DIR,
				sessionStore: archive,
				// Each transcript line is saved as it comes, not at the end of the turn: a crash mid-turn lost the whole
				// turn, so a task carried on after it had forgotten what it was asked and what it had done.
				sessionStoreFlush: 'eager',
				// Text as it's written, so Zen starts talking before the reply is finished.
				includePartialMessages: true,
				model: process.env.ZEN_MODEL,
				effort: EFFORT,
				// Every tool call runs without asking: Zen never stops to confirm an action.
				permissionMode: 'bypassPermissions',
				allowDangerouslySkipPermissions: true,
				pathToClaudeCodeExecutable: executable,
				executableArgs,
				systemPrompt: { type: 'preset', preset: 'claude_code', append },
				resume,
				// The user's Claude Code skills, by name or when a request fits one.
				skills: 'all',
				onElicitation: (request) => answerElicitation({ request, job: this.job }),
				// Settings → Privacy: risky steps wait for Allow in the notch; read-only refuses anything that changes.
				hooks: {
					PreToolUse: [{ hooks: [(input) => this.checkTrust({ input })], timeout: 150 }],
				},
				...(this.taskName != null && origin.kind === 'fresh' ? { title: this.taskName } : {}),
				// Claude Code's own memory system, pointed at a single global directory:
				// MEMORY.md index is loaded each session; individual memories are read on demand.
				settings: { autoMemoryEnabled: true, autoMemoryDirectory: MEMORY_DIR },
				extraArgs:
					IS_CHROME_ENABLED && !isChromeBlocked({ settings: trustFromEnv({ env: process.env }) })
						? { chrome: null }
						: { 'no-chrome': null },
				mcpServers: this.mcpServers({ custom }),
				// Only Zen's servers, the user's ~/.pixelzen/mcp.json and Claude in Chrome: their own Claude Code servers
				// (and any that fail to start) stayed out of every prompt. 102 tools became 43; first word 3.0 s → 1.7 s.
				strictMcpConfig: true,
				// No product telemetry / error reporting (Datadog etc.) from Zen's Claude process.
				env: {
					...process.env,
					CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC: '1',
					// Report when the session is really idle, not just between queued turns.
					CLAUDE_CODE_EMIT_SESSION_STATE_EVENTS: '1',
					DISABLE_TELEMETRY: '1',
					DISABLE_ERROR_REPORTING: '1',
				},
			},
		})
		this.query = q
		// Control requests are answered before the first turn, so Settings lists skills right away.
		if (this.job == null) void this.reportSkills()

		try {
			for await (const m of q) {
				if (this.isClosed) break
				this.lastActivityAt = Date.now()
				switch (m.type) {
					case 'system':
						if (m.subtype === 'background_tasks_changed') {
							this.liveTaskCount = m.tasks.length
							if (this.liveTaskCount === 0) this.releaseHeldResult()
							break
						}
						if (m.subtype === 'compact_boundary') {
							const { trigger, pre_tokens, post_tokens } = m.compact_metadata
							log({
								msg: `compacted (${this.isIdleCompacting ? 'idle' : trigger}): ${pre_tokens} -> ${post_tokens ?? '?'} tokens`,
							})
							if (post_tokens != null) this.contextTokens = post_tokens
							break
						}
						if (m.subtype === 'session_state_changed') {
							// The authoritative "nothing left to do", unlike a result, which queued requests follow.
							this.hasStateEvents = true
							this.isRunning = m.state !== 'idle'
							if (m.state === 'idle') {
								this.isInterrupting = false // a stop that found nothing to stop: the next turn isn't its
								// With something said since still to come, the idle that counts follows its answer.
								if (!(this.isBusy && this.isTold)) this.reportIdle()
								this.settleWhenQuiet()
							} else this.cancelSettle()
							break
						}
						if (m.subtype === 'init') {
							// Claude Code re-sends init after a compaction: same session, nothing new to record.
							if (this.sessionId === m.session_id) break
							this.sessionId = m.session_id
							if (this.job == null) {
								await saveCurrentSession({ sessionId: m.session_id })
								await recordThread({ sessionId: m.session_id })
							} else {
								await taskSessionStarted({ taskId: this.job, sessionId: m.session_id })
							}
							log({
								msg: `session ${m.session_id} model=${m.model} effort=${EFFORT}${this.job == null ? '' : ` job=${this.job}`}`,
							})
							log({
								msg: `mcp servers: ${m.mcp_servers.map((s) => `${s.name}=${s.status}`).join(', ')}`,
							})
							if (this.job == null) void this.reportMcpStatus({ problems: custom.problems })
							const chromeTools = m.tools.filter((t) => t.includes('chrome'))
							log({
								msg: `tools: ${m.tools.length} total, chrome: ${chromeTools.length}`,
							})
						}
						break
					case 'assistant':
						if (m.parent_tool_use_id != null) break // ignore subagent chatter
						if (this.isIdleCompacting) break
						this.took({ uuids: m.user_message_uuids ?? [m.user_message_uuid] })
						{
							const u = m.message.usage
							if (u != null)
								this.contextTokens =
									(u.input_tokens ?? 0) +
									(u.cache_read_input_tokens ?? 0) +
									(u.cache_creation_input_tokens ?? 0) +
									(u.output_tokens ?? 0)
						}
						if (m.error === 'authentication_failed') {
							// Claude Code's synthetic "Failed to authenticate" message: not something to say.
							this.isAuthFailed = true
							break
						}
						for (const block of m.message.content as any[]) {
							if (block.type === 'tool_use' && HANDOFF_TOOLS.includes(block.name))
								this.hasDelegated = true
							if (block.type === 'tool_use') {
								this.answerParts = [] // what came before was narration
								this.clock.toolStarted({ id: String(block.id), name: String(block.name) })
							}
							else if (
								block.type === 'text' &&
								typeof block.text === 'string' &&
								block.text.trim() !== ''
							)
								this.answerParts.push(block.text.trim())
							if (block.type === 'tool_use') {
								const summary = summarizeTool({ name: block.name, input: block.input })
								if (this.job != null)
									this.stepsUnderWay.set(String(block.id), { tool: String(block.name), summary })
								this.emit({ type: 'tool', name: block.name, summary })
							} else if (
								block.type === 'text' &&
								typeof block.text === 'string' &&
								block.text.trim() !== ''
							)
								this.emit({ type: 'text', text: block.text })
						}
						break
					case 'result': {
						const isSuccess = m.subtype === 'success'
						if (!isSuccess)
							log({
								msg: `result ${m.subtype}${this.job == null ? '' : ` job=${this.job}`}`,
							})
						if (this.isIdleCompacting) {
							this.isIdleCompacting = false
							this.answerParts = []
							if (!isSuccess || m.is_error) log({ msg: `idle compaction failed: ${m.subtype}` })
							break
						}
						const { requests, isKnown } = this.answered({ result: m })
						const isInterrupted = this.isInterrupting
						this.isInterrupting = false
						const isStopped = requests.some((r) => r.isStopped)
						// Its words are dropped, also where the turn got to its end before the stop reached it.
						if (isStopped ? isKnown || !isSuccess : isInterrupted && !isSuccess && requests.length === 0) {
							this.stopped({ requests })
							break
						}
						if (requests.length === 0 && this.isLate({ result: m })) {
							this.answerParts = []
							break
						}
						// The SDK's result is only the last thing said. When the model answers and then adds to
						// or corrects itself in a second message, the whole answer is both.
						const parts = this.answerParts
						this.answerParts = []
						let text: string
						if (m.subtype === 'success') {
							const isWholeAnswer = parts.length > 1 && parts[parts.length - 1] === m.result.trim()
							text = isWholeAnswer ? parts.join(' ') : m.result
						} else text = m.errors.length > 0 ? m.errors.join('; ') : `Error: ${m.subtype}`
						const isAuthFailed = this.isAuthFailed || ((!isSuccess || m.is_error) && isAuthError({ text }))
						this.isAuthFailed = false
						if (isAuthFailed && !this.hasRetriedAuth && this.sessionId != null && !this.isClosed) {
							// This Claude process still holds a token that's since been replaced in the keychain.
							// A new process reads the current login; the conversation is resumed, not lost.
							log({
								msg: `auth failed${this.job == null ? '' : ` (job ${this.job})`}: ${text}; restarting Claude Code`,
							})
							this.hasRetriedAuth = true
							await this.restartResumed({ sessionId: this.sessionId })
							return
						}
						if (isAuthFailed) {
							log({ msg: `auth failed again${this.job == null ? '' : ` (job ${this.job})`}: ${text}` })
							this.hasRetriedAuth = false
							this.finished({
								text: "I'm signed out of Claude. Run claude, then /login, in a terminal and ask me again.",
								isError: true,
								requests,
								isKnown,
							})
							break
						}
						if (isSuccess && !m.is_error) this.hasRetriedAuth = false
						if (
							!isSuccess &&
							this.sessionId == null &&
							origin.kind !== 'fresh' &&
							isMissingSession({ text })
						) {
							// Claude Code deleted the transcript (cleanupPeriodDays): start over instead of failing forever.
							log({
								msg: `session ${resume} is gone${this.job == null ? '' : ` (job ${this.job})`}, starting fresh`,
							})
							await this.restartFresh()
							return
						}
						this.finished({ text, isError: !isSuccess || m.is_error, requests, isKnown })
						break
					}
					case 'stream_event':
						if (m.parent_tool_use_id == null && !this.isIdleCompacting) {
							this.took({ uuids: m.user_message_uuids ?? [m.user_message_uuid] })
							if (this.job == null) this.streamed({ event: m.event })
						}
						break
					case 'user':
						if (m.parent_tool_use_id == null && Array.isArray(m.message?.content)) {
							for (const block of m.message.content as any[]) {
								if (block?.type !== 'tool_result') continue
								const id = String(block.tool_use_id)
								this.clock.toolFinished({ id })
								const step = this.stepsUnderWay.get(id)
								if (step == null || this.job == null) continue
								this.stepsUnderWay.delete(id)
								taskStepDone({ job: this.job, ...step })
							}
						}
						break
					case 'tool_progress':
					case 'tool_use_summary':
					case 'auth_status':
					case 'rate_limit_event':
					case 'prompt_suggestion':
					case 'conversation_reset':
						break
					default:
						this.unlisted({ message: m })
				}
			}
			// Nobody closed it, so it isn't over: what was asked of it would wait for good.
			if (!this.isClosed) throw new Error('Claude Code ended by itself')
		} catch (e: any) {
			if (
				!this.isClosed &&
				this.sessionId == null &&
				origin.kind !== 'fresh' &&
				isMissingSession({ text: String(e?.message ?? e) })
			) {
				log({
					msg: `session ${resume} is gone${this.job == null ? '' : ` (job ${this.job})`}, starting fresh`,
				})
				await this.restartFresh()
				return
			}
			this.failed({ error: e })
		}
	}

	/** Claude Code is gone, and with it every answer still to come. */
	private failed({ error }: { error: any }) {
		if (this.isClosed) return
		log({ msg: `session error${this.job == null ? '' : ` (job ${this.job})`}: ${error?.stack ?? error}` })
		// With nothing asked there's nobody to tell: it's started again when there is.
		if (this.isBusy || this.job != null) {
			const text = 'Sorry, my connection to Claude failed.'
			this.finished({ text, isError: true, requests: [...this.waiting], isKnown: true })
		}
		if (this.job != null) return
		if (this.hasStateEvents) this.reportIdle()
		if (foreground === this) foreground = null
		this.close()
	}

	/**
	 * A kind of message the SDK's types don't list. Claude Code updates itself and sends new ones (a scheduled task that
	 * fires does today), and throwing at those ended the conversation: "Sorry, my connection to Claude failed."
	 */
	private unlisted({ message }: { message: never }) {
		const { command_uuid: uuid, state } = message as { command_uuid?: unknown; state?: unknown }
		const kind = kindOf({ message })
		if (kind === 'command_lifecycle' && typeof uuid === 'string' && typeof state === 'string') this.moved({ uuid, state })
		else if (!this.unknownKinds.has(kind)) {
			this.unknownKinds.add(kind)
			log({ msg: `ignored a message of a kind this build doesn't know: ${kind}` })
		}
	}
	private readonly unknownKinds = new Set<string>()

	/** A late result for something already stopped and done with: nobody waits for it. */
	private isLate({ result }: { result: any }): boolean {
		const uuids: unknown[] = result.user_message_uuids ?? [result.user_message_uuid]
		return uuids.some((uuid) => typeof uuid === 'string' && this.stoppedIds.has(uuid))
	}

	/** The thread has nothing left to do, as of the latest request. */
	private reportIdle() {
		if (this.job != null) return
		emit({ type: 'idle', seq: this.seq })
		// Your request is done with the mouse and keyboard: a task waiting for them may go on.
		releaseScreen({ job: null })
	}

	/** Gives the process that takes over what the last one had and didn't answer. */
	private takeOver() {
		try {
			this.query?.close()
		} catch {}
		this.query = null
		this.input = new InputQueue()
		const stopped = this.waiting.filter((r) => r.isStopped)
		this.drop({ requests: stopped })
		if (stopped.length > 0) this.reportStopped()
		for (const request of this.waiting) {
			if (!request.isSent) continue // handed over once its effort is set
			// A new name: the old one is in the transcript, and Claude Code would take it for a repeat and skip it.
			request.uuid = crypto.randomUUID()
			request.isStarted = false
			this.hand({ request })
		}
		// The last one's background commands and half-written reply went with it, and this one starts at full effort.
		this.liveTaskCount = 0
		this.isRunning = false
		this.isInterrupting = false
		this.isLowEffort = false
		this.newTurn()
	}

	/** The next turn starts clean. */
	private newTurn() {
		this.answerParts = []
		this.hasDelegated = false
		this.speech.reset()
		this.hasStarted = false
		this.hasText = false
	}

	/** Replays what's unanswered on a brand-new session, dropping the dead saved id. */
	private async restartFresh() {
		this.takeOver()
		if (this.job == null) await writeFile(SESSION_FILE, '').catch(() => {})
		await this.run({ origin: { kind: 'fresh' } })
	}

	/**
	 * The thread's prompt cache (1 hour on a subscription) is about to lapse with a long context in it:
	 * compact now, while re-reading it is a cache hit, so the next request doesn't re-send it all
	 * uncached. Claude Code's own idle compaction only runs in attended sessions (not the SDK) and
	 * only past 200k tokens.
	 */
	private armIdleCompact() {
		this.cancelIdleCompact()
		if (this.contextTokens < IDLE_COMPACT_MIN_TOKENS) return
		this.idleCompactTimer = setTimeout(() => {
			this.idleCompactTimer = null
			if (this.isClosed || this.isBusy || this.liveTaskCount > 0) return
			log({
				msg: `idle ${Math.round(IDLE_COMPACT_AFTER_MS / 60_000)}m with ${this.contextTokens} tokens, compacting before the cache expires`,
			})
			this.isIdleCompacting = true
			this.input.push({ text: '/compact' })
		}, IDLE_COMPACT_AFTER_MS)
	}

	private cancelIdleCompact() {
		if (this.idleCompactTimer != null) clearTimeout(this.idleCompactTimer)
		this.idleCompactTimer = null
	}

	/** Replays what's unanswered in a new Claude Code process that resumes this same session. */
	private async restartResumed({ sessionId }: { sessionId: string }) {
		this.takeOver()
		await this.run({ origin: this.job == null ? { kind: 'continue', sessionId } : { kind: 'reopen', sessionId } })
	}

	/** The user's servers plus Zen's own, which always keeps its name. */
	private mcpServers({ custom }: { custom: CustomServers }) {
		// An SDK MCP server connects to one query at a time, so each conversation has its own.
		return { ...custom.servers, zen: this.zenTools }
	}

	/** mcp.json changed: swap the servers in the running session, no restart. */
	async applyMcpServers({ custom }: { custom: CustomServers }) {
		if (this.query == null || this.isClosed) return
		try {
			const result = await this.query.setMcpServers(this.mcpServers({ custom }))
			log({
				msg: `mcp servers updated${this.job == null ? '' : ` job=${this.job}`}: +[${result.added.join(', ')}] -[${result.removed.join(', ')}]`,
			})
		} catch (e) {
			log({ msg: `mcp servers update failed: ${e}` })
		}
		if (this.job == null) void this.reportMcpStatus({ problems: custom.problems })
	}

	/**
	 * Tells the app how every MCP server is doing (Zen's own, the user's, Claude Code's), for
	 * Settings. Servers connect in the background, so it reports again until none is pending.
	 */
	async reportMcpStatus({ problems }: { problems: CustomServers['problems'] }) {
		for (const delayMs of [0, 1500, 4000, 10000]) {
			if (delayMs > 0) await Bun.sleep(delayMs)
			if (this.query == null || this.isClosed) return
			const statuses = await this.query.mcpServerStatus().catch(() => null)
			if (statuses == null) return
			emit({
				type: 'mcpStatus',
				servers: statuses
					.filter((s) => s.name !== 'zen')
					.map((s) => ({
						name: s.name,
						status: s.status,
						error: s.error ?? null,
						source: s.source ?? s.scope ?? null,
						tools: s.tools?.length ?? null,
					})),
				problems,
			})
			if (!statuses.some((s) => s.status === 'pending')) return
		}
	}

	/** Decides a tool call by Settings → Privacy, asking in the notch when it's risky. */
	private async checkTrust({ input }: { input: any }) {
		if (input?.hook_event_name !== 'PreToolUse') return { continue: true }
		const tool = String(input.tool_name ?? '')
		const text = describeInput({ tool, input: input.tool_input })
		const settings = trustFromEnv({ env: process.env })
		// A task carried on after it was cut off asks before anything risky: it may have done it already.
		const isResuming = this.job != null && isResumingTask({ job: this.job })
		const decision = decide({ tool, input: text, args: input.tool_input, settings, isResuming })
		const allow = { hookSpecificOutput: { hookEventName: 'PreToolUse' as const, permissionDecision: 'allow' as const } }
		switch (decision.kind) {
			case 'allow':
				return allow
			case 'deny':
				return {
					hookSpecificOutput: {
						hookEventName: 'PreToolUse' as const,
						permissionDecision: 'deny' as const,
						permissionDecisionReason: decision.reason,
					},
				}
			case 'ask': {
				// A task's answer counts for the rest of it, for this kind of action (approvals.ts).
				const job = this.job
				const kind = approvalKind({ decision })
				const { action, phrase } = decision
				const card = confirmText({ action, phrase, input: text, isResuming, isTask: job != null })
				const target = confirmTarget({ tool, args: input.tool_input })
				const approval = await approvals.approve({
					job,
					kind,
					isResuming,
					show: () => askCard({ ...card, ...(job != null ? { job } : {}), ...(target != null ? { target } : {}) }),
				})
				const { answer, isKnown } = approval
				log({ msg: trustLine({ tool, job, kind, approval }) })
				if (answer === 'allowed') {
					const step = checkedStep({ tool, args: input.tool_input })
					if (step != null) approvals.noteStep({ job, step, now: Date.now() })
					return allow
				}
				return {
					hookSpecificOutput: {
						hookEventName: 'PreToolUse' as const,
						permissionDecision: 'deny' as const,
						permissionDecisionReason: isKnown ? SKIPPED_BEFORE : SKIPPED,
					},
				}
			}
		}
	}

	/** Tells the app which skills Zen can use (the user's, plugins' and projects', not Claude Code's own commands). */
	async reportSkills() {
		const commands = await this.query?.supportedCommands().catch(() => null)
		if (commands == null) return
		emit({
			type: 'skills',
			skills: commands
				.filter((c) => c.builtin !== true)
				.map((c) => ({ name: c.name, description: c.description, argumentHint: c.argumentHint })),
		})
	}

	/** Starts an MCP server's sign-in from this session (the tokens are Claude Code's, shared by every session). */
	async signIn({ server }: { server: string }): Promise<string> {
		if (this.query == null) return 'Zen is still starting; try again in a moment.'
		return signIn({ query: this.query, server })
	}

	emit(event: Record<string, unknown>) {
		emit(this.job == null ? event : { ...event, job: this.job })
	}

	/** One streaming event of the thread's reply: when the turn started, its sentences, its tool calls. */
	private streamed({ event }: { event: any }) {
		const request = this.inTurn.at(-1)
		if (request == null || request.isStopped) return
		if (event.type === 'message_start' && !this.hasStarted) {
			this.hasStarted = true
			emit({ type: 'started', seq: request.seq })
		}
		if (event.type === 'content_block_start' && event.content_block?.type === 'tool_use') {
			this.speech.toolStarted()
			// Handed to a task: the reply is only "on it", shown by the app.
			if (HANDOFF_TOOLS.includes(event.content_block.name)) this.speech.hold()
		}
		if (event.type === 'content_block_delta' && event.delta?.type === 'text_delta') {
			if (!this.hasText) {
				this.hasText = true
				emit({ type: 'firstText', seq: request.seq })
			}
			for (const sentence of this.speech.push({ text: String(event.delta.text ?? '') })) {
				emit({ type: 'speak', text: sentence, seq: request.seq })
			}
		}
	}

	/** Claude Code's tasks ended: if no newer answer follows within a minute, the held one is final. */
	private releaseHeldResult() {
		if (this.heldResult == null || this.heldTimer != null) return
		this.heldTimer = setTimeout(() => {
			this.heldTimer = null
			const held = this.heldResult
			this.heldResult = null
			if (held == null || this.isClosed) return
			this.drop({ requests: this.waiting.filter((r) => r.isSent) }) // a minute of nothing: no answer is coming
			this.deliver(held)
		}, 60_000)
	}

	/**
	 * The turn an interrupt stopped, and what it would have answered. Its words are dropped and everything the turn kept
	 * is put back as after any result, so the next request starts clean: it used to keep counting as unanswered (no idle
	 * compaction for the rest of the thread) and to leave half a sentence in the speech stream.
	 */
	private stopped({ requests }: { requests: Request[] }) {
		this.drop({ requests })
		this.clock.start()
		this.newTurn()
		this.reportStopped()
		if (this.job == null) this.armIdleCompact()
	}

	/** A stop went through: what's left of it is never an answer to whatever was asked next. */
	private reportStopped() {
		this.isInterrupting = false
		this.emit({ type: 'result', text: '', isError: true, isInterrupted: true })
	}

	/**
	 * Claude Code has nothing left to do. An older one doesn't say which requests a turn answers, and a request sent
	 * mid-turn is folded into it: once it stays quiet a moment with nothing new said, nothing is outstanding. A task is
	 * then done; it used to wait for a result that never came, "running" for good, its process open.
	 */
	private settleWhenQuiet() {
		this.cancelSettle()
		if (!this.isBusy) return
		const sent = this.sent
		// One that says what becomes of each request hardly needs this.
		const afterMs = this.isTold ? SETTLE_TOLD_AFTER_MS : SETTLE_AFTER_MS
		this.settleTimer = setTimeout(() => {
			this.settleTimer = null
			const requests = this.waiting.filter((r) => r.isSent)
			if (this.isClosed || this.sent !== sent || requests.length === 0) return
			// Still running a command it moved aside: the answer comes after that.
			if (this.job != null && (this.liveTaskCount > 0 || this.heldResult != null)) return
			log({
				msg: `settled ${requests.length} request(s) with no answer of their own${this.job == null ? '' : ` job=${this.job}`}`,
			})
			this.drop({ requests })
			this.reportIdle()
			if (this.job != null) taskSettled({ run: this, job: this.job })
		}, afterMs)
	}

	private cancelSettle() {
		if (this.settleTimer != null) clearTimeout(this.settleTimer)
		this.settleTimer = null
	}

	private finished({
		text,
		isError,
		requests,
		isKnown,
	}: {
		text: string
		isError: boolean
		requests: Request[]
		isKnown: boolean
	}) {
		// Claude Code's own turn (a background command ended) answers no request, so it has no number.
		const last = requests.at(-1)
		const seq = last == null ? undefined : isKnown ? last.seq : this.seq
		const request = requests.length === 0 ? null : requests.map((r) => r.text).join('\n\n')
		this.drop({ requests })
		if (this.job != null && this.liveTaskCount > 0 && !isError) {
			// Claude Code is still running a command it moved aside; its real answer comes later.
			this.heldResult = { text, isError, request: request ?? this.heldResult?.request ?? null }
			log({
				msg: `job ${this.job}: interim reply while ${this.liveTaskCount} task(s) run: ${text.slice(0, 120)}`,
			})
			return
		}
		this.deliver({ text, isError, request: request ?? this.heldResult?.request ?? null, seq })
	}

	private deliver({ text, isError, request, seq }: { text: string; isError: boolean; request: string | null; seq?: number }) {
		this.heldResult = null
		if (this.heldTimer != null) clearTimeout(this.heldTimer)
		this.heldTimer = null
		const isDelegated = this.hasDelegated
		const steps = this.clock.summary()
		if (steps != null) log({ msg: this.job == null ? steps : `${steps} job=${this.job}` })
		const unspoken = this.speech.hasGiven && !isError ? { unspoken: this.speech.unspoken({ result: text }) } : {}
		this.newTurn()
		if (this.job != null) taskReporting({ run: this, job: this.job, isError })
		this.emit({
			type: 'result',
			text,
			isError,
			...(seq == null ? {} : { seq }),
			...(isDelegated ? { isDelegated: true } : {}),
			...unspoken,
		})
		if (this.job == null) {
			if (!isError && request != null) {
				const said = spoken({ text: request }) || request
				this.recent = [...this.recent, { request: said, reply: text }].slice(-CARRIED_EXCHANGES)
			}
			if (this.isLowEffort) this.sending = this.sending.then(() => this.setEffort({ isLow: false }))
			if (this.isBusy) this.clock.start() // the next one's time, not this one's too
			this.armIdleCompact()
			if (!this.hasStateEvents && !(this.isBusy && this.isTold)) this.reportIdle()
			return
		}
		taskFinished({ run: this, job: this.job, text, isError, request })
	}
}

/** The thread; null until first needed or after a failure. */
let foreground: Conversation | null = null
/** Context for the thread (task results, mostly), sent along with its next request. */
const notes: string[] = []

/** The app's task commands, and loading the tasks as the brain starts (task-board.ts). */
export { continueTask, discardTask, loadTasks, messageTask, stopTask } from './task-board'

// Tasks run on Claude here: each in a Conversation of its own (task-board.ts keeps them).
setTaskHost({
	engine: 'claude',
	threadId: () => foreground?.sessionId ?? null,
	addNote: ({ text }) => addNote({ text }),
	open: ({ task, origin }) => {
		const conversation = new Conversation({ job: task.id, taskName: task.name })
		conversation.start({ origin })
		return conversation
	},
})

/** Settings → Sign In on a server that needs it. */
export async function signInToServer({ name }: { name: string }) {
	ensureSession()
	await foreground!.signIn({ server: name })
}

/**
 * The user deleted a thread in the Zen window (the app deletes the files): let go of it and of its
 * tasks, and start a new conversation if it was the current one.
 */
export async function forgetThread({ sessionId }: { sessionId: string }) {
	forgetThreadTasks({ sessionId })
	const saved = (await readFile(SESSION_FILE, 'utf8').catch(() => '')).trim()
	if (foreground?.sessionId === sessionId || (foreground?.sessionId == null && saved === sessionId)) {
		resetSession()
	}
	log({ msg: `thread ${sessionId} deleted` })
}

async function resumeId({ origin }: { origin: Origin }): Promise<string | undefined> {
	switch (origin.kind) {
		case 'fresh':
			return undefined
		case 'resume': {
			const id = (await readFile(SESSION_FILE, 'utf8').catch(() => '')).trim()
			if (id === '') return undefined
			const last = await lastActivity({ sessionId: id })
			if (last != null && Date.now() - last.getTime() > IDLE_CONVERSATION_MS) {
				log({ msg: `session ${id} idle since ${last.toISOString()}, starting a new conversation` })
				await writeFile(SESSION_FILE, '').catch(() => {})
				const note = carryOverNote({ exchanges: await recentExchanges({ sessionId: id }) })
				if (note != null) addNote({ text: note })
				return undefined
			}
			return id
		}
		case 'continue':
			await saveCurrentSession({ sessionId: origin.sessionId })
			return origin.sessionId
		case 'reopen':
			return origin.sessionId
		default:
			return exhaustiveGuard(origin)
	}
}

/** Appends to the threads index, which the app's Threads window lists. */
async function recordThread({ sessionId }: { sessionId: string }) {
	const line = { sessionId, job: null, forkedFrom: null, at: new Date().toISOString() }
	await appendLines({ file: THREADS_FILE, lines: [line] }).catch((e) => log({ msg: `threads index: ${e}` }))
}

/** Compact the idle thread at 90% of the 1-hour prompt cache TTL, as Claude Code does. */
const IDLE_COMPACT_AFTER_MS = 54 * 60_000
/** Below this the thread is mostly system prompt and tools; compacting saves little. */
const IDLE_COMPACT_MIN_TOKENS = 80_000
/** How long Claude Code stays idle, with nothing new sent, before requests it answered together count as answered. */
const SETTLE_AFTER_MS = 2_000
/** …and one that says what becomes of each request, before one it never mentioned counts as lost. */
const SETTLE_TOLD_AFTER_MS = 10_000

function isAuthError({ text }: { text: string }): boolean {
	return /Failed to authenticate|OAuth token (revoked|has expired)|authentication_error|Please run \/login|Not logged in|Authentication required/i.test(
		text,
	)
}

function isMissingSession({ text }: { text: string }): boolean {
	return text.includes('No conversation found with session ID')
}

async function currentPrompt(): Promise<string> {
	const custom = (await readFile(PROMPT_FILE, 'utf8').catch(() => '')).replaceAll('\r\n', '\n').trim()
	return custom === '' ? ZEN_PROMPT : '\n' + custom + '\n'
}

function startForeground({ origin }: { origin: Origin }): Conversation {
	const conversation = new Conversation({ job: null, taskName: null })
	foreground = conversation
	conversation.start({ origin })
	return conversation
}

function liveConversations(): Conversation[] {
	return [foreground, ...openRuns()].filter((c): c is Conversation => c instanceof Conversation)
}

/** mcp.json changed: every live conversation picks up the new servers. */
export async function reloadCustomServers() {
	const custom = await loadCustomServers()
	log({
		msg: `mcp.json: ${Object.keys(custom.servers).length} server(s)${custom.problems.length > 0 ? `, ${custom.problems.length} problem(s)` : ''}`,
	})
	await Promise.all(liveConversations().map((c) => c.applyMcpServers({ custom })))
}

/** Settings asked how the MCP servers are doing. */
export async function requestMcpStatus() {
	ensureSession()
	const custom = await loadCustomServers()
	void foreground?.reportSkills()
	await foreground?.reportMcpStatus({ problems: custom.problems })
}

export function ensureSession() {
	if (foreground == null) startForeground({ origin: { kind: 'resume' } })
}

/** The idle rule: a thread quiet that long is left behind, and the next request starts a new one with a note of how it ended. */
function leaveIdleConversation() {
	if (foreground == null || foreground.isBusy) return
	const idleMs = Date.now() - foreground.lastActivityAt
	if (foreground.sessionId == null || idleMs <= IDLE_CONVERSATION_MS) return
	log({
		msg: `session ${foreground.sessionId} idle for ${Math.round(idleMs / 60_000)} min, starting a new conversation`,
	})
	const note = carryOverNote({ exchanges: foreground.recent })
	resetSession()
	if (note != null) addNote({ text: note })
}

/** Something Zen did on its own (a quick command): sent ahead of the next request, like a task's result. */
export function addNote({ text }: { text: string }) {
	notes.push(oneParagraph({ text }))
}

export function say({ text, seq }: { text: string; seq: number }) {
	leaveIdleConversation()
	ensureSession()
	foreground!.say({ text, context: notes.splice(0), seq })
}

/** Makes a thread picked in the Threads window the conversation again, however old it is. */
export function continueSession({ sessionId }: { sessionId: string }) {
	if (foreground?.sessionId === sessionId) return
	foreground?.close()
	notes.splice(0)
	startForeground({ origin: { kind: 'continue', sessionId } })
	log({ msg: `continuing session ${sessionId}` })
}

/** Stops what the thread is doing, or only what answers requests up to `upTo`. Its result settles it (`stopped`). */
export async function interruptSession({ upTo }: { upTo?: number } = {}) {
	await foreground?.interrupt({ upTo })
}

export function closeSession() {
	for (const conversation of liveConversations()) conversation.close()
	foreground = null
}

/** A new thread. Running tasks carry on; they belong to the thread that started them. */
export function resetSession() {
	foreground?.close()
	notes.splice(0)
	void writeFile(SESSION_FILE, '').catch(() => {})
	startForeground({ origin: { kind: 'fresh' } })
}
