import { z } from 'zod'
import { afterEach, beforeEach, expect, spyOn, test } from 'bun:test'
import { existsSync } from 'node:fs'
import { mkdtemp, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { makeControlTools, releaseScreen, resolveControl, resumeControl, stopControl } from './control'

let lines: string[] = []
let out: ReturnType<typeof spyOn>

beforeEach(() => {
	lines = []
	out = spyOn(process.stdout, 'write').mockImplementation((chunk: any) => lines.push(String(chunk)) > 0)
})
afterEach(() => {
	out.mockRestore()
	// The screen is one for the whole brain: every test leaves it free.
	for (const job of [null, 't1', 'tstop', 'tfirst', 'tsecond', 'ttask', 'tholder', 'twaits', 'tnext']) {
		releaseScreen({ job })
	}
})

/** Calls a tool as an engine would and returns the event the app gets, and the tool's answer to come. */
function call({ job, name, args }: { job: string | null; name: string; args: object }) {
	const tool = makeControlTools({ platform: 'mac', job }).find((t) => t.name === name)!
	const answer = tool.handler(args as never, {})
	return { event: JSON.parse(lines.at(-1)!), answer }
}

const done = { isError: false, images: [] }

test('the app is told which conversation an action is for', async () => {
	const task = call({ job: 't1', name: 'left_click', args: { coordinate: [1, 2] } })
	expect(task.event).toMatchObject({ type: 'control', job: 't1', action: { name: 'left_click', coordinate: [1, 2] } })
	const thread = call({ job: null, name: 'screenshot', args: {} })
	expect(thread.event).toMatchObject({ type: 'control', action: { name: 'screenshot' } })
	expect('job' in thread.event).toBeFalse()
	resolveControl({ id: thread.event.id, text: 'Screenshot.', ...done })
	resolveControl({ id: task.event.id, text: 'Clicked.', ...done })
	expect((await task.answer).content).toEqual([{ type: 'text', text: 'Clicked.' }])
	expect((await thread.answer).content).toEqual([{ type: 'text', text: 'Screenshot.' }])
})

test("an answer to another run's call is not taken for this one's", async () => {
	const { event, answer } = call({ job: null, name: 'read_clipboard', args: {} })
	// The brain restarted: the app still answers what the old one asked for. Its ids were c1, c2…, as were the new one's.
	resolveControl({ id: 'c1', text: 'from before', ...done })
	resolveControl({ id: `${crypto.randomUUID().slice(0, 8)}-${event.id.split('-')[1]}`, text: 'from before', ...done })
	resolveControl({ id: event.id, text: 'the clipboard', ...done })
	expect((await answer).content).toEqual([{ type: 'text', text: 'the clipboard' }])
})

// MARK: Stop means stop; one task at a time (FOUNDATION-PLAN §4)

const events = () => lines.flatMap((line) => line.split('\n').filter(Boolean).map((part) => JSON.parse(part)))

/**
 * Runs a tool and answers it as the app would, once its request reaches the app: it may wait its turn first, or be
 * refused and never reach it (then `event` is null).
 */
async function act({ job, name, args = {} }: { job: string | null; name: string; args?: object }) {
	const earlier = new Set(events().map((e) => e.id))
	const tool = makeControlTools({ platform: 'mac', job }).find((t) => t.name === name)!
	let isSettled = false
	const answer = tool.handler(args as never, {}).finally(() => {
		isSettled = true
	})
	let event = null
	while (event == null && !isSettled) {
		event =
			events().find(
				(e) =>
					e.type === 'control' &&
					!earlier.has(e.id) &&
					e.action?.name === name &&
					(job == null ? !('job' in e) : e.job === job),
			) ?? null
		if (event == null) await Bun.sleep(10)
	}
	if (event != null) resolveControl({ id: event.id, text: 'Done.', ...done })
	return { event, result: await answer }
}

test("a stopped task's screen action is refused, not sent to the app; carried on, it acts again", async () => {
	stopControl({ job: 'tstop' })
	const tool = makeControlTools({ platform: 'mac', job: 'tstop' }).find((t) => t.name === 'left_click')!
	const result = await tool.handler({ coordinate: [1, 2] } as never, {})
	expect(result.isError).toBeTrue()
	expect(result.content).toMatchObject([{ type: 'text', text: expect.stringContaining('stopped') }])
	// Looking is refused too: nothing of the task's reaches the app.
	const look = await makeControlTools({ platform: 'mac', job: 'tstop' })
		.find((t) => t.name === 'screenshot')!
		.handler({} as never, {})
	expect(look.isError).toBeTrue()
	expect(events().filter((e) => e.type === 'control')).toEqual([])
	resumeControl({ job: 'tstop' })
	const again = await act({ job: 'tstop', name: 'left_click', args: { coordinate: [1, 2] } })
	expect(again.event).not.toBeNull()
	expect(again.result.isError).toBeFalse()
	releaseScreen({ job: 'tstop' })
})

test('a second task waits for the screen, says so, and gets it when the first ends', async () => {
	const first = await act({ job: 'tfirst', name: 'type', args: { text: 'one' } })
	expect(first.result.isError).toBeFalse()
	const second = act({ job: 'tsecond', name: 'type', args: { text: 'two' } })
	await Bun.sleep(300)
	expect(events().filter((e) => e.type === 'control' && e.job === 'tsecond')).toEqual([])
	expect(events()).toContainEqual({
		type: 'tool',
		name: 'mcp__zen__wait_for_screen',
		summary: 'Waiting for the screen',
		job: 'tsecond',
	})
	// Looking doesn't wait.
	const look = await act({ job: 'tsecond', name: 'screenshot' })
	expect(look.event).not.toBeNull()
	releaseScreen({ job: 'tfirst' })
	expect((await second).result.isError).toBeFalse()
	// Its card goes back to what it's doing.
	expect(events()).toContainEqual({ type: 'tool', name: 'mcp__zen__type', summary: '', job: 'tsecond' })
	releaseScreen({ job: 'tsecond' })
})

test('your own request never waits; a task waits until your turn ends', async () => {
	await act({ job: 'ttask', name: 'left_click', args: { coordinate: [3, 4] } })
	const yours = await act({ job: null, name: 'key', args: { text: 'return' } })
	expect(yours.event).not.toBeNull()
	const task = act({ job: 'ttask', name: 'left_click', args: { coordinate: [5, 6] } })
	await Bun.sleep(300)
	expect(events().filter((e) => e.type === 'control' && e.job === 'ttask')).toHaveLength(1)
	releaseScreen({ job: null })
	expect((await task).result.isError).toBeFalse()
	releaseScreen({ job: 'ttask' })
})

test('a task stopped while it waits gives up, and the next in line goes on', async () => {
	await act({ job: 'tholder', name: 'scroll', args: { coordinate: [1, 1], scroll_direction: 'down', scroll_amount: 3 } })
	const stopped = act({ job: 'twaits', name: 'left_click', args: { coordinate: [1, 1] } })
	await Bun.sleep(50)
	const next = act({ job: 'tnext', name: 'left_click', args: { coordinate: [2, 2] } })
	await Bun.sleep(50)
	stopControl({ job: 'twaits' })
	const result = (await stopped).result
	expect(result.isError).toBeTrue()
	expect(events().filter((e) => e.type === 'control' && e.job === 'twaits')).toEqual([])
	releaseScreen({ job: 'tholder' })
	expect((await next).result.isError).toBeFalse()
	releaseScreen({ job: 'tnext' })
})

test('no picture of the screen is left behind', async () => {
	const dir = await mkdtemp(join(tmpdir(), 'zen-control-'))
	try {
		const picture = async (name: string) => {
			const path = join(dir, name)
			await writeFile(path, 'a screenshot')
			return path
		}
		const { event, answer } = call({ job: null, name: 'screenshot', args: {} })
		// The answer to a call the brain gave up on, or an earlier brain's.
		const late = await picture('late.jpg')
		resolveControl({ id: 'c1', text: 'Screenshot.', isError: false, images: [late] })
		for (let i = 0; i < 100 && existsSync(late); i++) await Bun.sleep(5)
		expect(existsSync(late)).toBeFalse()
		// This one's is read first.
		const asked = await picture('asked.jpg')
		resolveControl({ id: event.id, text: 'Screenshot.', isError: false, images: [asked, join(dir, 'gone.jpg')] })
		expect((await answer).content).toEqual([
			{ type: 'text', text: 'Screenshot.' },
			{ type: 'image', data: Buffer.from('a screenshot').toString('base64'), mimeType: 'image/jpeg' },
		])
		expect(existsSync(asked)).toBeFalse()
	} finally {
		await rm(dir, { recursive: true, force: true })
	}
})

for (const platform of ['windows', 'linux'] as const) {
	test(`${platform} exposes computer_control but keeps the app's action name`, async () => {
		const tools = makeControlTools({ platform, job: null, capabilities: 'computer_control, screenshot' })
		expect(tools.map((t) => t.name)).toEqual(['computer_control', 'screenshot'])
		const answer = tools[0]!.handler({ action: 'mute' } as never, {})
		const event = JSON.parse(lines.at(-1)!)
		expect(event.action).toEqual({ name: 'mac_control', command: 'mute' })
		resolveControl({ id: event.id, text: 'Muted.', ...done })
		expect((await answer).isError).toBe(false)
	})
}

test('Windows sends a Settings URI intact', async () => {
	const [settings] = makeControlTools({ platform: 'windows', job: null, capabilities: 'open_settings_pane' })
	const pane = 'ms-settings:network-wifi'
	const answer = settings!.handler({ pane } as never, {})
	const event = JSON.parse(lines.at(-1)!)
	expect(event.action).toEqual({ name: 'open_settings_pane', pane })
	resolveControl({ id: event.id, text: 'Wi-Fi', ...done })
	expect((await answer).isError).toBe(false)
})

test('a batch can only use actions the app supports', () => {
	const options = { platform: 'linux' as const, job: null }
	expect(makeControlTools({ ...options, capabilities: '' })).toEqual([])
	const tools = makeControlTools({ ...options, capabilities: 'screenshot,computer_batch' })
	const batch = tools.find((tool) => tool.name === 'computer_batch')!
	const schema = z.object(batch.inputSchema)
	expect(schema.safeParse({ actions: [{ action: 'screenshot' }] }).success).toBe(true)
	expect(schema.safeParse({ actions: [{ action: 'type', text: 'test' }] }).success).toBe(false)
})
