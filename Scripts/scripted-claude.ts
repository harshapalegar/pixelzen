// A stand-in for Claude Code that the real brain drives through the Agent SDK (Scripts/task-continue-test.ts and
// Scripts/screen-test.ts). It speaks the SDK's stream-json protocol on stdin and stdout, so the brain, the SDK and
// Zen's PreToolUse hook all run for real, while the "model" is this script: no Claude, no network, no quota.
//
// Told "SCREEN click 30 every 150" or "SCREEN type alpha 20 every 150", as a task or as the conversation, it uses the
// screen through Zen's own tools, as Claude Code calls an SDK server's tools (see `useTheScreen`). Told `#script {…}`
// (the brain's bun tests), it makes the calls the script lists and replies as it says (see `playScript`).
//
// As a task it plays one job: write numbered files one at a time into ZEN_SCRIPTED_DIR, then "send" a summary (a
// marker file, behind a command Zen counts as sending mail, so the trust hook sees a risky step). Each file is written
// in two goes with a pause between, so a kill can land half-way. Carried on with Zen's resume note, it does what the
// note asks: checks what's already there and does only the rest. Given anything else, it starts from the top, so a
// brain that forgot the note would show up as a file written twice.
//
// A network drop is played when ZEN_SCRIPTED_STATE/fail-at names the step about to begin ("3": file 3; "summary"): the
// turn ends with the API error Claude Code reports when its requests can't get through.
//
// Every finished write goes into ZEN_SCRIPTED_DIR/audit.log; what each process was (thread or task, which session,
// resumed or not, how much history a resume was handed, which SDK servers' calls must never move to the background;
// spawns.log), every resume note, and each step as it began (begun.log, with
// each drop and the pipe closing, timed) go into ZEN_SCRIPTED_STATE. Like Claude
// Code with a session store, it sends each transcript line back to the SDK (a transcript_mirror frame), which saves it
// in Zen's archive, so a later resume hands it over again. Nothing here reads or writes anywhere else but the transcript
// the SDK hands a resume (under CLAUDE_CONFIG_DIR), and it never runs the commands it shows.

import { appendFileSync, existsSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs'
import { homedir } from 'node:os'
import { join } from 'node:path'
import { createInterface } from 'node:readline'
import { readPage, scriptOf } from '../src/typescript/fixtures/fake-codex'

const DIR = process.env.ZEN_SCRIPTED_DIR ?? ''
const STATE = process.env.ZEN_SCRIPTED_STATE ?? ''
if (DIR === '' || STATE === '') {
	process.stderr.write('scripted-claude: set ZEN_SCRIPTED_DIR and ZEN_SCRIPTED_STATE\n')
	process.exit(2)
}
const FILES = Number(process.env.ZEN_SCRIPTED_FILES ?? 6)
const STEP_MS = Number(process.env.ZEN_SCRIPTED_STEP_MS ?? 250)
/** What Zen's resume note always asks: the sign that this message carries a cut-off task on. */
const RULE = "check what's already done"

const argv = process.argv.slice(2)
/** The SDK passes `--resume=<id>`; Claude Code takes `--resume <id>` too. */
const resumed =
	argv.find((arg) => arg.startsWith('--resume='))?.slice('--resume='.length) ??
	(argv.includes('--resume') ? argv[argv.indexOf('--resume') + 1] : undefined)
const sessionId = resumed ?? crypto.randomUUID()

const send = (message: object) => process.stdout.write(JSON.stringify(message) + '\n')
const note = (file: string, line: string) => appendFileSync(join(STATE, file), line + '\n')

// MARK: The transcript

/** Where Claude Code keeps transcripts: a resume finds its history here, and each new line goes back from here. */
const PROJECTS = join(process.env.CLAUDE_CONFIG_DIR ?? join(homedir(), '.claude'), 'projects')
const transcript = join(PROJECTS, process.cwd().replace(/[^a-zA-Z0-9]/g, '-'), `${sessionId}.jsonl`)

/** The lines of history the SDK handed this resume, in whichever project folder it put them. */
function history(): number {
	if (resumed == null || !existsSync(PROJECTS)) return 0
	for (const project of readdirSync(PROJECTS)) {
		const path = join(PROJECTS, project, `${resumed}.jsonl`)
		if (existsSync(path)) return readFileSync(path, 'utf8').split('\n').filter((line) => line.trim() !== '').length
	}
	return 0
}

/** One transcript line, back to the SDK: with a session store, that's how it reaches Zen's archive. */
const mirror = (entry: { type: 'user' | 'assistant'; uuid: string; message: object }) =>
	send({
		type: 'transcript_mirror',
		filePath: transcript,
		entries: [{ ...entry, sessionId, timestamp: new Date().toISOString() }],
	})

// MARK: Control requests, both ways

let nextRequest = 0
const pending = new Map<string, (response: any) => void>()

/** Asks the SDK something (a hook) and waits for its answer. */
function request(body: object): Promise<any> {
	const id = `scripted-${process.pid}-${++nextRequest}`
	send({ type: 'control_request', request_id: id, request: body })
	return new Promise((resolve) => pending.set(id, resolve))
}

const answer = (requestId: string, response: object) =>
	send({ type: 'control_response', response: { subtype: 'success', request_id: requestId, response } })

let role: 'thread' | 'task' = 'thread'
let preToolUse: string | null = null

function handleControl({ requestId, body }: { requestId: string; body: any }) {
	switch (body.subtype) {
		case 'initialize': {
			const append = String(body.appendSystemPrompt ?? '') + JSON.stringify(body.systemPrompt ?? '')
			role = append.includes('# You are a task') ? 'task' : 'thread'
			preToolUse = body.hooks?.PreToolUse?.[0]?.hookCallbackIds?.[0] ?? null
			// The SDK servers whose calls Claude Code must never move to the background.
			const configs: Record<string, { disableAutoBackground?: boolean }> = body.sdkMcpServerConfigs ?? {}
			const awaited = Object.keys(configs).filter((name) => configs[name]?.disableAutoBackground === true)
			note(
				'spawns.log',
				`${role} ${sessionId} resumed=${resumed ?? '-'} history=${history()} pid=${process.pid} awaited=${awaited.join(',') || '-'}`,
			)
			return answer(requestId, {
				commands: [],
				agents: [],
				models: [],
				output_style: 'default',
				available_output_styles: ['default'],
				account: {},
			})
		}
		case 'mcp_status':
			return answer(requestId, { mcpServers: [] })
		default:
			// Effort, permission mode, an interrupt with nothing running: done, as far as this script goes.
			return answer(requestId, {})
	}
}

// MARK: Turns

let hasStarted = false
let turns: Promise<void> = Promise.resolve()

function started() {
	if (hasStarted) return
	hasStarted = true
	send({
		type: 'system',
		subtype: 'init',
		cwd: process.cwd(),
		session_id: sessionId,
		tools: ['Bash'],
		mcp_servers: [],
		model: 'scripted',
		permissionMode: 'bypassPermissions',
		slash_commands: [],
		apiKeySource: 'none',
		claude_code_version: 'scripted',
		output_style: 'default',
		agents: [],
		skills: [],
		plugins: [],
		uuid: crypto.randomUUID(),
	})
}

function assistant({ content, asked }: { content: object[]; asked: string }) {
	const uuid = crypto.randomUUID()
	const message = {
		id: `msg_${crypto.randomUUID().slice(0, 12)}`,
		type: 'message',
		role: 'assistant',
		model: 'scripted',
		content,
		stop_reason: null,
		usage: { input_tokens: 1, output_tokens: 1 },
	}
	send({ type: 'assistant', message, parent_tool_use_id: null, session_id: sessionId, uuid, user_message_uuids: [asked] })
	mirror({ type: 'assistant', uuid, message })
}

/**
 * One tool call, as Claude Code makes it: announced, put to Zen's PreToolUse hook, run unless refused, answered. `run`
 * gives its output, and whether that's an error.
 */
async function call({
	asked,
	name,
	input,
	run,
}: {
	asked: string
	name: string
	input: object
	run: () => Promise<{ text: string; isError: boolean }>
}): Promise<{ text: string; isError: boolean; isRefused: boolean }> {
	const id = `toolu_${crypto.randomUUID().slice(0, 12)}`
	assistant({ content: [{ type: 'tool_use', id, name, input }], asked })
	let decision = 'allow'
	let reason = ''
	if (preToolUse != null) {
		const reply = await request({
			subtype: 'hook_callback',
			callback_id: preToolUse,
			tool_use_id: id,
			input: {
				session_id: sessionId,
				transcript_path: '',
				cwd: process.cwd(),
				permission_mode: 'bypassPermissions',
				hook_event_name: 'PreToolUse',
				tool_name: name,
				tool_input: input,
				tool_use_id: id,
			},
		})
		decision = reply?.response?.hookSpecificOutput?.permissionDecision ?? 'allow'
		reason = reply?.response?.hookSpecificOutput?.permissionDecisionReason ?? ''
	}
	const isRefused = decision === 'deny'
	const output = isRefused ? { text: reason, isError: true } : await run()
	const uuid = crypto.randomUUID()
	const message = {
		role: 'user',
		content: [{ type: 'tool_result', tool_use_id: id, content: output.text, is_error: output.isError }],
	}
	send({ type: 'user', message, parent_tool_use_id: null, session_id: sessionId, uuid })
	mirror({ type: 'user', uuid, message })
	return { ...output, isRefused }
}

/** The network went at this step: the turn ends with Claude Code's API error. */
class Dropped extends Error {}

/** The step a network drop is set for (ZEN_SCRIPTED_STATE/fail-at), taken once it's reached. */
function isDropped({ name }: { name: string }): boolean {
	const path = join(STATE, 'fail-at')
	if (!existsSync(path) || readFileSync(path, 'utf8').trim() !== name) return false
	rmSync(path, { force: true })
	return true
}

/** A Bash step of the numbered-files job, `name`d in begun.log ("check", "1"…, "summary"). False if Zen's hook refused it. */
async function step({
	asked,
	name,
	description,
	command,
	run,
}: {
	asked: string
	name: string
	description: string
	command: string
	run: () => Promise<string>
}): Promise<boolean> {
	if (isDropped({ name })) {
		note('begun.log', `dropped ${name} ${sessionId} ${Date.now()}`)
		throw new Dropped()
	}
	note('begun.log', `begin ${name} ${sessionId} ${Date.now()}`)
	const input = { command, description }
	const result = await call({ asked, name: 'Bash', input, run: async () => ({ text: await run(), isError: false }) })
	return !result.isRefused
}

// MARK: Using the screen (Scripts/screen-test.ts)

let mcpSeq = 0

/**
 * One of Zen's own screen tools, called as Claude Code calls an SDK server's tool: the SDK hands the call to Zen's
 * in-process server ("zen"), which asks the app (here, the test) to do it.
 */
function zenTool({ asked, name, args }: { asked: string; name: string; args: object }) {
	return call({
		asked,
		name: `mcp__zen__${name}`,
		input: args,
		run: async () => {
			const reply = await request({
				subtype: 'mcp_message',
				server_name: 'zen',
				message: { jsonrpc: '2.0', id: ++mcpSeq, method: 'tools/call', params: { name, arguments: args } },
			})
			const result = reply?.response?.mcp_response?.result
			if (result == null) return { text: `no result: ${JSON.stringify(reply).slice(0, 300)}`, isError: true }
			const text = (result.content ?? []).map((part: { text?: string }) => part.text ?? '').join('\n')
			return { text, isError: result.isError === true }
		},
	})
}

/**
 * "SCREEN click 30 every 150" or "SCREEN type alpha 20 every 150" in what it's told: that many clicks, or typings of
 * "alpha1 ", "alpha2 "…, that far apart. Each is noted in ZEN_SCRIPTED_DIR/screen.log; one refused because the task
 * was stopped ends it, as it would end a model's work. The last such line counts: what the conversation is told
 * starts with Zen's notes, which quote what tasks were told.
 */
async function useTheScreen({ text, asked }: { text: string; asked: string }): Promise<string | null> {
	const match = [...text.matchAll(/SCREEN (click|type)(?: ([a-z]+))? (\d+) every (\d+)/g)].at(-1)
	if (match == null) return null
	const [, kind, word = 'word', count, every] = match
	let done = 0
	for (let i = 1; i <= Number(count); i++) {
		const result =
			kind === 'click'
				? await zenTool({ asked, name: 'left_click', args: { coordinate: [10 * i, 10] } })
				: await zenTool({ asked, name: 'type', args: { text: `${word}${i} ` } })
		appendFileSync(join(DIR, 'screen.log'), `${role} ${kind} ${i}: ${result.isError ? 'error' : 'done'} ${result.text}\n`)
		if (result.isError && result.text.includes('stopped')) break
		if (!result.isError) done += 1
		await Bun.sleep(Number(every))
	}
	return `${kind === 'click' ? 'Clicked' : 'Typed'} ${done} time${done === 1 ? '' : 's'}.`
}

const file = (k: number) => join(DIR, `file-${k}.txt`)
const isWritten = (k: number) => existsSync(file(k)) && readFileSync(file(k), 'utf8') === `${k}\n`
const summary = join(DIR, 'summary-sent')

/** Writes file k in two goes: a kill between them leaves it half-written, which only a check can tell. */
async function write(k: number): Promise<string> {
	writeFileSync(file(k), 'half')
	await Bun.sleep(STEP_MS / 2)
	writeFileSync(file(k), `${k}\n`)
	appendFileSync(join(DIR, 'audit.log'), `wrote ${k}\n`)
	await Bun.sleep(STEP_MS / 2)
	return `wrote file-${k}.txt`
}

async function sendSummary(): Promise<string> {
	writeFileSync(summary, 'sent\n')
	appendFileSync(join(DIR, 'audit.log'), 'sent summary\n')
	await Bun.sleep(STEP_MS / 2)
	return 'sent'
}

// MARK: Scripted turns (the brain's bun tests)

/**
 * `#script {json}` at the end of what it's told, as fixtures/fake-codex.ts reads it (the last one; a carried-on task's
 * note runs its `onResume`): the turn makes `calls` in order, `[{tool, arguments}]`, then replies `reply` ("Done."),
 * followed by what the page `fetch` says, if it names one (Scripts/your-turn-test.ts). A
 * `Bash` call is put to Zen's hook and not run; any other tool is one of Zen's own, which the SDK hands to Zen's server.
 * Each call's outcome goes into ZEN_SCRIPTED_DIR/calls.log as a JSON line.
 */
async function playScript({ text, asked }: { text: string; asked: string }): Promise<string | null> {
	if (!text.includes('#script ')) return null
	const script = scriptOf({ text })
	for (const { tool, arguments: args } of script.calls ?? []) {
		const given = (args ?? {}) as object
		const result =
			tool === 'Bash'
				? await call({ asked, name: 'Bash', input: given, run: async () => ({ text: 'ran', isError: false }) })
				: await zenTool({ asked, name: tool, args: given })
		appendFileSync(join(DIR, 'calls.log'), JSON.stringify({ role, sessionId, tool, args: given, ...result }) + '\n')
		if (script.waitMs != null) await Bun.sleep(script.waitMs)
	}
	const fetched = script.fetch == null ? '' : ` ${await readPage({ url: script.fetch })}`
	return (script.reply ?? 'Done.') + fetched
}

async function turn({ text, asked }: { text: string; asked: string }) {
	started()
	send({ type: 'system', subtype: 'session_state_changed', state: 'running', session_id: sessionId })
	let reply = 'OK.'
	const scripted = await playScript({ text, asked })
	const screen = scripted == null ? await useTheScreen({ text, asked }) : null
	if (scripted != null) {
		reply = scripted
	} else if (screen != null) {
		reply = screen
	} else if (role === 'task') {
		try {
			reply = await job({ text, asked })
		} catch (error) {
			if (!(error instanceof Dropped)) throw error
			return finish({ text: 'API Error: Connection error.', isError: true, asked })
		}
	}
	finish({ text: reply, isError: false, asked })
}

/** The task's job: the numbered files, then the summary. What it replies. */
async function job({ text, asked }: { text: string; asked: string }): Promise<string> {
	const isCarriedOn = text.includes(RULE)
	if (isCarriedOn) note('notes.log', JSON.stringify({ sessionId, text }))
	if (isCarriedOn) {
		await step({
			asked,
			name: 'check',
			description: 'Check which files are done',
			command: `ls ${DIR}`,
			run: async () => readdirSync(DIR).join('\n'),
		})
	}
	let wrote = 0
	for (let k = 1; k <= FILES; k++) {
		if (isCarriedOn && isWritten(k)) continue
		await step({
			asked,
			name: String(k),
			description: `Write file ${k}`,
			command: `printf '${k}\\n' > ${file(k)}`,
			run: () => write(k),
		})
		wrote += 1
	}
	const isSent = isCarriedOn && existsSync(summary)
	if (!isSent) {
		await step({
			asked,
			name: 'summary',
			description: 'Send the summary',
			command: `osascript -e 'tell application "Mail" to send outgoing message 1' # files 1 to ${FILES}`,
			run: sendSummary,
		})
	}
	return `Wrote ${wrote} file${wrote === 1 ? '' : 's'}${isSent ? '' : ' and sent the summary'}.`
}

/** The turn's last words and its result (an error: what Claude Code says when the API can't be reached). */
function finish({ text: reply, isError, asked }: { text: string; isError: boolean; asked: string }) {
	assistant({ content: [{ type: 'text', text: reply }], asked })
	send({
		type: 'result',
		subtype: 'success',
		is_error: isError,
		duration_ms: 1,
		duration_api_ms: 1,
		num_turns: 1,
		result: reply,
		session_id: sessionId,
		total_cost_usd: 0,
		usage: { input_tokens: 1, output_tokens: 1 },
		modelUsage: {},
		permission_denials: [],
		uuid: crypto.randomUUID(),
		user_message_uuids: [asked],
	})
	send({ type: 'system', subtype: 'session_state_changed', state: 'idle', session_id: sessionId })
}

// MARK: Input

const input = createInterface({ input: process.stdin })
input.on('line', (line) => {
	let message: any
	try {
		message = JSON.parse(line)
	} catch {
		return
	}
	switch (message.type) {
		case 'control_request':
			return handleControl({ requestId: message.request_id, body: message.request })
		case 'control_response': {
			const resolve = pending.get(message.response?.request_id)
			pending.delete(message.response?.request_id)
			return resolve?.(message.response)
		}
		case 'user': {
			const content = message.message?.content
			const text = typeof content === 'string' ? content : JSON.stringify(content)
			const asked = String(message.uuid ?? crypto.randomUUID())
			mirror({ type: 'user', uuid: asked, message: message.message ?? { role: 'user', content: text } })
			turns = turns.then(() => turn({ text, asked }))
			return
		}
	}
})
// Its brain is gone (it closed the pipe, or was killed): stop at once, wherever the work is, as a crash would.
input.on('close', () => {
	note('begun.log', `closed ${process.pid} ${Date.now()}`)
	process.exit(0)
})
