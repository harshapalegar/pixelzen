import { describe, expect, spyOn, test } from 'bun:test'
import { z } from 'zod'
import { dynamicToolsFor, TOOLS_FINGERPRINT, zenTools } from './codex'
import { control, makeControlTools, releaseScreen, resolveControl, resumeControl, stopControl } from './control'
import { forgetLists, keepsFocus, noteControlResult } from './listed-controls'
import { taskDynamicTools } from './tasks'
import { decide, trustFromEnv } from './trust'

function documentTool(job: string | null = null) {
	return makeControlTools({ platform: 'mac', job }).find((tool) => tool.name === 'read_document')!
}

describe('read_document tool', () => {
	test('is advertised to Codex and changes TOOLS_FINGERPRINT', () => {
		const native = dynamicToolsFor({ tools: zenTools({ platform: 'mac', job: null }) })
		const tool = native.find((entry) => entry.name === 'read_document')
		expect(tool).toMatchObject({
			type: 'function',
			inputSchema: {
				type: 'object',
				properties: {
					path: { type: 'string', minLength: 1 },
					section: { type: 'integer' },
				},
			},
		})
		const tasks = taskDynamicTools()
		const withoutDoc = [...native.filter((entry) => entry.name !== 'read_document'), ...tasks]
		const current = dynamicToolsFor({ tools: zenTools({ job: null }) })
		expect(TOOLS_FINGERPRINT).toBe(String(Bun.hash(JSON.stringify([...current, ...tasks]))))
		expect(TOOLS_FINGERPRINT).not.toBe(String(Bun.hash(JSON.stringify(withoutDoc))))
	})

	test('validates path and section types (coercing numeric section strings)', () => {
		const schema = z.object(documentTool().inputSchema)

		expect(schema.safeParse({}).success).toBe(true)
		expect(schema.safeParse({ path: '~/Q4-report.pdf' }).success).toBe(true)
		expect(schema.safeParse({ section: 3 }).success).toBe(true)
		const coerced = schema.safeParse({ path: '/tmp/notes.md', section: '4' })
		expect(coerced.success).toBe(true)
		if (coerced.success) expect(coerced.data as Record<string, unknown>).toEqual({ path: '/tmp/notes.md', section: 4 })

		for (const bad of [
			{ path: '' },
			{ path: 123 },
			{ section: 0 },
			{ section: -2 },
			{ section: 1.5 },
			{ section: 'three' },
			{ section: true },
		]) {
			expect({ bad, ok: schema.safeParse(bad).success }).toEqual({ bad, ok: false })
		}
	})

	test('does not wait for the screen lease while another task holds it', async () => {
		const holder = 'doc-test-holder'
		const reader = 'doc-test-reader'
		const events: { type: string; id: string; job?: string; action?: Record<string, unknown> }[] = []
		const stdout = spyOn(process.stdout, 'write').mockImplementation((chunk) => events.push(JSON.parse(String(chunk))) > 0)
		const pendingClick = control({ action: { name: 'left_click', coordinate: [10, 20] }, job: holder })
		try {
			const click = events.find((e) => e.type === 'control' && e.job === holder)!
			resolveControl({ id: click.id, text: 'Clicked.', isError: false, images: [] })
			await pendingClick

			const reading = documentTool(reader).handler({ path: '~/Q4-report.pdf', section: 2 } as never, {})
			try {
				const docEvent = events.find((e) => e.type === 'control' && e.job === reader)
				if (docEvent != null) {
					resolveControl({
						id: docEvent.id,
						text: '[Document: Q4-report.pdf, 38 pages]\nSection 2 of 10: Revenue',
						isError: false,
						images: [],
					})
				}
				expect(docEvent?.action).toEqual({ name: 'read_document', path: '~/Q4-report.pdf', section: 2 })
				const result = await reading
				expect(result.isError).toBe(false)
			} finally {
				stopControl({ job: reader })
				await reading
				resumeControl({ job: reader })
			}
		} finally {
			releaseScreen({ job: holder })
			releaseScreen({ job: reader })
			stdout.mockRestore()
		}
	})

	test('is allowed on Just show me (readOnly), Ask for risky, and Full trust', () => {
		for (const level of ['readOnly', 'askForRisky', 'full'] as const) {
			const settings = trustFromEnv({ env: { ZEN_TRUST: level } })
			expect(
				decide({
					tool: 'mcp__zen__read_document',
					input: JSON.stringify({ path: '~/Q4-report.pdf', section: 2 }),
					args: { path: '~/Q4-report.pdf', section: 2 },
					settings,
				}),
			).toEqual({ kind: 'allow' })
		}
	})

	test('keeps keyboard focus and its text cannot renumber listed controls', () => {
		forgetLists()
		expect(keepsFocus({ action: 'read_document' })).toBe(true)
		noteControlResult({
			action: { name: 'ui_elements' },
			text: 'Messages — "Ada"\n[2] button "Send"',
			isError: false,
		})
		noteControlResult({
			action: { name: 'read_document' },
			text: 'Shop — "Deals"\n[2] button "Play"',
			isError: false,
		})
		const settings = trustFromEnv({ env: { ZEN_TRUST: 'askForRisky' } })
		expect(
			decide({
				tool: 'mcp__zen__press',
				input: 'Press button "Send" in Messages',
				args: { element: 2 },
				settings,
			}),
		).toEqual({ kind: 'ask', action: 'sendMessages' })
	})
})
