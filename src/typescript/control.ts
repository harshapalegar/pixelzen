// Computer control: screenshots, pointer, keyboard, clipboard and apps, as in-process MCP tools.
//
// Claude Code has its own computer use, but only wires it up in interactive sessions, never through
// the SDK. These tools follow its names and parameters, without its per-app permission step: the
// user has given Zen the run of this Mac. The Swift app performs each action, since it holds the
// Accessibility and Screen Recording grants; this file only describes the tools and relays them.

import { tool } from '@anthropic-ai/claude-agent-sdk'
import { readFile, unlink } from 'node:fs/promises'
import { z } from 'zod'
import { approvals, checkedStep } from './approvals'
import { PLATFORM, type Platform } from './platform'
import { noteControlResult, rememberList } from './listed-controls'
import { emit, log, type SentItem } from './protocol'
import { CONVERSATION, ScreenLease } from './screen-lease'
import { sentLedger } from './sent-ledger'
import {
	checkWalkthroughStep,
	forgetWalkthrough,
	rememberWalkthrough,
	walkthroughAt,
	walkthroughSteps,
} from './walkthrough'

const CONTROL_TIMEOUT_MS = 120_000
/** How often a task waiting for the screen looks again. */
const WAIT_POLL_MS = 200

/**
 * What uses the mouse or the keyboard, or brings another app to the front: one task at a time (FOUNDATION-PLAN §4).
 * Looking (screenshots, lists, reading text) never waits, and neither does letting go of the mouse button.
 */
const SCREEN_ACTIONS = new Set([
	'left_click',
	'right_click',
	'middle_click',
	'double_click',
	'triple_click',
	'left_click_drag',
	'left_mouse_down',
	'mouse_move',
	'scroll',
	'type',
	'key',
	'hold_key',
	'press',
	'type_into',
	'open_application',
	// Brings System Settings to the front (SHOW-ME-PLAN §5), though it changes nothing.
	'open_settings_pane',
	'mac_control',
	'computer_batch',
])

/** Who has the mouse and keyboard, and which tasks wait for them. */
const lease = new ScreenLease()
/**
 * Tasks that were stopped, found cut off or ended: whatever they still ask of the Mac is refused until they run again.
 */
const stoppedJobs = new Set<string>()
/**
 * Tasks the app refused the screen because the user took the mouse or keyboard back, until they're messaged again: one
 * that ends like that isn't done, it's paused (task-board.ts).
 */
const yieldedJobs = new Set<string>()
/** Of those, the ones refused since the user last said something: only they can give the screen back. */
const justYieldedJobs = new Set<string>()

/** Whether `job` was refused the screen because the user took it back, and nobody has told it to go on since. */
export function hasYielded({ job }: { job: string }): boolean {
	return yieldedJobs.has(job)
}

/** The user said something to Zen: what it does now is for that, telling a task to go on too. */
export function userSpoke() {
	justYieldedJobs.clear()
	lease.userGaveBack()
}

/** Whether the user took the mouse back from `job` and has said nothing since. */
export function isWaitingForWord({ job }: { job: string }): boolean {
	return justYieldedJobs.has(job)
}

/** The user told `job` to go on: the screen is its to use again. True if it had been refused it. */
export function endYield({ job }: { job: string }): boolean {
	justYieldedJobs.delete(job)
	return yieldedJobs.delete(job)
}

/**
 * A task was stopped, found cut off or ended: from now on what it asks of the Mac is refused (a call waiting for the
 * screen gives up), and it lets go of the screen.
 */
export function stopControl({ job }: { job: string }) {
	stoppedJobs.add(job)
	forgetWalkthrough(job)
	lease.release({ owner: job })
}

/** A task runs (again): Continue, or a message. It may use the Mac. */
export function resumeControl({ job }: { job: string }) {
	stoppedJobs.delete(job)
}

/** Your turn is over (`job` null), or a task's: the screen is free for a task that waits. */
export function releaseScreen({ job }: { job: string | null }) {
	lease.release({ owner: job ?? CONVERSATION })
}

/** Refused, not done: the task was stopped (or had ended) while this was on its way. */
function refused({ job, name }: { job: string; name: string }) {
	log({ msg: `task ${job}: ${name} refused, the task was stopped or had ended` })
	const text = 'This task was stopped, so Zen did not do this. Stop here.'
	return { content: [{ type: 'text' as const, text }], isError: true }
}

/**
 * A task that was told to wait for the mouse and keyboard (another task has them, or your request does): it says so on
 * its card and waits its turn. False if it was stopped meanwhile.
 */
async function waitForScreen({ job, name }: { job: string | null; name: string }): Promise<boolean> {
	const owner = job ?? CONVERSATION
	const holder = lease.owner === CONVERSATION ? 'your request' : `task ${lease.owner}`
	log({ msg: `task ${job}: waiting for the screen (${holder} has it)` })
	emit({ type: 'tool', name: 'mcp__zen__wait_for_screen', summary: 'Waiting for the screen', job })
	const since = Date.now()
	while (true) {
		await Bun.sleep(WAIT_POLL_MS)
		if (job != null && stoppedJobs.has(job)) {
			lease.release({ owner })
			return false
		}
		if (lease.request({ owner, now: Date.now() })) break
	}
	log({ msg: `task ${job}: has the screen after ${((Date.now() - since) / 1000).toFixed(1)} s` })
	// The card goes back to what it's doing.
	emit({ type: 'tool', name: `mcp__zen__${name}`, summary: '', job })
	return true
}

type ControlResult = { text: string; isError: boolean; images: string[]; sent?: SentItem[]; isYielded?: boolean }

/** Ids are this run's own: the app may still answer a call the brain before this one made. */
const RUN = crypto.randomUUID().slice(0, 8)
let controlSeq = 0
const pendingControls = new Map<string, (result: ControlResult) => void>()

export function resolveControl({ id, ...result }: { id: string } & ControlResult) {
	const resolve = pendingControls.get(id)
	pendingControls.delete(id)
	if (resolve != null) return resolve(result)
	// Given up on, or a call of the brain before this one: nobody will look at these pictures of the screen.
	for (const path of result.images) void unlink(path).catch(() => {})
}

/**
 * Has the app perform one action and returns its result as tool content (text plus any screenshots). `job`: the task
 * it's for, or null for the conversation; the app keeps each one's screenshot (what its clicks point into) apart.
 */
export async function control({ action, job }: { action: Record<string, unknown>; job: string | null }) {
	const name = String(action.name)
	if (job != null && stoppedJobs.has(job)) return refused({ job, name })
	// A press or typing you allowed on a card: the app checks the control still reads as it did, in a window still there
	// (the window may have changed while the card waited). Taken first: waiting for the screen can take a while.
	const step = checkedStep({ tool: name, args: action })
	if (step != null && approvals.takeStep({ job, step, now: Date.now() })) action = { ...action, approved: true }
	const isScreen = SCREEN_ACTIONS.has(name)
	// Most of the time the screen is free: the request goes out at once, with no wait in between.
	if (isScreen && !lease.request({ owner: job ?? CONVERSATION, now: Date.now() })) {
		if (!(await waitForScreen({ job, name }))) return refused({ job: job ?? '', name })
	}
	const id = `${RUN}-${++controlSeq}`
	const result = await new Promise<ControlResult>((resolve) => {
		const timer = setTimeout(() => {
			pendingControls.delete(id)
			resolve({ text: PLATFORM === 'mac' ? 'The Mac did not respond in time.' : 'The computer did not respond in time.', isError: true, images: [] })
		}, CONTROL_TIMEOUT_MS)
		pendingControls.set(id, (r) => {
			clearTimeout(timer)
			resolve(r)
		})
		emit({ type: 'control', id, action, ...(job != null ? { job } : {}) })
	})
	// Idle time counts from when the action ended: typing a long text is a use of the keyboard all through.
	if (isScreen) lease.used({ owner: job ?? CONVERSATION, now: Date.now() })
	if (result.isYielded === true && job != null) {
		if (!yieldedJobs.has(job)) justYieldedJobs.add(job)
		yieldedJobs.add(job)
		lease.userTook({ now: Date.now() })
	}
	// What the app's numbers stand for, so the trust check can tell what "press 2" is.
	noteControlResult({ action, text: result.text, isError: result.isError })
	if (name === 'open_settings_pane' && !result.isError) rememberList({ text: result.text, isWholeList: true })
	const content: ({ type: 'text'; text: string } | { type: 'image'; data: string; mimeType: string })[] = [
		{ type: 'text', text: result.text },
	]
	for (const path of result.images) {
		const data = await readFile(path).catch(() => null)
		if (data != null) content.push({ type: 'image', data: data.toString('base64'), mimeType: 'image/jpeg' })
		await unlink(path).catch(() => {})
	}
	// The thread lists what went to the engine: a picture only once it did; a document's text always goes.
	const hasPicture = content.length > 1
	void sentLedger.record({ items: result.sent?.filter((item) => hasPicture || item.kind === 'document'), job })
	return { content, isError: result.isError }
}

/**
 * Numbers, also when a model sends them as text. ChatGPT sent coordinates as ["786","276"] and every click failed with
 * Codex's bare "dynamic tool request failed" (docs/zen/SCREEN-CONTROL-PLAN.md, problem 1).
 */
const number = () => z.coerce.number()
const integer = () => z.coerce.number().int()

/** true or false, also as the text "true"/"false" (z.coerce.boolean would make "false" true). */
const flag = () =>
	z.preprocess((value) => (value === 'true' ? true : value === 'false' ? false : value), z.boolean())

/** A list of numbers given as an array, as "x, y" text, or as {x, y}. */
function numbers({ count }: { count: number }) {
	return z.preprocess(
		(value) => {
			if (typeof value === 'string') return value.replace(/[[\]()]/g, ' ').split(/[\s,]+/).filter(Boolean)
			if (value != null && typeof value === 'object' && !Array.isArray(value) && 'x' in value) {
				const { x, y } = value as { x: unknown; y: unknown }
				return [x, y]
			}
			return value
		},
		// A plain array, not a tuple: a tuple's JSON Schema (`prefixItems`) gave ChatGPT no item type at all.
		z.array(number()).length(count),
	)
}

const coordinate = numbers({ count: 2 }).describe('[x, y] in pixels of the latest screenshot (numbers)')
const region = numbers({ count: 4 }).describe('[x0, y0, x1, y1] in pixels of the latest screenshot (numbers)')
const sketchRegion = numbers({ count: 4 }).describe('[x, y, width, height] in pixels of the latest screenshot (numbers)')
const sketchTarget = z.object({
	element: integer().positive().optional().describe('A control number from ui_elements or a marked screenshot'),
	coordinate: coordinate.optional(),
	region: sketchRegion.optional(),
})

const sketchShape = z.object({
	shape: z.enum(['circle', 'box', 'underline', 'highlight', 'arrow', 'bracket', 'number', 'label', 'path', 'card']),
	target: sketchTarget.optional().describe('Target to draw on: one of element, coordinate or region (for arrows, the start)'),
	from: sketchTarget.optional().describe('Arrow start (alias for target)'),
	to: sketchTarget.optional().describe('Arrow end: one of element, coordinate or region'),
	n: integer().positive().optional().describe('Badge number, for shape "number"'),
	text: z.string().optional().describe('Short text, for shape "label"'),
	points: z.array(coordinate).min(2).optional().describe('Points [[x, y], ...] in screenshot pixels, for shape "path"'),
	title: z.string().optional().describe('Title text, for shape "card"'),
	body: z.string().optional().describe('Body text (up to two lines), for shape "card"'),
	say: integer().min(0).optional().describe('0-based index of the reply sentence this shape belongs to'),
})

type SketchTargetInput = z.infer<typeof sketchTarget>
type SketchShapeInput = z.infer<typeof sketchShape>

function validateSketchTarget(target: SketchTargetInput, label: string): { target: SketchTargetInput } | { error: string } {
	const hasElement = target.element != null
	const hasCoordinate = target.coordinate != null
	const hasRegion = target.region != null
	const count = Number(hasElement) + Number(hasCoordinate) + Number(hasRegion)
	if (count === 0) return { error: `sketch ${label} needs one of element, coordinate or region.` }
	if (count > 1) return { error: `sketch ${label} accepts only one of element, coordinate or region.` }
	if (hasElement) {
		if (!Number.isInteger(target.element) || target.element! < 1) {
			return { error: `sketch ${label} element must be a positive integer.` }
		}
		return { target: { element: target.element } }
	}
	if (hasCoordinate) {
		if (!Array.isArray(target.coordinate) || target.coordinate.length !== 2 || !target.coordinate.every(Number.isFinite)) {
			return { error: `sketch ${label} coordinate needs [x, y] as two finite numbers.` }
		}
		return { target: { coordinate: target.coordinate } }
	}
	if (
		!Array.isArray(target.region) ||
		target.region.length !== 4 ||
		!target.region.every(Number.isFinite) ||
		target.region[2]! <= 0 ||
		target.region[3]! <= 0
	) {
		return { error: `sketch ${label} region needs [x, y, width, height] with positive width and height.` }
	}
	return { target: { region: target.region } }
}

function validateSketchShapes(raw: unknown): { shapes: Record<string, unknown>[] } | { error: string } {
	if (!Array.isArray(raw) || raw.length === 0) return { error: 'sketch needs 1 to 8 shapes.' }
	if (raw.length > 8) return { error: 'sketch accepts at most 8 shapes at once.' }
	const normalized: Record<string, unknown>[] = []
	for (let index = 0; index < raw.length; index++) {
		const num = index + 1
		const item = raw[index] as SketchShapeInput | null | undefined
		if (item == null || typeof item !== 'object' || typeof item.shape !== 'string') {
			return { error: `sketch shape ${num} must be an object with a shape name.` }
		}
		const validShapes = ['circle', 'box', 'underline', 'highlight', 'arrow', 'bracket', 'number', 'label', 'path', 'card']
		if (!validShapes.includes(item.shape)) {
			return { error: `sketch shape ${num} has unknown shape "${item.shape}".` }
		}
		if (item.say != null && (!Number.isInteger(item.say) || item.say < 0)) {
			return { error: `sketch shape ${num} say must be a non-negative sentence index.` }
		}
		const out: Record<string, unknown> = { shape: item.shape }
		if (item.say != null) out.say = item.say

		if (item.shape === 'arrow') {
			if (item.target != null && item.from != null) {
				return { error: `sketch shape ${num} (arrow) accepts either target or from, not both.` }
			}
			const start = item.target ?? item.from
			if (start == null) return { error: `sketch shape ${num} (arrow) needs target (or from) and to.` }
			const checkedStart = validateSketchTarget(start, `shape ${num} target`)
			if ('error' in checkedStart) return checkedStart
			if (item.to == null) return { error: `sketch shape ${num} (arrow) needs to.` }
			const checkedTo = validateSketchTarget(item.to, `shape ${num} to`)
			if ('error' in checkedTo) return checkedTo
			out.target = checkedStart.target
			out.to = checkedTo.target
		} else if (item.shape === 'path') {
			if (item.from != null) return { error: `sketch shape ${num} (path) uses points, not from.` }
			if (
				!Array.isArray(item.points) ||
				item.points.length < 2 ||
				!item.points.every((p) => Array.isArray(p) && p.length === 2 && p.every(Number.isFinite))
			) {
				return { error: `sketch shape ${num} (path) needs at least two [x, y] points.` }
			}
			out.points = item.points
			if (item.target != null) {
				const checked = validateSketchTarget(item.target, `shape ${num} target`)
				if ('error' in checked) return checked
				out.target = checked.target
			}
		} else {
			if (item.from != null) return { error: `sketch shape ${num} (${item.shape}) uses target, not from.` }
			if (item.target == null) {
				return { error: `sketch shape ${num} (${item.shape}) needs target (element, coordinate or region).` }
			}
			const checked = validateSketchTarget(item.target, `shape ${num} target`)
			if ('error' in checked) return checked
			out.target = checked.target
			if (item.shape === 'number') {
				if (item.n == null || !Number.isInteger(item.n) || item.n < 1) {
					return { error: `sketch shape ${num} (number) needs a positive integer n.` }
				}
				out.n = item.n
			} else if (item.shape === 'label') {
				if (typeof item.text !== 'string' || item.text.trim() === '') {
					return { error: `sketch shape ${num} (label) needs non-empty text.` }
				}
				out.text = item.text
			} else if (item.shape === 'card') {
				if (typeof item.title !== 'string' || item.title.trim() === '') {
					return { error: `sketch shape ${num} (card) needs a non-empty title.` }
				}
				out.title = item.title
				out.body = typeof item.body === 'string' ? item.body : ''
			}
		}
		normalized.push(out)
	}
	return { shapes: normalized }
}

export type ControlOptions = { job: string | null; platform?: Platform; capabilities?: string }

/** The app lists its controls. A Mac predating that handshake supports the original set. */
export function availableControls({ platform = PLATFORM, capabilities = process.env.ZEN_CAPABILITIES }: Omit<ControlOptions, 'job'> = {}) {
	const listed = new Set(capabilities?.split(',').map((name) => name.trim()))
	return (name: string) => {
		if (platform !== 'mac' && ['point_at', 'sketch', 'guide_steps', 'mac_control'].includes(name)) return false
		if (platform === 'linux' && name === 'open_settings_pane') return false
		if (capabilities == null) return platform === 'mac'
		return listed.has(name) || (name === 'computer_control' && listed.has('mac_control'))
	}
}

const available = availableControls()
export const hasGuide = ['point_at', 'guide_steps', 'open_settings_pane'].every(available)

/** One step of computer_batch: the same actions and parameters as the single tools. */
const batchStep = z.object({
	action: z.enum([
		'screenshot',
		'zoom',
		'left_click',
		'right_click',
		'middle_click',
		'double_click',
		'triple_click',
		'left_click_drag',
		'left_mouse_down',
		'left_mouse_up',
		'mouse_move',
		'scroll',
		'type',
		'key',
		'hold_key',
		'cursor_position',
		'open_application',
		'read_clipboard',
		'write_clipboard',
		'wait',
	]),
	coordinate: coordinate.optional(),
	start_coordinate: coordinate.optional(),
	region: region.optional(),
	text: z.string().optional(),
	repeat: integer().optional(),
	scroll_direction: z.enum(['up', 'down', 'left', 'right']).optional(),
	scroll_amount: integer().optional(),
	duration: number().optional(),
	app: z.string().optional(),
})

function toAction({ action, start_coordinate, scroll_direction, scroll_amount, ...rest }: z.infer<typeof batchStep>) {
	return {
		name: action,
		startCoordinate: start_coordinate,
		scrollDirection: scroll_direction,
		scrollAmount: scroll_amount,
		...rest,
	}
}

/** The screen-control tools for one conversation: `job` is the task they're for, or null. */
export function makeControlTools({ job, platform = PLATFORM, capabilities }: ControlOptions) {
	const has = availableControls({ platform, capabilities })
	const isMac = platform === 'mac'
	const desktopKey = platform === 'windows' ? 'win' : 'super'
	const enter = isMac ? 'Return' : 'Enter'
	const access = { mac: 'Accessibility', windows: 'UI Automation', linux: 'AT-SPI' }[platform]
	const modifiers = z.string().optional().describe(
		`Modifier keys to hold during the click, e.g. "shift" or "${isMac ? 'cmd' : 'ctrl'}+shift"`,
	)
	const clickShape = { coordinate, text: modifiers }
	const keys = z.string().describe(isMac
		? 'A key or combination, e.g. "return", "escape", "cmd+a", "ctrl+shift+tab"'
		: `A key or combination, e.g. "enter", "escape", "ctrl+a", "alt+tab", "${desktopKey}"`)
	const actions = batchStep.shape.action.options.filter(has)
	const step = actions.length === batchStep.shape.action.options.length
		? batchStep
		: batchStep.extend({ action: z.enum(actions) })
	const run = ({ action }: { action: Record<string, unknown> }) => control({ action, job })
	const clickTool = ({ name, description }: { name: string; description: string }) =>
		tool(name, description, clickShape, ({ coordinate, text }) => run({ action: { name, coordinate, text } }))
	return [
		tool(
			'guide_steps',
			'Register a walkthrough plan once. After registering it, re-read the screen and point at step 1. ' +
				'After each point_at, let the person do the step and end the turn until Zen sends the next update.',
			{ steps: walkthroughSteps.describe('1–20 steps, each with a short caption and what to say') },
			async ({ steps }) => {
				const parsed = walkthroughSteps.safeParse(steps)
				if (!parsed.success) {
					return {
						content: [{ type: 'text', text: 'guide_steps needs 1–20 steps with a caption and say.' }],
						isError: true,
					}
				}
				const walkthroughID = crypto.randomUUID()
				const result = await run({ action: { name: 'guide_steps', steps: parsed.data, walkthroughID } })
				if (!result.isError) {
					rememberWalkthrough(job, {
						id: walkthroughID,
						total: parsed.data.length,
						index: 1,
						state: 'running',
						captions: parsed.data.map((step) => step.caption),
					})
				}
				return result
			},
		),
		tool(
			'open_settings_pane',
			isMac
				? "Open a named pane in macOS System Settings and list its numbered controls for point_at. " +
					'Opening a pane leaves its settings as they are.'
				: 'Open a Windows Settings page and list its controls without changing settings.',
			{ pane: isMac
				? z.string().describe('The pane name, such as Wi-Fi, Displays, or FileVault')
				: z.string().regex(/^ms-settings:[a-z0-9-]*$/i).describe('A Settings URI, e.g. ms-settings:display or ms-settings:network-wifi') },
			({ pane }) => run({ action: { name: 'open_settings_pane', pane } }),
		),
		tool(
			'ui_elements',
			"List the controls of an app's front window, numbered, read through " + access + ": an open dialog's first, then " +
				"the page's (in a browser or a web app), then the app's own, with headings for context. Only what's in view is " +
				'listed unless a filter finds more. Then press or type_into by number: no screenshot, no coordinates, any ' +
				'display. Every list has new numbers; a number stands for the control it was listed with.',
			{
				app: z.string().optional().describe('The app, by name; default: the one the user is in'),
				filter: z
					.string()
					.optional()
					.describe('Only controls whose label or value contains one of these words, e.g. "play" or "brooklyn|continue"'),
				scope: z
					.enum(['auto', 'browser', 'menu', 'all'])
					.optional()
					.describe(
						'"menu": the menu bar (File, Edit, View…) as items to press; "browser": a browser\'s bookmarks and ' +
							'extensions too; "all": out of view too. Default: auto',
					),
			},
			({ app, filter, scope }) => run({ action: { name: 'ui_elements', app, text: filter, scope } }),
		),
		tool(
			'point_at',
			'Show the user one control with a ring and a caption. Give exactly one of element (a number from ' +
				'ui_elements or a marked screenshot) and coordinate (pixels of the latest screenshot, for controls ' +
				'without Accessibility). Use a short caption. For a menu item, this opens the menu and reports its shortcut. ' +
				'In a walkthrough, pass the current step and wait for Zen to send the next update. After something the user ' +
				"says, pass whichever step they're ready for: the walkthrough follows.",
			{
				element: integer().positive().optional().describe('The number of the control'),
				coordinate: coordinate.optional(),
				caption: z.string().describe('A short label, cut to 60 characters if longer'),
				say: z.string().optional().describe('An optional instruction to say to the user'),
				step: z.object({ index: integer().positive(), total: integer().positive() }).optional(),
			},
			async ({ element, coordinate, caption, say, step }) => {
				if ((element == null) === (coordinate == null)) {
					const text = element == null
						? 'point_at needs either element or coordinate.'
						: 'point_at accepts either element or coordinate, but not both.'
					return Promise.resolve({ content: [{ type: 'text', text }], isError: true })
				}
				if (step == null) return run({ action: { name: 'point_at', element, coordinate, caption, say } })
				const checked = checkWalkthroughStep(job, step)
				if (checked.error != null) {
					return Promise.resolve({ content: [{ type: 'text', text: checked.error }], isError: true })
				}
				const result = await run({
					action: { name: 'point_at', element, coordinate, caption, say, step, walkthroughID: checked.id },
				})
				if (!result.isError) walkthroughAt(job, { id: checked.id, index: step.index })
				return result
			},
		),
		tool(
			'sketch',
			'Draw temporary annotations on the user\'s screen only to explain how something on screen works (up to 8 shapes, ' +
				'usually just a few). Always tie each shape to the reply sentence that talks about it with say (0 for the first ' +
				'sentence, 1 for the second, and so on) so every stroke reveals as you say that line; for simple "where is" ' +
				'questions, prefer point_at instead. Target controls with element from ui_elements or a marked screenshot, or ' +
				'use screenshot pixel coordinate [x, y] or region [x, y, width, height] when there is no accessibility target. ' +
				'A new sketch replaces the previous one unless add is true.',
			{
				shapes: z
					.preprocess((value) => {
						if (typeof value !== 'string') return value
						try {
							return JSON.parse(value)
						} catch {
							return value
						}
					}, z.array(sketchShape).min(1).max(8))
					.describe('1–8 shapes to draw on screen'),
				caption: z.string().optional().describe('Optional short title describing the sketch'),
				add: flag().optional().describe('Keep existing drawings and add these instead of replacing them (default false)'),
			},
			({ shapes, caption, add }) => {
				const checked = validateSketchShapes(shapes)
				if ('error' in checked) {
					return Promise.resolve({ content: [{ type: 'text', text: checked.error }], isError: true })
				}
				return run({ action: { name: 'sketch', shapes: checked.shapes, caption, add: add ?? false } })
			},
		),
		tool(
			'press',
			'Press a control from a list: a button, link, tab, checkbox, menu item or row. Answers with the ' +
				"window's new list (new numbers), so there's no need to list again.",
			{ element: integer().describe('Its number in the list') },
			({ element }) => run({ action: { name: 'press', element } }),
		),
		tool(
			'type_into',
			'Type text into a field from a list: Zen brings its app forward and focuses the field first, then ' +
				'reports what the field reads. End with "\\n" to press ' + enter + ' (then you get the window\'s new list).',
			{
				element: integer().describe('Its number in the list'),
				text: z.string().describe('What to type'),
			},
			({ element, text }) => run({ action: { name: 'type_into', element, text } }),
		),
		tool(
			'read_text',
			"Read the text in an app's front window through " + access + " (a web page, a document, an email) without a " +
				'screenshot.',
			{ app: z.string().optional().describe('The app, by name; default: the frontmost app') },
			({ app }) => run({ action: { name: 'read_text', app } }),
		),
		tool(
			'read_document',
			'Read a local document (PDF, DOCX, RTF, Markdown, CSV, plain text) or the document/web page currently in front. ' +
				'Omit path to read the document in front. For a section, pass the path from the document header and its section number.',
			{
				path: z.string().min(1).optional().describe('File path or browser reference from the document header'),
				section: z
					.preprocess((value) => (typeof value === 'boolean' || value === '' ? Number.NaN : value), integer().positive())
					.optional()
					.describe('1-based section number from the outline'),
			},
			({ path, section }) => run({ action: { name: 'read_document', path, section } }),
		),
		tool(
			isMac ? 'mac_control' : 'computer_control',
			`One-step ${isMac ? 'Mac' : 'computer'} actions with no screenshot: the volume, music and video playback (any player), dark or light ` +
				'mode, opening a URL or an app.',
			{
				action: z.enum([
					'volume_up',
					'volume_down',
					'set_volume',
					'mute',
					'unmute',
					'play_pause',
					'next_track',
					'previous_track',
					'dark_mode',
					'light_mode',
					'open_url',
					'open_app',
				]),
				value: z.string().optional().describe('set_volume: 0 to 100 · open_url: the URL · open_app: the app name'),
			},
			({ action, value }) => run({ action: { name: 'mac_control', command: action, text: value } }),
		),
		tool(
			'screenshot',
			'Take a screenshot of the display showing the frontmost window. Everything on screen is visible. ' +
				'Click, scroll and drag coordinates are pixels in the most recent screenshot, so take one before pointing at ' +
				'anything and again after the screen changes. With marks: true, each control of the front window gets a ' +
				'numbered box and the list comes with it: press or type_into by number instead of clicking.',
			{ marks: flag().optional().describe('Number the front window\'s controls on the image') },
			({ marks }) => run({ action: { name: 'screenshot', marks } }),
		),
		tool(
			'zoom',
			'Look closer at part of the latest screenshot, at higher resolution: small text, icons, fine detail. ' +
				'Read-only. Coordinates for later clicks still refer to the full screenshot, never to the zoomed image.',
			{ region },
			({ region }) => run({ action: { name: 'zoom', region } }),
		),
		clickTool({ name: 'left_click', description: 'Left-click at a point on the screen.' }),
		clickTool({ name: 'right_click', description: 'Right-click at a point, which usually opens a context menu.' }),
		clickTool({ name: 'middle_click', description: 'Middle-click (the scroll-wheel button) at a point.' }),
		clickTool({ name: 'double_click', description: 'Double-click at a point. Selects a word in most text fields.' }),
		clickTool({ name: 'triple_click', description: 'Triple-click at a point. Selects a line in most text fields.' }),
		tool(
			'left_click_drag',
			'Press the left button, move to the target and release: dragging files, sliders, selections, window edges.',
			{
				coordinate: coordinate.describe('Where to release, [x, y] in pixels of the latest screenshot'),
				start_coordinate: coordinate
					.optional()
					.describe('Where to press, [x, y]; defaults to where the pointer is now'),
			},
			({ coordinate, start_coordinate }) =>
				run({ action: { name: 'left_click_drag', coordinate, startCoordinate: start_coordinate } }),
		),
		tool(
			'left_mouse_down',
			'Press the left button where the pointer is and keep it held. Position the pointer with mouse_move first, and release with left_mouse_up.',
			{},
			() => run({ action: { name: 'left_mouse_down' } }),
		),
		tool('left_mouse_up', 'Release the left button where the pointer is. Safe to call when it is not held.', {}, () =>
			run({ action: { name: 'left_mouse_up' } }),
		),
		tool(
			'mouse_move',
			'Move the pointer without clicking, for example to reveal hover states.',
			{ coordinate },
			({ coordinate }) => run({ action: { name: 'mouse_move', coordinate } }),
		),
		tool(
			'scroll',
			'Scroll at a point on the screen.',
			{
				coordinate,
				scroll_direction: z.enum(['up', 'down', 'left', 'right']),
				scroll_amount: integer().describe('How far, in wheel notches (3 is a small scroll, 10 about a page)'),
			},
			({ coordinate, scroll_direction, scroll_amount }) =>
				run({
					action: { name: 'scroll', coordinate, scrollDirection: scroll_direction, scrollAmount: scroll_amount },
				}),
		),
		tool(
			'type',
			'Type text into whatever has keyboard focus, as if on the keyboard. Newlines press ' + enter + '. For shortcuts use key.',
			{ text: z.string() },
			({ text }) => run({ action: { name: 'type', text } }),
		),
		tool(
			'key',
			isMac
				? 'Press a key or key combination, including system shortcuts such as cmd+tab or cmd+q.'
				: `Press a key or key combination, e.g. ctrl+c, alt+tab or ${desktopKey}.`,
			{ text: keys, repeat: integer().optional().describe('How many times to press it (default 1)') },
			({ text, repeat }) => run({ action: { name: 'key', text, repeat } }),
		),
		tool(
			'hold_key',
			'Press and hold a key or combination for a duration, then release it.',
			{ text: keys, duration: number().describe('Seconds to hold (up to 30)') },
			({ text, duration }) => run({ action: { name: 'hold_key', text, duration } }),
		),
		tool('cursor_position', 'Where the pointer is now, in pixels of the latest screenshot.', {}, () =>
			run({ action: { name: 'cursor_position' } }),
		),
		tool(
			'open_application',
			'Open an app, or bring it to the front if it is already running.',
			{ app: z.string().describe(isMac ? 'The app name, e.g. "Notes", or its bundle identifier' : 'The app name') },
			({ app }) => run({ action: { name: 'open_application', app } }),
		),
		tool(
			'switch_display',
			'Choose which monitor screenshots capture, when the app you need is on another one. ' +
				'The screenshot tool names the monitor it captured and lists the others. Pass "auto" to follow the frontmost window again.',
			{ display: z.string().describe('A monitor name from a screenshot result, or "auto"') },
			({ display }) => run({ action: { name: 'switch_display', display } }),
		),
		tool('read_clipboard', 'Read the clipboard as text.', {}, () => run({ action: { name: 'read_clipboard' } })),
		tool('write_clipboard', 'Put text on the clipboard.', { text: z.string() }, ({ text }) =>
			run({ action: { name: 'write_clipboard', text } }),
		),
		tool(
			'wait',
			'Wait, for example while something loads.',
			{ duration: number().describe('Seconds (up to 30)') },
			({ duration }) => run({ action: { name: 'wait', duration } }),
		),
		tool(
			'computer_batch',
			'Run several actions in one call, in order, stopping at the first that fails. Every separate tool call costs seconds, ' +
				'so batch whenever you can predict the steps: click a field, type into it, press ' + enter + ', take a screenshot.',
			{
				// A model sometimes sends the list as JSON text.
				actions: z.preprocess((value) => {
					if (typeof value !== 'string') return value
					try {
						return JSON.parse(value)
					} catch {
						return value
					}
				}, z.array(step).min(1)),
			},
			({ actions }) => run({ action: { name: 'computer_batch', actions: actions.map(toAction) } }),
		),
	].filter(({ name }) => has(name) && (name !== 'computer_batch' || actions.length > 0))
}
