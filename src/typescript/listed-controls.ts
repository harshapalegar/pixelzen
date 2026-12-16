// The numbered controls Zen listed lately (ui_elements, the fresh list after press or type_into, a marked screenshot),
// so Settings → Privacy can tell what "press 41" is: a Send, a Delete or a Buy now button, which Ask for risky asks about.
//
// The app gives every control a number no other recent one has (control-lists.swift), so what a step is judged to be is
// what it acts on, whatever was listed in between: by a background task, by another press sent along with it, or while
// the confirm card waited.

/** A number from a list, as the list showed it: `button "Send"`, in `app`. */
export type ListedControl = {
	app: string
	/** In a browser, where its window was: `mail.google.com/mail/u/0`, else ''. */
	site: string
	kind: string
	label: string
}

type List = { app: string; site: string; controls: Map<number, ListedControl> }

/** How many lists are kept: as many as the app keeps (ControlLists.kept). */
const KEPT_LISTS = 30

/** The newest last. */
let lists: List[] = []

/**
 * The field type_into typed into last, while nothing has moved the focus since: where Return goes. `isCertain`: only
 * text was typed or edited there since (a key like Tab may have left it).
 */
let typedField: { control: ListedControl; isCertain: boolean } | null = null

/** What comes before the list in a result that carries one after other text (windowIntro, marksIntro: ui-elements.swift). */
export const LIST_INTROS = [
	'The window now, with new numbers:',
	'The numbered boxes are these controls: press or type_into by number.',
]

/** Actions that leave the keyboard focus where it was. */
const KEEPS_FOCUS = new Set([
	'type',
	'key',
	'hold_key',
	'write_clipboard',
	'read_clipboard',
	'read_text',
	'read_document',
	'ui_elements',
	'screenshot',
	'zoom',
	'wait',
	'cursor_position',
	'mouse_move',
	'scroll',
])

/**
 * Keeps what a control result says about the app's lists. Only lists the app wrote count (a ui_elements result, or what
 * follows its intro after a press, a type_into or a marked screenshot): a page's own text, from read_text or the
 * clipboard, can look just like one.
 */
export function noteControlResult({
	action,
	text,
	isError,
}: {
	action: Record<string, unknown>
	text: string
	isError: boolean
}) {
	const name = String(action.name ?? '')
	if (isError) {
		// Nothing new is listed, and who knows where the focus went.
		typedField = null
		return
	}
	if (name === 'type_into') {
		const control = listedControl({ number: action.element })
		typedField = control == null ? null : { control, isCertain: true }
		// Return may have sent it on, and put the focus somewhere else.
		if (typedField != null && String(action.text ?? '').includes('\n')) typedField.isCertain = false
	} else if (!keepsFocus({ action: name })) {
		typedField = null
	} else if (typedField != null && !staysInField({ action: name, text: String(action.text ?? '') })) {
		typedField.isCertain = false
	}
	if (name === 'ui_elements') rememberList({ text, isWholeList: true })
	else if (name === 'press' || name === 'type_into' || name === 'screenshot') {
		rememberList({ text, isWholeList: false })
	}
}

/** Whether an action (a tool's, or a computer_batch step's) leaves the keyboard focus where it was. */
export function keepsFocus({ action }: { action: string }): boolean {
	return KEEPS_FOCUS.has(action)
}

/** Keys that edit the text in a field, or move within it. Tab, Return, Escape and the rest can leave it. */
const EDITING_KEY =
	/^((cmd|command|shift|alt|option|opt|ctrl|control)\+)*(delete|backspace|forwarddelete|del|(arrow)?(left|right)|home|end|space(bar)?)$|^(cmd|command)\+[acvxz]$|^(shift\+)?[a-z0-9]$/

/** Whether an action that keeps the focus surely leaves it in the field, too: typing without Tab or Return, editing. */
export function staysInField({ action, text }: { action: string; text: string }): boolean {
	if (action === 'type') return !/[\n\t]/.test(text)
	if (action === 'key' || action === 'hold_key') return EDITING_KEY.test(text.toLowerCase().replace(/\s+/g, ''))
	return true
}

/** Keeps the list a result carries, if any. */
export function rememberList({ text, isWholeList }: { text: string; isWholeList: boolean }) {
	const lines = text.split('\n')
	// The app adds the list last, after anything a page could have put in the text.
	const intro = lines.findLastIndex((line) => LIST_INTROS.includes(line.trim()))
	if (intro < 0 && !isWholeList) return
	const listed = intro >= 0 ? lines.slice(intro + 1) : lines
	const { app, site } = windowOf({ header: listed[0] ?? '' })
	const controls = new Map<number, ListedControl>()
	for (const line of listed) {
		// `[3] button "Play (k)"`, `[7] text field "Search" = "f1 song"`, `[9] row (selected)`,
		// `[4] link "Go" (out of view)`
		const match = /^\[(\d+)\] (.+)$/.exec(line)
		if (match?.[1] == null || match[2] == null) continue
		const rest = match[2]
		const open = rest.indexOf('"')
		if (open < 0) {
			controls.set(Number(match[1]), { app, site, kind: rest.replace(/\s\(.*\)$/, '').trim(), label: '' })
			continue
		}
		// A label can hold quotes itself: it ends where the value starts, or at the last quote.
		const value = rest.indexOf('" = "', open + 1)
		const close = value >= 0 ? value : rest.lastIndexOf('"')
		controls.set(Number(match[1]), { app, site, kind: rest.slice(0, open).trim(), label: rest.slice(open + 1, close) })
	}
	if (controls.size === 0) return // "No controls Accessibility can see here"
	// Numbers handed out again, after thousands of them: as in the app, they no longer mean what they did.
	lists = lists.filter((list) => ![...controls.keys()].some((number) => list.controls.has(number)))
	lists = [...lists, { app, site, controls }].slice(-KEPT_LISTS)
}

/** A list starts with its window: `Mail — "New Message"`, `Google Chrome — "Inbox" · mail.google.com/mail/u/0`. */
function windowOf({ header }: { header: string }): { app: string; site: string } {
	const app = header.split(' — ')[0]?.split(' · ')[0]?.trim() ?? ''
	// The address is last, after the title (which is the page's to choose, separators included).
	const dot = header.lastIndexOf(' · ')
	const address = dot > header.lastIndexOf('"') ? header.slice(dot + 3).trim() : ''
	return { app, site: address.toLowerCase().replace(/^https?:\/\//, '').replace(/^www\./, '') }
}

/** What a number stands for, or null when it isn't in a recent list (the app refuses those). */
export function listedControl({ number }: { number: unknown }): ListedControl | null {
	const n = typeof number === 'number' ? number : Number(number)
	if (!Number.isInteger(n)) return null
	return lists.findLast((list) => list.controls.has(n))?.controls.get(n) ?? null
}

/** The window the latest list is from: most likely the one in front. */
export function listedWindow(): { app: string; site: string } {
	const { app = '', site = '' } = lists.at(-1) ?? {}
	return { app, site }
}

/** The field Return goes to, if Zen typed into one by number and nothing moved the focus since. */
export function focusedField(): { control: ListedControl; isCertain: boolean } | null {
	return typedField
}

/** For tests: forget everything. */
export function forgetLists() {
	lists = []
	typedField = null
}
