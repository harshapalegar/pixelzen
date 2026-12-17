// Tasks: named sessions the thread starts for real work, on the engine it runs on (a Claude Agent SDK session, or a
// ChatGPT thread on Codex). Each runs on its own from a brief Zen writes, reports its result, and can be messaged again
// later (by voice through Zen, or from the Threads window), resuming its session if it had finished. The thread gets
// these as tools; task-board.ts runs them.

import { tool } from '@anthropic-ai/claude-agent-sdk'
import { readFile, realpath, rename, rm, stat, writeFile } from 'node:fs/promises'
import { homedir } from 'node:os'
import { basename, win32 } from 'node:path'
import { z } from 'zod'
import { TASKS_FILE } from './constants'
import { appendLines } from './files'
import { focusedField, type ListedControl, listedControl } from './listed-controls'
import { PLATFORM, type Platform } from './platform'
import { emit, log } from './protocol'
import { cut } from './utils'

// MARK: Records
//
// ~/.pixelzen/tasks.jsonl is append-only, one JSON object per line, written by the brain (and by the app, for a deleted
// task). Four kinds of line, told apart by their fields:
//   record   {taskId, name, sessionId, threadId, at, brief?, engine?}
//                                                       which session a task is (again when its session changes), what
//                                                       it was asked to do, so a cut-off task can be carried on, and the
//                                                       engine it runs on (none: Claude, as every task before 1.0.20)
//   state    {taskId, state, at, step?, error?}        where it is, saved every time that changes
//   step     {taskId, step, tool, summary, at}         a step it finished (a tool call that came back)
//   deleted  {taskId, isDeleted: true, at}             gone with its thread: the lines before it no longer count
// Any other line (one cut short, or a kind from a newer PixelZen) is skipped, so every version loads every file.

/**
 * Where a task is. `unknown` is a task from before states were saved (or a state from a newer PixelZen): it may have
 * finished or not, and it no longer says "Done" either way.
 */
export type TaskState =
	| 'queued'
	| 'running'
	| 'waiting'
	| 'paused'
	| 'interrupted'
	| 'stopped'
	| 'failed'
	| 'done'
	| 'unknown'

const TASK_STATES: readonly string[] = [
	'queued',
	'running',
	'waiting',
	'paused',
	'interrupted',
	'stopped',
	'failed',
	'done',
	'unknown',
] satisfies TaskState[]

/** States only a running brain keeps a task in: a task found in one at launch lost its brain on the way. */
const CUT_OFF_STATES: readonly TaskState[] = ['queued', 'running', 'waiting']

/** Steps kept per task when the file is compacted (and in memory). */
export const KEPT_STEPS = 50
/** Past this the file is compacted as the brain starts. */
export const COMPACT_AFTER_BYTES = 1_000_000
/** A brief longer than this is saved cut short (the session's own transcript has all of it). */
export const KEPT_BRIEF_CHARACTERS = 2000
/** The latest steps the note that carries on a cut-off task lists. */
export const RESUME_STEPS = 15

/** The engines a task can run on. A record may name one a newer PixelZen knows: such a task runs on neither. */
export type TaskEngine = 'claude' | 'chatgpt'

/** The engine a record names: missing from those written before 1.0.20, which all ran on Claude. */
export const DEFAULT_TASK_ENGINE = 'claude'

/**
 * One line of ~/.pixelzen/tasks.jsonl: which session a task is (a Codex thread for a ChatGPT task), which thread
 * started it, what it was asked to do (`brief`) and the engine it runs on (`engine`); both are missing from records
 * written before 1.0.20.
 */
export type TaskRecord = {
	taskId: string
	name: string
	sessionId: string
	threadId: string | null
	at: string
	brief?: string
	engine?: string
}

/** A step a task finished: the tool it called and what with (as the app's activity line shows it). */
export type TaskStep = { step: number; tool: string; summary: string; at: string }

/** Everything the file says about one task. */
export type TaskEntry = {
	/** Its latest record: name, session and thread. */
	record: TaskRecord
	/** When its first record was written: when it started. */
	startedAt: string
	state: TaskState
	/** When it got there (null: no state saved). */
	stateAt: string | null
	/** What went wrong, for a failed one. */
	error: string | null
	/** The steps it finished, the last {@link KEPT_STEPS}. */
	steps: TaskStep[]
	/** How many steps it finished in all: the last step's number. */
	stepCount: number
	/** What it was asked to do, from the latest record that says (null: none does). */
	brief: string | null
	/** The engine it runs on, from the latest record that says ({@link DEFAULT_TASK_ENGINE} if none does). */
	engine: string
	/** This launch found it cut off and marked it interrupted (it was queued, running or waiting). */
	wasCutOff: boolean
}

const RecordSchema = z.object({
	taskId: z.string(),
	name: z.string(),
	sessionId: z.string(),
	threadId: z.string().nullable(),
	at: z.string(),
	brief: z.string().optional(),
	engine: z.string().optional(),
})
const StateSchema = z.object({
	taskId: z.string(),
	state: z.string(),
	at: z.string(),
	step: z.number().optional(),
	error: z.string().optional(),
})
const StepSchema = z.object({
	taskId: z.string(),
	step: z.number(),
	at: z.string(),
	tool: z.string().optional(),
	summary: z.string().optional(),
})
/** A task deleted with its thread (the app appends these): earlier lines for it no longer count. */
const DeletedSchema = z.object({ taskId: z.string(), isDeleted: z.literal(true) })

type Line =
	| { kind: 'record'; record: TaskRecord }
	| { kind: 'state'; taskId: string; state: TaskState; at: string; error: string | null }
	| { kind: 'step'; taskId: string; step: TaskStep }
	| { kind: 'deleted'; taskId: string }
	/** Valid JSON of a kind this version doesn't know: skipped, and kept when the file is compacted. */
	| { kind: 'other' }
	/** Not JSON: a line cut short by a crash or a full disk. */
	| { kind: 'broken' }

function parseLine({ line }: { line: string }): Line {
	let json: unknown
	try {
		json = JSON.parse(line)
	} catch {
		return { kind: 'broken' }
	}
	const deleted = DeletedSchema.safeParse(json)
	if (deleted.success) return { kind: 'deleted', taskId: deleted.data.taskId }
	const record = RecordSchema.safeParse(json)
	if (record.success) return { kind: 'record', record: record.data }
	const state = StateSchema.safeParse(json)
	if (state.success) {
		const value = TASK_STATES.includes(state.data.state) ? (state.data.state as TaskState) : 'unknown'
		return { kind: 'state', taskId: state.data.taskId, state: value, at: state.data.at, error: state.data.error ?? null }
	}
	const step = StepSchema.safeParse(json)
	if (step.success) {
		const { taskId, step: number, at, tool, summary } = step.data
		return { kind: 'step', taskId, step: { step: number, tool: tool ?? '', summary: summary ?? '', at } }
	}
	return { kind: 'other' }
}

/**
 * One entry per task the file holds and hasn't deleted, in the order they started. A state or step for a task with no
 * record yet is ignored: the brain always writes the record first.
 */
export function foldTaskLines({ text }: { text: string }): TaskEntry[] {
	const entries = new Map<string, TaskEntry>()
	for (const line of text.split('\n')) {
		if (line.trim() === '') continue
		const parsed = parseLine({ line })
		switch (parsed.kind) {
			case 'deleted':
				entries.delete(parsed.taskId)
				break
			case 'record': {
				const entry = entries.get(parsed.record.taskId)
				if (entry == null) {
					entries.set(parsed.record.taskId, {
						record: parsed.record,
						startedAt: parsed.record.at,
						state: 'unknown',
						stateAt: null,
						error: null,
						steps: [],
						stepCount: 0,
						brief: parsed.record.brief ?? null,
						engine: parsed.record.engine ?? DEFAULT_TASK_ENGINE,
						wasCutOff: false,
					})
				} else {
					entry.record = parsed.record
					entry.brief = parsed.record.brief ?? entry.brief
					entry.engine = parsed.record.engine ?? entry.engine
				}
				break
			}
			case 'state': {
				const entry = entries.get(parsed.taskId)
				if (entry == null) break
				entry.state = parsed.state
				entry.stateAt = parsed.at
				entry.error = parsed.error
				break
			}
			case 'step': {
				const entry = entries.get(parsed.taskId)
				if (entry == null) break
				entry.steps.push(parsed.step)
				if (entry.steps.length > KEPT_STEPS) entry.steps.shift()
				entry.stepCount = parsed.step.step // they're numbered as they finish
				break
			}
			case 'other':
			case 'broken':
				break
		}
	}
	return [...entries.values()]
}

/**
 * The file with only the lines that still count: per task its first and latest record, its latest state and its last
 * {@link KEPT_STEPS} steps; every deleted line; every line of a kind this version doesn't know. Lines keep their order,
 * so it folds to the same tasks. Null when nothing would go.
 */
export function compactTaskLines({ text }: { text: string }): string | null {
	const lines = text.split('\n').filter((line) => line.trim() !== '')
	type Kept = { firstRecord: number; lastRecord: number; lastState: number | null; steps: number[] }
	const tasks = new Map<string, Kept>()
	const always: number[] = []
	lines.forEach((line, i) => {
		const parsed = parseLine({ line })
		switch (parsed.kind) {
			case 'deleted':
				tasks.delete(parsed.taskId)
				always.push(i)
				break
			case 'record': {
				const kept = tasks.get(parsed.record.taskId)
				if (kept == null) tasks.set(parsed.record.taskId, { firstRecord: i, lastRecord: i, lastState: null, steps: [] })
				else kept.lastRecord = i
				break
			}
			case 'state': {
				const kept = tasks.get(parsed.taskId)
				if (kept != null) kept.lastState = i
				break
			}
			case 'step': {
				const kept = tasks.get(parsed.taskId)
				if (kept == null) break
				kept.steps.push(i)
				if (kept.steps.length > KEPT_STEPS) kept.steps.shift()
				break
			}
			case 'other':
				always.push(i)
				break
			case 'broken':
				break
		}
	})
	const keep = new Set(always)
	for (const kept of tasks.values()) {
		keep.add(kept.firstRecord).add(kept.lastRecord)
		if (kept.lastState != null) keep.add(kept.lastState)
		for (const i of kept.steps) keep.add(i)
	}
	if (keep.size === lines.length) return null
	return lines.filter((_, i) => keep.has(i)).join('\n') + (keep.size === 0 ? '' : '\n')
}

// MARK: Writing

/** Every write to the file, one after another: a state never lands before the record it belongs to. */
let writes: Promise<void> = Promise.resolve()

function enqueue({ work }: { work: () => Promise<void> }): Promise<void> {
	const done = writes.then(work).catch((e) => log({ msg: `tasks index: ${e}` }))
	writes = done
	return done
}

/** Resolves once everything asked of the file so far has been written. */
export function flushTaskWrites(): Promise<void> {
	return writes
}

export function recordTask(record: TaskRecord, { file = TASKS_FILE }: { file?: string } = {}): Promise<void> {
	const { brief, ...rest } = record
	const line = brief == null || brief === '' ? rest : { ...rest, brief: cut({ text: brief, max: KEPT_BRIEF_CHARACTERS }) }
	return enqueue({ work: () => appendLines({ file, lines: [line] }) })
}

/** Saves where a task is now, with the step it was on and what went wrong (if anything did). */
export function recordTaskState({
	taskId,
	state,
	step,
	error,
	file = TASKS_FILE,
}: {
	taskId: string
	state: TaskState
	step: number
	error?: string
	file?: string
}): Promise<void> {
	const line = {
		taskId,
		state,
		at: new Date().toISOString(),
		...(step > 0 ? { step } : {}),
		...(error != null && error !== '' ? { error: cut({ text: error, max: 500 }) } : {}),
	}
	return enqueue({ work: () => appendLines({ file, lines: [line] }) })
}

/** Saves a step a task finished. */
export function recordTaskStep({
	taskId,
	step,
	tool,
	summary,
	file = TASKS_FILE,
}: {
	taskId: string
	step: number
	tool: string
	summary: string
	file?: string
}): Promise<void> {
	const line = { taskId, step, tool, summary: cut({ text: summary, max: 160 }), at: new Date().toISOString() }
	return enqueue({ work: () => appendLines({ file, lines: [line] }) })
}

/**
 * Rewrites the file with only what still counts, once it has grown past {@link COMPACT_AFTER_BYTES}: written aside,
 * then renamed into place. A line the app added meanwhile (a deleted thread) leaves it for the next launch.
 */
function compactIfLarge({ file }: { file: string }): Promise<void> {
	return enqueue({
		work: async () => {
			const target = await realpath(file).catch(() => file)
			const size = (await stat(target).catch(() => null))?.size ?? 0
			if (size <= COMPACT_AFTER_BYTES) return
			const text = await readFile(target, 'utf8')
			const compacted = compactTaskLines({ text })
			if (compacted == null) return
			const temporary = `${target}.${process.pid}-compact.tmp`
			try {
				await writeFile(temporary, compacted, { mode: 0o600 })
				if ((await stat(target)).size !== Buffer.byteLength(text)) {
					log({ msg: 'tasks index: changed while it was being compacted; compacting next time' })
					await rm(temporary, { force: true })
					return
				}
				await rename(temporary, target)
				log({ msg: `tasks index: compacted from ${size} to ${Buffer.byteLength(compacted)} bytes` })
			} catch (e) {
				await rm(temporary, { force: true }).catch(() => {})
				throw e
			}
		},
	})
}

// MARK: Loading

/**
 * Every task Zen has started and not deleted, as the file has it. One left queued, running or waiting lost the brain
 * that ran it (a crash, a quit, a restart): it's marked interrupted now, saved and the app told, so it no longer looks
 * finished or still going. Run once, as the brain starts.
 */
export async function loadTaskEntries({ file = TASKS_FILE }: { file?: string } = {}): Promise<TaskEntry[]> {
	await compactIfLarge({ file })
	const entries = foldTaskLines({ text: await readFile(file, 'utf8').catch(() => '') })
	for (const entry of entries) {
		if (!CUT_OFF_STATES.includes(entry.state)) continue
		const { taskId, name, sessionId } = entry.record
		log({ msg: `task ${taskId} "${name}" interrupted: it was ${entry.state} when Zen's brain stopped` })
		entry.state = 'interrupted'
		entry.stateAt = new Date().toISOString()
		entry.error = null
		entry.wasCutOff = true
		void recordTaskState({ taskId, state: 'interrupted', step: entry.stepCount, file })
		emit({
			type: 'task',
			job: taskId,
			name,
			status: 'interrupted',
			sessionId,
			engine: entry.engine,
			...shownSteps({ entry }),
		})
	}
	return entries
}

/** The steps a cut-off task's card lists (the app knows nothing of them after a launch): how many, and the latest. */
export function shownSteps({ entry }: { entry: Pick<TaskEntry, 'steps' | 'stepCount'> }) {
	return {
		step: entry.stepCount,
		steps: entry.steps.slice(-SHOWN_STEPS).map(({ tool, summary }) => ({ tool, summary })),
	}
}
/** As many as a card's step list shows. */
const SHOWN_STEPS = 8

/**
 * What a cut-off task is sent when it's carried on (Continue, or a message): what it was doing, how far it got, and
 * the rule. The step under way when the brain stopped may have happened or not, so nothing is simply done again.
 */
export function resumeNote({
	name,
	brief,
	steps,
	stepCount,
}: {
	name: string
	brief: string | null
	steps: TaskStep[]
	stepCount: number
}): string {
	const shown = steps.slice(-RESUME_STEPS)
	const count = `${stepCount} step${stepCount === 1 ? '' : 's'}`
	const done =
		stepCount === 0
			? 'None of your steps had finished.'
			: shown.length === 0
				? `${count} had finished.`
				: `What you'd done (${count}${shown.length < stepCount ? `, the last ${shown.length}` : ''}):\n` +
					shown.map(({ step, tool, summary }) => `${step}. ${summary === '' ? tool : `${summary} (${tool})`}`).join('\n')
	return [
		`[Zen restarted while you were working on the task "${name}", so you were cut off. The user wants you to carry on.`,
		...(brief == null ? [] : [`The task: ${brief}`]),
		done,
		"The step you were on when it stopped may have finished, half-finished or not happened at all. Before you go on, check what's already done (files, folders, pages, sent mail) and carry on from there; don't redo what's done. Never repeat something that can't be undone, such as sending a message or an email, paying, posting or deleting, unless you've checked that it didn't happen. Until you finish, Zen asks the user before any such step.]",
	].join('\n')
}

function cleanSummary(value: unknown, max = 40): string {
	if (typeof value !== 'string') return ''
	const trimmed = value.replace(/\s+/g, ' ').trim()
	return trimmed === '' ? '' : cut({ text: trimmed, max })
}

function isSecureControl(control: ListedControl): boolean {
	return /password|secure/i.test(control.kind)
}

function isSensitiveFieldLabel(label: string): boolean {
	return /\b(password|passcode|passphrase|pin|otp|secret)\b/i.test(label)
}

const KEY_MODIFIERS: Record<string, { rank: number; symbol: string; isShortcut: boolean }> = {
	ctrl: { rank: 0, symbol: '⌃', isShortcut: true },
	control: { rank: 0, symbol: '⌃', isShortcut: true },
	alt: { rank: 1, symbol: '⌥', isShortcut: true },
	option: { rank: 1, symbol: '⌥', isShortcut: true },
	opt: { rank: 1, symbol: '⌥', isShortcut: true },
	shift: { rank: 2, symbol: '⇧', isShortcut: false },
	cmd: { rank: 3, symbol: '⌘', isShortcut: true },
	command: { rank: 3, symbol: '⌘', isShortcut: true },
	super: { rank: 3, symbol: '⌘', isShortcut: true },
	meta: { rank: 3, symbol: '⌘', isShortcut: true },
	win: { rank: 3, symbol: '⌘', isShortcut: true },
	fn: { rank: 4, symbol: 'fn', isShortcut: true },
	function: { rank: 4, symbol: 'fn', isShortcut: true },
	globe: { rank: 4, symbol: 'fn', isShortcut: true },
}

const SPECIAL_KEYS: Record<string, string> = {
	return: 'Return',
	enter: 'Return',
	escape: 'Esc',
	esc: 'Esc',
	tab: 'Tab',
	space: 'Space',
	spacebar: 'Space',
	delete: 'Delete',
	backspace: 'Delete',
	forwarddelete: 'Forward Delete',
	del: 'Forward Delete',
	up: '↑',
	arrowup: '↑',
	down: '↓',
	arrowdown: '↓',
	left: '←',
	arrowleft: '←',
	right: '→',
	arrowright: '→',
	home: 'Home',
	end: 'End',
	pageup: 'Page Up',
	page_up: 'Page Up',
	pagedown: 'Page Down',
	page_down: 'Page Down',
	f1: 'F1',
	f2: 'F2',
	f3: 'F3',
	f4: 'F4',
	f5: 'F5',
	f6: 'F6',
	f7: 'F7',
	f8: 'F8',
	f9: 'F9',
	f10: 'F10',
	f11: 'F11',
	f12: 'F12',
}

const SHORTCUT_KEY_CHARS: Record<string, string> = {
	plus: '+',
	minus: '-',
	equal: '=',
	comma: ',',
	period: '.',
	slash: '/',
	backslash: '\\',
	semicolon: ';',
	quote: "'",
	grave: '`',
}

/**
 * Formats a safe shortcut or special key (e.g. `cmd+c` → `⌘C`, `return` → `Return`). Plain characters, shift+letter,
 * arbitrary text, or anything pressed while a password field is focused return `''` so typed text is never leaked.
 */
function formatKeyShortcut(value: unknown, platform: Platform): string {
	if (typeof value !== 'string') return ''
	const focused = focusedField()
	if (focused != null && (isSecureControl(focused.control) || isSensitiveFieldLabel(focused.control.label))) return ''
	let parts = value
		.toLowerCase()
		.split('+')
		.map((part) => part.trim())
	if (parts.length >= 2 && parts.at(-1) === '' && parts.at(-2) === '') parts = [...parts.slice(0, -2), 'plus']
	if (parts.length === 0 || parts.some((part) => part === '')) return ''
	const mods = new Map<number, { symbol: string; isShortcut: boolean }>()
	let key: string | null = null
	for (const part of parts) {
		const mod = KEY_MODIFIERS[part]
		if (mod != null) {
			mods.set(mod.rank, { symbol: mod.symbol, isShortcut: mod.isShortcut })
		} else if (key == null) {
			key = part
		} else {
			return ''
		}
	}
	const labels = ['Ctrl', 'Alt', 'Shift', platform === 'windows' ? 'Win' : 'Super', 'Fn']
	const symbols = [...mods.entries()]
		.sort((a, b) => a[0] - b[0])
		.map(([rank, mod]) => platform === 'mac' ? mod.symbol : labels[rank])
	const prefix = platform === 'mac' ? symbols.join('') : symbols.join('+') + (mods.size && key != null ? '+' : '')
	const hasShortcutMod = [...mods.values()].some((mod) => mod.isShortcut)
	if (key == null) return prefix
	const special = platform === 'mac' ? SPECIAL_KEYS[key] : ({
		return: 'Enter', enter: 'Enter', backspace: 'Backspace', del: 'Delete', forwarddelete: 'Delete',
	} as Record<string, string>)[key] ?? SPECIAL_KEYS[key]
	if (special != null) return `${prefix}${special}`
	if (!hasShortcutMod) return ''
	const mapped = SHORTCUT_KEY_CHARS[key]
	if (mapped != null) return `${prefix}${mapped}`
	if (/^[a-z0-9\-=,./\\;'`[\]]$/.test(key)) return `${prefix}${key.toUpperCase()}`
	return ''
}

function summarizeControlTarget({
	element,
	forTyping,
}: {
	element: unknown
	forTyping: boolean
}): string {
	const control = listedControl({ number: element })
	if (control == null || isSecureControl(control)) return ''
	if (forTyping && isSensitiveFieldLabel(control.label)) return ''
	return cleanSummary(control.label, 40) || cleanSummary(control.kind, 40)
}

function safeHost(value: unknown): string {
	if (typeof value !== 'string') return ''
	try {
		const url = new URL(value.trim())
		if (url.protocol !== 'http:' && url.protocol !== 'https:') return ''
		return cut({ text: url.hostname.replace(/^www\./i, ''), max: 40 })
	} catch {
		return ''
	}
}

function summarizeComputerControl(inp: any): string {
	const action = typeof inp?.action === 'string' ? inp.action : ''
	switch (action) {
		case 'volume_up':
			return 'Turning volume up'
		case 'volume_down':
			return 'Turning volume down'
		case 'set_volume': {
			const raw = typeof inp?.value === 'string' ? inp.value.trim().replace(/%$/, '').trim() : ''
			const n = raw === '' ? Number.NaN : Number(raw)
			return Number.isInteger(n) && n >= 0 && n <= 100 ? `Setting volume to ${n}%` : 'Setting volume'
		}
		case 'mute':
			return 'Muting audio'
		case 'unmute':
			return 'Unmuting audio'
		case 'play_pause':
			return 'Toggling playback'
		case 'next_track':
			return 'Next track'
		case 'previous_track':
			return 'Previous track'
		case 'dark_mode':
			return 'Turning on dark mode'
		case 'light_mode':
			return 'Turning on light mode'
		case 'open_app': {
			const app = cleanSummary(inp?.value, 40)
			return app !== '' ? `Opening ${app}` : 'Opening an app'
		}
		case 'open_url': {
			const host = safeHost(inp?.value)
			return host !== '' ? `Opening ${host}` : 'Opening a page'
		}
		default:
			return ''
	}
}

function summarizeBatchStep(step: Record<string, unknown>, platform: Platform): string {
	switch (String(step.action ?? '')) {
		case 'left_click':
		case 'left_mouse_down':
		case 'left_mouse_up':
			return 'click'
		case 'right_click':
			return 'right-click'
		case 'middle_click':
			return 'middle-click'
		case 'double_click':
			return 'double-click'
		case 'triple_click':
			return 'triple-click'
		case 'left_click_drag':
			return 'drag'
		case 'mouse_move':
			return 'move pointer'
		case 'scroll':
			return 'scroll'
		case 'type':
			return 'type'
		case 'key':
		case 'hold_key':
			return formatKeyShortcut(step.text, platform) || 'press key'
		case 'open_application': {
			const app = cleanSummary(step.app, 24)
			return app !== '' ? `open ${app}` : 'open app'
		}
		case 'screenshot':
		case 'zoom':
			return 'look'
		case 'read_clipboard':
		case 'write_clipboard':
			return 'clipboard'
		case 'wait':
			return 'wait'
		case 'cursor_position':
			return 'check pointer'
		default:
			return ''
	}
}

function summarizeBatch(inp: any, platform: Platform): string {
	let actions = inp?.actions
	if (typeof actions === 'string') {
		try {
			actions = JSON.parse(actions)
		} catch {
			return ''
		}
	}
	if (!Array.isArray(actions) || actions.length === 0) return ''
	const labels: string[] = []
	for (const raw of actions) {
		if (raw == null || typeof raw !== 'object') continue
		const label = summarizeBatchStep(raw as Record<string, unknown>, platform)
		if (label !== '' && labels.at(-1) !== label) labels.push(label)
	}
	if (labels.length === 0) return ''
	const joined = labels.slice(0, 3).join(', ') + (labels.length > 3 ? '…' : '')
	const text = /^[a-z]/.test(joined) ? joined[0]!.toUpperCase() + joined.slice(1) : joined
	return cut({ text, max: 48 })
}

/**
 * What a tool call does, in a few words for the task's card and its saved steps: its description or command, the file,
 * the search, the target control or app. Never includes typed text or anything from a secure/password field.
 * Claude-style names (a ChatGPT task's calls are named the same way, `transcriptTool`).
 */
export function summarizeTool({ name, input: inp, platform = PLATFORM }: { name: string; input: any; platform?: Platform }): string {
	if (name === 'Bash' || name === 'PowerShell')
		return typeof inp?.description === 'string' && inp.description !== ''
			? inp.description
			: cut({ text: String(inp?.command ?? ''), max: 80 })
	if (name === 'Read' || name === 'Write' || name === 'Edit')
		return platform === 'windows' ? String(inp?.file_path ?? '') : String(inp?.file_path ?? '').replaceAll(homedir(), '~')
	if (name === 'WebSearch') return String(inp?.query ?? '')
	if (name === 'WebFetch') return String(inp?.url ?? '')
	if (name === 'Glob' || name === 'Grep') return String(inp?.pattern ?? '')
	// Another server's tool: the title the model gave the call, when it gives one.
	if (!name.startsWith('mcp__zen__')) return cleanSummary(inp?.title, 60)
	switch (name.slice('mcp__zen__'.length)) {
		case 'press':
			return summarizeControlTarget({ element: inp?.element, forTyping: false })
		case 'type_into':
			return summarizeControlTarget({ element: inp?.element, forTyping: true })
		case 'type':
		case 'write_clipboard':
			return ''
		case 'key':
		case 'hold_key':
			return formatKeyShortcut(inp?.text, platform)
		case 'open_application':
			return cleanSummary(inp?.app, 40)
		case 'open_settings_pane':
			return cleanSummary(inp?.pane, 40)
		case 'ui_elements':
			return cleanSummary(inp?.app, 40) || (inp?.scope === 'menu' ? 'menu bar' : '')
		case 'read_text':
			return cleanSummary(inp?.app, 40)
		case 'read_document': {
			const raw = typeof inp?.path === 'string' ? inp.path.trim() : ''
			if (raw === '' || raw.startsWith('browser:') || /^https?:\/\//i.test(raw)) return ''
			return cleanSummary(platform === 'windows' ? win32.basename(raw) : basename(raw), 40)
		}
		case 'point_at': {
			const control = inp?.element != null ? listedControl({ number: inp.element }) : null
			if (control != null && isSecureControl(control)) return ''
			return cleanSummary(inp?.caption, 40) || summarizeControlTarget({ element: inp?.element, forTyping: false })
		}
		case 'sketch':
			return cleanSummary(inp?.caption, 40)
		case 'look_at_screen':
			return cleanSummary(inp?.reason, 48)
		case 'computer_control':
		case 'mac_control':
			return summarizeComputerControl(inp)
		case 'computer_batch':
			return summarizeBatch(inp, platform)
		case 'switch_display': {
			const display = cleanSummary(inp?.display, 40)
			return display.toLowerCase() === 'auto' ? '' : display
		}
		default:
			return ''
	}
}

/** What the thread's own tools do; task-board.ts implements them. Each returns the text the model sees. */
export type ThreadHandlers = {
	start: (args: { name: string; brief: string }) => Promise<string>
	message: (args: { name: string; text: string }) => Promise<string>
	list: () => Promise<string>
	stop: (args: { name: string }) => Promise<string>
}

/**
 * The thread's task tools, described once. Each engine offers them its own way: the Agent SDK's `tool()` on Claude
 * (`makeThreadTools`), dynamic tools on ChatGPT (`taskDynamicTools`, `callTaskTool`).
 */
export const TASK_TOOLS = {
	start_task: {
		description:
			'Start a named task: a separate session that does real work on its own (research, writing, coding, files, ' +
			"operating apps or the browser, anything that takes more than a few seconds) while you stay free for the user. It can't see this " +
			'conversation, so the brief must hold everything it needs. Its result reaches the user when it finishes.',
		shape: {
			name: z
				.string()
				.min(1)
				.max(40)
				.describe('Short, unique name the user can refer to, 2-4 words, e.g. "Chrome extension icon"'),
			brief: z
				.string()
				.min(1)
				.describe("Self-contained instructions: the goal, the user's words, every detail, path and preference it needs"),
		},
	},
	message_task: {
		description:
			"Send a follow-up to a task, running or finished: a change, more detail, or the next step. Use it whenever the user refers to a task's work instead of starting a new one.",
		shape: {
			name: z.string().describe("The task's name (as list_tasks shows it)"),
			text: z.string().min(1).describe('The message, self-contained'),
		},
	},
	list_tasks: { description: "List this conversation's tasks: name, status and latest result.", shape: {} },
	stop_task: { description: 'Stop a running task.', shape: { name: z.string().describe("The task's name") } },
} as const

export type TaskToolName = keyof typeof TASK_TOOLS

/** Tools that hand the request to a task: the thread's reply after them is only "on it". */
export const TASK_HANDOFF_TOOLS: readonly TaskToolName[] = ['start_task', 'message_task']

/** Runs a task tool for the thread. Its arguments were checked against the tool's shape. */
function runTaskTool({ name, args, handlers }: { name: TaskToolName; args: any; handlers: ThreadHandlers }) {
	switch (name) {
		case 'start_task':
			return handlers.start({ name: args.name, brief: args.brief })
		case 'message_task':
			return handlers.message({ name: args.name, text: args.text })
		case 'list_tasks':
			return handlers.list()
		case 'stop_task':
			return handlers.stop({ name: args.name })
	}
}

const asText = (text: string) => ({ content: [{ type: 'text' as const, text }] })

/**
 * The Claude thread's own tools: tasks, and signing in to MCP servers (`signIn` starts a server's sign-in, OAuth, and
 * opens its page in the browser).
 */
export function makeThreadTools({
	handlers,
	signIn,
}: {
	handlers: ThreadHandlers
	signIn: (args: { server: string }) => Promise<string>
}) {
	const taskTools = (Object.keys(TASK_TOOLS) as TaskToolName[]).map((name) =>
		tool(name, TASK_TOOLS[name].description, TASK_TOOLS[name].shape, async (args) =>
			asText(await runTaskTool({ name, args, handlers })),
		),
	)
	return [
		...taskTools,
		tool(
			'sign_in_to_server',
			"Sign the user in to an MCP server or connector that needs it (its tools fail with an authorization error, or the user asks): opens the server's sign-in page in their browser, and it connects once they finish there.",
			{ server: z.string().describe("The MCP server's name, as its tools show it (mcp__<server>__…)") },
			async ({ server }) => asText(await signIn({ server })),
		),
	]
}

/** The task tools as Codex's dynamic tools, for the ChatGPT thread. */
export function taskDynamicTools() {
	return (Object.keys(TASK_TOOLS) as TaskToolName[]).map((name) => ({
		type: 'function',
		name,
		description: TASK_TOOLS[name].description,
		inputSchema: z.toJSONSchema(z.object(TASK_TOOLS[name].shape)),
	}))
}

/**
 * A ChatGPT thread called `tool`: the text it gets back, or null when it isn't a task tool. Arguments that don't fit
 * say what was wrong, so the model can fix the call.
 */
export async function callTaskTool({
	tool,
	args,
	handlers,
}: {
	tool: string
	args: unknown
	handlers: ThreadHandlers
}): Promise<{ text: string; isError: boolean } | null> {
	if (!Object.hasOwn(TASK_TOOLS, tool)) return null
	const name = tool as TaskToolName
	const parsed = z.object(TASK_TOOLS[name].shape).safeParse(args ?? {})
	if (!parsed.success) {
		return {
			text: `${name} wasn't run: its arguments were wrong.\n${z.prettifyError(parsed.error)}\nFix them and call it again.`,
			isError: true,
		}
	}
	return { text: await runTaskTool({ name, args: parsed.data, handlers }), isError: false }
}

/** How the thread hands work to tasks, on either engine. */
export const TASKS_PROMPT = `
# Tasks
You are the user's one long-running conversation, and you stay free for them. For anything that takes more than a few seconds or several steps (research, writing, coding, file work, operating apps or the browser), call start_task with a short unique name and a self-contained brief: the task can't see this conversation, so include the user's words, every detail, path and preference it needs. Then reply in one short sentence ("On it, I'll tell you when it's done."). Answer quick questions and one-step actions yourself.
When one request asks for several things that don't depend on each other, start a task for each in the same turn, so they run side by side; say all of them in your one sentence. Steps that need each other's result stay in one task. There is one mouse and keyboard, and tasks take turns with it: give a task that doesn't need the screen a brief that says so.
When the user refers to a task, running or finished ("tell the icon task to…", "make it blue instead"), use message_task rather than starting a new one; list_tasks shows them, stop_task stops one. Task results reach the user directly and come back to you as notes: don't repeat them unless asked.
`

/** The Claude thread's prompt: tasks, then the skills and sign-ins only Claude has. */
export const THREAD_TASK_PROMPT =
	TASKS_PROMPT +
	`
# Skills and sign-ins
The user's Claude Code skills are available through the Skill tool. When they name one ("use my release skill", "run the morning brief") or a request fits one, use it, or start a task whose brief says to use that skill.
If an MCP server or connector needs the user to sign in, call sign_in_to_server and tell them to finish in the browser.
`

export function taskPrompt({ name }: { name: string }) {
	return `
# You are a task
You are Zen's task "${name}", working on your own in the background on the request that follows. The user isn't watching: make sensible choices rather than asking, and only ask if you truly can't go on. When you're done, your final message is read aloud to the user and shown in Zen's voice bar: one or two short spoken sentences with the outcome and anything the user must do next. It's an announcement, not a conversation: don't end with a question or an offer of more. No links or source lists unless they asked for them. No headings, bullet lists, bold labels or step-by-step recaps of what you changed; plain sentences only. Follow-up messages with changes may arrive later.
`
}
