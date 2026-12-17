import { expect, spyOn, test } from 'bun:test'
import { z } from 'zod'
import { dynamicToolsFor, TOOLS_FINGERPRINT, zenTools } from './codex'
import { control, makeControlTools, releaseScreen, resolveControl, resumeControl, stopControl } from './control'
import { taskDynamicTools } from './tasks'

function sketchTool(job: string | null = null) {
	return makeControlTools({ platform: 'mac', job }).find((tool) => tool.name === 'sketch')!
}

function firstText(result: { content: { type: string; text?: string }[] }): string {
	const first = result.content[0]
	return first?.type === 'text' ? (first.text ?? '') : ''
}

test('sketch rejects empty or oversized shape lists before dispatch', async () => {
	const tool = sketchTool()
	const stdout = spyOn(process.stdout, 'write').mockReturnValue(true)
	try {
		const empty = await tool.handler({ shapes: [] } as never, {})
		expect(empty.isError).toBe(true)
		expect(firstText(empty)).toContain('1 to 8')

		const nine = Array.from({ length: 9 }, (_, i) => ({ shape: 'circle', target: { element: i + 1 } }))
		const tooMany = await tool.handler({ shapes: nine } as never, {})
		expect(tooMany.isError).toBe(true)
		expect(firstText(tooMany)).toContain('at most 8')
		expect(stdout).not.toHaveBeenCalled()
	} finally {
		stdout.mockRestore()
	}
})

test('sketch validates targets, regions, arrows, paths, numbers, labels and cards', async () => {
	const tool = sketchTool()
	const stdout = spyOn(process.stdout, 'write').mockReturnValue(true)
	try {
		const cases: [Record<string, unknown>, string][] = [
			[{ shapes: [{ shape: 'circle', target: {} }] }, 'needs one of element, coordinate or region'],
			[
				{ shapes: [{ shape: 'circle', target: { element: 1, coordinate: [10, 20] } }] },
				'accepts only one of element, coordinate or region',
			],
			[{ shapes: [{ shape: 'box', target: { region: [10, 20, 0, 40] } }] }, 'positive width and height'],
			[{ shapes: [{ shape: 'arrow', target: { element: 1 } }] }, 'needs to'],
			[{ shapes: [{ shape: 'arrow', target: { element: 1 }, from: { element: 2 }, to: { element: 3 } }] }, 'not both'],
			[{ shapes: [{ shape: 'number', target: { element: 1 } }] }, 'positive integer n'],
			[{ shapes: [{ shape: 'label', target: { element: 1 }, text: '   ' }] }, 'non-empty text'],
			[{ shapes: [{ shape: 'card', target: { element: 1 }, title: '' }] }, 'non-empty title'],
			[{ shapes: [{ shape: 'path', points: [[10, 20]] }] }, 'at least two'],
			[{ shapes: [{ shape: 'circle', target: { element: 1 }, say: -1 }] }, 'non-negative sentence index'],
		]
		for (const [args, expected] of cases) {
			const res = await tool.handler(args as never, {})
			expect(res.isError).toBe(true)
			expect(firstText(res)).toContain(expected)
		}
		expect(stdout).not.toHaveBeenCalled()
	} finally {
		stdout.mockRestore()
	}
})

test('sketch normalizes arrow from->target, defaults add to false, and bypasses screen lease', async () => {
	const holder = 'sketch-test-holder'
	const watcher = 'sketch-test-watcher'
	const events: { type: string; id: string; job?: string; action?: Record<string, unknown> }[] = []
	const stdout = spyOn(process.stdout, 'write').mockImplementation((chunk) => events.push(JSON.parse(String(chunk))) > 0)
	const pending = control({ action: { name: 'left_click', coordinate: [2, 3] }, job: holder })
	try {
		const click = events.find((event) => event.type === 'control' && event.job === holder)!
		resolveControl({ id: click.id, text: 'Clicked.', isError: false, images: [] })
		await pending

		const result = sketchTool(watcher).handler(
			{
				shapes: [
					{ shape: 'circle', target: { element: 12 }, say: 0 },
					{ shape: 'arrow', from: { element: 12 }, to: { element: 31 }, say: 1 },
					{ shape: 'label', target: { element: 31 }, text: 'Colour wheels', say: 1 },
					{ shape: 'card', target: { region: [10, 20, 120, 80] }, title: 'Node', say: 2 },
					{ shape: 'path', points: [[10, 20], [50, 60]], say: 2 },
				],
				caption: 'How a grade flows',
			} as never,
			{},
		)
		try {
			const dispatched = events.find((event) => event.type === 'control' && event.job === watcher)
			if (dispatched != null) {
				resolveControl({
					id: dispatched.id,
					text: 'Drew 5 shapes.',
					isError: false,
					images: [],
				})
			}
			expect(dispatched?.action).toEqual({
				name: 'sketch',
				caption: 'How a grade flows',
				add: false,
				shapes: [
					{ shape: 'circle', target: { element: 12 }, say: 0 },
					{ shape: 'arrow', target: { element: 12 }, to: { element: 31 }, say: 1 },
					{ shape: 'label', target: { element: 31 }, text: 'Colour wheels', say: 1 },
					{ shape: 'card', target: { region: [10, 20, 120, 80] }, title: 'Node', body: '', say: 2 },
					{ shape: 'path', points: [[10, 20], [50, 60]], say: 2 },
				],
			})
			expect((await result).isError).toBe(false)
		} finally {
			stopControl({ job: watcher })
			await result
			resumeControl({ job: watcher })
		}
	} finally {
		releaseScreen({ job: holder })
		releaseScreen({ job: watcher })
		stdout.mockRestore()
	}
})

test('Codex advertises sketch with its description guidance and updates the tool fingerprint', () => {
	const native = dynamicToolsFor({ tools: zenTools({ platform: 'mac', job: null }) })
	const sketch = native.find((tool) => tool.name === 'sketch')
	expect(sketch).toMatchObject({
		type: 'function',
		inputSchema: {
			required: ['shapes'],
			properties: {
				shapes: {
					type: 'array',
					minItems: 1,
					maxItems: 8,
					items: {
						type: 'object',
						required: ['shape'],
						properties: {
							shape: { type: 'string' },
							target: { type: 'object' },
							to: { type: 'object' },
							n: { type: 'integer' },
							text: { type: 'string' },
							points: { type: 'array' },
							title: { type: 'string' },
							body: { type: 'string' },
							say: { type: 'integer' },
						},
					},
				},
				caption: { type: 'string' },
				add: { type: 'boolean' },
			},
		},
	})
	expect(sketch?.description).toContain('point_at')
	expect(sketch?.description).toContain('explain')
	expect(sketch?.description).toContain('say')
	const tasks = taskDynamicTools()
	const previous = [...native.filter((tool) => tool.name !== 'sketch'), ...tasks]
	const current = dynamicToolsFor({ tools: zenTools({ job: null }) })
	expect(TOOLS_FINGERPRINT).toBe(String(Bun.hash(JSON.stringify([...current, ...tasks]))))
	expect(TOOLS_FINGERPRINT).not.toBe(String(Bun.hash(JSON.stringify(previous))))
})

test('sketch schema coerces stringified shapes and numeric strings as Codex sometimes sends them', () => {
	const tool = sketchTool()
	const parsed = z.object(tool.inputSchema as z.ZodRawShape).parse({
		shapes: JSON.stringify([
			{ shape: 'circle', target: { coordinate: ['100', '200'] }, say: '0' },
			{ shape: 'box', target: { region: ['10', '20', '300', '40'] }, say: '1' },
		]),
		add: 'true',
	})
	expect(parsed.add).toBe(true)
	expect(parsed.shapes).toEqual([
		{ shape: 'circle', target: { coordinate: [100, 200] }, say: 0 },
		{ shape: 'box', target: { region: [10, 20, 300, 40] }, say: 1 },
	])
})
