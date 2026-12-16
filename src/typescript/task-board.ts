// The tasks Zen has started, on either engine: where each is (saved in tasks.jsonl, told to the app as `task` events),
// what the thread's task tools do, and Continue, Discard, Stop and messages from the app. The engine this brain runs
// opens each task's session (session.ts on Claude, codex-task.ts on ChatGPT) and reports back what comes of it here.
// A task runs on the engine it started on: on the other one it can be listed, stopped or put away, not carried on.

import { approvals } from './approvals'
import { endYield, hasYielded, isWaitingForWord, releaseScreen, resumeControl, stopControl, userSpoke } from './control'
import { emit, log } from './protocol'
import {
	loadTaskEntries,
	recordTask,
	recordTaskState,
	recordTaskStep,
	RESUME_STEPS,
	resumeNote,
	shownSteps,
	type TaskEngine,
	type TaskState,
	type TaskStep,
	type ThreadHandlers,
} from './tasks'
import { watchTaskQuestions } from './trust'
import { cut } from './utils'
import { ANSWERS, destinationOf, YourTurn } from './your-turn'

/** A task's session, while it's open. */
export type TaskRun = {
	/** Something for it to do: its brief, a follow-up, or the note that carries it on. */
	send({ text }: { text: string }): void
	/** Done with it: what's under way stops, and nothing it still sends counts. */
	close(): void
	/** It has something under way or still to take up (a follow-up came in while it answered). */
	readonly isBusy: boolean
}

/** How a task's session starts: new, or its earlier one picked up again. */
export type TaskOrigin = { kind: 'fresh' } | { kind: 'reopen'; sessionId: string }

/** The engine this brain runs: it opens the tasks' sessions, and the thread's notes go to it. */
export type TaskHost = {
	engine: TaskEngine
	/** The thread being talked in (its session or thread id), whose tasks are "this conversation's". */
	threadId(): string | null
	/** Context for the thread's next request (a task's result, mostly). */
	addNote({ text }: { text: string }): void
	/** Opens a session for `task`; what it's asked follows with `send`. */
	open({ task, origin }: { task: Task; origin: TaskOrigin }): TaskRun
}

/** A task Zen started: live while its session runs, kept (by name) so it can be messaged later. */
export type Task = {
	id: string
	name: string
	/** The engine it runs on (`TaskEngine`, or one a newer PixelZen knows). */
	engine: string
	/** The thread that started it. */
	threadId: string | null
	/** Its session: a Claude session id, or a ChatGPT (Codex) thread id. */
	sessionId: string | null
	run: TaskRun | null
	/** Saved every time it changes (tasks.jsonl), once the task has a session to be found by. */
	status: TaskState
	/** Its latest result, for list_tasks. */
	result: string
	/** That result was an error. */
	isFailed: boolean
	/** Steps it finished (tool calls that came back), counted across restarts. */
	steps: number
	/** The latest of them, for the note that carries it on if it's cut off. */
	recentSteps: TaskStep[]
	/** Its confirm cards up now: while there's one, it's waiting for you. */
	questions: number
	/** What it was asked to do (start_task's brief), saved with its record. Null for one from before 1.0.20. */
	brief: string | null
	/** Carried on after it was cut off: until it finishes, anything risky asks first (it may have happened already). */
	isResuming: boolean
}

const ENGINE_NAMES: Record<string, string> = { claude: 'Claude', chatgpt: 'ChatGPT' }

/** "Claude", "ChatGPT", or the name a newer PixelZen gave its engine. */
export function engineName({ engine }: { engine: string }): string {
	return ENGINE_NAMES[engine] ?? engine
}

/**
 * Why a task can't be run on this engine (null when it can): it carries on in the session it began in, which only its
 * own engine has.
 */
export function otherEngine({ task, engine }: { task: Pick<Task, 'engine' | 'name'>; engine: string }): string | null {
	if (task.engine === engine) return null
	return `The task "${task.name}" runs on ${engineName({ engine: task.engine })}, and Zen is on ${engineName({ engine })} now. Switch to ${engineName({ engine: task.engine })} in Settings → AI to carry it on.`
}

const tasks = new Map<string, Task>()
let host: TaskHost | null = null

/** The engine this brain runs. Set once, as it starts. */
export function setTaskHost(given: TaskHost) {
	host = given
}

/** The thread something sent for `job` belongs to: the task's session, or the conversation's (null: not known yet). */
export function sentSession({ job }: { job: string | null }): string | null {
	if (job == null) return host?.threadId() ?? null
	return tasks.get(job)?.sessionId ?? null
}

/** The sessions open now (tasks running, or answering a follow-up). */
export function openRuns(): TaskRun[] {
	return [...tasks.values()].flatMap((task) => (task.run == null ? [] : [task.run]))
}

/** A carried-on task asks before anything risky until it finishes (trust.ts `decide`). */
export function isResumingTask({ job }: { job: string }): boolean {
	return tasks.get(job)?.isResuming === true
}

/**
 * Earlier tasks, from ~/.pixelzen/tasks.jsonl, so they can be messaged after a restart. One the last brain was still
 * running comes back interrupted (tasks.ts saves that and tells the app), not done; the thread hears of one it can carry
 * on, in case you ask.
 */
export async function loadTasks() {
	for (const entry of await loadTaskEntries()) {
		const { record } = entry
		if (tasks.has(record.taskId)) continue
		tasks.set(record.taskId, {
			id: record.taskId,
			name: record.name,
			engine: entry.engine,
			threadId: record.threadId,
			sessionId: record.sessionId,
			run: null,
			status: entry.state,
			result: '',
			isFailed: entry.state === 'failed',
			steps: entry.stepCount,
			recentSteps: entry.steps.slice(-RESUME_STEPS),
			questions: 0,
			brief: entry.brief,
			isResuming: false,
		})
		if (entry.wasCutOff && entry.engine === host?.engine) {
			host.addNote({
				text: `[Zen restarted while the task "${record.name}" was working, so it was cut off after ${entry.stepCount} step${entry.stepCount === 1 ? '' : 's'}. The user has been told. If they ask to carry it on, use message_task: it picks up where it stopped.]`,
			})
		}
	}
}

/** The thread's task with this name (case and spacing aside); failing that, the latest anywhere. */
function findTask({ name }: { name: string }): Task | null {
	const key = name.trim().toLowerCase()
	const matching = [...tasks.values()].filter((task) => task.name.toLowerCase() === key)
	const threadId = host?.threadId() ?? null
	return matching.findLast((task) => task.threadId === threadId) ?? matching.at(-1) ?? null
}

/**
 * Tells the app where a task is, with how many steps it has done (and, cut off, the latest of them for its card), and
 * the engine it runs on. `isCarriedOn`: the user has just told it something, so it may use the screen again even if they
 * had taken the mouse back from it.
 */
function taskEvent({ task, isCarriedOn = false }: { task: Task; isCarriedOn?: boolean }) {
	const steps =
		task.status === 'interrupted'
			? shownSteps({ entry: { steps: task.recentSteps, stepCount: task.steps } })
			: { step: task.steps }
	emit({
		type: 'task',
		job: task.id,
		name: task.name,
		status: task.status,
		sessionId: task.sessionId,
		engine: task.engine,
		...steps,
		...(isCarriedOn ? { isCarriedOn: true } : {}),
	})
}

/**
 * A task's state changes: saved (in order with its other lines, once it has a session; until then its record and state
 * are written together when the session starts), then the app is told.
 */
function setStatus({
	task,
	status,
	error,
	isCarriedOn = false,
}: {
	task: Task
	status: TaskState
	error?: string
	isCarriedOn?: boolean
}) {
	task.status = status
	// Stop means stop (FOUNDATION-PLAN §4): a task that stopped, was cut off or ended has whatever it still asks of the
	// screen refused (a call left waiting for it too), and lets go of it for the next task in line, until it runs again.
	if (status === 'running' || status === 'waiting' || status === 'queued') resumeControl({ job: task.id })
	else stopControl({ job: task.id })
	if (task.sessionId != null) void recordTaskState({ taskId: task.id, state: status, step: task.steps, error })
	taskEvent({ task, isCarriedOn })
}

/** A task's session began (or changed): saved with its record, so a restart can find it. */
export async function taskSessionStarted({ taskId, sessionId }: { taskId: string; sessionId: string }) {
	const task = tasks.get(taskId)
	if (task == null) return
	if (task.sessionId === sessionId) return
	task.sessionId = sessionId
	taskEvent({ task })
	const record = recordTask({
		taskId,
		name: task.name,
		sessionId,
		threadId: task.threadId,
		at: new Date().toISOString(),
		...(task.brief == null ? {} : { brief: task.brief }),
		engine: task.engine,
	})
	// Where it is, after the record it belongs to: a crash from here on finds it interrupted.
	const state = recordTaskState({ taskId, state: task.status, step: task.steps })
	await Promise.all([record, state])
}

/** A task finished a step (a tool call came back): counted, and saved so a restart knows how far it got. */
export function taskStepDone({ job, tool, summary }: { job: string; tool: string; summary: string }) {
	const task = tasks.get(job)
	if (task == null || task.sessionId == null) return
	task.steps += 1
	task.recentSteps.push({ step: task.steps, tool, summary: cut({ text: summary, max: 160 }), at: new Date().toISOString() })
	if (task.recentSteps.length > RESUME_STEPS) task.recentSteps.shift()
	void recordTaskStep({ taskId: task.id, step: task.steps, tool, summary })
}

/**
 * A task's confirm card went up, or was answered or ended: while one is up it's waiting for you. A task that has
 * finished or stopped meanwhile keeps that state.
 */
function taskAsks({ job, isAsking }: { job: string; isAsking: boolean }) {
	const task = tasks.get(job)
	if (task == null) return
	task.questions = Math.max(0, task.questions + (isAsking ? 1 : -1))
	if (task.run == null || (task.status !== 'running' && task.status !== 'waiting')) return
	const status = task.questions > 0 ? 'waiting' : 'running'
	if (status !== task.status) setStatus({ task, status })
}
watchTaskQuestions({ onChange: taskAsks })

/**
 * The tasks waiting for the user to do something (your-turn.ts): each counts as a card that's up, so the task is
 * `waiting`. A minute is shorter in tests (ZEN_TEST_MINUTE_MS), never in the app.
 */
const yourTurn = new YourTurn({
	minuteMs: Number(process.env.ZEN_TEST_MINUTE_MS) || 60_000,
	emit,
	log: (msg) => log({ msg }),
	onWaiting: ({ job, isWaiting }) => taskAsks({ job, isAsking: isWaiting }),
})

/**
 * A task's needs_user: the card goes up (with Open where it's done, an http or https page or an app; anything else is
 * refused), the thread hears of it in case you tell Zen you're done, and the task gets your answer when it comes.
 */
export async function needsUser({
	job,
	what,
	open,
}: {
	job: string
	what: string
	open?: string
}): Promise<{ text: string; isError: boolean }> {
	const task = tasks.get(job)
	if (task == null || task.run == null) return { text: ANSWERS.stopped(), isError: true }
	const given = destinationOf({ open })
	if ('refused' in given) return { text: given.refused, isError: true }
	const shown = cut({ text: what.replace(/\s+/g, ' ').trim(), max: 200 })
	if (shown === '') return { text: 'Say what the user needs to do (what).', isError: true }
	// The Mac is theirs now: a task waiting for the mouse and keyboard needn't wait for this one.
	releaseScreen({ job })
	host?.addNote({
		text: `[Task "${task.name}" is waiting for the user to do this: ${shown}. If they say they've done it or answer it, pass that on with message_task.]`,
	})
	return { text: await yourTurn.ask({ job, name: task.name, what: shown, destination: given.destination }), isError: false }
}

/** The user answered a task that waits for them: if they'd taken the mouse back from it meanwhile, it may go on. */
function giveScreenBack({ task }: { task: Task }) {
	if (endYield({ job: task.id })) taskEvent({ task, isCarriedOn: true })
}

/** Done on a task's Your turn card. */
export function yourTurnDone({ job }: { job: string }) {
	const task = tasks.get(job)
	if (task != null && yourTurn.waitingFor({ job }) != null) giveScreenBack({ task })
	if (!yourTurn.done({ job })) log({ msg: `your turn: done for task ${job}, which wasn't waiting` })
}

/** The task `run` is the session of, if it still is. */
function taskOf({ run, job }: { run: TaskRun; job: string | null }): Task | null {
	const task = job == null ? undefined : tasks.get(job)
	return task != null && task.run === run ? task : null
}

/**
 * A task is about to report back. If the user took the mouse back from it and nobody has told it to go on, what it says
 * is what's left, not a result: the app hears that it's paused first, so it isn't announced as done.
 */
export function taskReporting({ run, job, isError }: { run: TaskRun; job: string | null; isError: boolean }) {
	const task = taskOf({ run, job })
	if (task == null || isError || run.isBusy || !hasYielded({ job: task.id })) return
	setStatus({ task, status: 'paused' })
}

/** Where a task that ended is: failed, paused (the user took the mouse back before it was through), or done. */
function endState({ task, isError }: { task: Task; isError: boolean }): TaskState {
	if (isError) return 'failed'
	return hasYielded({ job: task.id }) ? 'paused' : 'done'
}

/**
 * A task's session answered (`isError`: with an error). It's finished unless a follow-up came in meanwhile, which it
 * carries on with. The thread hears of it.
 */
export function taskFinished({
	run,
	job,
	text,
	isError,
	request,
}: {
	run: TaskRun
	job: string | null
	text: string
	isError: boolean
	request: string | null
}) {
	const task = taskOf({ run, job })
	if (task == null) {
		run.close()
		return
	}
	task.result = text
	task.isFailed = isError
	if (!run.isBusy) {
		task.run = null // first: a card it closes isn't an answer that sets it running again
		task.isResuming = false
		yourTurn.stop({ job: task.id })
		run.close() // reopened if it's messaged again
		approvals.forget({ job: task.id }) // its next run asks again
		const status = endState({ task, isError })
		// Said already, as it reported back (`taskReporting`).
		if (status !== task.status) setStatus({ task, status, ...(isError ? { error: text } : {}) })
	}
	const ended =
		isError ? 'failed'
		: task.status === 'paused' ? "is paused: the user took the mouse back before it was through. If they want it to go on, use message_task"
		: 'finished'
	host?.addNote({
		text: `[Task "${task.name}" ${ended}; the user was already told, so don't repeat it unless asked. Last request: "${request ?? ''}". Result: ${text}]`,
	})
}

/** A task went quiet with a follow-up answered in the same turn: it's finished, as after its last result. */
export function taskSettled({ run, job }: { run: TaskRun; job: string | null }) {
	const task = taskOf({ run, job })
	if (task == null) return
	task.run = null
	task.isResuming = false
	yourTurn.stop({ job: task.id })
	run.close() // reopened if it's messaged again
	approvals.forget({ job: task.id }) // its next run asks again
	const status = endState({ task, isError: task.isFailed })
	if (status !== task.status) setStatus({ task, status, ...(task.isFailed ? { error: task.result } : {}) })
}

/** What a task that gave the screen back hears when the user tells it to go on. */
export const SCREEN_IS_YOURS =
	"[The user wants you to go on: the mouse and keyboard are yours again, and Zen's screen tools work. Look at the screen first (things may have moved), then finish what's left of the task.]"

/**
 * Sends `text` to a task: into its running session, or by reopening its finished one. A cut-off one is carried on:
 * the note of how far it got and the rule go first, and until it finishes anything risky asks first. False (and
 * nothing done) when it runs on the other engine.
 */
function sendToTask({ task, text }: { task: Task; text: string }): boolean {
	if (host == null || otherEngine({ task, engine: host.engine }) != null) return false
	// It waits for the user (needs_user): this is their answer, not a turn of its own.
	if (task.run != null && text !== '' && yourTurn.waitingFor({ job: task.id }) != null) {
		giveScreenBack({ task })
		return yourTurn.message({ job: task.id, text })
	}
	if (task.status === 'interrupted') {
		const note = resumeNote({ name: task.name, brief: task.brief, steps: task.recentSteps, stepCount: task.steps })
		text = text === '' ? note : `${note}\n\n${text}`
		task.isResuming = true
	}
	if (endYield({ job: task.id }) || task.status === 'paused') {
		userSpoke() // Continue, or their message: they're done with the mouse
		// It was told to stop using the screen and wait: without this it took that to hold still.
		text = text === '' ? SCREEN_IS_YOURS : `${SCREEN_IS_YOURS}\n\n${text}`
	}
	if (task.run == null) {
		const origin: TaskOrigin = task.sessionId == null ? { kind: 'fresh' } : { kind: 'reopen', sessionId: task.sessionId }
		task.run = host.open({ task, origin })
	}
	setStatus({ task, status: task.questions > 0 ? 'waiting' : 'running', isCarriedOn: true })
	task.run.send({ text })
	return true
}

/** What the thread's task tools do. */
export const threadHandlers: ThreadHandlers = {
	async start({ name, brief }) {
		if (host == null) return "Zen can't start tasks yet; try again in a moment."
		const existing = findTask({ name })
		if (existing != null && existing.threadId === host.threadId()) {
			return `There's already a task named "${existing.name}" (${describeStatus({ task: existing })}). Use message_task to change it, or pick another name.`
		}
		const task: Task = {
			id: 't' + crypto.randomUUID().slice(0, 8),
			name: name.trim(),
			engine: host.engine,
			threadId: host.threadId(),
			sessionId: null,
			run: null,
			status: 'running',
			result: '',
			isFailed: false,
			steps: 0,
			recentSteps: [],
			questions: 0,
			brief,
			isResuming: false,
		}
		tasks.set(task.id, task)
		sendToTask({ task, text: brief })
		log({ msg: `task ${task.id} "${task.name}" started on ${host.engine}: ${brief.slice(0, 160)}` })
		return `Started task "${task.name}". Its result will reach the user when it's done; reply in one short sentence.`
	},
	async message({ name, text }) {
		const task = findTask({ name })
		if (task == null) return `No task named "${name}". ${await threadHandlers.list()}`
		// The model doesn't give the screen back by itself: the user has to have said something since they took it.
		if (isWaitingForWord({ job: task.id })) {
			return `Not sent: the user has just taken the mouse back from "${task.name}". Ask them whether it should go on, and wait for their answer.`
		}
		if (!sendToTask({ task, text })) return otherEngine({ task, engine: host?.engine ?? '' }) ?? ''
		log({ msg: `task ${task.id} "${task.name}" messaged: ${text.slice(0, 160)}` })
		return `Sent to "${task.name}"${task.sessionId == null ? '' : ', which is working on it again'}.`
	},
	async list() {
		const threadId = host?.threadId() ?? null
		const own = [...tasks.values()].filter((task) => task.threadId === threadId)
		if (own.length === 0) return 'No tasks in this conversation yet.'
		return own
			.map(
				(task) =>
					`- ${task.name}: ${describeStatus({ task })}${task.result === '' ? '' : `. ${cut({ text: task.result, max: 200 })}`}`,
			)
			.join('\n')
	},
	async stop({ name }) {
		const task = findTask({ name })
		if (task == null) return `No task named "${name}".`
		stopTask({ job: task.id })
		return `Stopped "${task.name}".`
	},
}

/**
 * Messages a task from the Threads window. `quiet`: a note Zen sends on its own (a walkthrough's step), not something
 * the person said, so a task that has ended since is no error to show.
 */
export function messageTask({ job, text, quiet = false }: { job: string; text: string; quiet?: boolean }) {
	const task = tasks.get(job)
	if (task == null) {
		log({ msg: `message for unknown task ${job}${quiet ? ' (a walkthrough note, dropped)' : ''}` })
		if (!quiet) emit({ type: 'result', text: "That task is gone, so I couldn't give it your message.", isError: true })
		return
	}
	if (!sendToTask({ task, text })) {
		log({ msg: `task ${job} "${task.name}" not messaged: it runs on ${task.engine}` })
		if (!quiet) emit({ type: 'result', text: otherEngine({ task, engine: host?.engine ?? '' }) ?? '', isError: true })
		return
	}
	host?.addNote({ text: `[The user sent task "${task.name}" a message from the Threads window: "${text}"]` })
	log({ msg: `task ${task.id} "${task.name}" messaged from Threads: ${text.slice(0, 160)}` })
}

/** The user deleted a thread in the Zen window (the app deletes the files): its tasks are stopped and let go of. */
export function forgetThreadTasks({ sessionId }: { sessionId: string }) {
	for (const task of [...tasks.values()]) {
		if (task.threadId !== sessionId) continue
		// The app hears that a running one stopped: it showed it as running until the next launch.
		stopTask({ job: task.id })
		tasks.delete(task.id)
	}
}

export function stopTask({ job }: { job: string }) {
	const task = tasks.get(job)
	if (task == null) return
	if (task.run == null) {
		// Paused, it has nothing under way: Stop puts it away.
		if (task.status !== 'paused') return
		endYield({ job })
		setStatus({ task, status: 'stopped' })
		log({ msg: `task ${job} "${task.name}" stopped while it was paused` })
		return
	}
	const run = task.run
	endYield({ job })
	task.run = null // first: the cards it closes aren't answers that set it running again
	task.isResuming = false
	yourTurn.stop({ job })
	run.close()
	approvals.forget({ job })
	setStatus({ task, status: 'stopped' })
	log({ msg: `task ${job} "${task.name}" stopped` })
}

/** Continue on the card of a cut-off or paused task: it picks up where it stopped (see `sendToTask`). */
export function continueTask({ job }: { job: string }) {
	const task = tasks.get(job)
	if (task == null) {
		log({ msg: `continue for unknown task ${job}` })
		emit({ type: 'result', text: "That task is gone, so I couldn't carry it on.", isError: true })
		return
	}
	const wasPaused = task.status === 'paused'
	if (task.status !== 'interrupted' && !wasPaused) {
		// Its card was behind: it says where the task really is.
		log({ msg: `task ${job} "${task.name}" not continued: it's ${task.status}` })
		taskEvent({ task })
		return
	}
	if (!sendToTask({ task, text: '' })) {
		log({ msg: `task ${job} "${task.name}" not continued: it runs on ${task.engine}` })
		emit({ type: 'result', text: otherEngine({ task, engine: host?.engine ?? '' }) ?? '', isError: true })
		return
	}
	log({ msg: `task ${job} "${task.name}" continued after ${task.steps} step${task.steps === 1 ? '' : 's'}` })
	host?.addNote({
		text: `[The user carried on the task "${task.name}", which had been ${wasPaused ? 'paused' : 'cut off'}.]`,
	})
}

/** Discard on a cut-off task's card: it stays stopped (whichever engine it ran on). */
export function discardTask({ job }: { job: string }) {
	const task = tasks.get(job)
	if (task == null) return log({ msg: `discard for unknown task ${job}` })
	if (task.status !== 'interrupted') {
		log({ msg: `task ${job} "${task.name}" not discarded: it's ${task.status}` })
		taskEvent({ task })
		return
	}
	setStatus({ task, status: 'stopped' })
	log({ msg: `task ${job} "${task.name}" discarded` })
}

/** A task's state as list_tasks tells the model. */
function describeStatus({ task }: { task: Task }): string {
	const engine = host == null || task.engine === host.engine ? '' : ` (on ${engineName({ engine: task.engine })})`
	switch (task.status) {
		case 'waiting': {
			const what = yourTurn.waitingFor({ job: task.id })
			return what == null ? `waiting for the user to answer its card${engine}` : `waiting for the user to do this: ${what}${engine}`
		}
		case 'interrupted':
			return `interrupted (Zen restarted${task.steps > 0 ? ` after ${task.steps} steps` : ''}; message it to carry on)${engine}`
		case 'paused':
			return `paused (the user took the mouse back before it was through; message it to go on)${engine}`
		case 'unknown':
			return `outcome unknown${engine}`
		default:
			return task.status + engine
	}
}
