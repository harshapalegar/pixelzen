// session.ts (the Claude thread and its tasks) against a fake Claude Code: each scenario in fixtures/fake-claude.ts
// runs in its own Bun process with HOME in a temporary folder, so the real ~/.pixelzen is never touched.

import { describe, expect, test } from 'bun:test'
import { mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

const HARNESS = join(import.meta.dir, 'fixtures', 'fake-claude.ts')
const EFFORT = 'high'

/** The task every scenario finds in tasks.jsonl (the lines after it: `tasks`). */
const TASK = { taskId: 'tfake1', name: 'build check', sessionId: 'task-session-0', threadId: null, at: '' }

async function run({
	scenario,
	trust,
	tasks = [],
}: {
	scenario: string
	trust?: string
	tasks?: object[]
}): Promise<Record<string, any>> {
	const home = await mkdtemp(join(tmpdir(), 'zen-session-'))
	try {
		// Stands in for /usr/bin/open: records what it was asked to open.
		const bin = join(home, 'bin')
		await mkdir(bin)
		await writeFile(join(bin, 'open'), `#!/bin/sh\nprintf '%s\\n' "$*" >> "${join(home, 'opened')}"\n`, { mode: 0o755 })
		await mkdir(join(home, '.pixelzen'), { recursive: true })
		const lines = [TASK, ...tasks].map((line) => JSON.stringify(line) + '\n')
		await writeFile(join(home, '.pixelzen', 'tasks.jsonl'), lines.join(''))
		const child = Bun.spawn([process.execPath, HARNESS, scenario], {
			env: {
				...process.env,
				HOME: home,
				PATH: `${bin}:${process.env.PATH}`,
				ZEN_FAKE_CLAUDE_HOME: home,
				ZEN_EFFORT: EFFORT,
				ZEN_CWD: home,
				ZEN_TRUST: trust ?? 'askForRisky',
			},
			stdout: 'pipe',
			stderr: 'pipe',
		})
		const [out, err] = await Promise.all([new Response(child.stdout).text(), new Response(child.stderr).text()])
		await child.exited
		const line = out.split('\n').find((l) => l.startsWith('{"type":"observed"'))
		if (line == null) throw new Error(`${scenario} printed nothing to check:\n${out}\n${err}`)
		const observed = JSON.parse(line)
		if (observed.error != null) throw new Error(`${scenario}: ${observed.error}\n${(observed.logs ?? []).join('\n')}`)
		const opened = Bun.file(join(home, 'opened'))
		return { ...observed, opened: (await opened.exists()) ? (await opened.text()).trim().split('\n') : [] }
	} finally {
		await rm(home, { recursive: true, force: true })
	}
}

describe('the answer style (memory.ts)', () => {
	test('goes with the instructions of the thread and of a task, and both have its tool', async () => {
		const seen = { saysHow: true, style: 'The yes or no first, then one reason.', hasTool: true }
		expect(await run({ scenario: 'answerStyleInTheThread' })).toMatchObject(seen)
		expect(await run({ scenario: 'answerStyleInATask' })).toMatchObject(seen)
	})

	test('with none saved, only how to keep one', async () => {
		expect(await run({ scenario: 'noAnswerStyleYet' })).toMatchObject({ saysHow: true, style: null, hasTool: true })
	})
})

describe('a server asking for a page to be opened', () => {
	const pages = ['https://zen-test.invalid/skipped', 'https://zen-test.invalid/allowed?state=1']

	test('opens only with your OK, and only a web page', async () => {
		for (const trust of ['askForRisky', 'readOnly']) {
			const observed = await run({ scenario: 'pagesServersAskFor', trust })
			expect(observed.answers).toEqual(['decline', 'accept', 'decline', 'decline', 'decline'])
			expect(observed.opened).toEqual([pages[1]])
			expect(observed.signIns).toEqual([pages[1]])
			const card = { question: 'Open this to continue?', detail: 'Sign in to Calendar (zen-test.invalid)' }
			expect(observed.cards).toEqual([card, card])
		}
	})

	test('asks for a task on the task', async () => {
		const observed = await run({ scenario: 'pageATasksServerAsksFor' })
		expect(observed).toMatchObject({ job: 'tfake1', ended: true, action: 'decline', opened: [] })
	})
})

describe('stopping a turn', () => {
	test('a request said while the stop is on its way can still be stopped', async () => {
		const observed = await run({ scenario: 'requestSaidWhileStopping' })
		expect(observed.interrupts).toBe(2)
		expect(observed.results.map((r: any) => r.isInterrupted)).toEqual([true, true])
	})

	test('a stopped turn counts as answered: the next short question takes the quick lane', async () => {
		const observed = await run({ scenario: 'quickLaneAfterAStop' })
		expect(observed.calls).toEqual([
			'input research flights to Lisbon for May and compare prices',
			'effort low',
			'input how are you today',
		])
	})

	test("a stopped quick turn doesn't leave low effort for the work that follows", async () => {
		const observed = await run({ scenario: 'effortAfterAStoppedQuickTurn' })
		expect(observed.calls).toEqual([
			'effort low',
			'input how are you today',
			`effort ${EFFORT}`,
			'input research flights to Lisbon for May and compare prices',
		])
	})

	test("a quick answer still hands Settings' effort back", async () => {
		const observed = await run({ scenario: 'effortAfterAQuickAnswer' })
		expect(observed.calls).toEqual([
			'effort low',
			'input how are you today',
			`effort ${EFFORT}`,
			'input research flights to Lisbon for May and compare prices',
		])
		expect(observed.results.map((r: any) => r.text)).toEqual(['Doing well.'])
	})
})

describe('which request a reply answers', () => {
	test("a reply that comes while another request waits keeps its own request's number", async () => {
		const observed = await run({ scenario: 'replyWhileAnotherWaits' })
		expect(observed.heard).toEqual([
			'started 1',
			'speak 1: The capital is Lima.',
			'speak 1: It sits on the coast.', // the next request had been said by then
			'result 1: The capital is Lima. It sits on the coast.',
			'started 2',
			'speak 2: About ten million.', // it wasn't spoken as it was written
			'result 2: About ten million.',
			'idle 2',
		])
	})

	test('a request folded into the turn is answered by it, at once', async () => {
		const observed = await run({ scenario: 'replyToARequestFoldedIn' })
		expect(observed.heard).toEqual(['started 1', 'started 2', 'result 2: It is open and printing.', 'idle 2'])
		expect(observed.idleMs).toBeLessThan(500)
		expect(observed.logs.filter((l: string) => l.startsWith('settled'))).toEqual([])
	})

	test("an idle from before a request arrived isn't that request's", async () => {
		const observed = await run({ scenario: 'idleBeforeTheNextOneArrives' })
		expect(observed.meanwhile).toEqual(['started 1', 'result 1: Lima.'])
		expect(observed.heard.slice(2)).toEqual(['result 2: Santiago.', 'idle 2'])
	})

	test('a turn Claude Code starts itself answers nothing asked', async () => {
		const observed = await run({ scenario: 'turnOfItsOwn' })
		expect(observed.heard).toEqual([
			'started 1',
			'result 1: It is building.',
			'idle 1',
			'result -: The build finished.',
			'idle 1',
		])
	})

	test("with an older Claude Code replies go by the latest request, and two answered together don't linger", async () => {
		const observed = await run({ scenario: 'olderClaude' })
		expect(observed.heard).toEqual([
			'started 1',
			'speak 1: The capital is Lima.',
			'result 1: The capital is Lima.',
			'idle 1',
			'started 3',
			'speak 3: Santiago, and Sucre.',
			'result 3: Santiago, and Sucre.',
			'idle 3',
		])
		expect(observed.calls.slice(-2)).toEqual(['effort low', 'input how are you today'])
	}, 10_000)
})

describe('stopping what else was asked', () => {
	test('a stop takes the requests queued behind the turn with it', async () => {
		const observed = await run({ scenario: 'stopReachesTheQueue' })
		expect(observed.stops).toEqual([{ cancelQueued: true }])
		expect(observed.heard).toEqual(['started 1', 'stopped', 'idle 2'])
		expect(observed.calls).toEqual(['effort low', 'input how are you today']) // nothing is outstanding
	})

	test("what a Claude Code can't cancel with the stop is cancelled one by one", async () => {
		const observed = await run({ scenario: 'stopReachesTheQueueOfAnOlderClaude' })
		expect(observed.stops).toHaveLength(2) // not the message Zen never sent
		expect(observed.isQueuedOne).toBe(true)
		expect(observed.heard).toEqual(['started 1', 'stopped', 'idle 2'])
	})

	test('talking over a reply stops that one only', async () => {
		const observed = await run({ scenario: 'stopOnlyTheReply' })
		expect(observed.stops).toEqual([{ cancelQueued: false }])
		expect(observed.heard).toEqual([
			'started 1',
			'speak 1: The capital is Lima.', // and nothing more of it
			'stopped',
			'started 2',
			'result 2: The lights are off.',
			'idle 2',
		])
		expect(observed.isLateStopIgnored).toBe(true)
	})

	test('a reply cut off a moment too late takes nothing newer with it', async () => {
		const observed = await run({ scenario: 'stopOfAReplyThatIsDone' })
		expect(observed.interrupts).toBe(0)
		expect(observed.heard).toEqual([
			'started 1',
			'result 1: The capital is Lima.',
			'started 2',
			'result 2: The lights are off.',
			'idle 2',
		])
	})

	test('a request handed over while Claude Code starts is taken back before it reads it', async () => {
		const observed = await run({ scenario: 'stopOnceHandedOver' })
		expect(observed.isUpAlready).toBe(false)
		expect(observed.inputs).toEqual([])
		expect(observed.heard).toEqual(['stopped'])
	})

	test("a stop that found nothing under way isn't the next request's", async () => {
		const observed = await run({ scenario: 'stopThatFoundNothing' })
		expect(observed.heard.at(-1)).toBe('error 2: Error: error_during_execution')
		expect(observed.heard).not.toContain('stopped')
	})

	test('a request stopped before Claude Code is up never reaches it', async () => {
		const observed = await run({ scenario: 'stopBeforeItStarts' })
		expect(observed.inputsThen).toEqual([])
		expect(observed.heard).toEqual(['stopped'])
		expect(observed.inputs).toEqual(['[Zen turned the volume down]\n\nresearch hotels in Lisbon for May'])
	})

	test("a reply finished just before the stop isn't said, and the next request's error is its own", async () => {
		const observed = await run({ scenario: 'stopTooLate' })
		expect(observed.heard).toEqual(['started 1', 'stopped', 'idle 1', 'error 2: Error: error_during_execution'])
	})

	test('a stop reaches a turn Claude Code started itself', async () => {
		const observed = await run({ scenario: 'stopATurnOfItsOwn' })
		expect(observed.heard).toEqual(['started 1', 'result 1: It is building.', 'idle 1', 'stopped', 'idle 1'])
		expect(observed.interruptsThen).toBe(1)
		expect(observed.interrupts).toBe(1) // with nothing running there's nothing to stop
	})
})

describe('when Claude Code fails', () => {
	test("kinds of messages this build doesn't know are ignored", async () => {
		const observed = await run({ scenario: 'unknownMessages' })
		expect(observed.heard[0]).toBe('result 1: I will.')
		expect(observed.ignored).toHaveLength(3) // each kind once, and the one it knows by another road not at all
		expect(observed.isClosed).toBe(false)
	})

	test('a new sign-in is given everything that was unanswered, under new names', async () => {
		const observed = await run({ scenario: 'signInReplaced' })
		expect(observed.resumed).toBe('thread-1')
		expect(observed.inputs).toEqual(['research flights to Lisbon', 'and hotels'])
		expect(observed.isRenamed).toBe(true) // a name it has seen would be taken for a repeat, and skipped
		expect(observed.heard).toEqual(['started 1', 'result 1: Flights.', 'result 2: Hotels.'])
	})

	test('a crash with nothing asked is nobody to tell of', async () => {
		const observed = await run({ scenario: 'crashWhileIdle' })
		expect(observed.afterwards).toEqual([])
		expect(observed.resumed).toBe('thread-1')
		expect(observed.inputs).toEqual(['and of Chile'])
	})

	test('a crash answers everything that waited, once', async () => {
		const observed = await run({ scenario: 'crashWithTwoWaiting' })
		expect(observed.heard).toEqual(['started 1', 'error 2: Sorry, my connection to Claude failed.', 'idle 2'])
	})

	test("one that just ends doesn't leave a request waiting", async () => {
		const observed = await run({ scenario: 'endsByItself' })
		expect(observed.heard).toEqual(['started 1', 'error 1: Sorry, my connection to Claude failed.', 'idle 1'])
	})

	test("one that can't be started says so each time, and works once it's back", async () => {
		const observed = await run({ scenario: 'cannotStart' })
		expect(observed.heard).toEqual([
			'error 1: Sorry, my connection to Claude failed.',
			'idle 1',
			'error 2: Sorry, my connection to Claude failed.',
			'idle 2',
		])
		expect(observed.inputs).toEqual(['and of Bolivia'])
	})

	test('a request Claude Code drops by itself is heard of', async () => {
		const observed = await run({ scenario: 'droppedByClaude' })
		expect(observed.heard).toEqual([
			'started 1',
			'speak 1: The capital is Lima.',
			"error 2: Claude didn't take that one. Please ask me again.",
			'result 1: The capital is Lima. It sits on the coast.',
			'idle 2',
		])
		expect(observed.unspoken).toBe('It sits on the coast.') // the turn under way went on as it was
	})
})

describe('tasks', () => {
	test("a command still running keeps the task going, and its answer isn't lost", async () => {
		const observed = await run({ scenario: 'taskWithABackgroundCommand' })
		expect(observed.isOpenMeanwhile).toBe(true)
		expect(observed.heardMeanwhile).toEqual([])
		expect(observed.heard).toEqual(['result 0: The build is done.'])
		expect(observed.status).toBe('done')
	}, 10_000)

	test('a reply from while a command runs answers its messages, so the last one ends the task', async () => {
		const observed = await run({ scenario: 'toldTaskWithABackgroundCommand' })
		expect(observed.heard).toEqual(['result -: The build is done.'])
		expect(observed.status).toBe('done')
	})

	test('one answer to both messages ends the task at once where Claude Code says so', async () => {
		const observed = await run({ scenario: 'toldTaskWithAFoldedFollowUp' })
		expect(observed.heard).toEqual(['result 0: Build and tests pass.'])
		expect(observed.status).toBe('done')
	})

	test('a task whose Claude Code goes away has failed, also with a follow-up queued', async () => {
		const observed = await run({ scenario: 'taskThatCrashes' })
		expect(observed.heard).toEqual(['error 0: Sorry, my connection to Claude failed.'])
		expect(observed.saved.at(-1)).toEqual({
			taskId: 'tfake1',
			state: 'failed',
			error: 'Sorry, my connection to Claude failed.',
		})
		// Stop means stop (FOUNDATION-PLAN §4): a task that ended doesn't touch the screen.
		expect(observed.isClickRefused).toBe(true)
		expect(observed.controls).toBe(0)
	})

	test('a follow-up answered in the same turn still lets the task finish', async () => {
		const observed = await run({ scenario: 'taskWithAFoldedFollowUp' })
		expect(observed.statusAfterAnswer).toBe('running') // the second message might still be coming
		expect(observed.status).toBe('done')
		expect(observed.isClosed).toBe(true)
	}, 10_000)

	test('a follow-up that reaches Claude just after it went idle keeps the task open for its answer', async () => {
		const observed = await run({ scenario: 'taskWithALateFollowUp' })
		expect(observed.isOpenMeanwhile).toBe(true)
		expect(observed.status).toBe('done')
	}, 10_000)
})

describe('task records', () => {
	const record = ({ sessionId, engine }: { sessionId: string; engine?: string }) => ({
		taskId: 'tfake1',
		name: 'build check',
		...(engine == null ? {} : { engine }),
		sessionId,
		threadId: null,
	})

	test('every state is saved as it changes, after the record it belongs to, with the steps that came back', async () => {
		const observed = await run({ scenario: 'taskStatesSaved' })
		expect(observed.statuses).toEqual(['running', 'running', 'done'])
		expect(observed.saved).toEqual([
			record({ sessionId: 'task-session-0' }), // saved before tasks said their engine: so, Claude's
			{ taskId: 'tfake1', state: 'running' }, // messaged: its old session is known
			record({ sessionId: 'task-session-1', engine: 'claude' }), // a new session: its record, then where it is
			{ taskId: 'tfake1', state: 'running' },
			{ taskId: 'tfake1', step: 1, tool: 'Bash', summary: 'Rename the files' },
			{ taskId: 'tfake1', state: 'done', step: 1 }, // the second step never came back
		])
	})

	test('a task waits for you while its cards are up, then runs on', async () => {
		const observed = await run({ scenario: 'taskWaitsForYou' })
		expect(observed.afterOne).toBe('waiting')
		expect(observed.afterBoth).toBe('running')
		expect(observed.statuses).toEqual(['running', 'waiting', 'running', 'done'])
		expect(observed.saved.slice(1).map((l: any) => l.state)).toEqual(['running', 'waiting', 'running', 'done'])
	})

	test('stopped while it waits for you: stopped, and never running again on the way', async () => {
		const observed = await run({ scenario: 'taskStoppedWhileWaiting' })
		expect(observed.statuses).toEqual(['running', 'waiting', 'stopped'])
		expect(observed.saved.slice(1).map((l: any) => l.state)).toEqual(['running', 'waiting', 'stopped'])
	})

	test('a task the last brain was running loads interrupted, saved and told; a message carries it on', async () => {
		const observed = await run({
			scenario: 'taskCutOff',
			tasks: [
				{ taskId: 'tfake1', state: 'running', at: '2026-12-05T10:00:00.000Z' },
				{ taskId: 'tfake1', step: 1, tool: 'Bash', summary: 'Rename file 1', at: '2026-12-05T10:00:01.000Z' },
				{ taskId: 'tfake1', step: 2, tool: 'Bash', summary: 'Rename file 2', at: '2026-12-05T10:00:02.000Z' },
			],
		})
		expect(observed.atLoad).toEqual(['interrupted'])
		expect(observed.savedAtLoad.at(-1)).toEqual({ taskId: 'tfake1', state: 'interrupted', step: 2 })
		expect(observed.statuses).toEqual(['interrupted', 'running'])
		expect(observed.resumed).toBe('task-session-0')
		// Its card lists how far it got; the message goes after the note of that, and the rule.
		expect(observed.cardSteps).toEqual([
			{ tool: 'Bash', summary: 'Rename file 1' },
			{ tool: 'Bash', summary: 'Rename file 2' },
		])
		expect(observed.input).toStartWith('[Zen restarted while you were working on the task "build check"')
		expect(observed.input).toContain("What you'd done (2 steps):\n1. Rename file 1 (Bash)\n2. Rename file 2 (Bash)")
		expect(observed.input).toEndWith(']\n\ncarry on')
	})
})

describe('carrying on a cut-off task', () => {
	const brief = 'Write files 1 to 6 into the test folder, one at a time'
	const cutOff = [
		{ ...TASK, brief },
		{ taskId: 'tfake1', state: 'running', at: '2026-12-05T10:00:00.000Z' },
		{ taskId: 'tfake1', step: 1, tool: 'Bash', summary: 'Write file 1', at: '2026-12-05T10:00:01.000Z' },
		{ taskId: 'tfake1', step: 2, tool: 'Bash', summary: 'Write file 2', at: '2026-12-05T10:00:02.000Z' },
	]

	test('Continue reopens its own session with its goal, its steps and the rule; risky steps ask until it finishes', async () => {
		const observed = await run({ scenario: 'taskContinued', trust: 'full', tasks: cutOff })
		expect(observed.atLoad.map((e: any) => [e.status, e.step, e.steps.length])).toEqual([['interrupted', 2, 2]])
		expect(observed.resumed).toBe('task-session-0')
		expect(observed.note).toContain(`The task: ${brief}`)
		expect(observed.note).toContain("What you'd done (2 steps):\n1. Write file 1 (Bash)\n2. Write file 2 (Bash)")
		expect(observed.note).toContain("check what's already done")
		// Full access, yet sending mail asks: it may have gone already. Writing a file doesn't.
		expect(observed.card.job).toBe('tfake1')
		expect(observed.card.detail).toStartWith('This task was cut off, so Zen asks before sending email again')
		expect(observed.whileResuming).toBe('allow')
		expect(observed.safe).toBe('allow')
		expect(observed.afterwards).toBe('allow')
		expect(observed.cards).toBe(1)
		expect(observed.nextMessage).toBe('and one more') // an ordinary message once it's no longer cut off
		expect(observed.threadContext).toContain('[Zen restarted while the task "build check" was working, so it was cut off after 2 steps.')
		expect(observed.threadContext).toContain('[The user carried on the task "build check", which had been cut off.]')
		expect(observed.statuses).toEqual(['interrupted', 'running', 'waiting', 'running', 'done', 'running'])
		expect(observed.saved.slice(cutOff.length + 1).map((l: any) => [l.state, l.step])).toEqual([
			['interrupted', 2],
			['running', 2],
			['waiting', 2],
			['running', 2],
			['done', 2],
			['running', 2],
		])
		expect(observed.logs).toContain('task tfake1 "build check" continued after 2 steps')
	})

	test('Discard saves it as stopped and reopens nothing; Continue afterwards leaves it so', async () => {
		const observed = await run({
			scenario: 'taskDiscarded',
			tasks: [...cutOff, { taskId: 'tfake1', state: 'interrupted', step: 2, at: '2026-12-05T10:01:00.000Z' }],
		})
		expect(observed.atLoad).toEqual([]) // cut off at an earlier launch: not announced again
		expect(observed.statuses).toEqual(['stopped', 'stopped'])
		expect(observed.claudes).toBe(0)
		expect(observed.saved.at(-1)).toEqual({ taskId: 'tfake1', state: 'stopped', step: 2 })
		expect(observed.saved.filter((l: any) => l.state === 'stopped')).toHaveLength(1)
		expect(observed.logs).toEqual([
			'task tfake1 "build check" discarded',
			'task tfake1 "build check" not continued: it\'s stopped',
			'discard for unknown task nope',
			'continue for unknown task nope',
		])
		expect(observed.heard).toEqual(["error -: That task is gone, so I couldn't carry it on."])
	})
})
