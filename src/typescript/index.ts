// Zen brain: the conversation and its tasks, on Claude (the Agent SDK) or on ChatGPT (Codex), driven over stdio.
// The Swift menu-bar app spawns this process and talks to it with JSON lines (see protocol.ts).

import { mkdir, writeFile } from 'node:fs/promises'
import { createInterface } from 'node:readline'
import { readFile } from 'node:fs/promises'
import { carryOverNote, recentExchanges } from './carry-over'
import { CodexConversation, deleteCodexThread, lastCodexThread, stopCodexServer } from './codex'
import {
	ZEN_PROMPT,
	CLAUDE_BINARY,
	CODEX_BINARY,
	DEFAULT_PROMPT_FILE,
	ENGINE,
	MEMORY_DIR,
	SESSION_FILE,
	THREADS_DIR,
	WORKSPACE_DIR,
} from './constants'
import { resolveControl, userSpoke } from './control'
import { writeWhole } from './files'
import { stopLeftoverBrains } from './leftover-brains'
import { watchCustomServers } from './mcp-config'
import { Command, emit, log, onAppGone } from './protocol'
import { interruptionNote, STEER_NOTE } from './speech-stream'
import {
	continueTask,
	discardTask,
	forgetThreadTasks,
	loadTasks,
	messageTask,
	openRuns,
	setTaskHost,
	stopTask,
	yourTurnDone,
} from './task-board'
import { sentLedger } from './sent-ledger'
import { flushTaskWrites } from './tasks'
import { findLeftResumeFolders, removeLeftResumeFolders, removeResumeFoldersOnClose } from './thread-archive'
import { resolveConfirm } from './trust'
import { exhaustiveGuard } from './utils'
import { applyWalkthroughEvent, forgetWalkthrough, walkthroughNote } from './walkthrough'

if (CLAUDE_BINARY == null && ENGINE === 'claude') {
	throw new Error('Claude Code is not installed (set ZEN_CLAUDE_PATH or put `claude` on PATH)')
}

/** When this brain began: resume folders made before then were left by one that's gone. */
const STARTED_AT = Date.now()
await Promise.all([MEMORY_DIR, THREADS_DIR, WORKSPACE_DIR].map((dir) => mkdir(dir, { recursive: true })))
void removeLeftResumeFolders({ before: STARTED_AT }).then((count) => {
	if (count > 0) log({ msg: `removed ${count} resume folder(s) an earlier brain left, with what was left of the Claude login` })
})
await writeWhole({ file: DEFAULT_PROMPT_FILE, text: ZEN_PROMPT.trim() + '\n' }).catch(() => {})

/** ChatGPT (Codex) handles the conversation when it's the engine, and its tasks; MCP stays with Claude Code. */
let codex = ENGINE === 'chatgpt' ? new CodexConversation() : null
// After a restart (launch, a settings change), ChatGPT carries on the conversation it was in, as Claude does; one
// that went quiet is left behind, and the new one gets a note of how it ended. Codex starts now, so it's ready.
if (codex != null) {
	const threadId = await lastCodexThread()
	if (threadId != null) {
		codex.continueThread({ threadId })
		log({ msg: `resuming ChatGPT thread ${threadId}` })
	} else {
		const previous = (await readFile(SESSION_FILE, 'utf8').catch(() => '')).trim()
		codex.startOver({ note: carryOverNote({ exchanges: await recentExchanges({ sessionId: previous }) }) })
	}
	codex.prewarm()
	// Tasks run on ChatGPT here: each on a Codex thread of its own (codex-task.ts; task-board.ts keeps them).
	const { CodexTask } = await import('./codex-task')
	setTaskHost({
		engine: 'chatgpt',
		threadId: () => codex?.threadId ?? null,
		addNote: ({ text }) => codex?.addNote({ text }),
		open: ({ task, origin }) => new CodexTask({ task, origin }),
	})
}

/** Leaves ChatGPT's conversation: the next request starts a new one, also after a restart (it resumed the old one). */
async function leaveCodexConversation() {
	codex?.close()
	codex = new CodexConversation()
	await writeFile(SESSION_FILE, '').catch(() => {})
}

/**
 * You deleted a thread. The one being talked in is left: what you said next went on in it, unseen (deleted threads
 * aren't listed) and with all you'd deleted still known. Its tasks are stopped and let go of. Codex's own copy goes
 * too; the app deletes the other files (its tasks' threads among them).
 */
async function forgetCodexThread({ threadId }: { threadId: string }) {
	forgetThreadTasks({ sessionId: threadId })
	const current = codex?.threadId ?? (await readFile(SESSION_FILE, 'utf8').catch(() => '')).trim()
	if (current === threadId) await leaveCodexConversation()
	log({ msg: `thread ${threadId} deleted` })
	await deleteCodexThread({ threadId })
}

// Loading Claude's session module is exclusive to the Claude engine.
const claude = codex == null ? await import('./session') : null

const rl = createInterface({ input: process.stdin, crlfDelay: Infinity })

rl.on('line', async (line) => {
	let cmd: Command
	try {
		cmd = Command.parse(JSON.parse(line))
	} catch (e) {
		log({ msg: `bad command ${line.slice(0, 200)}: ${e}` })
		return
	}
	if (cmd.type === 'confirmResult') return resolveConfirm({ id: cmd.id, isAllowed: cmd.isAllowed })
	if (cmd.type === 'controlResult') return resolveControl(cmd)
	if (cmd.type === 'yourTurnDone') return yourTurnDone(cmd)
	// Another conversation: the last one's walkthrough isn't this one's (a paused one is sent again by the app).
	if (cmd.type === 'reset' || cmd.type === 'continue' || cmd.type === 'forgetThread') forgetWalkthrough(null)
	if (cmd.type === 'walkthroughEvent') {
		const prompt = applyWalkthroughEvent(cmd.event)
		if (prompt == null) return
		const job = cmd.event.job
		// The walkthrough runs on the Mac: once its task has ended, its notes have nowhere to go and that's fine.
		if (job != null) {
			return codex != null
				? messageTask({ job, text: prompt, quiet: true })
				: claude?.messageTask({ job, text: prompt, quiet: true })
		}
		if (codex != null) return codex.say({ text: prompt, seq: cmd.seq ?? 0 })
		return claude?.say({ text: prompt, seq: cmd.seq ?? 0 })
	}
	if (cmd.type === 'say' || cmd.type === 'steer') userSpoke()
	// What goes with the request (Show Zen pictures, the document, dropped files) is listed in its thread: filed once the
	// request is under way, when a new conversation it starts has replaced the old one.
	if (cmd.type === 'say' || cmd.type === 'steer') void sentLedger.record({ items: cmd.sent, job: null })
	// Cut off mid-reply: the model hears what was said aloud and what wasn't, and answers again with the change. With a
	// walkthrough open, it hears where that is.
	const notes =
		cmd.type === 'say'
			? [cmd.interrupted == null ? null : interruptionNote(cmd.interrupted), walkthroughNote(null)].filter((n) => n != null)
			: []
	const said = cmd.type === 'say' && notes.length > 0 ? [...notes, cmd.text].join('\n\n') : null
	if (codex != null) {
		switch (cmd.type) {
			case 'say': codex.say({ text: said ?? cmd.text, seq: cmd.seq ?? 0 }); break
			case 'steer': codex.steer({ text: cmd.text, seq: cmd.seq ?? 0 }); break
			case 'warm':
				codex.prewarm()
				codex.warmUp()
				break
			case 'note': codex.addNote({ text: cmd.text }); break
			case 'interrupt': codex.interrupt({ upTo: cmd.upTo }); break
			case 'reset': await leaveCodexConversation(); break
			case 'mcpStatus': emit({ type: 'mcpStatus', servers: [], problems: [] }); break
			case 'forgetThread': await forgetCodexThread({ threadId: cmd.sessionId }); break
			// A task Claude ran can be stopped or put away here, not carried on (task-board.ts says so).
			case 'messageTask': messageTask(cmd); break
			case 'stopTask': stopTask(cmd); break
			case 'continueTask': continueTask(cmd); break
			case 'discardTask': discardTask(cmd); break
			case 'continue':
				codex.continueThread({ threadId: cmd.sessionId })
				log({ msg: `continuing ChatGPT thread ${cmd.sessionId}` })
				break
			case 'mcpSignIn':
				emit({ type: 'mcpSignIn', name: cmd.name, error: 'This connection belongs to Claude.' })
				break
			default: exhaustiveGuard(cmd)
		}
		return
	}
	if (claude == null) return
	switch (cmd.type) {
		case 'say': claude.say({ text: said ?? cmd.text, seq: cmd.seq ?? 0 }); break
		// Claude reads a message sent mid-turn at its next step, or right after the turn.
		case 'steer': claude.say({ text: `${STEER_NOTE}\n\n${cmd.text}`, seq: cmd.seq ?? 0 }); break
		case 'warm': claude.ensureSession(); break
		case 'note': claude.addNote({ text: cmd.text }); break
		case 'messageTask': claude.messageTask(cmd); break
		case 'stopTask': claude.stopTask(cmd); break
		case 'continueTask': claude.continueTask(cmd); break
		case 'discardTask': claude.discardTask(cmd); break
		case 'interrupt': await claude.interruptSession({ upTo: cmd.upTo }); break
		case 'reset': claude.resetSession(); break
		case 'continue': claude.continueSession(cmd); break
		case 'mcpStatus': await claude.requestMcpStatus(); break
		case 'mcpSignIn': await claude.signInToServer(cmd); break
		case 'forgetThread': await claude.forgetThread(cmd); break
		default: exhaustiveGuard(cmd)
	}
})

let isClosing = false
async function close() {
	if (isClosing) return
	isClosing = true
	// Gone within seconds whatever happens on the way: a step that throws or never settles kept a brain running after
	// its app, Codex's server and all.
	setTimeout(() => process.exit(0), 5_000)
	try {
		// The resumed sessions' copies of their transcript and the login, as they are before the sessions close: the
		// SDK removes each only once its Claude Code has exited, and a brain that exited half-way through that left
		// the rest. A brain starting meanwhile (a settings change) makes its own later, and keeps them.
		const copies = await findLeftResumeFolders({ before: Date.now() }).catch(() => [] as string[])
		codex?.close()
		// ChatGPT's tasks go with Codex: saved as running, they come back cut off, with Continue (Claude's close with
		// closeSession).
		if (codex != null) for (const run of openRuns()) run.close()
		stopCodexServer()
		claude?.closeSession()
		// How a task ended (done, stopped) is saved before the brain goes: a quit just after a task finished left it
		// "running" in the file, and the next launch offered to carry on a task that was done.
		await Promise.race([
			Promise.all([flushTaskWrites(), removeResumeFoldersOnClose({ names: copies })]),
			Bun.sleep(3_000),
		])
	} finally {
		process.exit(0)
	}
}
// Closing stdin is the normal quit on every system, including Windows where there is no SIGTERM.
rl.once('close', close)
process.stdin.once('end', close)
process.stdin.once('error', close)
if (process.platform !== 'win32') process.on('SIGTERM', close)
// The app went without a word: its output can't be written any more (`onAppGone`), or it crashed or was killed and
// launchd (1) took the brain over, perhaps before the brain had even started. Either way the brain goes too, rather
// than run on with nobody to answer.
onAppGone(() => void close())
const parent = process.ppid
if (process.platform !== 'win32') {
	setInterval(() => {
		if (process.ppid === 1 || process.ppid !== parent) void close()
	}, 5_000).unref()
}
// Brains that earlier quits left running, perhaps spinning a core (up to 1.0.18: installing the update that fixed it
// was one such quit) are stopped.
void stopLeftoverBrains().then((pids) => {
	if (pids.length > 0) log({ msg: `stopped ${pids.length} brain(s) left running by earlier quits: ${pids.join(', ')}` })
})
// One failed call in a command handler (an interrupt or an MCP request during a network blip) is an unhandled
// rejection, and Bun exits on those: the brain died and took the conversation in flight with it. Log and carry on;
// the failing request has already reported its own error where it can.
process.on('unhandledRejection', (reason) => {
	log({ msg: `unhandled rejection: ${reason instanceof Error ? (reason.stack ?? reason.message) : String(reason)}` })
})
process.on('uncaughtException', (error) => {
	log({ msg: `uncaught exception: ${error.stack ?? error.message}` })
})

if (claude == null) {
	log({ msg: `engine: chatgpt via ${CODEX_BINARY}` })
	// Earlier tasks, either engine's: one cut off says so now, and ChatGPT's own can be carried on here.
	await loadTasks()
} else {
	log({ msg: `claude code: ${CLAUDE_BINARY}` })
	await claude.loadTasks()
	claude.ensureSession()
	watchCustomServers({ onChange: () => void claude.reloadCustomServers() })
}
emit({ type: 'ready' })
