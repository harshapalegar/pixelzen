// tasks.jsonl: what each kind of file loads as (today's, a crash mid-task, a newer version's, one grown past a
// megabyte), and that the brain writes its lines in order. Every file lives in a temporary folder.

import { afterEach, describe, expect, test } from 'bun:test'
import { mkdtemp, readFile, rm, stat, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { forgetLists, noteControlResult } from './listed-controls'
import {
	COMPACT_AFTER_BYTES,
	compactTaskLines,
	flushTaskWrites,
	foldTaskLines,
	KEPT_BRIEF_CHARACTERS,
	KEPT_STEPS,
	loadTaskEntries,
	recordTask,
	recordTaskState,
	recordTaskStep,
	RESUME_STEPS,
	resumeNote,
	summarizeTool,
	type TaskStep,
} from './tasks'

const folders: string[] = []
async function tasksFile({ lines }: { lines: (object | string)[] }): Promise<string> {
	const dir = await mkdtemp(join(tmpdir(), 'zen-tasks-'))
	folders.push(dir)
	const file = join(dir, 'tasks.jsonl')
	const text = lines.map((line) => (typeof line === 'string' ? line : JSON.stringify(line))).join('\n')
	await writeFile(file, text === '' ? '' : text + '\n')
	return file
}
afterEach(async () => {
	await told({ run: flushTaskWrites }) // a test's last writes land in its own folder, before that goes
	for (const dir of folders.splice(0)) await rm(dir, { recursive: true, force: true })
})

/** What the brain says to the app meanwhile (events and log lines), instead of printing it. */
async function told<T>({ run }: { run: () => Promise<T> }): Promise<{ result: T; events: any[] }> {
	const events: any[] = []
	const write = process.stdout.write
	process.stdout.write = ((chunk: string | Uint8Array) => {
		for (const line of String(chunk).split('\n')) if (line.trim() !== '') events.push(JSON.parse(line))
		return true
	}) as typeof process.stdout.write
	try {
		return { result: await run(), events }
	} finally {
		process.stdout.write = write
	}
}

const lines = async ({ file }: { file: string }) =>
	(await readFile(file, 'utf8'))
		.split('\n')
		.filter((line) => line !== '')
		.map((line) => JSON.parse(line))

const record = ({ taskId, name = 'Rename files', sessionId = `s-${taskId}`, at = '2026-12-01T10:00:00.000Z' }: any) => ({
	taskId,
	name,
	sessionId,
	threadId: 'thread-1',
	at,
})
const state = ({ taskId, state, at = '2026-12-01T10:05:00.000Z', ...rest }: any) => ({ taskId, state, at, ...rest })
const step = ({ taskId, step, tool = 'Bash', summary = `Rename file ${step}` }: any) => ({
	taskId,
	step,
	tool,
	summary,
	at: '2026-12-01T10:01:00.000Z',
})

// MARK: Loading

test("today's file (records only) loads every task as outcome unknown, not done", async () => {
	const file = await tasksFile({
		lines: [
			record({ taskId: 't1' }),
			record({ taskId: 't2', name: 'Expense report' }),
			// Its session changed: the latest record counts, the first one says when it started.
			record({ taskId: 't1', sessionId: 's-t1-again', at: '2026-12-02T09:00:00.000Z' }),
		],
	})
	const { result: entries, events } = await told({ run: () => loadTaskEntries({ file }) })
	expect(entries.map((e) => [e.record.taskId, e.record.sessionId, e.startedAt, e.state, e.stepCount])).toEqual([
		['t1', 's-t1-again', '2026-12-01T10:00:00.000Z', 'unknown', 0],
		['t2', 's-t2', '2026-12-01T10:00:00.000Z', 'unknown', 0],
	])
	expect(events.filter((e) => e.type === 'task')).toEqual([])
	await flushTaskWrites()
	expect(await lines({ file })).toHaveLength(3) // nothing written
})

test('a task cut off by a crash comes back interrupted: saved with its step, and the app told', async () => {
	const file = await tasksFile({
		lines: [
			record({ taskId: 't1' }),
			state({ taskId: 't1', state: 'running' }),
			step({ taskId: 't1', step: 1 }),
			step({ taskId: 't1', step: 2 }),
			step({ taskId: 't1', step: 3 }),
		],
	})
	const { result: entries, events } = await told({ run: () => loadTaskEntries({ file }) })
	expect(entries).toHaveLength(1)
	expect(entries[0]).toMatchObject({ state: 'interrupted', stepCount: 3, error: null })
	expect(entries[0]!.steps.map((s) => s.summary)).toEqual(['Rename file 1', 'Rename file 2', 'Rename file 3'])
	expect(events.filter((e) => e.type === 'task')).toEqual([
		{
			type: 'task',
			job: 't1',
			name: 'Rename files',
			engine: 'claude', // saved before tasks said their engine: those all ran on Claude
			status: 'interrupted',
			sessionId: 's-t1',
			// Its card lists how far it got: the app knows nothing of it after a launch.
			step: 3,
			steps: [1, 2, 3].map((n) => ({ tool: 'Bash', summary: `Rename file ${n}` })),
		},
	])
	expect(entries[0]!.wasCutOff).toBe(true)
	expect(events.some((e) => e.type === 'log' && /t1 "Rename files" interrupted: it was running/.test(e.msg))).toBe(true)
	await flushTaskWrites()
	const saved = (await lines({ file })).at(-1)
	expect(saved).toMatchObject({ taskId: 't1', state: 'interrupted', step: 3 })
	expect(Date.parse(saved.at)).toBeGreaterThan(Date.parse('2026-12-01T10:05:00.000Z'))

	// The next launch finds it interrupted already: nothing more is written or said.
	const again = await told({ run: () => loadTaskEntries({ file }) })
	expect(again.result[0]!.state).toBe('interrupted')
	expect(again.result[0]!.wasCutOff).toBe(false)
	expect(again.events.filter((e) => e.type === 'task')).toEqual([])
	await flushTaskWrites()
	expect(await lines({ file })).toHaveLength(6)
})

test('queued and waiting were cut off too; paused stays paused', async () => {
	const file = await tasksFile({
		lines: [
			record({ taskId: 'tq' }),
			state({ taskId: 'tq', state: 'queued' }),
			record({ taskId: 'tw' }),
			state({ taskId: 'tw', state: 'running' }),
			state({ taskId: 'tw', state: 'waiting' }),
			record({ taskId: 'tp' }),
			state({ taskId: 'tp', state: 'paused' }),
		],
	})
	const { result: entries, events } = await told({ run: () => loadTaskEntries({ file }) })
	expect(entries.map((e) => [e.record.taskId, e.state])).toEqual([
		['tq', 'interrupted'],
		['tw', 'interrupted'],
		['tp', 'paused'],
	])
	expect(events.filter((e) => e.type === 'task').map((e) => e.job)).toEqual(['tq', 'tw'])
})

test('stopped, failed and done load as they were, with the error of a failed one', async () => {
	const file = await tasksFile({
		lines: [
			record({ taskId: 'ts' }),
			state({ taskId: 'ts', state: 'running' }),
			state({ taskId: 'ts', state: 'stopped', step: 2 }),
			record({ taskId: 'tf' }),
			state({ taskId: 'tf', state: 'failed', error: 'Sorry, my connection to Claude failed.' }),
			record({ taskId: 'td' }),
			state({ taskId: 'td', state: 'running' }),
			state({ taskId: 'td', state: 'done' }),
		],
	})
	const { result: entries, events } = await told({ run: () => loadTaskEntries({ file }) })
	expect(entries.map((e) => [e.record.taskId, e.state, e.error])).toEqual([
		['ts', 'stopped', null],
		['tf', 'failed', 'Sorry, my connection to Claude failed.'],
		['td', 'done', null],
	])
	expect(events.filter((e) => e.type === 'task')).toEqual([])
})

test('a deleted task is gone with everything before it; a later record starts it again', () => {
	const entries = foldTaskLines({
		text: [
			record({ taskId: 't1' }),
			state({ taskId: 't1', state: 'done' }),
			record({ taskId: 't2' }),
			{ taskId: 't1', isDeleted: true, at: '2026-12-02T00:00:00.000Z' },
			// The brain's stop can land after the app's delete: it doesn't bring the task back.
			state({ taskId: 't1', state: 'stopped' }),
			step({ taskId: 't1', step: 4 }),
			{ taskId: 't2', isDeleted: true, at: '2026-12-02T00:00:00.000Z' },
			record({ taskId: 't2', at: '2026-12-03T00:00:00.000Z' }),
		]
			.map((line) => JSON.stringify(line))
			.join('\n'),
	})
	expect(entries.map((e) => [e.record.taskId, e.state, e.startedAt])).toEqual([
		['t2', 'unknown', '2026-12-03T00:00:00.000Z'],
	])
})

test('a last line cut short is skipped, and the next line still starts on a line of its own', async () => {
	const file = await tasksFile({ lines: [record({ taskId: 't1' }), state({ taskId: 't1', state: 'done' })] })
	await writeFile(file, (await readFile(file, 'utf8')) + '{"taskId":"t1","state":"runn')
	const { result: entries } = await told({ run: () => loadTaskEntries({ file }) })
	expect(entries.map((e) => e.state)).toEqual(['done'])
	await recordTaskState({ taskId: 't1', state: 'running', step: 0, file })
	const text = await readFile(file, 'utf8')
	expect(text.endsWith('"state":"runn\n' + text.split('\n').at(-2) + '\n')).toBe(true)
	expect(foldTaskLines({ text }).map((e) => e.state)).toEqual(['running'])
})

test("a newer version's lines load: unknown kinds skipped, an unknown state is unknown, extra fields ignored", async () => {
	const file = await tasksFile({
		lines: [
			{ ...record({ taskId: 't1' }), color: 'blue', budget: { steps: 40 } },
			{ taskId: 't1', kind: 'checkpoint', data: { files: 3 } },
			{ ...step({ taskId: 't1', step: 1 }), durationMs: 1200 },
			state({ taskId: 't1', state: 'blocked', reason: 'the screen is busy' }),
			'not json at all',
			'42',
			record({ taskId: 't2' }),
			{ ...state({ taskId: 't2', state: 'done' }), cost: 0 },
		],
	})
	const { result: entries, events } = await told({ run: () => loadTaskEntries({ file }) })
	expect(entries.map((e) => [e.record.taskId, e.state, e.stepCount])).toEqual([
		['t1', 'unknown', 1],
		['t2', 'done', 0],
	])
	expect(events.filter((e) => e.type === 'task')).toEqual([]) // unknown isn't cut off: nothing is claimed
})

test("a task saved on ChatGPT comes back as ChatGPT's: in its entry, and on the card when it was cut off", async () => {
	const file = await tasksFile({
		lines: [
			{ ...record({ taskId: 't1' }), engine: 'chatgpt' },
			state({ taskId: 't1', state: 'running' }),
			record({ taskId: 't2' }),
			state({ taskId: 't2', state: 'running' }),
		],
	})
	const { result: entries, events } = await told({ run: () => loadTaskEntries({ file }) })
	expect(entries.map((e) => [e.record.taskId, e.engine, e.state])).toEqual([
		['t1', 'chatgpt', 'interrupted'],
		['t2', 'claude', 'interrupted'],
	])
	expect(events.filter((e) => e.type === 'task').map((e: any) => [e.job, e.engine])).toEqual([
		['t1', 'chatgpt'],
		['t2', 'claude'],
	])
	// A later record that names no engine (as one written before 1.0.20 would) leaves it as it was.
	const folded = foldTaskLines({
		text: [{ ...record({ taskId: 't1' }), engine: 'chatgpt' }, record({ taskId: 't1', sessionId: 's-2' })]
			.map((line) => JSON.stringify(line))
			.join('\n'),
	})
	expect(folded.map((e) => [e.engine, e.record.sessionId])).toEqual([['chatgpt', 's-2']])
})

test('a state or step with no record before it is ignored', () => {
	const entries = foldTaskLines({
		text: [state({ taskId: 't1', state: 'running' }), step({ taskId: 't1', step: 1 }), record({ taskId: 't1' })]
			.map((line) => JSON.stringify(line))
			.join('\n'),
	})
	expect(entries.map((e) => [e.state, e.stepCount])).toEqual([['unknown', 0]])
})

test('a missing or empty file loads no tasks', async () => {
	const dir = await mkdtemp(join(tmpdir(), 'zen-tasks-'))
	folders.push(dir)
	expect((await told({ run: () => loadTaskEntries({ file: join(dir, 'none.jsonl') }) })).result).toEqual([])
	const empty = await tasksFile({ lines: [] })
	expect((await told({ run: () => loadTaskEntries({ file: empty }) })).result).toEqual([])
})

test(`only the last ${KEPT_STEPS} steps are kept, and the count is the last step's number`, () => {
	const text = [record({ taskId: 't1' }), ...Array.from({ length: 70 }, (_, i) => step({ taskId: 't1', step: i + 1 }))]
		.map((line) => JSON.stringify(line))
		.join('\n')
	const [entry] = foldTaskLines({ text })
	expect(entry!.stepCount).toBe(70)
	expect(entry!.steps).toHaveLength(KEPT_STEPS)
	expect(entry!.steps[0]!.step).toBe(21)
	expect(entry!.steps.at(-1)!.step).toBe(70)
})

// MARK: Compaction

/** A file like a long-used one: many tasks, many steps, sessions that changed, deletions, a newer version's lines. */
function bigFile({ tasks, steps }: { tasks: number; steps: number }): string {
	const out: unknown[] = []
	for (let t = 0; t < tasks; t++) {
		const taskId = `t${t}`
		out.push(record({ taskId, name: `Task ${t}`, at: `2026-11-${String(1 + (t % 28)).padStart(2, '0')}T08:00:00.000Z` }))
		out.push(state({ taskId, state: 'running' }))
		for (let s = 1; s <= steps; s++) {
			out.push(step({ taskId, step: s, summary: `Step ${s} of task ${t}: ${'x'.repeat(80)}` }))
			if (s === Math.floor(steps / 2)) {
				out.push(record({ taskId, name: `Task ${t}`, sessionId: `s-${taskId}-2`, at: '2026-12-01T00:00:00.000Z' }))
				out.push({ taskId, kind: 'checkpoint', step: s, note: 'from a newer PixelZen' })
			}
		}
		out.push(state({ taskId, state: ['done', 'failed', 'stopped', 'running'][t % 4], error: t % 4 === 1 ? 'boom' : undefined }))
		if (t % 7 === 3) out.push({ taskId, isDeleted: true, at: '2026-12-02T00:00:00.000Z' })
	}
	return out.map((line) => JSON.stringify(line)).join('\n') + '\n{"taskId":"t0","state":"do'
}

test('compaction keeps what matters: the file folds to the same tasks', () => {
	const text = bigFile({ tasks: 40, steps: 120 })
	const compacted = compactTaskLines({ text })
	expect(compacted).not.toBeNull()
	expect(foldTaskLines({ text: compacted! })).toEqual(foldTaskLines({ text }))
	expect(compacted!.length).toBeLessThan(text.length / 2)
	const kept = compacted!.trim().split('\n').map((line) => JSON.parse(line))
	// A newer version's lines and every deletion stay; a deleted task's own lines go.
	expect(kept.filter((l) => l.kind === 'checkpoint')).toHaveLength(40)
	expect(kept.filter((l) => l.isDeleted === true).map((l) => l.taskId)).toEqual(['t3', 't10', 't17', 't24', 't31', 't38'])
	expect(kept.filter((l) => l.taskId === 't3' && l.isDeleted !== true && l.kind == null)).toEqual([])
	// Per task: first and latest record, the latest state, the last steps.
	const t1 = kept.filter((l) => l.taskId === 't1' && l.kind == null)
	expect(t1.filter((l) => l.name != null).map((l) => l.sessionId)).toEqual(['s-t1', 's-t1-2'])
	expect(t1.filter((l) => l.state != null).map((l) => l.state)).toEqual(['failed'])
	expect(t1.filter((l) => l.summary != null)).toHaveLength(KEPT_STEPS)
	// Compacting again changes nothing.
	expect(compactTaskLines({ text: compacted! })).toBeNull()
})

test('a file past a megabyte is compacted as the brain starts, then loads the same', async () => {
	const text = bigFile({ tasks: 60, steps: 200 })
	expect(Buffer.byteLength(text)).toBeGreaterThan(COMPACT_AFTER_BYTES)
	const file = await tasksFile({ lines: [text.trimEnd()] })
	const before = foldTaskLines({ text: await readFile(file, 'utf8') })
	const { result: entries, events } = await told({ run: () => loadTaskEntries({ file }) })
	await flushTaskWrites()
	expect((await stat(file)).size).toBeLessThan(Buffer.byteLength(text) / 3)
	expect(events.some((e) => e.type === 'log' && /tasks index: compacted from \d+ to \d+ bytes/.test(e.msg))).toBe(true)
	// The same tasks, except that the ones left running are interrupted now (and saved so).
	const expected = before.map((e) => ({ ...e, state: e.state === 'running' ? 'interrupted' : e.state }))
	expect(entries.map((e) => [e.record.taskId, e.state, e.stepCount])).toEqual(
		expected.map((e) => [e.record.taskId, e.state, e.stepCount]),
	)
	const reloaded = foldTaskLines({ text: await readFile(file, 'utf8') })
	expect(reloaded.map((e) => [e.record.taskId, e.state, e.stepCount, e.steps.length])).toEqual(
		entries.map((e) => [e.record.taskId, e.state, e.stepCount, e.steps.length]),
	)
})

test("a small file isn't compacted", async () => {
	const text = bigFile({ tasks: 3, steps: 80 })
	const file = await tasksFile({ lines: [text.trimEnd()] })
	await told({ run: () => loadTaskEntries({ file }) })
	await flushTaskWrites()
	expect((await readFile(file, 'utf8')).startsWith(text.trimEnd())).toBe(true)
})

// MARK: Writing

test('lines are written in the order they were asked for, a record before its states and steps', async () => {
	const file = await tasksFile({ lines: [] })
	const pending: Promise<void>[] = []
	for (let t = 0; t < 20; t++) {
		const taskId = `t${t}`
		pending.push(recordTask(record({ taskId }), { file }))
		pending.push(recordTaskState({ taskId, state: 'running', step: 0, file }))
		for (let s = 1; s <= 5; s++) pending.push(recordTaskStep({ taskId, step: s, tool: 'Bash', summary: `step ${s}`, file }))
		pending.push(recordTaskState({ taskId, state: 'failed', step: 5, error: 'x'.repeat(2_000), file }))
	}
	await Promise.all(pending)
	const written = await lines({ file })
	expect(written).toHaveLength(20 * 8)
	for (let t = 0; t < 20; t++) {
		const own = written.filter((l) => l.taskId === `t${t}`)
		expect(own.map((l) => l.name ?? l.state ?? `step ${l.step}`)).toEqual([
			'Rename files',
			'running',
			'step 1',
			'step 2',
			'step 3',
			'step 4',
			'step 5',
			'failed',
		])
		expect(own.at(-1).error.length).toBeLessThanOrEqual(500)
		expect(own.at(-1).step).toBe(5)
		expect(own[1].step).toBeUndefined() // no step yet: not written
	}
	expect(foldTaskLines({ text: await readFile(file, 'utf8') }).map((e) => e.state)).toEqual(Array(20).fill('failed'))
})

test("a write that fails doesn't stop the ones after it", async () => {
	const dir = await mkdtemp(join(tmpdir(), 'zen-tasks-'))
	folders.push(dir)
	const file = join(dir, 'tasks.jsonl')
	const { events } = await told({
		run: async () => {
			await recordTaskState({ taskId: 't1', state: 'running', step: 0, file: join(dir, 'missing', 'tasks.jsonl') })
			await recordTask(record({ taskId: 't1' }), { file })
		},
	})
	expect(events.some((e) => e.type === 'log' && e.msg.startsWith('tasks index:'))).toBe(true)
	expect((await lines({ file })).map((l) => l.taskId)).toEqual(['t1'])
})

// MARK: Carrying on a cut-off task

test('a task is saved with what it was asked to do; a record from before then has none', async () => {
	const dir = await mkdtemp(join(tmpdir(), 'zen-tasks-'))
	folders.push(dir)
	const file = join(dir, 'tasks.jsonl')
	await writeFile(file, JSON.stringify(record({ taskId: 'told' })) + '\n')
	await recordTask({ ...record({ taskId: 't1' }), brief: 'Rename the photos on the Desktop by date' }, { file })
	await recordTask({ ...record({ taskId: 't2' }), brief: 'x'.repeat(5_000) }, { file })
	// A new session's record (from a version that didn't save briefs, say) keeps the brief it had.
	await recordTask(record({ taskId: 't1', sessionId: 's-t1-again' }), { file })
	const written = await lines({ file })
	expect(written[1].brief).toBe('Rename the photos on the Desktop by date')
	expect(written[2].brief.length).toBeLessThanOrEqual(KEPT_BRIEF_CHARACTERS)
	expect('brief' in written[3]).toBe(false)
	const entries = foldTaskLines({ text: await readFile(file, 'utf8') })
	expect(entries.map((e) => [e.record.taskId, e.record.sessionId, e.brief?.slice(0, 12) ?? null])).toEqual([
		['told', 's-told', null],
		['t1', 's-t1-again', 'Rename the p'],
		['t2', 's-t2', 'xxxxxxxxxxxx'],
	])
	// An older PixelZen reads the record as it always did: the brief is a field it doesn't know.
	expect(Object.keys(written[1]).sort()).toEqual(['at', 'brief', 'name', 'sessionId', 'taskId', 'threadId'])
})

const steps = (count: number): TaskStep[] =>
	Array.from({ length: count }, (_, i) => ({ step: i + 1, tool: 'Bash', summary: `Write file ${i + 1}`, at: '' }))

test('the note that carries a cut-off task on has its goal, the steps it had done and the rule', () => {
	const note = resumeNote({ name: 'Numbered files', brief: 'Write files 1 to 6 on the Desktop', steps: steps(4), stepCount: 4 })
	expect(note).toStartWith('[Zen restarted while you were working on the task "Numbered files", so you were cut off.')
	expect(note).toContain('The task: Write files 1 to 6 on the Desktop')
	expect(note).toContain("What you'd done (4 steps):\n1. Write file 1 (Bash)\n2. Write file 2 (Bash)\n3. Write file 3 (Bash)\n4. Write file 4 (Bash)")
	// The rule: check before going on, and nothing that can't be undone is simply done again.
	expect(note).toContain('may have finished, half-finished or not happened at all')
	expect(note).toContain("check what's already done")
	expect(note).toContain('Never repeat something that can\'t be undone')
	expect(note).toEndWith(']')
})

test('the note lists the latest steps of a long task, and says when none had finished', () => {
	const long = resumeNote({ name: 'Big job', brief: null, steps: steps(50), stepCount: 70 })
	expect(long).toContain(`What you'd done (70 steps, the last ${RESUME_STEPS}):`)
	expect(long).toContain('50. Write file 50 (Bash)')
	expect(long).not.toContain('35. Write file 35')
	expect(long).not.toContain('The task:') // a task from before briefs were saved: its session still has it
	const none = resumeNote({ name: 'Big job', brief: 'Do it', steps: [], stepCount: 0 })
	expect(none).toContain('None of your steps had finished.')
	const one = resumeNote({ name: 'Big job', brief: 'Do it', steps: [{ step: 1, tool: 'mcp__zen__click', summary: '', at: '' }], stepCount: 1 })
	expect(one).toContain("What you'd done (1 step):\n1. mcp__zen__click")
})

describe('summarizeTool', () => {
	afterEach(() => forgetLists())

	const sampleList = [
		'Safari — "Inbox" · mail.google.com/mail/u/0',
		'[10] button "Send"',
		'[11] text field "Search"',
		'[12] text area',
		'[13] password field "Master Password"',
		'[14] text field "Enter password"',
		'[15] secure text field "PIN"',
	].join('\n')

	test('resolves press and type_into targets via listedControl without leaking typed text or password fields', () => {
		noteControlResult({ action: { name: 'ui_elements' }, text: sampleList, isError: false })
		expect(summarizeTool({ name: 'mcp__zen__press', input: { element: 10 } })).toBe('Send')
		expect(summarizeTool({ name: 'mcp__zen__press', input: { element: 12 } })).toBe('text area')
		expect(summarizeTool({ name: 'mcp__zen__press', input: { element: 999 } })).toBe('')
		// Password / secure fields never leak their label or kind.
		expect(summarizeTool({ name: 'mcp__zen__press', input: { element: 13 } })).toBe('')
		expect(summarizeTool({ name: 'mcp__zen__press', input: { element: 15 } })).toBe('')

		// type_into names the field, NEVER the typed text.
		expect(summarizeTool({ name: 'mcp__zen__type_into', input: { element: 11, text: 'super-secret-query' } })).toBe('Search')
		expect(summarizeTool({ name: 'mcp__zen__type_into', input: { element: 12, text: 'draft body' } })).toBe('text area')
		expect(summarizeTool({ name: 'mcp__zen__type_into', input: { element: 999, text: 'secret' } })).toBe('')
		// Password / sensitive fields return empty for type_into (neither field label nor typed password).
		expect(summarizeTool({ name: 'mcp__zen__type_into', input: { element: 13, text: 'hunter2' } })).toBe('')
		expect(summarizeTool({ name: 'mcp__zen__type_into', input: { element: 14, text: 'hunter2' } })).toBe('')
		expect(summarizeTool({ name: 'mcp__zen__type_into', input: { element: 15, text: '1234' } })).toBe('')
	})

	test('never includes typed text for type, write_clipboard, or plain/password keystrokes, while formatting safe shortcuts', () => {
		expect(summarizeTool({ name: 'mcp__zen__type', input: { text: 'hunter2' } })).toBe('')
		expect(summarizeTool({ name: 'mcp__zen__write_clipboard', input: { text: 'api-key-123' } })).toBe('')

		// Shortcuts and named special keys are formatted cleanly.
		expect(summarizeTool({ platform: 'mac', name: 'mcp__zen__key', input: { text: 'cmd+c' } })).toBe('⌘C')
		expect(summarizeTool({ platform: 'mac', name: 'mcp__zen__key', input: { text: 'cmd+shift+s' } })).toBe('⇧⌘S')
		expect(summarizeTool({ platform: 'mac', name: 'mcp__zen__key', input: { text: 'ctrl+tab' } })).toBe('⌃Tab')
		expect(summarizeTool({ platform: 'mac', name: 'mcp__zen__key', input: { text: 'return' } })).toBe('Return')
		expect(summarizeTool({ platform: 'mac', name: 'mcp__zen__key', input: { text: 'escape' } })).toBe('Esc')
		expect(summarizeTool({ platform: 'mac', name: 'mcp__zen__hold_key', input: { text: 'cmd+delete', duration: 1 } })).toBe('⌘Delete')

		// Plain characters, shift+letter, and arbitrary text are never echoed.
		expect(summarizeTool({ platform: 'mac', name: 'mcp__zen__key', input: { text: 'a' } })).toBe('')
		expect(summarizeTool({ platform: 'mac', name: 'mcp__zen__key', input: { text: 'shift+a' } })).toBe('')
		expect(summarizeTool({ platform: 'mac', name: 'mcp__zen__key', input: { text: '7' } })).toBe('')
		expect(summarizeTool({ platform: 'mac', name: 'mcp__zen__key', input: { text: 'hunter2' } })).toBe('')
		expect(summarizeTool({ platform: 'mac', name: 'mcp__zen__hold_key', input: { text: 'p', duration: 1 } })).toBe('')

		// While a password field is focused, even shortcuts / Return return empty.
		noteControlResult({ action: { name: 'ui_elements' }, text: sampleList, isError: false })
		noteControlResult({ action: { name: 'type_into', element: 13, text: 'hunter2' }, text: 'Typed.', isError: false })
		expect(summarizeTool({ platform: 'mac', name: 'mcp__zen__key', input: { text: 'return' } })).toBe('')
		expect(summarizeTool({ platform: 'mac', name: 'mcp__zen__key', input: { text: 'cmd+v' } })).toBe('')
	})

	test('summarizes screen reading, pointing, settings, mac_control, and batch actions safely', () => {
		noteControlResult({ action: { name: 'ui_elements' }, text: sampleList, isError: false })
		expect(summarizeTool({ name: 'mcp__zen__ui_elements', input: { app: 'Safari' } })).toBe('Safari')
		expect(summarizeTool({ name: 'mcp__zen__ui_elements', input: { scope: 'menu' } })).toBe('menu bar')
		expect(summarizeTool({ name: 'mcp__zen__ui_elements', input: {} })).toBe('')

		expect(summarizeTool({ name: 'mcp__zen__read_text', input: { app: 'Mail' } })).toBe('Mail')
		expect(summarizeTool({ name: 'mcp__zen__read_text', input: {} })).toBe('')

		expect(summarizeTool({ name: 'mcp__zen__read_document', input: { path: '/Users/me/Desktop/Q4-report.pdf' } })).toBe(
			'Q4-report.pdf',
		)
		expect(summarizeTool({ name: 'mcp__zen__read_document', input: { path: 'browser:550e8400-e29b' } })).toBe('')
		expect(summarizeTool({ name: 'mcp__zen__read_document', input: { path: 'https://example.com/secret?t=1' } })).toBe('')
		expect(summarizeTool({ name: 'mcp__zen__read_document', input: {} })).toBe('')

		expect(summarizeTool({ name: 'mcp__zen__point_at', input: { element: 10, caption: 'FileVault' } })).toBe('FileVault')
		expect(summarizeTool({ name: 'mcp__zen__point_at', input: { element: 10, caption: '' } })).toBe('Send')
		expect(summarizeTool({ name: 'mcp__zen__point_at', input: { element: 13, caption: 'Enter password' } })).toBe('')

		expect(summarizeTool({ name: 'mcp__zen__open_settings_pane', input: { pane: 'Privacy & Security' } })).toBe(
			'Privacy & Security',
		)
		expect(summarizeTool({ name: 'mcp__zen__open_application', input: { app: 'Notes' } })).toBe('Notes')
		expect(summarizeTool({ name: 'mcp__zen__look_at_screen', input: { reason: 'Check Safari' } })).toBe('Check Safari')
		expect(summarizeTool({ name: 'mcp__zen__sketch', input: { caption: 'Toolbar layout' } })).toBe('Toolbar layout')
		expect(summarizeTool({ name: 'mcp__zen__switch_display', input: { display: 'Studio Display' } })).toBe('Studio Display')
		expect(summarizeTool({ name: 'mcp__zen__switch_display', input: { display: 'auto' } })).toBe('')

		expect(summarizeTool({ name: 'mcp__zen__mac_control', input: { action: 'volume_up' } })).toBe('Turning volume up')
		expect(summarizeTool({ name: 'mcp__zen__mac_control', input: { action: 'set_volume', value: '40%' } })).toBe(
			'Setting volume to 40%',
		)
		expect(summarizeTool({ name: 'mcp__zen__mac_control', input: { action: 'dark_mode' } })).toBe('Turning on dark mode')
		expect(summarizeTool({ name: 'mcp__zen__mac_control', input: { action: 'open_app', value: 'Safari' } })).toBe(
			'Opening Safari',
		)
		expect(
			summarizeTool({
				name: 'mcp__zen__mac_control',
				input: { action: 'open_url', value: 'https://www.github.com/org/private?token=secret' },
			}),
		).toBe('Opening github.com')

		// computer_batch summarizes action names, never typed text, and accepts JSON-string actions.
		const batchActions = [
			{ action: 'left_click', coordinate: [10, 20] },
			{ action: 'type', text: 'hunter2-never-shown' },
			{ action: 'key', text: 'return' },
		]
		expect(summarizeTool({ platform: 'mac', name: 'mcp__zen__computer_batch', input: { actions: batchActions } })).toBe('Click, type, Return')
		expect(
			summarizeTool({ platform: 'mac', name: 'mcp__zen__computer_batch', input: { actions: JSON.stringify(batchActions) } }),
		).toBe('Click, type, Return')
		expect(
			summarizeTool({
				name: 'mcp__zen__computer_batch',
				input: {
					actions: [
						{ action: 'open_application', app: 'Notes' },
						{ action: 'write_clipboard', text: 'top-secret' },
						{ action: 'key', text: 'a' },
					],
				},
			}),
		).toBe('Open Notes, clipboard, press key')
	})
})

for (const platform of ['windows', 'linux'] as const) {
	test(`${platform} task cards use desktop shortcuts and computer controls`, () => {
		const chord = (text: string) => summarizeTool({ platform, name: 'mcp__zen__key', input: { text } })
		expect(chord('ctrl+c')).toBe('Ctrl+C')
		expect(chord('super+e')).toBe(platform === 'windows' ? 'Win+E' : 'Super+E')
		expect(chord('return')).toBe('Enter')
		expect(chord('shift+a')).toBe('')
		expect(summarizeTool({ platform, name: 'mcp__zen__computer_control', input: { action: 'mute' } })).toBe('Muting audio')
	})
}
