// ChatGPT through Codex: one long-running `codex app-server` (JSON-RPC over stdio), started with the brain. A request
// only starts a turn in the current thread; the reply streams out sentence by sentence as it's written. Tasks run on
// threads of their own on the same server (codex-task.ts).
import { readFile, stat } from 'node:fs/promises'
import { join } from 'node:path'
import { createInterface } from 'node:readline'
import { Readable } from 'node:stream'
import { z } from 'zod'
import { CARRIED_EXCHANGES, carryOverNote, recentExchanges, spoken, type Exchange } from './carry-over'
import {
	COMPUTER,
	OPEN,
	CODEX_BINARY,
	CODEX_EFFORT,
	CODEX_HOME,
	CODEX_MODEL,
	IDLE_CONVERSATION_MS,
	SCREEN_MODE,
	SESSION_FILE,
	THREADS_DIR,
	THREADS_FILE,
	TRUST,
	WORKSPACE_DIR,
	ZEN_DIR,
	ZEN_PROMPT,
	zenInstructions,
} from './constants'
import { PLATFORM, type Platform } from './platform'
import { hasGuide, makeControlTools, releaseScreen, type ControlOptions } from './control'
import { appendLines, writeWhole } from './files'
import { openPageToContinue } from './mcp-sign-in'
import type { makeNeedsUserTool } from './needs-user'
import { answerStylePrompt, memoryPrompt, memoryTools } from './memory'
import { emit, log } from './protocol'
import { isQuickRequest } from './quick-lane'
import { windowsScript } from './shell-risk'
import { SentenceStream } from './speech-stream'
import { StepClock } from './step-clock'
import { threadHandlers } from './task-board'
import { callTaskTool, summarizeTool, TASK_HANDOFF_TOOLS, taskDynamicTools, TASKS_PROMPT } from './tasks'
import { saveCurrentSession } from './thread-archive'
import {
	type ApprovalKind,
	approvalKind,
	approvals,
	checkedStep,
	commandKind,
	phraseOf,
	riskyActionOf,
	SKIPPED_BEFORE,
	trustLine,
} from './approvals'
import {
	askCard,
	askUser,
	classify,
	confirmTarget,
	confirmText,
	decide,
	describeInput,
	endConfirms,
	SKIPPED,
	trustFromEnv,
} from './trust'
import { guidePrompt, requestGuide } from './guide-intent'
import { cut, engineCommand, oneParagraph } from './utils'

const settings = trustFromEnv({ env: process.env })

/**
 * Zen's own tools for a ChatGPT conversation: the screen (each call carries `job`, the thread's null or a task's id)
 * and memory, which works whatever the screen setting: Codex has no memory of its own (memory.ts).
 */
export function zenTools(options: ControlOptions) {
	return [...(SCREEN_MODE === 'off' ? [] : makeControlTools(options)), ...memoryTools]
}

/** One of Zen's own tools, as `zenTools` makes them. */
export type ZenTool = ReturnType<typeof zenTools>[number] | ReturnType<typeof makeNeedsUserTool>

const nativeTools = zenTools({ job: null })
/**
 * Codex hands a tool's result to its `exec` scripts as one string, the text and then the image as a data URL. Told
 * nothing, ChatGPT spent 2-4 calls per thread trying `r.content` and `r.image_url` before finding the image
 * (docs/zen/SCREEN-CONTROL-PLAN.md, problem 3).
 */
const IMAGE_TOOLS = new Set(['screenshot', 'zoom', 'computer_batch'])
export const SCRIPT_IMAGE_NOTE =
	' In an exec script the result is one string: its text, then the image as a data URL. Show the image with ' +
	'image(r.slice(r.indexOf("data:image/"))) and read the text with r.slice(0, r.indexOf("data:image/")).'

/** Zen's tools as Codex's dynamic tools: what a thread is given when it starts. */
export function dynamicToolsFor({ tools }: { tools: ZenTool[] }) {
	return tools.map(({ name, description, inputSchema }) => ({
		type: 'function',
		name,
		description: IMAGE_TOOLS.has(name) ? description + SCRIPT_IMAGE_NOTE : description,
		inputSchema: z.toJSONSchema(z.object(inputSchema)),
	}))
}

/** The thread's tools: Zen's own, and the task tools (a task has only Zen's own: it does its own work). */
const dynamicTools = [...dynamicToolsFor({ tools: nativeTools }), ...taskDynamicTools()]

type Model = { model: string; hidden: boolean; isDefault: boolean; supportedReasoningEfforts: { reasoningEffort: string }[] }

/**
 * Zen's tools reach a ChatGPT thread only when it starts (resuming can't add any). Each thread's tool set is recorded,
 * and one started with an older set is replaced by a new thread (carrying how it ended) so new tools are there.
 */
export const TOOLS_FINGERPRINT = String(Bun.hash(JSON.stringify(dynamicTools)))
const TOOLS_FILE = join(ZEN_DIR, 'codex-tools.json')

/** A file that can't be read counts as empty (half of one failed every request): each thread's tools are noted again. */
async function threadTools(): Promise<Record<string, unknown>> {
	try {
		const all = JSON.parse(await readFile(TOOLS_FILE, 'utf8'))
		return all != null && typeof all === 'object' && !Array.isArray(all) ? all : {}
	} catch {
		return {}
	}
}

export async function hasCurrentTools({ threadId }: { threadId: string }): Promise<boolean> {
	return (await threadTools())[threadId] === TOOLS_FINGERPRINT
}

async function recordTools({ threadId }: { threadId: string }) {
	const text = JSON.stringify({ ...(await threadTools()), [threadId]: TOOLS_FINGERPRINT }) + '\n'
	await writeWhole({ file: TOOLS_FILE, text }).catch((e) => log({ msg: `codex tools: ${e}` }))
}

export function modelChoice(models: Model[], selected?: string, effort?: string) {
	const visible = models.filter(m => !m.hidden)
	const model = visible.find(m => m.model === selected) ?? visible.find(m => m.isDefault) ?? visible[0]
	return { model: model?.model, effort: model?.supportedReasoningEfforts.some(e => e.reasoningEffort === effort) ? effort : undefined }
}

export function friendlyError({ text }: { text: string }): string {
	if (needsSignIn({ text })) return SIGN_IN
	if (/usage limit|rate limit|\b429\b|\bquota\b/i.test(text)) return 'ChatGPT hit its usage limit.'
	return text.replace(/^Error: /, '')
}

export const SIGN_IN = 'Sign in to Codex with your ChatGPT account in Settings → AI.'

/** An error that only signing in fixes. "Author" and "catalog in use" used to count too. */
export function needsSignIn({ text }: { text: string }): boolean {
	return /\b(log|sign)(ged|ed)? ?(in|out)\b|\bauth(entication|enticated|orization)?\b|unauthori[sz]ed|\b401\b/i.test(text)
}

export function isSignedIn({ info }: { info: ServerInfo }): boolean {
	return info.account?.account?.type === 'chatgpt'
}

/**
 * ChatGPT gets Zen's own tools for operating the Mac (screenshot, left_click, type, key, scroll, open_application…),
 * which need no extra approval. It's steered to them, and to plain commands, ahead of OpenAI's Computer Use plugin.
 */
export function codexToolsPrompt(platform: Platform = PLATFORM) {
	const control = platform === 'mac' ? 'mac_control' : 'computer_control'
	return `
# Your tools in Zen
- Zen's tools (ui_elements, press, type_into, read_text, ${control}, screenshot and the click and key tools) are how
  you see and work this ${COMPUTER[platform]}, Chrome included. They need no approval. Codex's own Computer Use and browser tools aren't
  available here.
- The user's AGENTS.md describes their own coding setup. Tools it names (lean-ctx and others) don't exist in Zen: use
  only the tools you have.
- To open an app, a site or a file, use ${control} (open_app, open_url) or run \`${OPEN[platform]}\`.
`
}

export const CODEX_TOOLS_PROMPT = codexToolsPrompt()

/** "Allow Computer Use to use Google Chrome?" from the plugin's own message. */
export function approvalQuestion({ message }: { message: string }): string {
	const app = message.match(/use ([A-Z][\w ]+?)(?:[?.,]|$)/)?.[1]
	return app != null ? `Let ChatGPT use ${app.trim()}?` : 'Allow this?'
}

/** A verb that says no on its own ("Cancel"); with an object it does something ("Cancel the order"). */
const REFUSING_VERB = /^(deny|decline|reject|refuse|cancel|skip|stop|abort|block|disallow)( (always|once|this|it))*$/
const REFUSING_WORDS = /^(no|nope|never(?! ask)|not (now|yet)|don.?t(?! ask)|do not(?! ask))\b/
/** A choice that lets a tool go ahead. */
const PERMITS = /^(allow|approve|accept|always|run|permit|grant)\b/

/** A choice in plain words: "deny_always" and "**Deny** (recommended)" both say deny. */
function inWords({ choice }: { choice: string }): string {
	const words = choice.toLowerCase().replace(/\([^)]*\)/g, ' ')
	return words.replace(/[^\p{L}\p{N}'’]+/gu, ' ').trim()
}

/** Whether a choice says no. */
export function refuses({ choice }: { choice: string }): boolean {
	const words = inWords({ choice })
	return REFUSING_VERB.test(words) || REFUSING_WORDS.test(words)
}

/**
 * What to answer Codex when it offers choices: Allow takes the first that isn't a no, Skip the first that is one, or
 * nothing. Skip used to take the second choice, and Codex's own are "Allow", "Allow for this session", "Cancel": tapping
 * Skip let the tool run, for the whole session.
 */
export function chosenAnswer({ options, isAllowed }: { options: string[]; isAllowed: boolean }): string | null {
	return options.find((choice) => refuses({ choice }) !== isAllowed) ?? null
}

/** More access Codex asks for, in words: its own reason for it can say anything. Null if it asks for none. */
export function accessAsked({ permissions }: { permissions: any }): string | null {
	const files = permissions?.fileSystem
	const named = (path: any): string =>
		typeof path === 'string' ? path : String(path?.path ?? path?.pattern ?? path?.value?.kind ?? JSON.stringify(path))
	const entries: any[] = Array.isArray(files?.entries) ? files.entries : []
	const paths = ({ access }: { access: 'read' | 'write' }) => [
		...new Set([
			...(Array.isArray(files?.[access]) ? files[access].map(named) : []),
			...entries.filter((entry) => entry?.access === access).map((entry) => named(entry.path)),
		]),
	]
	const written = paths({ access: 'write' })
	const read = paths({ access: 'read' }).filter((path) => !written.includes(path))
	const parts = [
		...(permissions?.network != null && permissions.network.enabled !== false ? ['use the network'] : []),
		...(written.length > 0 ? [`change ${written.join(', ')}`] : []),
		...(read.length > 0 ? [`read ${read.join(', ')}`] : []),
	]
	return parts.length > 0 ? parts.join('; ') : null
}

/** A file a Codex change touches, and how. */
export type FileChange = { path: string; kind: 'add' | 'delete' | 'update' }

/** The files of a Codex `fileChange` item. */
export function fileChanges({ changes }: { changes: any[] }): FileChange[] {
	return changes.flatMap((change) => {
		const path = change?.path
		const kind = change?.kind?.type ?? change?.kind
		return typeof path === 'string' && path !== '' ? [{ path, kind: kind === 'add' || kind === 'delete' ? kind : 'update' }] : []
	})
}

/** What Codex wants your OK for, on the card: the site, the command or the files, and any access that comes with it. */
export function approvalDetail({ params, files }: { params: any; files: FileChange[] }): string {
	const host = params.networkApprovalContext?.host
	const access = accessAsked({ permissions: params.additionalPermissions })
	const named = ({ verb, kind }: { verb: string; kind: FileChange['kind'] }) => {
		const paths = files.filter((file) => file.kind === kind).map((file) => file.path)
		return paths.length > 0 ? [`${verb} ${paths.join(', ')}.`] : []
	}
	const parts = [
		...(params.command != null ? [String(params.command)] : []),
		...(host != null ? [`Connect to ${host}.`] : []),
		...named({ verb: 'Delete', kind: 'delete' }),
		...named({ verb: 'Change', kind: 'update' }),
		...named({ verb: 'Create', kind: 'add' }),
		...(access != null ? [`It asks to ${access}.`] : []),
	]
	return parts.length > 0 ? parts.join(' ') : String(params.reason ?? 'Change files in the working directory.')
}

/** What a tool wants your OK for, on the card: its message, and what Codex would call it with. */
export function elicitationDetail({ message, meta }: { message: string; meta: any }): string {
	const value = (given: unknown) => (typeof given === 'string' ? given : JSON.stringify(given))
	const shown: any[] = Array.isArray(meta?.tool_params_display) ? meta.tool_params_display : []
	const params = shown.length > 0
		? shown.map((param) => [param?.display_name ?? param?.name, value(param?.value)].filter((part) => part != null).join(': '))
		: Object.entries(meta?.tool_params ?? {}).map(([name, given]) => `${name}: ${value(given)}`)
	return params.length > 0 ? `${message} ${params.join('; ')}` : message
}

/**
 * What to send back when you allow a form: every field gets its most permissive sensible answer. Booleans are true;
 * a choice prefers "always" (no asking again), then an "allow"/"accept"/"yes" option, then the first one.
 */
export function acceptContent({ schema }: { schema: any }): Record<string, unknown> {
	const content: Record<string, unknown> = {}
	const properties = schema?.properties ?? {}
	for (const [key, field] of Object.entries<any>(properties)) {
		const choices: string[] = (field.enum ?? field.oneOf?.map((o: any) => o.const) ?? field.anyOf?.map((o: any) => o.const) ?? [])
			.filter((c: unknown) => c != null)
			.map(String)
		if (field.type === 'boolean') content[key] = true
		else if (choices.length > 0) {
			// "deny_always" isn't an "always", nor "disallow" an "allow".
			const willing = choices.filter((choice) => !refuses({ choice }))
			content[key] =
				willing.find((c) => /always|session|forever/i.test(c)) ??
				willing.find((c) => /allow|accept|approve|yes/i.test(c)) ??
				willing[0] ??
				choices[0]
		} else if (field.default != null) content[key] = field.default
		else if (field.type === 'string') content[key] = ''
	}
	return content
}

// MARK: Threads

/**
 * Keeps ChatGPT conversations in the Threads window: each one is written to ~/.pixelzen/threads/<thread id>.jsonl
 * in the same transcript shape Claude Code uses (user / assistant lines, tool_use and tool_result blocks), and
 * listed in threads.jsonl with its first request as the title. It also becomes the current conversation.
 */
export class CodexTranscript {
	constructor(readonly threadId: string) {}

	private file() {
		return join(THREADS_DIR, `${this.threadId}.jsonl`)
	}

	private async write(entry: Record<string, unknown>) {
		const line = { uuid: crypto.randomUUID(), sessionId: this.threadId, timestamp: new Date().toISOString(), ...entry }
		await appendLines({ file: this.file(), lines: [line] }).catch((e) => log({ msg: `codex transcript: ${e}` }))
	}

	/** Lists the thread (once) and makes it the one Zen is talking in. */
	async register({ title, isNew }: { title: string; isNew: boolean }) {
		await saveCurrentSession({ sessionId: this.threadId })
		if (!isNew) return
		const at = new Date().toISOString()
		const lines = [
			{ sessionId: this.threadId, job: null, forkedFrom: null, at },
			{ sessionId: this.threadId, title: cut({ text: title.replace(/\s+/g, ' ').trim(), max: 60 }), at },
		]
		await appendLines({ file: THREADS_FILE, lines }).catch((e) => log({ msg: `threads index: ${e}` }))
	}

	user({ text }: { text: string }) {
		return this.write({ type: 'user', message: { role: 'user', content: text } })
	}

	toolStarted({ id, name, input }: { id: string; name: string; input: Record<string, unknown> }) {
		return this.write({
			type: 'assistant',
			message: { role: 'assistant', model: CODEX_MODEL || 'chatgpt', content: [{ type: 'tool_use', id, name, input }] },
		})
	}

	toolFinished({ id, output, isError }: { id: string; output: string; isError: boolean }) {
		return this.write({
			type: 'user',
			message: {
				role: 'user',
				content: [{ type: 'tool_result', tool_use_id: id, content: cut({ text: output, max: 8000 }), is_error: isError }],
			},
		})
	}

	reply({ text, model }: { text: string; model: string }) {
		return this.write({ type: 'assistant', message: { role: 'assistant', model, content: [{ type: 'text', text }] } })
	}
}

/**
 * The ChatGPT conversation to pick up after the brain restarts (app launch, settings change): the current thread, if
 * it's a ChatGPT one and was active within IDLE_CONVERSATION_MS. Otherwise null, and the next request starts fresh.
 */
export async function lastCodexThread(): Promise<string | null> {
	const id = (await readFile(SESSION_FILE, 'utf8').catch(() => '')).trim()
	if (!/^[A-Za-z0-9_-]{1,64}$/.test(id)) return null
	const file = join(THREADS_DIR, `${id}.jsonl`)
	const info = await stat(file).catch(() => null)
	if (info == null || Date.now() - info.mtime.getTime() > IDLE_CONVERSATION_MS) return null
	// A Claude thread is resumed by Claude; only one ChatGPT wrote (its replies name a non-Claude model) is ours.
	const text = await readFile(file, 'utf8').catch(() => '')
	const models = [...text.matchAll(/"model":"([^"]+)"/g)].map((m) => m[1]!)
	if (models.length === 0 || models.some((m) => m.startsWith('claude'))) return null
	return id
}

function toolArguments(raw: unknown): Record<string, unknown> {
	if (typeof raw === 'string') {
		try {
			const parsed = JSON.parse(raw)
			return parsed != null && typeof parsed === 'object' && !Array.isArray(parsed)
				? (parsed as Record<string, unknown>)
				: {}
		} catch {
			return {}
		}
	}
	return raw != null && typeof raw === 'object' && !Array.isArray(raw) ? (raw as Record<string, unknown>) : {}
}

/** How a Codex item reads as a Claude-style tool call in the transcript. */
export function transcriptTool({ item }: { item: any }): { name: string; input: Record<string, unknown> } {
	switch (item?.type) {
		case 'commandExecution':
			return { name: 'Bash', input: { command: item.command ?? '' } }
		case 'fileChange':
			return { name: 'Edit', input: { file_path: (item.changes ?? []).map((c: any) => c.path).join(', ') } }
		case 'webSearch':
			return { name: 'WebSearch', input: { query: item.query ?? '' } }
		case 'mcpToolCall':
			return { name: `mcp__${item.server ?? 'tool'}__${item.tool ?? ''}`, input: toolArguments(item.arguments) }
		case 'dynamicToolCall':
			return { name: `mcp__zen__${item.tool ?? 'tool'}`, input: toolArguments(item.arguments) }
		default:
			return { name: String(item?.type ?? 'tool'), input: {} }
	}
}

/** Claude-style tool name, arguments and short step summary for a Codex `item/started` notification. */
export function codexToolEvent({ item }: { item: any }): {
	name: string
	input: Record<string, unknown>
	summary: string
} {
	const { name, input } = transcriptTool({ item })
	const summary =
		name === 'Bash' || name === 'PowerShell'
			? summarizeTool({ name, input: { command: shellBody({ command: String(input.command ?? '') }) } })
			: summarizeTool({ name, input })
	return { name, input, summary }
}

/**
 * The tokens a thread's next request re-sends, from the last token count in its rollout file (only its end is read:
 * a thread with screenshots runs to tens of MB). 0 when unknown.
 */
export async function lastContextTokens({ path }: { path: string }): Promise<number> {
	try {
		const file = Bun.file(path)
		const size = file.size
		const tail = await file.slice(Math.max(0, size - 512 * 1024), size).text()
		const lines = tail.split('\n')
		for (let i = lines.length - 1; i >= 0; i--) {
			const line = lines[i]!
			if (!line.includes('"last_token_usage"')) continue
			const usage = JSON.parse(line)?.payload?.info?.last_token_usage
			if (usage != null) return (usage.input_tokens ?? 0) + (usage.output_tokens ?? 0)
		}
	} catch {}
	return 0
}

// MARK: The server

/**
 * Codex's own screen and browser control, off for Zen: Zen's tools are its one way to see and work the Mac. Codex's
 * need approval in the ChatGPT app, which Zen can't show, so inside Zen they failed ("Computer Use was not approved to
 * use Google Chrome", "The browser access host is unavailable") and their `::browser-complete{…}` markers reached the
 * voice (docs/zen/SCREEN-CONTROL-PLAN.md, problem 2).
 */
const ZEN_FEATURES_OFF = ['computer_use', 'browser_use', 'browser_use_external', 'in_app_browser', 'plugins']

/**
 * Zen's own setup for its Codex process. The user's MCP servers and plugins start with every Codex process and add
 * their tools to every prompt; Zen's ChatGPT uses its own tools, the shell, web search and the user's ChatGPT apps
 * (Gmail…) instead. They all stay on for Codex itself, which reads its config.toml as usual.
 *
 * Codex splits a `-c` path at its dots and knows no quotes there: `plugins."x@y".enabled=false` set nothing, so Codex's
 * own Computer Use (`cua_repl`) stayed on and worked the screen past a takeover, and `mcp_servers."my.server"…` kept
 * Codex from starting. A name that needs quotes goes in the value instead, a table Codex merges into its own.
 * `features.plugins` covers the plugins that aren't in config.toml (docs/zen/MULTITASK-PLAN.md, A3).
 */
export function zenOnlyOverrides({ configText }: { configText: string }): string[] {
	const overrides: string[] = ZEN_FEATURES_OFF.map((feature) => `features.${feature}=false`)
	for (const m of configText.matchAll(/^\s*\[mcp_servers\.("[^"\n]+"|[A-Za-z0-9_-]+)\]\s*$/gm)) {
		overrides.push(
			m[1]!.startsWith('"') ? `mcp_servers={${m[1]}={enabled=false}}` : `mcp_servers.${m[1]}.enabled=false`,
		)
	}
	for (const m of configText.matchAll(/^\s*\[plugins\.("[^"\n]+"|[A-Za-z0-9_-]+)\]\s*$/gm)) {
		overrides.push(`plugins={${m[1]}={enabled=false}}`)
	}
	return overrides.flatMap((o) => ['-c', o])
}

/** A dynamic tool call that didn't run, with the reason for the model. */
function toolFailure(text: string) {
	return { success: false, contentItems: [{ type: 'inputText', text }] }
}

/** A command as it runs, without the shell Codex wraps it in: `/bin/zsh -lc 'rm a.txt'` is `rm a.txt`. */
export function shellBody({ command, platform = PLATFORM }: { command: string; platform?: Platform }): string {
	if (platform !== 'mac') {
		const script = windowsScript(command)
		if (script) return script.body
	}
	const wrapped = command.match(/^\s*(?:\S*\/)?(?:ba|z|da|k)?sh\s+-(?:l?c|cl)\s+([\s\S]+?)\s*$/)
	if (wrapped == null) return command.trim()
	const body = wrapped[1]!
	const quote = body[0]
	if ((quote !== "'" && quote !== '"') || body.length < 2 || !body.endsWith(quote)) return body
	const inner = body.slice(1, -1)
	return quote === "'" ? inner.replaceAll(`'\\''`, "'") : inner.replace(/\\(["\\$`])/g, '$1')
}

/**
 * The risky thing (trust.ts `classify`) a command or file change Codex asks to run would do, if any: the command
 * itself and each part Codex read in it are checked, and deleting a file counts as moving it to the Trash.
 */
export function riskyCodexAction({ params, files, platform = PLATFORM }: { params: any; files: FileChange[]; platform?: Platform }) {
	const parts: unknown[] = [params?.command, ...(Array.isArray(params?.commandActions) ? params.commandActions : []).map((a: any) => a?.command)]
	for (const part of parts) {
		if (typeof part !== 'string' || part.trim() === '') continue
		// Keep the wrapper for the new parser. It determines how to read escapes, inner quotes and encoded scripts.
		const command = platform === 'mac' ? shellBody({ command: part, platform }) : part
		const tool = platform === 'windows' ? 'PowerShell' : 'Bash'
		const action = classify({ tool, input: command, args: { command }, platform })
		if (action != null) return action
	}
	return files.some((file) => file.kind === 'delete') ? ('moveToTrash' as const) : null
}

/**
 * The card for a command or file change Codex asks about. A task's says what its answer counts for (approvals.ts): one
 * that's risky is asked as Claude's tasks ask; a plain one's answer covers the task's other plain ones. Carried on
 * after a cut-off, it says why it asks again. The conversation keeps nothing, and asks as before.
 */
export function codexCard({
	kind,
	detail,
	isResuming,
	isTask,
}: {
	kind: ApprovalKind
	detail: string
	isResuming: boolean
	isTask: boolean
}): { question: string; detail: string } {
	const action = riskyActionOf({ kind })
	const phrase = phraseOf({ kind })
	if (isResuming) return confirmText({ action, phrase, input: detail, isResuming })
	if (!isTask) return { question: 'Allow this Codex action?', detail }
	if (kind !== 'command') return confirmText({ action, phrase, input: detail, isTask })
	return {
		question: 'Allow this Codex action?',
		detail: `Your answer counts for the rest of this task; Zen still asks before anything risky. ${detail}`,
	}
}

/** What a turn holds that answering Codex's requests needs. */
export type AnsweringTurn = {
	/** It was stopped: nothing more of it runs. */
	isCancelled: boolean
	/** Zen's screen tools ran in it. */
	usedScreen: boolean
	/** The files each of its file changes touches, for the card that asks about it. */
	files: Map<string, FileChange[]>
}

/** Runs one of the thread's own tools (the task tools): its text back, or null when `tool` isn't one of them. */
export type ThreadTool = (call: { tool: string; args: unknown }) => Promise<{ text: string; isError: boolean } | null>

/**
 * Answers what Codex asks of a conversation mid-turn: a call to one of Zen's tools, an approval, a question. For the
 * thread (`job` null) or a task (`job`), whose cards are its own; one carried on after it was cut off asks before
 * anything risky, whatever the settings (`isResuming`, as on Claude). `threadTool` runs the thread's task tools.
 */
export async function answerRequest({
	msg,
	turn,
	job,
	tools,
	isResuming,
	threadTool,
}: {
	msg: any
	turn: AnsweringTurn
	job: string | null
	tools: ZenTool[]
	isResuming: boolean
	threadTool: ThreadTool | null
}): Promise<any> {
	const { method, params } = msg
	const asker = job == null ? {} : { job }
	if (method === 'item/tool/call') {
		const own = await threadTool?.({ tool: String(params.tool), args: params.arguments })
		if (own != null) return { success: !own.isError, contentItems: [{ type: 'inputText', text: own.text }] }
		const tool = tools.find((t) => t.name === params.tool)
		// A thrown error reaches the model as Codex's bare "dynamic tool request failed": say what went wrong.
		if (!tool) return toolFailure(`There's no Zen tool called ${params.tool}.`)
		if (SCREEN_TOOLS.has(tool.name)) turn.usedScreen = true
		const parsed = z.object(tool.inputSchema).safeParse(params.arguments ?? {})
		if (!parsed.success) return toolFailure(invalidArguments({ tool: tool.name, error: parsed.error }))
		const args = parsed.data
		const name = 'mcp__zen__' + tool.name
		const input = describeInput({ tool: name, input: args })
		const d = decide({ tool: name, input, args, settings, isResuming })
		if (d.kind === 'deny') return toolFailure(d.reason)
		if (d.kind === 'ask') {
			// A task's answer counts for the rest of it, for this kind of action (approvals.ts).
			const kind = approvalKind({ decision: d })
			const card = confirmText({ action: d.action, phrase: d.phrase, input, isResuming, isTask: job != null })
			const target = confirmTarget({ tool: name, args })
			const approval = await approvals.approve({
				job,
				kind,
				isResuming,
				show: () => askCard({ ...card, ...asker, ...(target != null ? { target } : {}) }),
			})
			log({ msg: trustLine({ tool: name, job, kind, approval }) })
			if (approval.answer !== 'allowed') return toolFailure(approval.isKnown ? SKIPPED_BEFORE : SKIPPED)
			const step = checkedStep({ tool: name, args })
			if (step != null) approvals.noteStep({ job, step, now: Date.now() })
		}
		if (turn.isCancelled) throw new Error('Turn stopped')
		const result = await tool.handler(args as never, {}).catch((e: unknown) => {
			if (turn.isCancelled) throw e
			return { isError: true, content: [{ type: 'text' as const, text: e instanceof Error ? e.message : String(e) }] }
		})
		return {
			success: !result.isError,
			contentItems: result.content.flatMap((part): object[] => {
				if (part.type === 'image') return [{ type: 'inputImage', imageUrl: `data:${part.mimeType};base64,${part.data}` }]
				if (part.type === 'text') return [{ type: 'inputText', text: part.text }]
				return []
			}),
		}
	}
	if (method === 'item/commandExecution/requestApproval' || method === 'item/fileChange/requestApproval') {
		const files = turn.files.get(String(params.itemId)) ?? []
		const detail = approvalDetail({ params, files })
		if (TRUST === 'readOnly') return { decision: 'decline' }
		const risky = riskyCodexAction({ params, files })
		if (TRUST === 'full' && !(isResuming && risky != null)) return { decision: 'accept' }
		// A task's answer counts for the rest of it: for a plain command, the task's other plain ones (approvals.ts).
		const kind = commandKind({ risky, text: detail, settings, isResuming })
		const approval = await approvals.approve({
			job,
			kind,
			isResuming,
			show: () => askCard({ ...codexCard({ kind, detail, isResuming, isTask: job != null }), ...asker }),
		})
		log({ msg: trustLine({ tool: method === 'item/fileChange/requestApproval' ? 'fileChange' : 'command', job, kind, approval }) })
		return { decision: approval.answer === 'allowed' ? 'accept' : 'decline' }
	}
	if (method === 'item/permissions/requestApproval') {
		// More file or network access for this turn: granted as asked, once you allow it. For this turn only: one Allow
		// "to finish this request" used to open it up for the rest of the session.
		const access = accessAsked({ permissions: params.permissions })
		const reason = params.reason ?? 'It needs more file or network access to finish this request.'
		const allowed =
			TRUST === 'full' ||
			(TRUST !== 'readOnly' &&
				(await askUser({
					question: 'Give ChatGPT more access?',
					detail: access == null ? reason : `It asks to ${access}. ${reason}`,
					...asker,
				})))
		if (!allowed) return { permissions: {}, scope: 'turn' }
		const granted: Record<string, unknown> = {}
		if (params.permissions?.network != null) granted.network = params.permissions.network
		if (params.permissions?.fileSystem != null) granted.fileSystem = params.permissions.fileSystem
		return { permissions: granted, scope: TRUST === 'full' ? 'session' : 'turn' }
	}
	if (method === 'mcpServer/elicitation/request') return elicitation({ params, asker })
	if (method === 'item/tool/requestUserInput') return userInput({ params, asker })
	throw new Error('This request is unavailable in Zen.')
}

/**
 * A tool asking before it acts: chiefly ChatGPT's Computer Use plugin ("use Google Chrome?"). It shows as the confirm
 * card in the notch (Full trust allows it straight away); Allow grants what it asks, preferring a lasting grant so the
 * same app isn't asked about every time.
 */
async function elicitation({ params, asker }: { params: any; asker: { job?: string } }) {
	const message = String(params.message ?? 'A tool wants your OK.')
	if (params.mode === 'url') {
		const isOpened = await openPageToContinue({ url: params.url, message })
		return { action: isOpened ? 'accept' : 'decline', content: null, _meta: null }
	}
	if (TRUST === 'readOnly') return { action: 'decline', content: null, _meta: null }
	const detail = elicitationDetail({ message, meta: params._meta })
	const allowed = TRUST === 'full' || (await askUser({ question: approvalQuestion({ message }), detail, ...asker }))
	if (!allowed) return { action: 'decline', content: null, _meta: null }
	return { action: 'accept', content: acceptContent({ schema: params.requestedSchema }), _meta: null }
}

/** Codex asking you a question mid-task (see `chosenAnswer`); on Read only, what would let a tool run isn't asked. */
async function userInput({ params, asker }: { params: any; asker: { job?: string } }) {
	const answers: Record<string, { answers: string[] }> = {}
	for (const question of params.questions ?? []) {
		const options: string[] = (question.options ?? []).map((o: any) => String(o.label ?? o.value ?? o))
		const isPermission = options.some((choice) => PERMITS.test(inWords({ choice })))
		const isAllowed =
			!(TRUST === 'readOnly' && isPermission) &&
			(await askUser({
				question: String(question.question ?? question.header ?? 'Continue?'),
				detail: options.join(' · '),
				...asker,
			}))
		const answer = chosenAnswer({ options, isAllowed })
		answers[question.id] = { answers: answer == null ? [] : [answer] }
	}
	return { answers }
}

/** What was wrong with a tool call's arguments, in words a model can fix the call from. */
export function invalidArguments({ tool, error }: { tool: string; error: z.ZodError }): string {
	return `${tool} wasn't run: its arguments were wrong.\n${z.prettifyError(error)}\nFix them and call it again.`
}

export type ServerInfo = { account: any; models: Model[] }
type Pending = { resolve: (value: any) => void; reject: (error: Error) => void }

/** A conversation listening to the server: its notifications and the requests Codex makes of it. */
export type Subscriber = {
	/** The thread it answers for: Codex's requests for that thread, and only those, come to it. */
	readonly threadId: string | undefined
	notification(msg: any): void
	request(msg: any): Promise<any>
	serverExited(): void
}

/**
 * Which conversation answers what Codex asks: the one that has the thread the request names. None if no conversation
 * has it (a stopped task's, or one naming no thread): it used to go to whichever had subscribed last, and with tasks on
 * threads of their own that let one conversation answer, and run Zen's tools, for another.
 */
export function requestOwner<S extends { readonly threadId: string | undefined }>({
	subscribers,
	params,
}: {
	subscribers: Iterable<S>
	params: any
}): S | null {
	const threadId = params?.threadId ?? params?.conversationId
	if (typeof threadId !== 'string' || threadId === '') return null
	return [...subscribers].find((s) => s.threadId === threadId) ?? null
}

/** A transient startup timeout in Codex's account/routing handshake that a retry on the live server can recover from. */
export function isTransientStartupError({ error }: { error: unknown }): boolean {
	return /\bworkspace routing discovery timed out\b/i.test(String(error))
}

/** Codex says no turn is active (either not yet activated after `turn/start`, or already completed). */
export function isNoActiveTurn({ error }: { error: unknown }): boolean {
	return /\bno active turn\b/i.test(String(error))
}

/** Waits after the server failed to start this many times in a row (0, 1, 2, 3 or more). */
const RESTART_DELAYS_MS = [0, 1000, 5000, 30_000]
const STARTUP_TIMEOUT_MS = 45_000
/** How long a process told to stop has before it's made to. */
const KILL_AFTER_MS = 2000

/**
 * One `codex app-server` (JSON-RPC over stdio) for the brain's lifetime. It starts with the brain, so a request
 * finds it ready: setting it up (initialize, the account, the model list) took 1.4 to 7 seconds on every turn when
 * each turn had its own process.
 */
class CodexServer {
	private child: ReturnType<typeof Bun.spawn> | null = null
	private pending = new Map<number, Pending>()
	private nextId = 0
	private starting: Promise<ServerInfo> | null = null
	private failures = 0
	private subscribers = new Set<Subscriber>()
	/** Goes up with every new process: a thread loaded in an older one must be resumed again. */
	generation = 0

	subscribe(subscriber: Subscriber): () => void {
		this.subscribers.add(subscriber)
		return () => this.subscribers.delete(subscriber)
	}

	/** The running server, started if it isn't. */
	ready(): Promise<ServerInfo> {
		if (this.starting != null) return this.starting
		const starting: Promise<ServerInfo> = this.launch().catch((error) => {
			if (this.starting === starting) this.starting = null // not the one that has taken its place
			throw error
		})
		this.starting = starting
		return starting
	}

	private async launch(): Promise<ServerInfo> {
		const delay = RESTART_DELAYS_MS[Math.min(this.failures, RESTART_DELAYS_MS.length - 1)]!
		if (delay > 0) await Bun.sleep(delay)
		const configText = await readFile(join(CODEX_HOME, 'config.toml'), 'utf8').catch(() => '')
		const startedAt = performance.now()
		const child = Bun.spawn(
			[
				...engineCommand({ path: CODEX_BINARY }),
				'app-server',
				'-c',
				'model_provider="openai"',
				'-c',
				'forced_login_method="chatgpt"',
				...zenOnlyOverrides({ configText }),
			],
			{ stdin: 'pipe', stdout: 'pipe', stderr: 'ignore' },
		)
		this.child = child
		this.generation += 1
		const lines = createInterface({ input: Readable.fromWeb(child.stdout as any), crlfDelay: Infinity })
		lines.on('line', (line) => this.receive({ line, child }))
		lines.once('close', () => this.exited({ child }))
		const timeout = setTimeout(() => this.stopped({ child }), STARTUP_TIMEOUT_MS)
		try {
			await this.rpc('initialize', {
				clientInfo: { name: 'pixelzen', title: 'PixelZen', version: '1' },
				capabilities: { experimentalApi: true },
			})
			this.notify('initialized')
			const info = await this.readServerInfo({ child })
			this.failures = 0
			log({ msg: `codex: app-server ready in ${Math.round(performance.now() - startedAt)} ms` })
			return info
		} catch (error) {
			this.failures += 1
			if (this.child === child) this.stopped({ child })
			throw error
		} finally {
			clearTimeout(timeout)
		}
	}

	/** Reads the account and model catalog once Codex is initialized; retries once on a transient routing timeout. */
	private async readServerInfo({ child }: { child: ReturnType<typeof Bun.spawn> }): Promise<ServerInfo> {
		const read = async (): Promise<ServerInfo> => {
			const [account, models] = await Promise.all([this.rpc('account/read', { refreshToken: false }), this.models()])
			return { account, models }
		}
		try {
			return await read()
		} catch (error) {
			if (!isTransientStartupError({ error }) || this.child !== child) throw error
			log({ msg: `codex: startup handshake timed out (${error}); retrying once` })
			return await read()
		}
	}

	private async models(): Promise<Model[]> {
		const models: Model[] = []
		let cursor: string | null = null
		do {
			const page: any = await this.rpc('model/list', { cursor, includeHidden: false })
			models.push(...(page?.data ?? []))
			cursor = page?.nextCursor ?? null
		} while (cursor)
		return models
	}

	rpc(method: string, params: object): Promise<any> {
		const child = this.child
		if (child == null) return Promise.reject(new Error('Codex stopped before the request finished.'))
		return new Promise((resolve, reject) => {
			const id = ++this.nextId
			this.pending.set(id, { resolve, reject })
			this.write({ child, msg: { method, params, id } })
		})
	}

	notify(method: string, params?: object) {
		if (this.child != null) this.write({ child: this.child, msg: params == null ? { method } : { method, params } })
	}

	private write({ child, msg }: { child: ReturnType<typeof Bun.spawn>; msg: object }) {
		try {
			const stdin = child.stdin as import('bun').FileSink
			stdin.write(JSON.stringify(msg) + '\n')
			stdin.flush()
		} catch (error) {
			log({ msg: `codex: write failed: ${error}` })
		}
	}

	private receive({ line, child }: { line: string; child: ReturnType<typeof Bun.spawn> }) {
		if (child !== this.child) return
		let msg: any
		try {
			msg = JSON.parse(line)
		} catch {
			return
		}
		if (msg.id != null && msg.method == null) {
			const waiter = this.pending.get(msg.id)
			this.pending.delete(msg.id)
			if (msg.error) waiter?.reject(new Error(msg.error.message ?? String(msg.error)))
			else waiter?.resolve(msg.result)
			return
		}
		if (msg.id != null) {
			void this.answer({ msg, child })
			return
		}
		for (const subscriber of this.subscribers) subscriber.notification(msg)
	}

	/** Codex asks something of Zen (a tool call, an approval): the conversation that owns the thread answers. */
	private async answer({ msg, child }: { msg: any; child: ReturnType<typeof Bun.spawn> }) {
		const owner = requestOwner({ subscribers: this.subscribers, params: msg.params })
		try {
			if (owner == null) {
				const thread = msg.params?.threadId ?? '(none)'
				log({ msg: `codex: ${msg.method} for thread ${thread}, which nothing in Zen has open: refused` })
				throw new Error('Nothing in Zen is waiting for this.')
			}
			const result = await owner.request(msg)
			if (child === this.child) this.write({ child, msg: { id: msg.id, result } })
		} catch (error) {
			if (child === this.child) {
				this.write({ child, msg: { id: msg.id, error: { code: -32603, message: String(error) } } })
			}
		}
	}

	private exited({ child }: { child: ReturnType<typeof Bun.spawn> }) {
		if (child !== this.child) return
		this.child = null
		this.starting = null
		const error = new Error('Codex stopped before the request finished.')
		for (const waiter of this.pending.values()) waiter.reject(error)
		this.pending.clear()
		log({ msg: 'codex: app-server stopped' })
		for (const subscriber of this.subscribers) subscriber.serverExited()
	}

	/** Stops the process; the next request starts a new one. Each reads Codex's login once, when it starts. */
	restart() {
		if (this.child != null) this.stopped({ child: this.child })
	}

	/** Done with this process, whether or not it goes when told: one that hung used to be waited for for good. */
	private stopped({ child }: { child: ReturnType<typeof Bun.spawn> }) {
		child.kill()
		const force = setTimeout(() => child.kill('SIGKILL'), KILL_AFTER_MS)
		void child.exited.finally(() => clearTimeout(force))
		this.exited({ child })
	}

	stop() {
		this.subscribers.clear()
		this.child?.kill()
	}
}

const server = new CodexServer()

/** The brain's one app-server: the conversation's thread and every task's run on it. */
export const codexServer: Pick<CodexServer, 'ready' | 'rpc' | 'subscribe' | 'restart' | 'generation'> = server

/** Codex's own copy of a conversation you deleted (its screenshots too), and its place in Codex's lists. */
export async function deleteCodexThread({ threadId }: { threadId: string }) {
	try {
		await server.ready()
		await server.rpc('thread/delete', { threadId })
		log({ msg: `codex: deleted thread ${threadId}` })
	} catch (error) {
		// One of Claude's, as a rule. An older Codex can't; the app deletes the transcript itself then.
		log({ msg: `codex: no copy of ${threadId} deleted: ${error}` })
	}
}

/** The brain is closing: Codex goes with it. */
export function stopCodexServer() {
	server.stop()
}

// MARK: The conversation

type Request = { text: string; seq: number }

/** One `turn/start` and what came of it. */
type Turn = {
	id: string | null
	/** The latest request it answers: the one that started it, or one added to it since. */
	seq: number
	/** What those asked. */
	asked: string[]
	reply: string
	done: PromiseWithResolvers<string>
	isCancelled: boolean
	hasStarted: boolean
	/** Codex announced this turn as active (`turn/started` or an item event). */
	hasServerStarted: boolean
	/** An early `turn/interrupt` arrived before Codex activated the turn; send it again once it starts. */
	needsInterrupt: boolean
	hasText: boolean
	/** Items Codex marked as commentary: not spoken, not the answer. */
	commentary: Set<string>
	/** Zen's screen tools ran: the screenshots now ride along in every later request until compacted. */
	usedScreen: boolean
	/** The files each file change of it touches, for the card that asks about it. */
	files: Map<string, FileChange[]>
	/** It handed the request to a task (start_task, message_task): its reply is only "on it", shown by the app. */
	hasDelegated: boolean
}

/** ChatGPT's screen tools; a turn that used them leaves screenshots in the thread. */
export const SCREEN_TOOLS = new Set(['screenshot', 'zoom', 'computer_batch', 'look_at_screen'])

/** The kinds of Codex item that are tool calls (a step, for a task). */
export const TOOL_ITEM_TYPES = new Set(['commandExecution', 'fileChange', 'dynamicToolCall', 'mcpToolCall', 'webSearch'])

/** The thread's task tools, run on the task board (task-board.ts) as on Claude. */
const runThreadTool: ThreadTool = ({ tool, args }) => callTaskTool({ tool, args, handlers: threadHandlers })
/**
 * Compact a quiet thread over this many tokens: small prompts answer faster (a 128K one took 14 s for one line).
 * A new thread is already ~27K (Codex's own instructions and tools), so this is about 30K of conversation.
 */
const COMPACT_MIN_TOKENS = 60_000
/** …or over this many when the last turn took screenshots, which only weigh on every later request. */
const COMPACT_AFTER_SCREEN_TOKENS = 45_000
/** How long the thread must be quiet first: soon enough that the next request finds it small. */
const COMPACT_AFTER_MS = 90_000
/** A big thread found on resume (launch, a settings change) is compacted this soon. */
const COMPACT_SOON_MS = 5000
const COMPACT_TIMEOUT_MS = 120_000
/**
 * Quiet this long, the prompt cache has likely gone cold: the next first word takes 4.5–10 s instead of ~2. When you
 * start talking after such a pause, a throwaway turn warms it while you speak, and is undone before your request.
 */
const CACHE_COLD_MS = 5 * 60_000
/** Your request waits at most this long for the warm-up to finish. */
const WARM_UP_WAIT_MS = 8000
const WARM_UP_TEXT = '(Warm-up from Zen, not from the user. Reply with just: ok)'
/** An interrupt that Codex doesn't confirm by then restarts the server. */
const INTERRUPT_TIMEOUT_MS = 4000
/** Backoff before retrying `turn/interrupt` when it raced ahead of `turn/started`. */
const NO_ACTIVE_TURN_RETRY_DELAYS_MS = [150, 350, 700]
/** Notifications that prove Codex's thread worker has activated the turn. */
const TURN_ACTIVE_METHODS = new Set(['turn/started', 'item/started', 'item/agentMessage/delta', 'item/completed'])

/** Warm the prompt cache only while the thread is still active (not past idle reset) and its cache has cooled. */
export function isWarmUpNeeded({
	lastActivityAt,
	cacheWarmAt,
	now = Date.now(),
}: {
	lastActivityAt: number
	cacheWarmAt: number
	now?: number
}): boolean {
	return now - lastActivityAt <= IDLE_CONVERSATION_MS && now - cacheWarmAt >= CACHE_COLD_MS
}

export class CodexConversation implements Subscriber {
	threadId: string | undefined
	private transcript?: CodexTranscript
	private model = ''
	/** The server generation the thread is loaded in (0: not loaded). */
	private loadedOn = 0
	private loading: Promise<void> | null = null
	private queue: Request[] = []
	/** The latest request taken up or queued: `idle` says everything up to it is done. */
	private latestSeq = 0
	/** The latest request there was, also while it's being added to a turn. */
	private givenSeq = 0
	/** Requests up to this one were stopped: one of them that comes back (it couldn't be added) isn't wanted any more. */
	private stoppedSeq = 0
	/** The request being worked on, from the moment it's taken off the queue. */
	private current: Request | null = null
	private busy = false
	private closed = false
	/** The request being worked on was stopped. */
	private cancelled = false
	private turn: Turn | null = null
	private readonly speech = new SentenceStream()
	/** How the current request's time splits between thinking and tools. */
	private readonly clock = new StepClock()
	/** Tokens the next request re-sends. */
	private contextTokens = 0
	private usedScreen = false
	private compactTimer: ReturnType<typeof setTimeout> | null = null
	private compacting: PromiseWithResolvers<void> | null = null
	/** The compaction's own turn, so a request can stop it (known once Codex starts it). */
	private compactingTurnId: string | null = null
	private compactionStarted: PromiseWithResolvers<void> | null = null
	private lastActivityAt = Date.now()
	/** When the server last read the whole thread (a turn or a compaction): its prompt cache is warm for a while. */
	private cacheWarmAt = Date.now()
	/** The latest exchanges, carried into a new conversation when this one goes quiet. */
	private recent: Exchange[] = []
	/** Sent ahead of the first request of a new conversation (carry-over.ts). */
	private carryOver: string | null = null
	/** Things Zen did on its own since the last request (quick commands), sent ahead of the next one. */
	private notes: string[] = []
	private readonly unsubscribe: () => void

	constructor() {
		this.unsubscribe = server.subscribe(this)
	}

	/** Picks up a ChatGPT thread from the Threads window. */
	continueThread({ threadId }: { threadId: string }) {
		this.dropWarmUp()
		this.threadId = threadId
		this.loadedOn = 0
		this.lastActivityAt = Date.now()
		this.cacheWarmAt = 0 // picked up after a while: its cache is cold, so the first request warms it
		this.carryOver = null
		this.transcript = new CodexTranscript(threadId)
		void this.transcript.register({ title: '', isNew: false })
	}

	addNote({ text }: { text: string }) {
		this.notes = [...this.notes, oneParagraph({ text })].slice(-5)
	}

	/** Starts the next request in a new thread, with this note ahead of it. */
	startOver({ note }: { note: string | null }) {
		this.dropWarmUp()
		this.threadId = undefined
		this.transcript = undefined
		this.loadedOn = 0
		this.contextTokens = 0
		this.carryOver = note
	}

	/** Gets the server (and the thread) ready now, so the first request only has to start its turn. */
	prewarm() {
		void server
			.ready()
			.then((info) => (this.threadId == null ? undefined : this.loadThread({ info })))
			.catch((error) => log({ msg: `codex: warm-up failed: ${error}` }))
	}

	say(request: Request) {
		this.latestSeq = Math.max(this.latestSeq, request.seq)
		this.givenSeq = Math.max(this.givenSeq, request.seq)
		this.queue.push(request)
		if (!this.busy) void this.drain()
	}

	/** More for the request being worked on: added to its turn, or a new request if none is running. */
	steer(request: Request) {
		const turn = this.turn
		if (turn == null || turn.id == null || turn.isCancelled || this.threadId == null) return this.say(request)
		this.givenSeq = Math.max(this.givenSeq, request.seq)
		server
			.rpc('turn/steer', { threadId: this.threadId, input: [{ type: 'text', text: [...(hasGuide ? requestGuide(request.text) : []), request.text].join('\n\n') }], expectedTurnId: turn.id })
			.then(
				() => this.steered({ turn, request }),
				(error) => {
					// Stopped meanwhile: it isn't wanted any more. It used to be started as a new request then.
					if (this.closed || request.seq <= this.stoppedSeq) return
					log({ msg: `codex: steer failed (${error}); sending it as a new request` })
					this.say(request)
				},
			)
	}

	/** The turn took it: what it says from here on answers this request too, and goes by its number. */
	private steered({ turn, request }: { turn: Turn; request: Request }) {
		log({ msg: `codex: steered turn ${turn.id}` })
		void this.transcript?.user({ text: request.text })
		turn.seq = request.seq
		turn.asked.push(request.text)
		turn.hasText = false
		this.latestSeq = Math.max(this.latestSeq, request.seq)
		if (this.closed) return
		if (this.turn === turn) emit({ type: 'started', seq: turn.seq })
		else if (!this.busy) emit({ type: 'idle', seq: this.latestSeq }) // it ended just then
	}

	private async drain() {
		this.busy = true
		this.cancelCompact()
		while (!this.closed && this.queue.length) {
			const request = this.queue.shift()!
			this.current = request
			this.cancelled = false
			this.leaveIfIdle()
			try {
				const reply = await this.run({ request })
				if (!this.closed && !this.cancelled) {
					const text = reply || 'Done.'
					const unspoken = this.speech.hasGiven ? { unspoken: this.speech.unspoken({ result: text }) } : {}
					const delegated = this.turn?.hasDelegated ? { isDelegated: true } : {}
					emit({ type: 'result', text, isError: false, seq: this.turn?.seq ?? request.seq, ...delegated, ...unspoken })
					void this.transcript?.reply({ text, model: this.model })
					const asked = (this.turn?.asked ?? [request.text]).map((text) => spoken({ text }) || text)
					this.remember({ request: asked.join(' '), reply: text })
				}
			} catch (error) {
				if (!this.closed && !this.cancelled) {
					const text = friendlyError({ text: String(error) })
					emit({ type: 'result', text, isError: true, seq: this.turn?.seq ?? request.seq })
				}
				// Turned away in the middle of a turn: the next request's process reads the login as it is by then.
				if (this.turn != null && needsSignIn({ text: String(error) })) server.restart()
			}
			const steps = this.clock.summary()
			if (steps != null) log({ msg: steps })
			if (this.turn?.usedScreen) this.usedScreen = true
			this.turn = null
			this.current = null
			this.lastActivityAt = Date.now()
			this.cacheWarmAt = Date.now()
			if (this.cancelled && !this.closed) emit({ type: 'result', text: '', isError: false, isInterrupted: true })
		}
		this.busy = false
		if (!this.closed) {
			emit({ type: 'idle', seq: this.latestSeq })
			releaseScreen({ job: null }) // your turn is over: a task that waits for the mouse and keyboard has them
			this.armCompact()
		}
	}

	/** Quiet for IDLE_CONVERSATION_MS: the next request starts a new thread, carrying how this one ended. */
	private leaveIfIdle() {
		if (this.threadId == null || Date.now() - this.lastActivityAt <= IDLE_CONVERSATION_MS) return
		log({ msg: `codex: thread ${this.threadId} idle, starting a new conversation` })
		this.startOver({ note: carryOverNote({ exchanges: this.recent }) })
	}

	private remember(exchange: Exchange) {
		this.recent = [...this.recent, exchange].slice(-CARRIED_EXCHANGES)
	}

	private async run({ request }: { request: Request }): Promise<string> {
		let info = await server.ready()
		// Signed in since it started? Every request after you'd signed in was still told to, until Zen was reopened.
		if (!isSignedIn({ info })) {
			server.restart()
			info = await server.ready()
		}
		if (!isSignedIn({ info })) throw new Error(SIGN_IN)
		// A compaction still running gives way: the thread takes one turn at a time, and you don't wait for it.
		await this.stopCompacting()
		await this.finishWarmUp()
		await this.loadThread({ info })
		if (this.closed || this.cancelled) throw new Error('Stopped')
		// Started by this request, or just before it (at launch, or replacing a thread with older tools).
		const isNew = this.isFreshThread
		this.isFreshThread = false
		const ahead = [...(isNew && this.carryOver != null ? [this.carryOver] : []), ...this.notes]
		this.carryOver = null
		this.notes = []
		const text = [...ahead, ...(hasGuide ? requestGuide(request.text) : []), request.text].join('\n\n')
		if (this.transcript?.threadId !== this.threadId) this.transcript = new CodexTranscript(this.threadId!)
		await this.transcript!.register({ title: spoken({ text: request.text }) || request.text, isNew })
		await this.transcript!.user({ text: request.text })
		const turn: Turn = {
			id: null,
			seq: request.seq,
			asked: [request.text],
			reply: '',
			done: Promise.withResolvers<string>(),
			isCancelled: false,
			hasStarted: false,
			hasServerStarted: false,
			needsInterrupt: false,
			hasText: false,
			commentary: new Set(),
			usedScreen: false,
			files: new Map(),
			hasDelegated: false,
		}
		void turn.done.promise.catch(() => {})
		this.turn = turn
		this.speech.reset()
		this.clock.start()
		const effort = this.effort({ info, text: request.text })
		log({ msg: `ChatGPT via Codex · ${this.model} · ${info.account.account.planType}${effort == null ? '' : ` · ${effort}`}` })
		const started = await server.rpc('turn/start', {
			threadId: this.threadId,
			input: [{ type: 'text', text }],
			...(effort == null ? {} : { effort }),
		})
		turn.id = started?.turn?.id ?? null
		if (!turn.hasStarted) {
			turn.hasStarted = true
			emit({ type: 'started', seq: turn.seq })
		}
		if (this.cancelled) {
			turn.isCancelled = true
			void this.stopTurn({ turn })
			if (this.closed) turn.done.reject(new Error('Closed')) // closed while it started: nothing hears its end
		}
		return turn.done.promise
	}

	/** The quick lane: chat and short questions at low effort; everything else at the effort set in Settings. */
	private effort({ info, text }: { info: ServerInfo; text: string }): string | undefined {
		const chosen = modelChoice(info.models, CODEX_MODEL, CODEX_MODEL ? CODEX_EFFORT : undefined)
		if (!isQuickRequest({ text })) return chosen.effort
		return modelChoice(info.models, chosen.model, 'low').effort ?? chosen.effort
	}

	/** Resumes (or starts) the thread in the current server, once. */
	private loadThread({ info }: { info: ServerInfo }): Promise<void> {
		if (this.threadId != null && this.loadedOn === server.generation) return Promise.resolve()
		this.loading ??= this.load({ info }).finally(() => {
			this.loading = null
		})
		return this.loading
	}

	/** The loaded thread was just started and has had no request yet. */
	private isFreshThread = false

	private async load({ info }: { info: ServerInfo }) {
		if (this.threadId != null && !(await hasCurrentTools({ threadId: this.threadId }))) {
			log({ msg: `codex: thread ${this.threadId} has older tools; starting a new one that has Zen's current ones` })
			const note = carryOverNote({ exchanges: await recentExchanges({ sessionId: this.threadId }) })
			this.startOver({ note: this.carryOver ?? note })
		}
		const chosen = modelChoice(info.models, CODEX_MODEL, CODEX_MODEL ? CODEX_EFFORT : undefined)
		const generation = server.generation
		const config = {
			model: chosen.model,
			modelProvider: 'openai',
			cwd: process.env.ZEN_CWD ?? WORKSPACE_DIR,
			approvalPolicy: TRUST === 'askForRisky' ? 'untrusted' : 'never',
			approvalsReviewer: 'user',
			sandbox: TRUST === 'full' ? 'danger-full-access' : 'read-only',
			developerInstructions:
				zenInstructions({ prompt: ZEN_PROMPT }) +
				(hasGuide ? guidePrompt() : '') +
				(await answerStylePrompt()) +
				CODEX_TOOLS_PROMPT +
				TASKS_PROMPT +
				(await memoryPrompt()),
		}
		const startedAt = performance.now()
		const thread =
			this.threadId != null
				? await server.rpc('thread/resume', { ...config, threadId: this.threadId, excludeTurns: true })
				: await server.rpc('thread/start', { ...config, dynamicTools })
		const isStarted = this.threadId == null
		this.threadId = thread?.thread?.id ?? this.threadId
		this.model = thread?.model ?? chosen.model ?? ''
		this.loadedOn = generation
		if (isStarted && this.threadId != null) {
			this.isFreshThread = true
			await recordTools({ threadId: this.threadId })
		}
		// A resumed thread's size is in its rollout: a big one is compacted now, before the next request pays for it.
		const path = thread?.thread?.path
		if (this.contextTokens === 0 && typeof path === 'string') this.contextTokens = await lastContextTokens({ path })
		log({
			msg: `codex: thread ${this.threadId} ready in ${Math.round(performance.now() - startedAt)} ms (${this.contextTokens} tokens)`,
		})
		if (!this.busy) this.armCompact({ afterMs: COMPACT_SOON_MS })
	}

	// MARK: From the server

	notification(msg: any) {
		const params = msg.params ?? {}
		if (params.threadId != null && params.threadId !== this.threadId) return
		if (msg.method === 'thread/tokenUsage/updated') {
			const last = params.tokenUsage?.last
			if (last != null) this.contextTokens = (last.inputTokens ?? 0) + (last.outputTokens ?? 0)
			return
		}
		const eventTurnId = params.turnId ?? params.turn?.id ?? null
		// The warm-up's events are its own: nothing of it is said or shown.
		if (this.warming != null && (this.turn == null || eventTurnId === this.warming.turnId)) {
			if (msg.method === 'turn/started' && this.warming.turnId == null) this.warming.turnId = eventTurnId
			if (msg.method === 'turn/completed') this.warming.done.resolve()
			return
		}
		// Nor those of a warm-up that was stopped: they may come once your turn is under way.
		if (eventTurnId != null && this.strayTurnIds.has(eventTurnId)) {
			if (msg.method === 'turn/completed') this.strayTurnIds.delete(eventTurnId)
			return
		}
		// Compaction runs as a turn of its own: its events are its own while no request's turn is running.
		if (this.compacting != null && (this.turn == null || eventTurnId === this.compactingTurnId)) {
			if (msg.method === 'turn/started') {
				this.compactingTurnId = eventTurnId
				this.compactionStarted?.resolve()
			}
			if (msg.method === 'turn/completed') this.compacting.resolve()
			return
		}
		const turn = this.turn
		if (turn == null) return
		if (eventTurnId != null && turn.id != null && eventTurnId !== turn.id) return
		if (TURN_ACTIVE_METHODS.has(msg.method) && !turn.hasServerStarted) {
			turn.hasServerStarted = true
			if (turn.needsInterrupt) {
				turn.needsInterrupt = false
				void this.sendInterrupt({ turn })
			}
		}
		const item = params.item
		switch (msg.method) {
			case 'turn/started':
				if (!turn.hasStarted) {
					turn.hasStarted = true
					emit({ type: 'started', seq: turn.seq })
				}
				return
			case 'item/started':
				if (item?.type === 'agentMessage' && item.phase === 'commentary') turn.commentary.add(String(item.id))
				if (item?.type === 'fileChange' && Array.isArray(item.changes)) {
					turn.files.set(String(item.id), fileChanges({ changes: item.changes }))
				}
				if (TOOL_ITEM_TYPES.has(item?.type)) {
					this.speech.toolStarted()
					// Handed to a task: the reply is only "on it", shown by the app.
					if (item.type === 'dynamicToolCall' && TASK_HANDOFF_TOOLS.some((name) => name === item.tool)) {
						this.speech.hold()
						turn.hasDelegated = true
					}
					this.clock.toolStarted({ id: String(item.id ?? ''), name: String(item.tool ?? item.type) })
					// ChatGPT's own Computer Use plugin operating the screen: the app shows its glow, as for Zen's tools.
					if (item.type === 'mcpToolCall' && /computer|cua/i.test(String(item.server ?? ''))) {
						emit({ type: 'screen', reason: 'Using your screen' })
					}
					if (item.type === 'dynamicToolCall' && SCREEN_TOOLS.has(String(item.tool))) turn.usedScreen = true
					const { name, input, summary } = codexToolEvent({ item })
					emit({ type: 'tool', name, summary })
					void this.transcript?.toolStarted({ id: String(item.id ?? crypto.randomUUID()), name, input })
				}
				return
			case 'item/agentMessage/delta': {
				if (!turn.hasText) {
					turn.hasText = true
					emit({ type: 'firstText', seq: turn.seq })
				}
				if (turn.isCancelled || turn.commentary.has(String(params.itemId))) return
				for (const sentence of this.speech.push({ text: String(params.delta ?? '') })) {
					emit({ type: 'speak', text: sentence, seq: turn.seq })
				}
				return
			}
			case 'item/completed':
				if (item?.type === 'agentMessage' && item.phase !== 'commentary') turn.reply = String(item.text ?? '')
				if (TOOL_ITEM_TYPES.has(item?.type)) {
					this.clock.toolFinished({ id: String(item.id ?? '') })
					const output = String(item.aggregatedOutput ?? item.result ?? item.status ?? '')
					const isError = item.status === 'failed' || item.status === 'declined'
					void this.transcript?.toolFinished({ id: String(item.id ?? ''), output, isError })
				}
				return
			case 'turn/completed': {
				const status = params.turn?.status
				if (status === 'completed' || status === 'interrupted') turn.done.resolve(turn.reply)
				else turn.done.reject(new Error(params.turn?.error?.message ?? String(status)))
				return
			}
		}
	}

	serverExited() {
		this.warming?.done.resolve()
		this.warming = null
		this.turn?.done.reject(new Error('Codex stopped before the request finished.'))
		this.compacting?.resolve()
	}

	async request(msg: any): Promise<any> {
		const turn = this.turn
		if (turn == null || turn.isCancelled) throw new Error('Turn stopped')
		return answerRequest({ msg, turn, job: null, tools: nativeTools, isResuming: false, threadTool: runThreadTool })
	}

	// MARK: Compaction

	/** Once the thread has been quiet a while, compact it if it's grown: the next request then answers faster. */
	private armCompact({ afterMs = COMPACT_AFTER_MS }: { afterMs?: number } = {}) {
		this.cancelCompact()
		const threshold = this.usedScreen ? COMPACT_AFTER_SCREEN_TOKENS : COMPACT_MIN_TOKENS
		if (this.threadId == null || this.contextTokens < threshold) return
		this.compactTimer = setTimeout(() => void this.compact(), afterMs)
	}

	private cancelCompact() {
		if (this.compactTimer != null) clearTimeout(this.compactTimer)
		this.compactTimer = null
	}

	private async compact() {
		this.compactTimer = null
		if (this.busy || this.closed || this.threadId == null || this.compacting != null || this.warming != null) return
		const before = this.contextTokens
		log({ msg: `codex: compacting thread ${this.threadId} (${before} tokens${this.usedScreen ? ', screenshots' : ''})` })
		const compacting = Promise.withResolvers<void>()
		this.compacting = compacting
		this.compactingTurnId = null
		this.compactionStarted = Promise.withResolvers<void>()
		const startedAt = performance.now()
		const timeout = setTimeout(() => compacting.resolve(), COMPACT_TIMEOUT_MS)
		try {
			await server.rpc('thread/compact/start', { threadId: this.threadId })
			await compacting.promise
			if (this.isCompactionStopped) {
				log({ msg: 'codex: compaction gave way to a request; it runs again once the thread is quiet' })
			} else {
				this.usedScreen = false
				// Its size is only known from the next request; until then, nothing to compact.
				this.contextTokens = 0
				this.cacheWarmAt = Date.now() // compacting warmed the cache
				log({ msg: `codex: compacted ${before} tokens in ${Math.round((performance.now() - startedAt) / 1000)} s` })
			}
		} catch (error) {
			log({ msg: `codex: compaction failed: ${error}` })
		} finally {
			clearTimeout(timeout)
			this.compacting = null
			this.compactingTurnId = null
			this.compactionStarted = null
			this.isCompactionStopped = false
		}
	}

	private isCompactionStopped = false

	// MARK: Warming up

	/** A warm-up turn in flight (or done, waiting to be undone). */
	private warming: { threadId: string; turnId: string | null; done: PromiseWithResolvers<void> } | null = null
	/** Warm-ups a request stopped waiting for: whatever they still send is theirs, never a request's. */
	private strayTurnIds = new Set<string>()

	/** You're about to talk after a quiet spell: a throwaway turn warms the prompt cache while you speak. */
	warmUp() {
		if (this.threadId == null || this.busy || this.warming != null || this.compacting != null) return
		if (!isWarmUpNeeded({ lastActivityAt: this.lastActivityAt, cacheWarmAt: this.cacheWarmAt })) return
		const threadId = this.threadId
		const warming = { threadId, turnId: null as string | null, done: Promise.withResolvers<void>() }
		this.warming = warming
		void (async () => {
			try {
				const info = await server.ready()
				if (this.warming !== warming || this.threadId !== threadId) return
				await this.loadThread({ info })
				if (this.warming !== warming || this.threadId !== threadId) return
				const started = await server.rpc('turn/start', {
					threadId,
					input: [{ type: 'text', text: WARM_UP_TEXT }],
					effort: 'low',
				})
				warming.turnId = started?.turn?.id ?? null
				// Your request stopped waiting (or left the thread) before Codex even named it: it's stopped, and set aside.
				if (this.warming !== warming && warming.turnId != null) {
					this.strayTurnIds.add(warming.turnId)
					await this.stopWarmUp({ threadId, turnId: warming.turnId })
					return
				}
				log({ msg: 'codex: warming the cache while you talk' })
			} catch (error) {
				log({ msg: `codex: warm-up failed: ${error}` })
				warming.done.resolve()
			}
		})()
	}

	/** Gives up on a warm-up whose thread we're leaving, without blocking the new thread. */
	private dropWarmUp() {
		const warming = this.warming
		if (warming == null) return
		this.warming = null
		warming.done.resolve()
		if (warming.turnId != null) {
			this.strayTurnIds.add(warming.turnId)
			void this.stopWarmUp({ threadId: warming.threadId, turnId: warming.turnId })
		}
	}

	/**
	 * Before your request: the warm-up finishes (it's quick once started) and is taken out of the thread. On a cold
	 * cache it can outlast your request's wait (4.5–10 s to a first word): it's stopped then, like a compaction. It
	 * used to be left running beside your request, undone while still going, its "ok" no longer set aside.
	 */
	private async finishWarmUp() {
		const warming = this.warming
		if (warming == null) return
		if (warming.threadId !== this.threadId) {
			this.dropWarmUp()
			return
		}
		const isDone = await Promise.race([
			warming.done.promise.then(() => true),
			Bun.sleep(WARM_UP_WAIT_MS).then(() => false),
		])
		if (!isDone && warming.turnId != null && this.threadId != null) {
			const isStopping = await this.stopWarmUp({ threadId: this.threadId, turnId: warming.turnId })
			// It ends at once when stopped; one that won't stop is waited for, at most a few seconds, then set aside.
			const hasStopped =
				!isStopping ||
				(await Promise.race([
					warming.done.promise.then(() => true),
					Bun.sleep(INTERRUPT_TIMEOUT_MS).then(() => false),
				]))
			if (!hasStopped) this.strayTurnIds.add(warming.turnId)
		}
		this.warming = null
		if (warming.turnId == null || this.threadId == null) return
		await server
			.rpc('thread/revert', { threadId: this.threadId, beforeTurnId: warming.turnId })
			.catch((error) => log({ msg: `codex: couldn't undo the warm-up: ${error}` }))
	}

	private async stopWarmUp({ threadId, turnId }: { threadId: string; turnId: string }): Promise<boolean> {
		log({ msg: 'codex: the warm-up is still going; stopping it' })
		try {
			await server.rpc('turn/interrupt', { threadId, turnId })
			return true
		} catch (error) {
			if (isNoActiveTurn({ error })) return false
			log({ msg: `codex: couldn't stop the warm-up: ${error}` })
			return true
		}
	}

	/** A request came in: a compaction in progress is stopped (it's tried again later) rather than waited for. */
	private async stopCompacting() {
		this.cancelCompact()
		const compacting = this.compacting
		if (compacting == null) return
		this.isCompactionStopped = true
		// Just asked for: Codex names its turn in a moment.
		if (this.compactingTurnId == null) await Promise.race([this.compactionStarted?.promise, Bun.sleep(1500)])
		const turnId = this.compactingTurnId
		if (turnId != null) {
			await server.rpc('turn/interrupt', { threadId: this.threadId, turnId }).catch((error) => {
				if (isNoActiveTurn({ error })) {
					compacting.resolve()
					return
				}
				log({ msg: `codex: couldn't stop the compaction: ${error}` })
			})
		}
		// It ends at once when stopped; a compaction that won't stop is waited for, at most a few seconds.
		await Promise.race([compacting.promise, Bun.sleep(4000)])
	}

	// MARK: Stopping

	/** Stops what's being worked on and what waits behind it (`upTo`: only up to that request). */
	interrupt({ upTo = Infinity }: { upTo?: number } = {}) {
		this.stoppedSeq = Math.max(this.stoppedSeq, Math.min(upTo, this.givenSeq))
		this.queue = this.queue.filter((r) => r.seq > upTo)
		if (!this.busy || (this.current?.seq ?? 0) > upTo) return
		this.cancelled = true
		const turn = this.turn
		if (turn == null || turn.isCancelled) return // still setting up: `run` stops before starting the turn
		turn.isCancelled = true
		void this.stopTurn({ turn })
	}

	private async stopTurn({ turn }: { turn: Turn }) {
		if (turn.id == null) return // `run` stops it once Codex names the turn
		const fallback = setTimeout(() => {
			// Closed, this conversation no longer hears how its turn ended; the server is the next one's now.
			if (this.turn !== turn || this.closed) return
			log({ msg: 'codex: the interrupt went unanswered; restarting Codex' })
			server.restart()
		}, INTERRUPT_TIMEOUT_MS)
		void turn.done.promise.catch(() => {}).finally(() => clearTimeout(fallback))
		await this.sendInterrupt({ turn })
	}

	private async sendInterrupt({ turn, retry = 0 }: { turn: Turn; retry?: number }) {
		if (turn.id == null || this.threadId == null) return
		if (retry > 0 && (this.turn !== turn || this.closed)) return
		try {
			await server.rpc('turn/interrupt', { threadId: this.threadId, turnId: turn.id })
		} catch (error) {
			if (this.turn !== turn || this.closed) return
			if (isNoActiveTurn({ error })) {
				// Codex answers `turn/start` before its thread worker activates the turn (`turn/started`, 1–400 ms
				// later on 0.172): an interrupt in between is refused and the turn runs on. It's sent again when
				// `turn/started` arrives, and tried a few times meanwhile. A turn Codex never said it started is never
				// counted as over: if nothing comes, INTERRUPT_TIMEOUT_MS restarts Codex, so no turn runs on unseen.
				if (!turn.hasServerStarted) {
					turn.needsInterrupt = true
					if (retry < NO_ACTIVE_TURN_RETRY_DELAYS_MS.length) {
						const delay = NO_ACTIVE_TURN_RETRY_DELAYS_MS[retry]!
						setTimeout(() => {
							if (this.turn !== turn || this.closed || !turn.needsInterrupt) return
							turn.needsInterrupt = false
							void this.sendInterrupt({ turn, retry: retry + 1 })
						}, delay)
					}
					return
				}
				// Started, and now nothing is active: it just ended. Its `turn/completed` is on the way; settle if not.
				setTimeout(() => {
					if (this.turn === turn && !this.closed) turn.done.resolve(turn.reply)
				}, 100)
				return
			}
			log({ msg: `codex: interrupt failed: ${error}` })
		}
	}

	/**
	 * A new conversation replaces this one on the same server. Its stopped turn is settled here: unsubscribed, it
	 * never hears `turn/completed`, so `drain` waited forever, and 4 s later the interrupt's fallback restarted the
	 * server under the new conversation, failing the request you'd just made.
	 */
	close() {
		this.closed = true
		endConfirms({ job: null }) // nothing is left to allow
		this.dropWarmUp()
		this.cancelCompact()
		this.interrupt()
		this.unsubscribe()
		this.turn?.done.reject(new Error('Closed'))
	}
}
