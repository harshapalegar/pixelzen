// JSON-lines protocol between the Swift app and this process.
//
// stdin  (from app): {type:"say", text, seq, interrupted?: {heard, unheard}} | {type:"messageTask", job, text}
//                    | {type:"stopTask", job}
//                    | {type:"continueTask", job} | {type:"discardTask", job}: a cut-off task's Continue and Discard
//                    | {type:"steer", text, seq}: more for the request being worked on (a new request if none is)
//                    | {type:"warm"}: the user is about to talk; get the engine ready if it isn't
//                    | {type:"note", text}: something Zen did on its own, sent ahead of the next request
//                    | {type:"interrupt", upTo?}: stop everything, or only what answers requests up to that number
//                    | {type:"reset"} | {type:"continue", sessionId}
//                    | {type:"mcpSignIn", name}
//                    | {type:"forgetThread", sessionId}: the user deleted that thread (and its tasks)
// stdout (to app):   {type:"ready"} | {type:"tool", name, summary} | {type:"text", text}
//                    | {type:"result", text, isError, isInterrupted?, isDelegated?, unspoken?, seq?}
//                    | {type:"started", seq}: the engine took the request · {type:"firstText", seq}: it began writing
//                    | {type:"speak", text, seq}: a finished sentence of the reply, to say before the reply is done
//                    | {type:"screen", reason} | {type:"log", msg}
//                    | {type:"idle", seq} | {type:"control", id, action}
//                    | {type:"mcpStatus", servers: [{name, status, error, source, tools}], problems: [{name, error}]}
//                    | {type:"task", job, name, status, sessionId, step, steps?}: a task started, was messaged,
//                      finished, stopped or was cut off. `step`: the steps it has done; `steps`, on a cut-off one, the
//                      latest of them ([{tool, summary}]) for its card
//                    | {type:"skills", skills: [{name, description, argumentHint}]}: the skills Zen can use
//                    | {type:"mcpSignIn", name, url, error}: a server's sign-in page was opened (or couldn't be)
//                    | {type:"mcpSignInDone", name, status}: it connected, failed, or the sign-in timed out
// {type:"mcpStatus"} on stdin asks for one; it's also sent when servers connect or mcp.json changes.
// `control` asks the app to operate the Mac (see control.ts); it answers with
// {type:"controlResult", id, text, isError, images, sent?} on stdin, `images` being JPEG paths to attach and `sent`
// what they show (sent-ledger.ts); `say` and `steer` carry `sent` too, for the pictures, document and files with them.
// tool, text, result, screen and control carry `job` (the task id) when they come from a task.
// {type:"confirm", id, question, detail, job?, target?} asks for Skip / Allow before a risky step (Settings → Privacy);
// the app answers {type:"confirmResult", id, isAllowed}.
// {type:"yourTurn", id, job, name, what, open?, isReminder, minutes}: a task waits for the user to do something
// (your-turn.ts). `open`: {kind:"page", url, site} or {kind:"app", name}. `isReminder`: shown again after `minutes`,
// not said. {type:"yourTurnEnded", id, job, reason}: it doesn't any more (done, message, timedOut, stopped). The app
// sends {type:"yourTurnDone", job} for Done on its card.
// `isDelegated`: the thread's turn only handed the request to a task, so its reply is an acknowledgement.
// `unspoken`: set when `speak` sentences went out for this result: the part of `text` they didn't cover.
// `interrupted` on `say`: the user cut Zen off mid-reply; `heard` is what was said aloud, `unheard` the rest.
// `seq` on what comes of a request is that request's number: the latest one a turn answers (a request sent mid-turn
// can be folded into it). A `result` without one answers nothing asked: a background command ended, say.
// `idle` means the thread has nothing left to do (queued requests included); `seq` is the
// sequence number of the latest `say` it had received.

import { z } from 'zod'
import { forTheUser } from './speech-stream'

/** Something the app sent to the engine (a screenshot, a document…), for the thread's list (sent-ledger.ts). */
export const SentItem = z.object({
	kind: z.enum(['screenshot', 'zoom', 'window', 'crop', 'document', 'file']),
	app: z.string().optional(),
	detail: z.string().optional(),
	redactedFields: z.number().int().min(0),
	redactedWindows: z.array(z.string()),
})
export type SentItem = z.infer<typeof SentItem>

export const Command = z.discriminatedUnion('type', [
	z.object({
		type: z.literal('say'),
		text: z.string(),
		seq: z.number().optional(),
		interrupted: z.object({ heard: z.string(), unheard: z.string() }).optional(),
		sent: z.array(SentItem).optional(),
	}),
	z.object({
		type: z.literal('steer'),
		text: z.string().min(1),
		seq: z.number().optional(),
		sent: z.array(SentItem).optional(),
	}),
	z.object({ type: z.literal('warm') }),
	z.object({ type: z.literal('note'), text: z.string().min(1) }),
	z.object({ type: z.literal('messageTask'), job: z.string(), text: z.string().min(1) }),
	z.object({ type: z.literal('stopTask'), job: z.string() }),
	z.object({ type: z.literal('continueTask'), job: z.string() }),
	z.object({ type: z.literal('discardTask'), job: z.string() }),
	z.object({ type: z.literal('interrupt'), upTo: z.number().optional() }),
	z.object({ type: z.literal('reset') }),
	z.object({ type: z.literal('continue'), sessionId: z.string().regex(/^[0-9a-f-]{36}$/) }),
	z.object({ type: z.literal('mcpStatus') }),
	z.object({ type: z.literal('mcpSignIn'), name: z.string().min(1) }),
	z.object({ type: z.literal('forgetThread'), sessionId: z.string().regex(/^[0-9a-f-]{36}$/) }),
	z.object({
		type: z.literal('controlResult'),
		id: z.string(),
		text: z.string(),
		isError: z.boolean(),
		images: z.array(z.string()),
		sent: z.array(SentItem).optional(),
		// Refused, or cut short, because the user took the mouse or keyboard back.
		isYielded: z.boolean().optional(),
	}),
	z.object({ type: z.literal('confirmResult'), id: z.string(), isAllowed: z.boolean() }),
	z.object({ type: z.literal('yourTurnDone'), job: z.string() }),
	// A walkthrough moved on (SHOW-ME-PLAN §6a): the plan is kept in step, and the engine is asked to point at the next
	// step when `reread` is set (`seq` numbers that turn).
	z.object({
		type: z.literal('walkthroughEvent'),
		seq: z.number().optional(),
		event: z.object({
			kind: z.enum(['stepDone', 'stepSkipped', 'stepChanged', 'paused', 'resumed', 'failed', 'finished']),
			id: z.string(),
			job: z.string().optional(),
			index: z.number().int(),
			total: z.number().int(),
			previousIndex: z.number().int(),
			caption: z.string(),
			say: z.string(),
			message: z.string().optional(),
			reread: z.boolean(),
		}),
	}),
])
export type Command = z.infer<typeof Command>

// The app reading the brain's output has gone: it quit, crashed or was killed before the brain did. Nothing more is
// written. Without this, the write failed (EPIPE), the failure came back as an uncaught error, and its log line was
// another failed write, round and round without a pause: the brain held a core at 100% and never got as far as
// exiting (2026-12-05: two left running for half an hour after quits, one crashed after 77 minutes).
let isAppGone = false
const appGone: (() => void)[] = []
function appGoneOnce() {
	if (isAppGone) return
	isAppGone = true
	for (const handler of appGone.splice(0)) handler()
}
process.stdout.on('error', appGoneOnce)
process.stdout.on('close', appGoneOnce)

/** Calls `handler` once the app reading the brain's output has gone (`index.ts`: the brain closes too). */
export function onAppGone(handler: () => void) {
	if (isAppGone) handler()
	else appGone.push(handler)
}

export function emit(obj: Record<string, unknown>) {
	if (isAppGone) return
	// What's spoken or shown as the reply, cleaned of chat-window markup once, here, for both engines.
	if (obj.type === 'speak' || obj.type === 'result') {
		for (const key of ['text', 'unspoken'] as const) {
			if (typeof obj[key] === 'string') obj = { ...obj, [key]: forTheUser({ text: obj[key] }) }
		}
	}
	// Half a character (an emoji cut in two by whoever made the text) would cost the app the whole message.
	const line = JSON.stringify(obj, (_, value) => (typeof value === 'string' ? value.toWellFormed() : value))
	try {
		process.stdout.write(line + '\n')
	} catch {
		appGoneOnce()
	}
}

export function log({ msg }: { msg: string }) {
	emit({ type: 'log', msg })
}
