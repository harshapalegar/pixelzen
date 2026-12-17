import { expect, spyOn, test } from 'bun:test'
import { dynamicToolsFor, TOOLS_FINGERPRINT, zenTools } from './codex'
import { control, makeControlTools, releaseScreen, resolveControl, resumeControl, stopControl } from './control'
import { taskDynamicTools } from './tasks'

function pointingTool(job: string | null = null) {
	return makeControlTools({ platform: 'mac', job }).find((tool) => tool.name === 'point_at')!
}

test('2a.4 exactly one of element and coordinate is required', async () => {
	const tool = pointingTool()
	const stdout = spyOn(process.stdout, 'write').mockReturnValue(true)
	try {
		const both = await tool.handler({ element: 12, coordinate: [2, 3], caption: 'FileVault' } as never, {})
		expect(both).toEqual({
			isError: true,
			content: [{ type: 'text', text: 'point_at accepts either element or coordinate, but not both.' }],
		})
		const neither = await tool.handler({ caption: 'FileVault' } as never, {})
		expect(neither).toEqual({
			isError: true,
			content: [{ type: 'text', text: 'point_at needs either element or coordinate.' }],
		})
		expect(stdout).not.toHaveBeenCalled()
	} finally {
		stdout.mockRestore()
	}
})

test("2a.9 pointing doesn't need the screen lease even when another task is using it", async () => {
	const holder = 'point-test-holder'
	const watcher = 'point-test-watcher'
	const events: { type: string; id: string; job?: string; action?: Record<string, unknown> }[] = []
	const stdout = spyOn(process.stdout, 'write').mockImplementation((chunk) => events.push(JSON.parse(String(chunk))) > 0)
	const pending = control({ action: { name: 'left_click', coordinate: [2, 3] }, job: holder })
	try {
		const click = events.find((event) => event.type === 'control' && event.job === holder)!
		expect(click.action).toMatchObject({ name: 'left_click' })
		resolveControl({ id: click.id, text: 'Clicked.', isError: false, images: [] })
		await pending

		const args = { element: 12, caption: 'FileVault', say: 'Here it is' }
		const result = pointingTool(watcher).handler(args as never, {})
		try {
			const point = events.find((event) => event.type === 'control' && event.job === watcher)
			if (point != null) {
				resolveControl({
					id: point.id, text: 'Pointing at "FileVault" (switch) in System Settings.', isError: false, images: [],
				})
			}
			expect(point?.action).toEqual({ name: 'point_at', ...args })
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

test('2a.10 Codex advertises point_at and replaces threads with the earlier tool fingerprint', () => {
	const native = dynamicToolsFor({ tools: zenTools({ platform: 'mac', job: null }) })
	const point = native.find((tool) => tool.name === 'point_at')
	expect(point).toMatchObject({
		type: 'function',
		inputSchema: {
			required: ['caption'],
			properties: {
				element: { type: 'integer' },
				coordinate: { type: 'array', minItems: 2, maxItems: 2 },
				caption: { type: 'string' },
				say: { type: 'string' },
				step: { type: 'object', required: ['index', 'total'] },
			},
		},
	})
	const tasks = taskDynamicTools()
	const previous = [...native.filter((tool) => tool.name !== 'point_at'), ...tasks]
	const current = dynamicToolsFor({ tools: zenTools({ job: null }) })
	expect(TOOLS_FINGERPRINT).toBe(String(Bun.hash(JSON.stringify([...current, ...tasks]))))
	expect(TOOLS_FINGERPRINT).not.toBe(String(Bun.hash(JSON.stringify(previous))))
})
