// session.ts against a stand-in for Claude Code. session.test.ts runs this file in its own Bun process with HOME
// in a temporary folder, so nothing here touches the real ~/.pixelzen or starts Claude. It prints one JSON line,
// `{"type": "observed", ...}`, with what the scenario named on the command line saw.

import { plugin } from 'bun'
import { homedir } from 'node:os'
import { join } from 'node:path'

type Message = Record<string, unknown>

const print = process.stdout.write.bind(process.stdout)
const observe = ({ observed }: { observed: Message }) => print(JSON.stringify({ type: 'observed', ...observed }) + '\n')

// session.ts writes the thread's id and index under ~/.pixelzen: only ever in the test's own folder.
const home = process.env.ZEN_FAKE_CLAUDE_HOME
if (home == null || homedir() !== home) {
	observe({ observed: { error: `refusing to run outside a test home (home is ${homedir()})` } })
	process.exit(1)
}

type Prompt = AsyncIterable<{ message: { content: unknown }; uuid?: string }>

/** One `query()`: records what Zen sends it and plays back what a test tells it to say. */
class FakeClaude {
	readonly inputs: string[] = []
	/** What each input was called. */
	readonly uuids: string[] = []
	/** Inputs and effort changes in the order they arrived. */
	readonly calls: string[] = []
	readonly resumed: string | undefined
	/** Zen's PreToolUse hook (Settings → Privacy), as Claude Code calls it before each tool. */
	readonly preToolUse: (input: Message) => Promise<any>
	/** Asks Zen for something on a server's behalf, as Claude Code does. */
	readonly elicit: (request: Message) => Promise<Message>
	interrupts = 0
	/** What each interrupt asked for, and the messages taken back one by one. */
	readonly stops: Message[] = []
	/** What an interrupt answers; an older Claude Code answers nothing. */
	receipt: Message | undefined
	isClosed = false
	private queued: Message[] = []
	private end: { error: Error | null } | null = null
	private waiter: { resolve: (result: IteratorResult<Message>) => void; reject: (error: Error) => void } | null = null

	/** What `query()` was given: the instructions, Zen's MCP servers and the rest. */
	readonly options: Record<string, any>

	constructor({ prompt, options }: { prompt: Prompt; options?: { resume?: string; onElicitation?: any; hooks?: any } }) {
		this.options = options ?? {}
		this.resumed = options?.resume
		const hook = options?.hooks?.PreToolUse?.[0]?.hooks?.[0]
		this.preToolUse = (input) => hook({ hook_event_name: 'PreToolUse', ...input }, undefined, { signal: new AbortController().signal })
		this.elicit = (request) => options?.onElicitation(request, { signal: new AbortController().signal, requestId: 'r' })
		void (async () => {
			for await (const m of prompt) {
				const text = String(m.message.content)
				this.inputs.push(text)
				this.uuids.push(String(m.uuid))
				this.calls.push(`input ${text}`)
			}
		})()
	}

	/** Claude Code sends `message`. */
	send({ message }: { message: Message }) {
		if (this.waiter == null) return void this.queued.push(message)
		const waiter = this.waiter
		this.waiter = null
		waiter.resolve({ value: message, done: false })
	}

	/** Claude Code's process goes away: it crashed, or (no error) just ended. */
	stop({ error }: { error: Error | null }) {
		this.end = { error }
		if (error != null) this.waiter?.reject(error)
		else this.waiter?.resolve({ value: undefined, done: true })
		this.waiter = null
	}

	[Symbol.asyncIterator]() {
		return {
			next: (): Promise<IteratorResult<Message>> => {
				const message = this.queued.shift()
				if (message != null) return Promise.resolve({ value: message, done: false })
				if (this.end?.error != null) return Promise.reject(this.end.error)
				if (this.isClosed || this.end != null) return Promise.resolve({ value: undefined, done: true })
				return new Promise((resolve, reject) => (this.waiter = { resolve, reject }))
			},
			return: async (): Promise<IteratorResult<Message>> => ({ value: undefined, done: true }),
		}
	}

	/** Like Claude Code, answers once the stop has gone through. */
	async interrupt(options?: Message) {
		this.interrupts += 1
		this.stops.push(options ?? {})
		await Bun.sleep(30)
		return this.receipt
	}

	async cancelAsyncMessage(uuid: string) {
		this.stops.push({ cancelled: uuid })
		return true
	}

	async applyFlagSettings({ effortLevel }: { effortLevel: string }) {
		await Bun.sleep(5)
		this.calls.push(`effort ${effortLevel}`)
	}

	close() {
		this.isClosed = true
		this.waiter?.resolve({ value: undefined, done: true })
		this.waiter = null
	}

	async supportedCommands() {
		return []
	}
	async mcpServerStatus() {
		return []
	}
	async setMcpServers() {
		return { added: [], removed: [], errors: {} }
	}
}

const claudes: FakeClaude[] = []
/** Claude Code can't be started at all (it was removed): `query()` itself throws. */
let isMissing = false
// The real SDK by its file, for its tools: the package name itself becomes the fake below.
const real = await import(join(import.meta.dir, '../../../node_modules/@anthropic-ai/claude-agent-sdk/sdk.mjs'))
plugin({
	name: 'fake Claude Code',
	setup(build) {
		build.module('@anthropic-ai/claude-agent-sdk', () => ({
			loader: 'object',
			exports: {
				...real,
				query: (options: ConstructorParameters<typeof FakeClaude>[0]) => {
					if (isMissing) throw new ReferenceError('Claude Code native binary not found')
					const claude = new FakeClaude(options)
					claudes.push(claude)
					return claude
				},
			},
		}))
	},
})

// What session.ts emits for the app, collected instead of printed.
const events: Message[] = []
process.stdout.write = ((chunk: string | Uint8Array) => {
	for (const line of String(chunk).split('\n')) {
		if (line.trim() !== '') events.push(JSON.parse(line))
	}
	return true
}) as typeof process.stdout.write

const session = await import('../session')

async function until({ check, what, ms = 3_000 }: { check: () => boolean; what: string; ms?: number }) {
	const end = Date.now() + ms
	while (!check()) {
		if (Date.now() > end) throw new Error(`timed out waiting for ${what}`)
		await Bun.sleep(5)
	}
}

const results = () => events.filter((e) => e.type === 'result')
const lastTaskStatus = () => events.filter((e) => e.type === 'task').at(-1)?.status
const init = ({ claude, sessionId }: { claude: FakeClaude; sessionId: string }) =>
	claude.send({
		message: { type: 'system', subtype: 'init', session_id: sessionId, model: 'fake', mcp_servers: [], tools: [] },
	})
/** `answers`: the requests it names, as a Claude Code that says so does (by their place among the inputs). */
const answer = ({ claude, text, answers }: { claude: FakeClaude; text: string; answers?: number[] }) =>
	claude.send({
		message: {
			type: 'result',
			subtype: 'success',
			result: text,
			is_error: false,
			usage: {},
			num_turns: 1,
			...named({ claude, answers }),
		},
	})
const stoppedTurn = ({ claude, answers }: { claude: FakeClaude; answers?: number[] }) =>
	claude.send({
		message: {
			type: 'result',
			subtype: 'error_during_execution',
			errors: [],
			is_error: true,
			usage: {},
			...named({ claude, answers }),
		},
	})
const named = ({ claude, answers }: { claude: FakeClaude; answers?: number[] }) =>
	answers == null ? {} : { user_message_uuids: answers.map((i) => claude.uuids[i]) }
/** Claude Code says what becomes of an input (queued, started, cancelled…). */
const lifecycle = ({ claude, input, to }: { claude: FakeClaude; input: number; to: string }) =>
	claude.send({ message: { type: 'command_lifecycle', command_uuid: claude.uuids[input], state: to } })
const stream = ({ claude, event }: { claude: FakeClaude; event: Message }) =>
	claude.send({ message: { type: 'stream_event', parent_tool_use_id: null, event } })
const writes = ({ claude, text }: { claude: FakeClaude; text: string }) =>
	stream({ claude, event: { type: 'content_block_delta', delta: { type: 'text_delta', text } } })
const turnStarts = ({ claude }: { claude: FakeClaude }) => stream({ claude, event: { type: 'message_start' } })
const usesTool = ({ claude }: { claude: FakeClaude }) =>
	stream({ claude, event: { type: 'content_block_start', content_block: { type: 'tool_use', name: 'Bash' } } })
/** What the app hears of requests: `started 1`, `speak 1: …`, `result 1: …`, `idle 1`. */
const heard = () =>
	events.flatMap((e) => {
		if (e.type === 'started' || e.type === 'idle') return [`${e.type} ${e.seq}`]
		if (e.type === 'speak') return [`speak ${e.seq}: ${e.text}`]
		if (e.type !== 'result') return []
		if (e.isInterrupted === true) return ['stopped']
		return [`${e.isError === true ? 'error' : 'result'} ${e.seq ?? '-'}: ${e.text}`]
	})
const logs = () => events.filter((e) => e.type === 'log').map((e) => String(e.msg))
/** Everything sent so far has been taken in. */
const settle = () => Bun.sleep(40)
const state = ({ claude, to }: { claude: FakeClaude; to: 'idle' | 'running' }) =>
	claude.send({ message: { type: 'system', subtype: 'session_state_changed', state: to } })

/** Starts the thread (as the app's `warm` does), then sends its first request. */
async function thread({ first }: { first: string }): Promise<FakeClaude> {
	session.ensureSession()
	await until({ check: () => claudes.length === 1, what: 'the thread to start' })
	const claude = claudes[0]!
	init({ claude, sessionId: 'thread-1' })
	session.say({ text: first, seq: 1 })
	await until({ check: () => claude.inputs.length === 1, what: 'the first request' })
	return claude
}

/** The thread with a first request that a Claude Code which says what becomes of requests has taken up. */
async function toldThread({ first }: { first: string }): Promise<FakeClaude> {
	const claude = await thread({ first })
	state({ claude, to: 'running' })
	lifecycle({ claude, input: 0, to: 'queued' })
	lifecycle({ claude, input: 0, to: 'started' })
	turnStarts({ claude })
	await until({ check: () => heard().includes('started 1'), what: 'the first request to start' })
	return claude
}

/** Says another request while the first is worked on; Claude Code queues it. */
async function another({ claude, text, seq }: { claude: FakeClaude; text: string; seq: number }) {
	const input = claude.inputs.length
	session.say({ text, seq })
	await until({ check: () => claude.inputs.length === input + 1, what: text })
	lifecycle({ claude, input, to: 'queued' })
	await settle()
}

/** Reopens the task in tasks.jsonl with two messages, the second sent while the first is being worked on. */
async function taskWithTwoMessages(): Promise<FakeClaude> {
	await session.loadTasks()
	session.messageTask({ job: 'tfake1', text: 'check the build again' })
	await until({ check: () => claudes.length === 1, what: 'the task to reopen' })
	const claude = claudes[0]!
	init({ claude, sessionId: 'task-session-1' })
	session.messageTask({ job: 'tfake1', text: 'and the tests too' })
	await until({ check: () => claude.inputs.length === 2, what: 'both messages' })
	return claude
}

/** What a conversation or task was told about the answer style, and whether Zen's server gives it the tool. */
function answerStyleSeen({ claude }: { claude: FakeClaude }): Message {
	const append = String(claude.options.systemPrompt?.append ?? '')
	const tools = claude.options.mcpServers?.zen?.instance?._registeredTools ?? {}
	return {
		saysHow: append.includes('save it with the answer_style tool'),
		style: append.split("The user's answer style, which comes before the rules above")[1]?.split('\n')[1] ?? null,
		hasTool: 'answer_style' in tools,
	}
}

const scenarios: Record<string, () => Promise<Message>> = {
	/** The answer style in Zen's memory goes with the thread's instructions, and the thread has its tool. */
	async answerStyleInTheThread() {
		const { saveAnswerStyle } = await import('../memory')
		await saveAnswerStyle({ style: 'The yes or no first, then one reason.' })
		return answerStyleSeen({ claude: await thread({ first: 'is it raining' }) })
	},

	/** …and with a task's. */
	async answerStyleInATask() {
		const { saveAnswerStyle } = await import('../memory')
		await saveAnswerStyle({ style: 'The yes or no first, then one reason.' })
		return answerStyleSeen({ claude: await taskWithTwoMessages() })
	},

	/** No answer style saved: how to keep one, and nothing more. */
	async noAnswerStyleYet() {
		return answerStyleSeen({ claude: await thread({ first: 'is it raining' }) })
	},

	/** Servers ask Zen to open pages mid-call: the cards shown, and what each was answered. */
	async pagesServersAskFor() {
		const { resolveConfirm } = await import('../trust')
		const claude = await thread({ first: 'what is in my calendar' })
		const cards = () => events.filter((e) => e.type === 'confirm')
		const page = { serverName: 'calendar', message: 'Sign in to Calendar', mode: 'url' }
		const answers: Message[] = []
		for (const [url, isAllowed] of [
			['https://zen-test.invalid/skipped', false],
			['https://zen-test.invalid/allowed?state=1', true],
			['file:///zen-test-missing/Calculator.app', null],
			['smb://zen-test.invalid/share', null],
		] as const) {
			const shown = cards().length
			const answered = claude.elicit({ ...page, url })
			if (isAllowed != null) {
				await until({ check: () => cards().length === shown + 1, what: 'the card', ms: 500 })
				resolveConfirm({ id: String(cards().at(-1)!.id), isAllowed })
			}
			answers.push(await answered)
		}
		answers.push(await claude.elicit({ serverName: 'calendar', message: 'Your password?', mode: 'form' }))
		return {
			answers: answers.map((a) => a.action),
			cards: cards().map((e) => ({ question: e.question, detail: e.detail, job: e.job })),
			signIns: events.filter((e) => e.type === 'mcpSignIn').map((e) => e.url),
		}
	},

	/** A task's server asks: the card is the task's, so it goes away with it. */
	async pageATasksServerAsksFor() {
		const claude = await taskWithTwoMessages()
		const cards = () => events.filter((e) => e.type === 'confirm')
		const answered = claude.elicit({ serverName: 'calendar', message: 'Sign in', mode: 'url', url: 'https://zen-test.invalid/' })
		await until({ check: () => cards().length === 1, what: 'the card', ms: 500 })
		session.stopTask({ job: 'tfake1' })
		const { action } = await answered
		return { job: cards()[0]!.job, ended: events.some((e) => e.type === 'confirmEnded'), action }
	},

	/** You talk over Zen and your new request goes out before the interrupt's answer comes back. */
	async requestSaidWhileStopping() {
		const claude = await thread({ first: 'research flights to Lisbon for May and compare prices' })
		const stopping = session.interruptSession()
		session.say({ text: 'actually make it June', seq: 2 })
		await stopping
		stoppedTurn({ claude })
		await until({ check: () => results().length === 1, what: 'the stopped turn' })
		await until({ check: () => claude.inputs.length === 2, what: 'the new request' })
		// Saying "stop" now must still reach Claude: the new request is the one running.
		await session.interruptSession()
		stoppedTurn({ claude })
		await until({ check: () => results().length === 2, what: 'the second stop' })
		return { interrupts: claude.interrupts, results: results() }
	},

	/** A stopped turn counts as answered, so the next short question gets the quick lane again. */
	async quickLaneAfterAStop() {
		const claude = await thread({ first: 'research flights to Lisbon for May and compare prices' })
		await session.interruptSession()
		stoppedTurn({ claude })
		await until({ check: () => results().length === 1, what: 'the stopped turn' })
		session.say({ text: 'how are you today', seq: 2 })
		await until({ check: () => claude.inputs.length === 2, what: 'the quick question' })
		return { calls: claude.calls }
	},

	/** A quick turn that's stopped doesn't leave low effort behind for the real work that follows. */
	async effortAfterAStoppedQuickTurn() {
		const claude = await thread({ first: 'how are you today' })
		await session.interruptSession()
		stoppedTurn({ claude })
		await until({ check: () => results().length === 1, what: 'the stopped turn' })
		session.say({ text: 'research flights to Lisbon for May and compare prices', seq: 2 })
		await until({ check: () => claude.inputs.length === 2, what: 'the real request' })
		return { calls: claude.calls }
	},

	/** A turn that ends normally still hands Settings' effort back after the quick lane. */
	async effortAfterAQuickAnswer() {
		const claude = await thread({ first: 'how are you today' })
		answer({ claude, text: 'Doing well.' })
		await until({ check: () => results().length === 1, what: 'the answer' })
		session.say({ text: 'research flights to Lisbon for May and compare prices', seq: 2 })
		await until({ check: () => claude.inputs.length === 2, what: 'the real request' })
		return { calls: claude.calls, results: results() }
	},

	/** Claude Code folds the second message into the turn under way: one answer for both. The task still ends. */
	async taskWithAFoldedFollowUp() {
		const claude = await taskWithTwoMessages()
		answer({ claude, text: 'Build and tests pass.' })
		await until({ check: () => results().length === 1, what: 'the answer' })
		const statusAfterAnswer = lastTaskStatus()
		state({ claude, to: 'idle' })
		await until({ check: () => claude.isClosed, what: 'the task to close', ms: 4_000 })
		return { statusAfterAnswer, status: lastTaskStatus(), isClosed: claude.isClosed }
	},

	/** The second message reached Claude Code just after it went idle: the task waits for that answer too. */
	async taskWithALateFollowUp() {
		const claude = await taskWithTwoMessages()
		answer({ claude, text: 'The build passes.' })
		await until({ check: () => results().length === 1, what: 'the first answer' })
		state({ claude, to: 'idle' })
		await Bun.sleep(100)
		state({ claude, to: 'running' })
		await Bun.sleep(2_300)
		const isOpenMeanwhile = !claude.isClosed
		answer({ claude, text: 'The tests pass too.' })
		await until({ check: () => claude.isClosed, what: 'the task to close after its last answer' })
		return { isOpenMeanwhile, status: lastTaskStatus() }
	},

	// MARK: Which request a reply answers

	/** The second request waits for a turn of its own: the first one's reply is still the first one's. */
	async replyWhileAnotherWaits() {
		const claude = await toldThread({ first: 'what is the capital of Peru' })
		writes({ claude, text: 'The capital is Lima. ' })
		await settle()
		await another({ claude, text: 'and how many people live there', seq: 2 })
		writes({ claude, text: 'It sits on the coast. ' })
		answer({ claude, text: 'The capital is Lima. It sits on the coast.', answers: [0] })
		lifecycle({ claude, input: 1, to: 'started' })
		turnStarts({ claude })
		writes({ claude, text: 'About ten million. ' })
		answer({ claude, text: 'About ten million.', answers: [1] })
		state({ claude, to: 'idle' })
		await until({ check: () => heard().includes('idle 2'), what: 'the end' })
		return { heard: heard() }
	},

	/** Claude Code folds the second request into the turn: what it says from there on answers both. */
	async replyToARequestFoldedIn() {
		const claude = await toldThread({ first: 'find the report and open it' })
		writes({ claude, text: 'Looking for it. ' })
		usesTool({ claude })
		await settle()
		await another({ claude, text: 'and print it too', seq: 2 })
		lifecycle({ claude, input: 1, to: 'started' })
		turnStarts({ claude })
		writes({ claude, text: 'It is open and printing. ' })
		await settle()
		lifecycle({ claude, input: 1, to: 'completed' })
		answer({ claude, text: 'It is open and printing.', answers: [0, 1] })
		const at = Date.now()
		state({ claude, to: 'idle' })
		await until({ check: () => heard().includes('idle 2'), what: 'the end' })
		return { heard: heard().filter((h) => !h.startsWith('speak')), idleMs: Date.now() - at, logs: logs() }
	},

	/** Claude Code goes idle before the next request reaches it: that idle isn't the next one's. */
	async idleBeforeTheNextOneArrives() {
		const claude = await toldThread({ first: 'what is the capital of Peru' })
		answer({ claude, text: 'Lima.', answers: [0] })
		await settle()
		session.say({ text: 'and of Chile', seq: 2 })
		state({ claude, to: 'idle' })
		await settle()
		const meanwhile = heard()
		await until({ check: () => claude.inputs.length === 2, what: 'the second request' })
		state({ claude, to: 'running' })
		lifecycle({ claude, input: 1, to: 'started' })
		answer({ claude, text: 'Santiago.', answers: [1] })
		state({ claude, to: 'idle' })
		await until({ check: () => heard().includes('idle 2'), what: 'the end' })
		return { meanwhile, heard: heard() }
	},

	/** A background command ends and Claude Code says so in a turn of its own: that answers nothing asked. */
	async turnOfItsOwn() {
		const claude = await toldThread({ first: 'start the build' })
		answer({ claude, text: 'It is building.', answers: [0] })
		state({ claude, to: 'idle' })
		await settle()
		state({ claude, to: 'running' })
		turnStarts({ claude })
		writes({ claude, text: 'The build finished. ' })
		answer({ claude, text: 'The build finished.' })
		state({ claude, to: 'idle' })
		await until({ check: () => heard().length === 5, what: 'its own turn' })
		return { heard: heard() }
	},

	/** An older Claude Code says nothing of the kind: replies go by the latest request, as they did. */
	async olderClaude() {
		const claude = await thread({ first: 'what is the capital of Peru' })
		state({ claude, to: 'running' })
		turnStarts({ claude })
		writes({ claude, text: 'The capital is Lima. ' })
		answer({ claude, text: 'The capital is Lima.' })
		state({ claude, to: 'idle' })
		await until({ check: () => heard().includes('idle 1'), what: 'the first answer' })
		session.say({ text: 'and of Chile', seq: 2 })
		await until({ check: () => claude.inputs.length === 2, what: 'the second request' })
		session.say({ text: 'and of Bolivia', seq: 3 })
		await until({ check: () => claude.inputs.length === 3, what: 'the third request' })
		state({ claude, to: 'running' })
		turnStarts({ claude })
		writes({ claude, text: 'Santiago, and Sucre. ' })
		answer({ claude, text: 'Santiago, and Sucre.' }) // one answer for both
		state({ claude, to: 'idle' })
		await until({ check: () => heard().at(-1) === 'idle 3', what: 'the second answer' })
		const beforeSettling = heard().length
		await Bun.sleep(2_200)
		session.say({ text: 'how are you today', seq: 4 }) // nothing is outstanding: the quick lane again
		await until({ check: () => claude.inputs.length === 4, what: 'the fourth request' })
		return { heard: heard().slice(0, beforeSettling), calls: claude.calls }
	},

	// MARK: Stopping

	/** "Stop" with another request queued behind the one worked on: neither goes on. */
	async stopReachesTheQueue() {
		const claude = await toldThread({ first: 'open YouTube and find a song' })
		await another({ claude, text: 'and play it', seq: 2 })
		claude.receipt = { still_queued: [], cancelled: [claude.uuids[1]] }
		await session.interruptSession()
		lifecycle({ claude, input: 1, to: 'cancelled' })
		lifecycle({ claude, input: 0, to: 'cancelled' })
		stoppedTurn({ claude, answers: [0] })
		state({ claude, to: 'idle' })
		await until({ check: () => heard().includes('stopped'), what: 'the stop' })
		await settle()
		session.say({ text: 'how are you today', seq: 3 })
		await until({ check: () => claude.inputs.length === 3, what: 'the next request' })
		return { stops: claude.stops, heard: heard(), calls: claude.calls.slice(-2) }
	},

	/** A Claude Code that can't cancel with the stop says what's left, which is cancelled one by one. */
	async stopReachesTheQueueOfAnOlderClaude() {
		const claude = await toldThread({ first: 'open YouTube and find a song' })
		await another({ claude, text: 'and play it', seq: 2 })
		claude.receipt = { still_queued: [claude.uuids[1], 'a-cron-trigger'] }
		await session.interruptSession()
		stoppedTurn({ claude, answers: [0] })
		state({ claude, to: 'idle' })
		await until({ check: () => heard().includes('idle 2'), what: 'the stop' })
		return { stops: claude.stops, isQueuedOne: claude.stops.at(-1)?.cancelled === claude.uuids[1], heard: heard() }
	},

	/** You talk over a reply: that one stops, what you'd added behind it is still done. */
	async stopOnlyTheReply() {
		const claude = await toldThread({ first: 'what is the capital of Peru' })
		writes({ claude, text: 'The capital is Lima. ' })
		await settle()
		await another({ claude, text: 'and turn the lights off', seq: 2 })
		claude.receipt = { still_queued: [claude.uuids[1]] }
		await session.interruptSession({ upTo: 1 })
		writes({ claude, text: 'It sits on the coast. ' })
		stoppedTurn({ claude, answers: [0] })
		lifecycle({ claude, input: 1, to: 'started' })
		turnStarts({ claude })
		answer({ claude, text: 'The lights are off.', answers: [1] })
		state({ claude, to: 'idle' })
		await until({ check: () => heard().includes('idle 2'), what: 'the end' })
		const interruptsBefore = claude.interrupts
		await session.interruptSession({ upTo: 2 }) // answered already
		return { stops: claude.stops, heard: heard(), isLateStopIgnored: claude.interrupts === interruptsBefore }
	},

	/** Cut off a moment too late: that reply is done, and what runs now is something newer. */
	async stopOfAReplyThatIsDone() {
		const claude = await toldThread({ first: 'what is the capital of Peru' })
		await another({ claude, text: 'and turn the lights off', seq: 2 })
		answer({ claude, text: 'The capital is Lima.', answers: [0] })
		lifecycle({ claude, input: 1, to: 'started' })
		turnStarts({ claude })
		await settle()
		await session.interruptSession({ upTo: 1 })
		const interrupts = claude.interrupts
		answer({ claude, text: 'The lights are off.', answers: [1] })
		state({ claude, to: 'idle' })
		await until({ check: () => heard().includes('idle 2'), what: 'the end' })
		return { interrupts, heard: heard() }
	},

	/** Stopped once it was handed over, with Claude Code still starting: it's taken back before Claude Code reads it. */
	async stopOnceHandedOver() {
		session.addNote({ text: '[Zen turned the volume down]' })
		session.say({ text: 'research flights to Lisbon for May and compare prices', seq: 1 })
		for (let turn = 0; turn < 20; turn++) await Promise.resolve()
		const isUpAlready = claudes.length > 0
		await session.interruptSession()
		await until({ check: () => claudes.length === 1, what: 'the thread to start' })
		const claude = claudes[0]!
		init({ claude, sessionId: 'thread-1' })
		await settle()
		return { isUpAlready, inputs: [...claude.inputs], heard: heard() }
	},

	/** A stop that found nothing under way any more: Claude Code's next failure is the next request's. */
	async stopThatFoundNothing() {
		const claude = await toldThread({ first: 'start the build' })
		answer({ claude, text: 'It is building.', answers: [0] })
		state({ claude, to: 'idle' })
		await settle()
		state({ claude, to: 'running' })
		await settle()
		await session.interruptSession()
		state({ claude, to: 'idle' }) // over already: nothing more comes of it
		await settle()
		session.say({ text: 'and run the tests', seq: 2 })
		await until({ check: () => claude.inputs.length === 2, what: 'the next request' })
		stoppedTurn({ claude }) // Claude Code fails before it takes it up
		await until({ check: () => heard().some((h) => h.startsWith('error 2')), what: 'its error' })
		return { heard: heard() }
	},

	/** Stopped before Claude Code was even up: it never hears of it, and the note that would have gone with it waits. */
	async stopBeforeItStarts() {
		session.addNote({ text: '[Zen turned the volume down]' })
		session.say({ text: 'research flights to Lisbon for May and compare prices', seq: 1 })
		await session.interruptSession()
		await until({ check: () => claudes.length === 1, what: 'the thread to start' })
		const claude = claudes[0]!
		init({ claude, sessionId: 'thread-1' })
		await settle()
		const inputsThen = [...claude.inputs]
		session.say({ text: 'research hotels in Lisbon for May', seq: 2 })
		await until({ check: () => claude.inputs.length === 1, what: 'the next request' })
		return { inputsThen, inputs: claude.inputs, heard: heard() }
	},

	/** The turn got to its end just before the stop reached it: its reply isn't wanted any more. */
	async stopTooLate() {
		const claude = await toldThread({ first: 'what is the capital of Peru' })
		const stopping = session.interruptSession()
		answer({ claude, text: 'Lima.', answers: [0] })
		state({ claude, to: 'idle' })
		await stopping
		await settle()
		// The stop found nothing running: the next failure is the next request's own.
		session.say({ text: 'and of Chile', seq: 2 })
		await until({ check: () => claude.inputs.length === 2, what: 'the next request' })
		lifecycle({ claude, input: 1, to: 'started' })
		stoppedTurn({ claude, answers: [1] })
		await until({ check: () => heard().some((h) => h.startsWith('error 2')), what: 'its error' })
		return { heard: heard() }
	},

	/** Claude Code works in a turn of its own (a background command ended): "Stop" stops that too. */
	async stopATurnOfItsOwn() {
		const claude = await toldThread({ first: 'start the build' })
		answer({ claude, text: 'It is building.', answers: [0] })
		state({ claude, to: 'idle' })
		await settle()
		state({ claude, to: 'running' })
		turnStarts({ claude })
		await settle()
		await session.interruptSession()
		stoppedTurn({ claude })
		state({ claude, to: 'idle' })
		await until({ check: () => heard().includes('stopped'), what: 'the stop' })
		const interruptsThen = claude.interrupts
		await session.interruptSession() // nothing runs now
		return { heard: heard(), interruptsThen, interrupts: claude.interrupts }
	},

	// MARK: When Claude Code fails

	/** Kinds of messages this build has never heard of, as a newer Claude Code sends them. */
	async unknownMessages() {
		const claude = await thread({ first: 'remind me in ten minutes' })
		for (const message of [
			{ type: 'command_lifecycle', command_uuid: 'a-cron-trigger', state: 'queued' },
			{ type: 'active_goal', value: null },
			{ type: 'brand_new', text: 'x' },
			{ type: 'brand_new', text: 'y' },
			{},
		]) {
			claude.send({ message })
		}
		answer({ claude, text: 'I will.' })
		await until({ check: () => results().length === 1, what: 'the answer' })
		return { heard: heard(), ignored: logs().filter((l) => l.includes('ignored')), isClosed: claude.isClosed }
	},

	/** Signed in again elsewhere: the new Claude Code gets everything the old one hadn't answered, under new names. */
	async signInReplaced() {
		const claude = await toldThread({ first: 'research flights to Lisbon' })
		await another({ claude, text: 'and hotels', seq: 2 })
		claude.send({
			message: { type: 'assistant', parent_tool_use_id: null, error: 'authentication_failed', message: { content: [] } },
		})
		stoppedTurn({ claude, answers: [0] })
		await until({ check: () => claudes.length === 2, what: 'a new Claude Code' })
		const next = claudes[1]!
		await until({ check: () => next.inputs.length === 2, what: 'both requests' })
		answer({ claude: next, text: 'Flights.', answers: [0] })
		answer({ claude: next, text: 'Hotels.', answers: [1] })
		await until({ check: () => results().length === 2, what: 'both answers' })
		return {
			resumed: next.resumed,
			inputs: next.inputs,
			isRenamed: !next.uuids.some((uuid) => claude.uuids.includes(uuid)),
			heard: heard(),
		}
	},

	/** Claude Code goes away while nothing is asked: nobody is told, and the next request starts it again. */
	async crashWhileIdle() {
		const claude = await toldThread({ first: 'what is the capital of Peru' })
		answer({ claude, text: 'Lima.', answers: [0] })
		state({ claude, to: 'idle' })
		await until({ check: () => heard().includes('idle 1'), what: 'the answer' })
		const before = heard().length
		claude.stop({ error: new Error('Claude Code process terminated by signal SIGKILL') })
		await settle()
		const afterwards = heard().slice(before).filter((h) => !h.startsWith('idle'))
		session.say({ text: 'and of Chile', seq: 2 })
		await until({ check: () => claudes.length === 2 && claudes[1]!.inputs.length === 1, what: 'a new one' })
		return { afterwards, resumed: claudes[1]!.resumed, inputs: claudes[1]!.inputs }
	},

	/** It goes away with two requests waiting: one error, for both, and then it's over. */
	async crashWithTwoWaiting() {
		const claude = await toldThread({ first: 'what is the capital of Peru' })
		await another({ claude, text: 'and of Chile', seq: 2 })
		claude.stop({ error: new Error('Claude Code process exited with code 1') })
		await until({ check: () => heard().includes('idle 2'), what: 'the error' })
		await settle()
		return { heard: heard() }
	},

	/** It ends without an error: what was asked doesn't wait for good. */
	async endsByItself() {
		const claude = await toldThread({ first: 'what is the capital of Peru' })
		claude.stop({ error: null })
		await until({ check: () => results().length === 1, what: 'the error' })
		session.say({ text: 'and of Chile', seq: 2 })
		await until({ check: () => claudes.length === 2 && claudes[1]!.inputs.length === 1, what: 'a new one' })
		return { heard: heard() }
	},

	/** Claude Code was removed: every request says so, and one after it's back works. */
	async cannotStart() {
		isMissing = true
		session.say({ text: 'what is the capital of Peru', seq: 1 })
		await until({ check: () => results().length === 1, what: 'the error' })
		session.say({ text: 'and of Chile', seq: 2 })
		await until({ check: () => results().length === 2, what: 'the second error' })
		isMissing = false
		session.say({ text: 'and of Bolivia', seq: 3 })
		await until({ check: () => claudes.length === 1 && claudes[0]!.inputs.length === 1, what: 'Claude Code' })
		return { heard: heard(), inputs: claudes[0]!.inputs }
	},

	/** Claude Code drops a request by itself: the user hears of it. */
	async droppedByClaude() {
		const claude = await toldThread({ first: 'what is the capital of Peru' })
		writes({ claude, text: 'The capital is Lima. ' })
		await another({ claude, text: 'and of Chile', seq: 2 })
		lifecycle({ claude, input: 1, to: 'discarded' })
		answer({ claude, text: 'The capital is Lima. It sits on the coast.', answers: [0] })
		state({ claude, to: 'idle' })
		await until({ check: () => heard().includes('idle 2'), what: 'the end' })
		return { heard: heard(), unspoken: results().at(-1)?.unspoken }
	},

	// MARK: Tasks

	/** A task moved a long command aside and went idle: it's left alone until that's done and it has answered. */
	async taskWithABackgroundCommand() {
		const claude = await taskWithTwoMessages()
		claude.send({ message: { type: 'system', subtype: 'background_tasks_changed', tasks: [{}] } })
		answer({ claude, text: 'It is building.' })
		state({ claude, to: 'idle' })
		await Bun.sleep(2_300)
		const isOpenMeanwhile = !claude.isClosed
		const heardMeanwhile = heard()
		claude.send({ message: { type: 'system', subtype: 'background_tasks_changed', tasks: [] } })
		state({ claude, to: 'running' })
		answer({ claude, text: 'The build is done.' })
		await until({ check: () => results().length === 1, what: 'the final answer' })
		state({ claude, to: 'idle' })
		await until({ check: () => claude.isClosed, what: 'the task to close', ms: 4_000 })
		return { isOpenMeanwhile, heardMeanwhile, heard: heard(), status: lastTaskStatus() }
	},

	/** The same where Claude Code says what it answers: the interim reply answered both messages, so the last one ends it. */
	async toldTaskWithABackgroundCommand() {
		const claude = await taskWithTwoMessages()
		for (const input of [0, 1]) lifecycle({ claude, input, to: 'started' })
		claude.send({ message: { type: 'system', subtype: 'background_tasks_changed', tasks: [{}] } })
		answer({ claude, text: 'It is building.', answers: [0, 1] })
		await settle()
		claude.send({ message: { type: 'system', subtype: 'background_tasks_changed', tasks: [] } })
		answer({ claude, text: 'The build is done.' })
		await until({ check: () => claude.isClosed, what: 'the task to close', ms: 500 })
		return { heard: heard(), status: lastTaskStatus() }
	},

	/** A task's Claude Code says which messages it answered: one answer for both ends it at once. */
	async toldTaskWithAFoldedFollowUp() {
		const claude = await taskWithTwoMessages()
		for (const input of [0, 1]) lifecycle({ claude, input, to: 'started' })
		answer({ claude, text: 'Build and tests pass.', answers: [0, 1] })
		await until({ check: () => claude.isClosed, what: 'the task to close', ms: 500 })
		return { status: lastTaskStatus(), heard: heard() }
	},

	/**
	 * A task's Claude Code goes away with a follow-up queued: the task failed. It used to be "running" for good. What it
	 * still asks of the screen afterwards (a call that was waiting for it) is refused, not done.
	 */
	async taskThatCrashes() {
		const claude = await taskWithTwoMessages()
		claude.stop({ error: new Error('Claude Code process exited with code 1') })
		await until({ check: () => lastTaskStatus() === 'failed', what: 'the task to fail', ms: 500 })
		const { control } = await import('../control')
		// Nothing answers a click here: one that went out would wait for good, so give it half a second.
		const clicked = await Promise.race([
			control({ action: { name: 'left_click', coordinate: [1, 2] }, job: 'tfake1' }),
			Bun.sleep(500).then(() => ({ isError: false })),
		])
		return {
			heard: heard(),
			isClosed: claude.isClosed,
			saved: await savedLines(),
			isClickRefused: clicked.isError === true,
			controls: events.filter((e) => e.type === 'control').length,
		}
	},

	// MARK: Task records

	/** A task messaged, a new session, two steps (one still under way when it answers), done: each saved in order. */
	async taskStatesSaved() {
		const claude = await taskWithOneMessage()
		init({ claude, sessionId: 'task-session-1' })
		await until({ check: () => taskStatuses().length === 2, what: 'the new session' })
		usesTools({ claude, tools: [{ id: 'tool-1', description: 'Rename the files' }, { id: 'tool-2', description: 'Check the names' }] })
		toolsCameBack({ claude, ids: ['tool-1'] })
		await settle()
		toolsCameBack({ claude, ids: ['tool-9'] }) // a result for no step of its own
		answer({ claude, text: 'Renamed 3 files.' })
		await until({ check: () => claude.isClosed, what: 'the task to finish' })
		return { statuses: taskStatuses(), saved: await savedLines() }
	},

	/** A task's server asks you something: it waits for you until you answer, then runs on. */
	async taskWaitsForYou() {
		const { resolveConfirm } = await import('../trust')
		const claude = await taskWithOneMessage()
		const cards = () => events.filter((e) => e.type === 'confirm')
		const page = { serverName: 'calendar', message: 'Sign in', mode: 'url', url: 'https://zen-test.invalid/' }
		const first = claude.elicit(page)
		const second = claude.elicit(page) // two at once: it waits until both are answered
		await until({ check: () => cards().length === 2, what: 'both cards', ms: 500 })
		resolveConfirm({ id: String(cards()[0]!.id), isAllowed: false })
		await first
		const afterOne = lastTaskStatus()
		resolveConfirm({ id: String(cards()[1]!.id), isAllowed: false })
		await second
		const afterBoth = lastTaskStatus()
		answer({ claude, text: 'Skipped the sign-in.' })
		await until({ check: () => claude.isClosed, what: 'the task to finish' })
		return { afterOne, afterBoth, statuses: taskStatuses(), saved: await savedLines() }
	},

	/** Stopped while it waits for you: the card goes, and the task is stopped (not running again on the way). */
	async taskStoppedWhileWaiting() {
		const claude = await taskWithOneMessage()
		const cards = () => events.filter((e) => e.type === 'confirm')
		const answered = claude.elicit({ serverName: 'calendar', message: 'Sign in', mode: 'url', url: 'https://zen-test.invalid/' })
		await until({ check: () => cards().length === 1, what: 'the card', ms: 500 })
		session.stopTask({ job: 'tfake1' })
		await answered
		await settle()
		return { statuses: taskStatuses(), saved: await savedLines() }
	},

	/** Zen's brain stopped under a running task: the next one loads it interrupted, and a message carries it on. */
	async taskCutOff() {
		await session.loadTasks()
		const atLoad = taskStatuses()
		const savedAtLoad = await savedLines()
		session.messageTask({ job: 'tfake1', text: 'carry on' })
		await until({ check: () => claudes.length === 1, what: 'the task to reopen' })
		await until({ check: () => claudes[0]!.inputs.length === 1, what: 'the message' })
		return {
			atLoad,
			savedAtLoad,
			statuses: taskStatuses(),
			resumed: claudes[0]!.resumed,
			input: claudes[0]!.inputs[0],
			cardSteps: events.find((e) => e.type === 'task')?.steps,
		}
	},

	// MARK: Carrying on a cut-off task

	/**
	 * Continue on a cut-off task: its own session again, with the note of how far it got. Until it finishes, a risky step
	 * asks first (even with full access); once it has, it doesn't.
	 */
	async taskContinued() {
		await session.loadTasks()
		const atLoad = events.filter((e) => e.type === 'task')
		const { say } = session
		session.continueTask({ job: 'tfake1' })
		await until({ check: () => claudes.length === 1, what: 'the task to reopen' })
		const claude = claudes[0]!
		await until({ check: () => claude.inputs.length === 1, what: 'the note' })
		init({ claude, sessionId: 'task-session-0' })
		const cards = () => events.filter((e) => e.type === 'confirm')
		const mail = { tool_name: 'Bash', tool_input: { command: 'osascript -e \'tell application "Mail" to send outgoing message 1\'' } }
		const asked = claude.preToolUse(mail)
		await until({ check: () => cards().length === 1, what: 'the card', ms: 500 })
		const { resolveConfirm } = await import('../trust')
		const card = cards()[0]!
		resolveConfirm({ id: String(card.id), isAllowed: true })
		const whileResuming = (await asked).hookSpecificOutput.permissionDecision
		const safe = (await claude.preToolUse({ tool_name: 'Bash', tool_input: { command: 'echo 3 > file-3.txt' } }))
			.hookSpecificOutput.permissionDecision
		answer({ claude, text: 'Wrote the rest of the files.' })
		await until({ check: () => claude.isClosed, what: 'the task to finish' })
		// Messaged again later: an ordinary turn, and full access asks nothing.
		session.messageTask({ job: 'tfake1', text: 'and one more' })
		await until({ check: () => claudes.length === 2, what: 'the task to reopen again' })
		const again = claudes[1]!
		await until({ check: () => again.inputs.length === 1, what: 'the message' })
		const afterwards = (await again.preToolUse(mail)).hookSpecificOutput.permissionDecision
		say({ text: 'hello', seq: 1 }) // the thread hears that it was carried on
		await until({ check: () => claudes.length === 3 && claudes[2]!.inputs.length === 1, what: 'the thread' })
		return {
			atLoad,
			resumed: claude.resumed,
			note: claude.inputs[0],
			card: { question: card.question, detail: card.detail, job: card.job },
			whileResuming,
			safe,
			afterwards,
			cards: cards().length,
			nextMessage: again.inputs[0],
			threadContext: claudes[2]!.inputs[0],
			statuses: taskStatuses(),
			saved: await savedLines(),
			logs: logs().filter((l) => l.startsWith('task tfake1')),
		}
	},

	/** Discard on a cut-off task: saved as stopped, nothing reopened; Continue afterwards does nothing. */
	async taskDiscarded() {
		await session.loadTasks()
		const atLoad = taskStatuses()
		session.discardTask({ job: 'tfake1' })
		session.continueTask({ job: 'tfake1' })
		session.discardTask({ job: 'nope' })
		session.continueTask({ job: 'nope' })
		await settle()
		return {
			atLoad,
			statuses: taskStatuses(),
			claudes: claudes.length,
			saved: await savedLines(),
			logs: logs().filter((l) => /task|discard|continue/.test(l)),
			heard: heard(),
		}
	},
}

/** The task in tasks.jsonl, messaged once. */
async function taskWithOneMessage(): Promise<FakeClaude> {
	await session.loadTasks()
	session.messageTask({ job: 'tfake1', text: 'rename the files' })
	await until({ check: () => claudes.length === 1, what: 'the task to reopen' })
	const claude = claudes[0]!
	await until({ check: () => claude.inputs.length === 1, what: 'the message' })
	return claude
}

const taskStatuses = () => events.filter((e) => e.type === 'task').map((e) => String(e.status))

/** tasks.jsonl as written so far, each line without its time. */
async function savedLines(): Promise<Message[]> {
	const { flushTaskWrites } = await import('../tasks')
	await flushTaskWrites()
	const text = await Bun.file(join(home!, '.pixelzen', 'tasks.jsonl')).text()
	return text
		.split('\n')
		.filter((line) => line !== '')
		.map((line) => {
			const { at, ...rest } = JSON.parse(line)
			return rest
		})
}

/** Claude calls tools (Bash, each with what it does), in one message. */
function usesTools({ claude, tools }: { claude: FakeClaude; tools: { id: string; description: string }[] }) {
	const content = tools.map(({ id, description }) => ({ type: 'tool_use', id, name: 'Bash', input: { command: 'true', description } }))
	claude.send({ message: { type: 'assistant', parent_tool_use_id: null, message: { content, usage: {} } } })
}

/** Tool calls come back. */
function toolsCameBack({ claude, ids }: { claude: FakeClaude; ids: string[] }) {
	const content = ids.map((id) => ({ type: 'tool_result', tool_use_id: id, content: 'ok' }))
	claude.send({ message: { type: 'user', parent_tool_use_id: null, message: { role: 'user', content } } })
}

const name = process.argv[2] ?? ''
const scenario = scenarios[name]
let observed: Message
try {
	if (scenario == null) throw new Error(`no scenario named "${name}"`)
	observed = await scenario()
} catch (error) {
	observed = { error: String(error), logs: events.filter((e) => e.type === 'log').map((e) => e.msg) }
}
observe({ observed })
session.closeSession()
process.exit(0)
