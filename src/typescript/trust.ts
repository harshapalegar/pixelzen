// Settings → Privacy, enforced on Claude's tool calls and on Zen's own tools under Codex (its commands get its sandbox).
// Full: nothing asks. Ask for risky: the actions you picked show a confirm card in the notch first.
// Read-only: only tools that look are allowed. Mirrors TrustPolicy in src/swift/core/trust.swift, but for screen
// control, which only the brain sees (it knows the listed controls, listed-controls.ts).

import { focusedField, keepsFocus, type ListedControl, listedControl, listedWindow, staysInField } from './listed-controls'
import { emit } from './protocol'

export type RiskyAction = 'moveToTrash' | 'sendMessages' | 'email' | 'payments' | 'sudo' | 'gitPush'
export type TrustLevel = 'full' | 'askForRisky' | 'readOnly'

/** Screen target for a confirm card's live amber highlight (H2): a listed control number or screenshot click point. */
export type ConfirmTarget = { element: number } | { coordinate: [number, number] }

export type TrustSettings = { level: TrustLevel; alwaysAsk: RiskyAction[]; custom: string[]; neverLookAt: string[] }

/** `phrase`: what it asks about is one of your own phrases (Settings → Privacy), as you wrote it. */
export type Decision =
	| { kind: 'allow' }
	| { kind: 'ask'; action: RiskyAction | null; phrase?: string }
	| { kind: 'deny'; reason: string }

const READ_TOOLS = new Set([
	'Read',
	'Glob',
	'Grep',
	'LS',
	'WebSearch',
	'WebFetch',
	'TodoWrite',
	'NotebookRead',
	'mcp__zen__screenshot',
	'mcp__zen__zoom',
	'mcp__zen__look_at_screen',
	'mcp__zen__read_clipboard',
	'mcp__zen__wait',
	'mcp__zen__ui_elements',
	'mcp__zen__read_text',
	'mcp__zen__read_document',
	'mcp__zen__open_settings_pane',
])

/** The thread's task tools (tasks.ts), as Claude names them. */
const TASK_TOOLS = new Set(['start_task', 'message_task', 'list_tasks', 'stop_task'].map((name) => `mcp__zen__${name}`))
/** A task's needs_user (needs-user.ts). */
const NEEDS_USER = 'mcp__zen__needs_user'
const POINT_AT = 'mcp__zen__point_at'
const SKETCH = 'mcp__zen__sketch'
const GUIDE_STEPS = 'mcp__zen__guide_steps'
const OPEN_SETTINGS_PANE = 'mcp__zen__open_settings_pane'

const TITLES: Record<RiskyAction, string> = {
	moveToTrash: 'moving things to the Trash',
	sendMessages: 'sending messages',
	email: 'sending email',
	payments: 'paying for anything',
	sudo: 'using sudo',
	gitPush: 'pushing with git',
}

/** The privacy settings the app passed at startup. */
export function trustFromEnv({ env }: { env: Record<string, string | undefined> }): TrustSettings {
	const level = (['full', 'askForRisky', 'readOnly'] as const).find((l) => l === env.ZEN_TRUST) ?? 'askForRisky'
	const alwaysAsk = (env.ZEN_TRUST_ASK ?? 'moveToTrash,sendMessages,email,payments,sudo,gitPush')
		.split(',')
		.filter((a): a is RiskyAction => a in TITLES)
	let custom: string[] = []
	try {
		const parsed = JSON.parse(env.ZEN_TRUST_CUSTOM ?? '[]')
		if (Array.isArray(parsed)) custom = parsed.filter((p) => typeof p === 'string' && p.length > 0)
	} catch {}
	const neverLookAt = (env.ZEN_NEVER_LOOK_AT ?? '').split(',').map((id) => id.trim().toLowerCase()).filter(Boolean)
	return { level, alwaysAsk, custom, neverLookAt }
}

export function isChromeBlocked({ settings }: { settings: TrustSettings }): boolean {
	return settings.neverLookAt.includes('com.google.chrome')
}

/** The text a tool call is judged on and the confirm card shows: a command, a screen-control step, or the JSON. */
export function describeInput({ tool, input }: { tool?: string; input: unknown }): string {
	const obj = (input ?? {}) as Record<string, unknown>
	if (typeof obj.command === 'string') return obj.command
	if (typeof obj.script === 'string') return obj.script
	return (tool == null ? null : describeScreenStep({ tool, args: obj })) ?? JSON.stringify(input ?? {})
}

// MARK: Screen control

/** Zen's own screen-control tools (control.ts), as both engines name them. */
const SCREEN = 'mcp__zen__'

const shownText = ({ text }: { text: string }) => `"${text.replace(/\r\n?|\n/g, '⏎')}"`

function shownControl({ control }: { control: ListedControl }): string {
	const label = control.label !== '' ? ` "${control.label}"` : ''
	return `${control.kind}${label}${control.app !== '' ? ` in ${control.app}` : ''}`
}

const CLICK_TOOLS = new Set([
	'left_click',
	'right_click',
	'middle_click',
	'double_click',
	'triple_click',
	'left_mouse_down',
	'mouse_move',
])

function extractCoordinate(value: unknown): [number, number] | null {
	if (!Array.isArray(value) || value.length !== 2) return null
	const x = Number(value[0])
	const y = Number(value[1])
	if (!Number.isFinite(x) || !Number.isFinite(y)) return null
	return [x, y]
}

/** Extracts the listed control number or screenshot click point a screen tool targets for the confirm-card outline. */
export function confirmTarget({ tool, args }: { tool: string; args: unknown }): ConfirmTarget | null {
	if (!tool.startsWith(SCREEN) || args == null || typeof args !== 'object') return null
	const a = args as Record<string, unknown>
	const name = tool.slice(SCREEN.length)
	if (name === 'press' || name === 'type_into') {
		const n = typeof a.element === 'number' ? a.element : Number(a.element)
		if (Number.isInteger(n) && n > 0) return { element: n }
		return null
	}
	if (CLICK_TOOLS.has(name)) {
		const coordinate = extractCoordinate(a.coordinate)
		if (coordinate != null) return { coordinate }
		return null
	}
	if (name === 'computer_batch') {
		let actions = a.actions
		if (typeof actions === 'string') {
			try {
				actions = JSON.parse(actions)
			} catch {
				return null
			}
		}
		if (Array.isArray(actions)) {
			for (const raw of actions) {
				if (raw == null || typeof raw !== 'object') continue
				const step = raw as Record<string, unknown>
				const stepAction = typeof step.action === 'string' ? step.action : ''
				const nested = confirmTarget({ tool: SCREEN + stepAction, args: step })
				if (nested != null) return nested
			}
		}
	}
	return null
}

/** A screen-control step in words: `Press button "Send" in Messages`, `Type "rm -rf old⏎"`. */
function describeScreenStep({ tool, args }: { tool: string; args: Record<string, unknown> }): string | null {
	if (!tool.startsWith(SCREEN)) return null
	const text = typeof args.text === 'string' ? args.text : ''
	const control = listedControl({ number: args.element })
	switch (tool.slice(SCREEN.length)) {
		case 'press':
			return control == null ? null : `Press ${shownControl({ control })}`
		case 'type_into':
			return `Type ${shownText({ text })}${control == null ? '' : ` into ${shownControl({ control })}`}`
		case 'type':
			return `Type ${shownText({ text })}`
		case 'write_clipboard':
			return `Copy ${shownText({ text })}`
		case 'key':
		case 'hold_key':
			return `Press ${text}`
		case 'computer_batch':
			return `Steps: ${batchSteps({ args })
				.map((step) => `${step.action}${step.text !== '' ? ` ${shownText({ text: step.text })}` : ''}`)
				.join(' · ')}`
	}
	return null
}

/** computer_batch's steps, also when a model sends them as JSON text. */
function batchSteps({ args }: { args: Record<string, unknown> }): { action: string; text: string }[] {
	let actions = args.actions
	if (typeof actions === 'string') {
		try {
			actions = JSON.parse(actions)
		} catch {
			return []
		}
	}
	if (!Array.isArray(actions)) return []
	return actions.map((step) => {
		const s = (step ?? {}) as Record<string, unknown>
		return { action: String(s.action ?? ''), text: typeof s.text === 'string' ? s.text : '' }
	})
}

/**
 * Typed or pasted text that reads as a command: a delete at the start of a line or after ; & | ( ` (so "take out the
 * trash" in a sentence isn't one). Typed into Terminal, it runs like the shell's.
 */
const TYPED_DELETE =
	/(^|[;&|(`])\s*(sudo\s+)?(xargs\s+)?(\/bin\/)?(rm|rmdir|unlink|trash|srm|shred)(\s|$)|\s-delete(\s|$)/m

function typedAction({ text }: { text: string }): RiskyAction | null {
	const s = text.toLowerCase()
	if (/(^|[\s;&|(`])sudo\s/m.test(s)) return 'sudo'
	if (/(^|[\s;&|(`])git\s+push(\s|$)/m.test(s)) return 'gitPush'
	if (TYPED_DELETE.test(s)) return 'moveToTrash'
	if (s.includes('tell application "messages"')) return 'sendMessages'
	if (s.includes('tell application "mail"') || /(^|[\s;&|(`])sendmail\s/m.test(s)) return 'email'
	return null
}

const MAIL_APPS = /^(mail|microsoft outlook|outlook|spark|airmail|mimestream|superhuman|thunderbird|proton mail)$/i
const CHAT_APPS =
	/^(messages|whatsapp|telegram|signal|slack|discord|microsoft teams|teams|messenger|wechat|line|skype|beeper)$/i
/** The same on the web, by how the browser's address starts. */
const MAIL_SITES = [
	'mail.google.com',
	'outlook.live.com',
	'outlook.office.com',
	'outlook.office365.com',
	'outlook.cloud.microsoft',
	'mail.yahoo.com',
	'mail.proton.me',
	'icloud.com/mail',
	'app.fastmail.com',
	'mail.zoho.com',
	'mail.aol.com',
	'app.hey.com',
	'mail.superhuman.com',
]
const CHAT_SITES = [
	'mail.google.com/chat',
	'chat.google.com',
	'messages.google.com',
	'web.whatsapp.com',
	'web.telegram.org',
	'messenger.com',
	'facebook.com/messages',
	'instagram.com/direct',
	'discord.com',
	'app.slack.com',
	'teams.microsoft.com',
	'teams.live.com',
	'teams.cloud.microsoft',
	'x.com/messages',
	'linkedin.com/messaging',
]

function isChat({ app, site }: { app: string; site: string }): boolean {
	return CHAT_APPS.test(app) || CHAT_SITES.some((start) => site.startsWith(start))
}

function isMail({ app, site }: { app: string; site: string }): boolean {
	return !isChat({ app, site }) && (MAIL_APPS.test(app) || MAIL_SITES.some((start) => site.startsWith(start)))
}

const PAYING =
	/\b(buy|pay|purchase|donate|check ?out|place (your |the )?order|order now|complete (your |the )?(purchase|order))\b/

/** A control pressed for what it says: Delete or Move to Trash, Send (an email's, where mail is), Buy now or Pay. */
function pressedAction({ control }: { control: ListedControl }): RiskyAction | null {
	const label = control.label.toLowerCase()
	if (/\b(delete|erase|move to (the )?(trash|bin)|empty (the )?(trash|bin))\b/.test(label)) return 'moveToTrash'
	if (/\b(send|post)\b/.test(label)) return isMail(control) ? 'email' : 'sendMessages'
	if (PAYING.test(label)) return 'payments'
	return null
}

/** Whether Return in this field sends what's in it: a message, chat or comment field, or a chat app's (not search). */
function isSendingField({ control }: { control: ListedControl }): boolean {
	const label = control.label.toLowerCase()
	if (/\b(search|find|filter|subject|body)\b/.test(label)) return false
	return /\b(i?message|reply|chat|comment)\b/.test(label) || isChat(control)
}

/** Where the keyboard goes: the field typed into last, or null when nothing says (focusedField). */
type Field = { control: ListedControl; isCertain: boolean } | null

/** Whether Return now sends: into the field typed into last, or, not knowing it, anywhere in a chat app. */
function returnSends({ field }: { field: Field }): boolean {
	return field != null ? isSendingField({ control: field.control }) : isChat(listedWindow())
}

/** Names the app takes for the modifier keys (KeyCombo.Modifier in control-action.swift), in any order. */
const COMMAND = ['cmd', 'command', 'super', 'meta', 'win']
const OPTION = ['alt', 'option', 'opt']
const MODIFIERS = [...COMMAND, ...OPTION, 'ctrl', 'control', 'shift', 'fn', 'function', 'globe']

/**
 * Keys that act: Finder's Move to Trash (cmd+delete) and Empty Trash (shift+cmd+delete), a mail app's Send
 * (shift+cmd+D, cmd+Return), and Return in a message field. Shift or Option with Return types a new line instead, and
 * cmd+delete in a field Zen is typing in deletes words.
 */
function keyAction({ keys, field }: { keys: string; field: Field }): RiskyAction | null {
	const parts = keys.toLowerCase().replace(/\s+/g, '').split('+')
	const key = parts.find((part) => !MODIFIERS.includes(part))
	const has = (names: string[]) => parts.some((part) => names.includes(part))
	const hasCommand = has(COMMAND)
	if (hasCommand && key != null && ['delete', 'backspace', 'forwarddelete', 'del'].includes(key)) {
		const isEditing = field != null && field.isCertain && !has(['shift'])
		return isEditing ? null : 'moveToTrash'
	}
	const isReturn = key === 'return' || key === 'enter'
	if (hasCommand && isMail(listedWindow()) && ((key === 'd' && has(['shift'])) || isReturn)) return 'email'
	if (isReturn && !has(['shift', ...OPTION]) && returnSends({ field })) return 'sendMessages'
	return null
}

/** Typed text: a command, or a Return that sends a message. */
function typedStepAction({ text, field }: { text: string; field: Field }): RiskyAction | null {
	return typedAction({ text }) ?? (/[\r\n]/.test(text) && returnSends({ field }) ? 'sendMessages' : null)
}

/**
 * The number a press or type_into acts on when no recent list has it: the app refuses it, and it can't be judged here
 * (after the brain restarts, the app still has the old lists), so it's refused before it gets there.
 */
function unlistedNumber({ tool, args }: { tool: string; args: unknown }): unknown {
	if (tool !== SCREEN + 'press' && tool !== SCREEN + 'type_into') return null
	const number = (args as { element?: unknown } | null | undefined)?.element
	return number == null || listedControl({ number }) != null ? null : number
}

/**
 * Screen control's risky steps. It used to do all of these without asking under Ask for risky: a command typed into
 * Terminal, a Send, Delete or Buy now pressed by its number, Return in a message field, Finder's trash shortcut.
 * Clicks by position can't be told apart here: the prompt steers to numbered controls.
 */
function screenAction({ tool, args }: { tool: string; args: unknown }): RiskyAction | null {
	if (!tool.startsWith(SCREEN) || args == null || typeof args !== 'object') return null
	const a = args as Record<string, unknown>
	const text = typeof a.text === 'string' ? a.text : ''
	switch (tool.slice(SCREEN.length)) {
		case 'type':
			return typedStepAction({ text, field: focusedField() })
		case 'write_clipboard':
			return typedAction({ text })
		case 'type_into': {
			const control = listedControl({ number: a.element })
			return typedStepAction({ text, field: control == null ? null : { control, isCertain: true } })
		}
		case 'press': {
			const control = listedControl({ number: a.element })
			return control == null ? null : pressedAction({ control })
		}
		case 'key':
		case 'hold_key':
			return keyAction({ keys: text, field: focusedField() })
		case 'computer_batch': {
			// A click or a new app in the batch moves the focus to who knows where.
			let field = focusedField()
			for (const step of batchSteps({ args: a })) {
				const action =
					step.action === 'type'
						? typedStepAction({ text: step.text, field })
						: step.action === 'write_clipboard'
							? typedAction({ text: step.text })
							: step.action === 'key' || step.action === 'hold_key'
								? keyAction({ keys: step.text, field })
								: null
				if (action != null) return action
				if (!keepsFocus({ action: step.action })) field = null
				else if (field != null && !staysInField(step)) field = { ...field, isCertain: false }
			}
			return null
		}
	}
	return null
}

/**
 * A command that deletes files: `rm`, `rmdir`, `unlink` or `trash`, also by path (`/bin/rm`), in a subshell, or last
 * (`… | xargs rm`, which the old pattern missed for want of a space after it). Mirrored in TrustPolicy (Swift).
 */
const DELETING = /(^|[\s;&|(`/])(rm|rmdir|unlink|trash)(\s|$)/

/**
 * Python's temporary-file flags (`NamedTemporaryFile(delete=False)`, `delete_on_close=True`): they delete nothing of the
 * user's, and Codex writes files that way, so a carried-on ChatGPT task asked "Move these to the Trash?" to write a file.
 * Any other "delete" still asks. Mirrored in TrustPolicy (Swift).
 */
const TEMP_FILE_FLAGS = /\bdelete(_on_close)?\s*=\s*(false|true)\b/g

/** `args`: the tool's input as sent, for screen control (what's typed, which numbered control is pressed). */
export function classify({ tool, input, args }: { tool: string; input: string; args?: unknown }): RiskyAction | null {
	const s = input.toLowerCase()
	if (tool === 'Bash' || tool.endsWith('run_shell') || tool.endsWith('applescript')) {
		if (s.includes('sudo ')) return 'sudo'
		if (s.includes('git push')) return 'gitPush'
		if (DELETING.test(s) || s.includes('move to trash') || s.replace(TEMP_FILE_FLAGS, '').includes('delete')) {
			return 'moveToTrash'
		}
		if (s.includes('tell application "messages"') || s.includes('imessage')) return 'sendMessages'
		if (s.includes('tell application "mail"') || s.includes('sendmail')) return 'email'
	}
	const screen = screenAction({ tool, args })
	if (screen != null) return screen
	if (s.includes('send message') || (s.includes('slack') && s.includes('send'))) return 'sendMessages'
	if (s.includes('send email') || (s.includes('gmail') && s.includes('send'))) return 'email'
	if (['checkout', 'purchase', 'pay now', 'place order', 'buy now'].some((w) => s.includes(w))) return 'payments'
	return null
}

/** A simple invocation of a reader ("ls -la", "pwd"): looking, so "Just show me" allows it, as the Swift side does. */
export function isReadOnlyCommand({ command }: { command: string }): boolean {
	// Only a simple invocation of these readers. Shell expansion, pipelines and executable options
	// aren't safe to evaluate by inspecting their first word.
	return /^(ls|pwd|whoami|sw_vers|uptime)( +[-a-zA-Z0-9_./~]+)*$/.test(command.trim())
}

/**
 * `isResuming`: a task carried on after it was cut off, which may already have done this. Anything risky asks first,
 * whatever the settings (read-only still refuses): it's never simply done again.
 */
export function decide({
	tool,
	input,
	args,
	settings,
	isResuming = false,
}: {
	tool: string
	input: string
	args?: unknown
	settings: TrustSettings
	isResuming?: boolean
}): Decision {
	if (tool.startsWith('mcp__claude-in-chrome__') && isChromeBlocked({ settings })) {
		return { kind: 'deny', reason: 'PixelZen is set never to look at Google Chrome.' }
	}
	// Asking, pointing or sketching changes nothing, whatever the tool's text names ("pay for the order").
	if (
		tool === NEEDS_USER ||
		tool === POINT_AT ||
		tool === SKETCH ||
		tool === GUIDE_STEPS ||
		tool === OPEN_SETTINGS_PANE
	) {
		return { kind: 'allow' }
	}
	if (settings.level === 'full') {
		const action = isResuming ? classify({ tool, input, args }) : null
		return action == null ? { kind: 'allow' } : { kind: 'ask', action }
	}
	if (settings.level === 'readOnly') {
		if (READ_TOOLS.has(tool) || (tool === 'Bash' && isReadOnlyCommand({ command: input }))) return { kind: 'allow' }
		return { kind: 'deny', reason: 'Zen is set to just show you (Settings → Privacy): point with point_at instead.' }
	}
	const unlisted = unlistedNumber({ tool, args })
	if (unlisted != null) {
		return { kind: 'deny', reason: `There's no [${unlisted}] in the latest lists. Call ui_elements, then use a number from its list.` }
	}
	// Handing work to a task does nothing risky itself, whatever its brief says ("buy the tickets"): the task asks
	// before it acts, on a card of its own. On ChatGPT these never came here.
	if (TASK_TOOLS.has(tool)) return { kind: 'allow' }
	const action = classify({ tool, input, args })
	if (action != null && (isResuming || settings.alwaysAsk.includes(action))) return { kind: 'ask', action }
	const phrase = customPhrase({ text: input, settings })
	if (phrase != null) return { kind: 'ask', action: null, phrase }
	return { kind: 'allow' }
}

/** The first of your own phrases (Settings → Privacy) that `text` has in it, case aside. */
export function customPhrase({ text, settings }: { text: string; settings: TrustSettings }): string | null {
	const lowered = text.toLowerCase()
	return settings.custom.find((phrase) => lowered.includes(phrase.toLowerCase())) ?? null
}

/**
 * What the confirm card says. `isResuming`: the task was cut off, so this may have happened already. `isTask`: a task
 * asks, and its answer counts for the rest of it (approvals.ts), Allow or Skip; an Allow to pay doesn't, and a
 * carried-on task's answers don't.
 */
export function confirmText({
	action,
	phrase,
	input,
	isResuming = false,
	isTask = false,
}: {
	action: RiskyAction | null
	phrase?: string
	input: string
	isResuming?: boolean
	isTask?: boolean
}) {
	const isKept = isTask && !isResuming
	const why =
		action == null
			? phrase == null
				? ''
				: `Zen asks before anything with "${phrase}". `
			: isResuming
				? `This task was cut off, so Zen asks before ${TITLES[action]} again: it may have happened already. `
				: `Zen asks before ${TITLES[action]}${isKept && action === 'payments' ? ', every time' : ''}. `
	const counts = !isKept
		? ''
		: action === 'payments'
			? 'A Skip counts for the rest of this task. '
			: 'Your answer counts for the rest of this task. '
	return {
		question: action === 'moveToTrash' ? 'Move these to the Trash?' : `OK to go ahead?`,
		detail: `${why}${counts}${input}`,
	}
}

/** The card scrolls: this is long enough for any command worth reading. */
const CARD_CHARACTERS = 2000
/** Of which the last part is the end of what's longer still. */
const CARD_END_CHARACTERS = 500

/**
 * Text as a confirm card shows it: all of it. Cut to its first 90 characters, a command did its worst past where you
 * could read. Line breaks, direction marks and other characters that can't be seen can't push any of it out of sight or
 * make it read as something else.
 */
export function forTheCard({ text }: { text: string }): string {
	const line = text.replace(/\s+/g, ' ').replace(/(?!\u200d)[\p{Cc}\p{Cf}]/gu, '\ufffd').trim()
	const characters = [...line]
	if (characters.length <= CARD_CHARACTERS) return line
	const start = characters.slice(0, CARD_CHARACTERS - CARD_END_CHARACTERS).join('')
	const end = characters.slice(-CARD_END_CHARACTERS).join('')
	return `${start} … ${characters.length - CARD_CHARACTERS} more characters … ${end}`
}

// MARK: Asking the app

/** What the model hears when you tap Skip. */
export const SKIPPED =
	"The user tapped Skip on the confirm card. Don't do it; say in one short sentence that you skipped it."

/** How a card ended: Allow, Skip, or nobody answered it (two minutes went by, or its conversation ended). */
export type CardAnswer = 'allowed' | 'skipped' | 'unanswered'

const waiting = new Map<string, { job: string | null; answer: (answer: CardAnswer) => void }>()

/** Told when a task's card goes up and when it's answered or gone (session.ts: the task is waiting for you). */
let onTaskQuestion: ((change: { job: string; isAsking: boolean }) => void) | null = null

export function watchTaskQuestions({ onChange }: { onChange: (change: { job: string; isAsking: boolean }) => void }) {
	onTaskQuestion = onChange
}

/**
 * Shows the confirm card and waits for Skip / Allow (or "yes" / "no"). No answer in two minutes counts as a Skip, as
 * does a card whose conversation ended, but either is told apart from a Skip you gave: only your answers are kept for
 * the rest of a task (approvals.ts).
 */
export function askCard({
	question,
	detail,
	job,
	target,
}: {
	question: string
	detail: string
	job?: string
	target?: ConfirmTarget | null
}): Promise<CardAnswer> {
	const id = crypto.randomUUID()
	return new Promise((resolve) => {
		const answer = (given: CardAnswer) => {
			clearTimeout(timer)
			if (!waiting.delete(id)) return // answered already
			if (job != null) onTaskQuestion?.({ job, isAsking: false })
			resolve(given)
		}
		const timer = setTimeout(() => {
			emit({ type: 'confirmEnded', id })
			answer('unanswered')
		}, 120_000)
		waiting.set(id, { job: job ?? null, answer })
		const card = { question: forTheCard({ text: question }), detail: forTheCard({ text: detail }) }
		emit({
			type: 'confirm',
			id,
			...card,
			...(job != null ? { job } : {}),
			...(target != null ? { target } : {}),
		})
		if (job != null) onTaskQuestion?.({ job, isAsking: true })
	})
}

/** The card, as yes or no: anything but Allow is a no. */
export async function askUser(card: { question: string; detail: string; job?: string }): Promise<boolean> {
	return (await askCard(card)) === 'allowed'
}

export function resolveConfirm({ id, isAllowed }: { id: string; isAllowed: boolean }) {
	waiting.get(id)?.answer(isAllowed ? 'allowed' : 'skipped')
}

/**
 * A conversation ended (a stopped task, a new conversation) with a question still up: its card goes away as a Skip. It
 * stayed for two minutes, and Allow on it did nothing.
 */
export function endConfirms({ job }: { job: string | null }) {
	for (const [id, question] of [...waiting]) {
		if (question.job !== job) continue
		emit({ type: 'confirmEnded', id })
		question.answer('unanswered')
	}
}
