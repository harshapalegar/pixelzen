import { describe, expect, test } from 'bun:test'
import { z } from 'zod'
import { invalidArguments } from './codex'
import { makeControlTools } from './control'
import { forTheUser } from './speech-stream'

function schema(name: string): z.ZodType {
	const tool = makeControlTools({ platform: 'mac', job: null }).find((t) => t.name === name)
	if (tool == null) throw new Error(`no tool ${name}`)
	return z.object(tool.inputSchema) as unknown as z.ZodType
}

describe('tool arguments as ChatGPT sends them', () => {
	test('coordinates given as text are clicks, not failures', () => {
		// The exact call that failed every time: "dynamic tool request failed".
		expect(schema('left_click').parse({ coordinate: ['786', '276'] })).toEqual({ coordinate: [786, 276] })
		expect(schema('left_click').parse({ coordinate: '786, 276' })).toEqual({ coordinate: [786, 276] })
		expect(schema('left_click').parse({ coordinate: { x: 10, y: 20 } })).toEqual({ coordinate: [10, 20] })
		expect(schema('scroll').parse({ coordinate: [1, 2], scroll_direction: 'down', scroll_amount: '5' })).toEqual({
			coordinate: [1, 2],
			scroll_direction: 'down',
			scroll_amount: 5,
		})
		expect(schema('press').parse({ element: '3' })).toEqual({ element: 3 })
		expect(schema('zoom').parse({ region: ['0', '0', '100', '50'] })).toEqual({ region: [0, 0, 100, 50] })
		expect(schema('wait').parse({ duration: '1.5' })).toEqual({ duration: 1.5 })
	})

	test('a batch with text coordinates, or sent as JSON text, runs', () => {
		const steps = [{ action: 'left_click', coordinate: ['425', '35'] }, { action: 'type', text: 'marketing' }]
		const parsed = schema('computer_batch').parse({ actions: steps }) as { actions: { coordinate?: number[] }[] }
		expect(parsed.actions[0]!.coordinate).toEqual([425, 35])
		const fromText = schema('computer_batch').parse({ actions: JSON.stringify(steps) }) as { actions: unknown[] }
		expect(fromText.actions).toHaveLength(2)
	})

	test("coordinates are described as an array of numbers (a tuple's prefixItems gave ChatGPT no item type)", () => {
		const json = z.toJSONSchema(schema('left_click')) as any
		expect(json.properties.coordinate).toMatchObject({ type: 'array', items: { type: 'number' }, minItems: 2 })
		expect(json.properties.coordinate.prefixItems).toBeUndefined()
	})

	test('wrong arguments come back as words the model can act on', () => {
		const result = schema('left_click').safeParse({ coordinate: ['a'] })
		expect(result.success).toBeFalse()
		const text = invalidArguments({ tool: 'left_click', error: result.error! })
		expect(text).toStartWith("left_click wasn't run: its arguments were wrong.")
		expect(text).toContain('coordinate')
		expect(text).toEndWith('Fix them and call it again.')
	})
})

describe('what reaches the voice and the island', () => {
	test("Codex's directives are dropped", () => {
		expect(forTheUser({ text: '::browser-complete{title="Could not access Chrome"}' })).toBe('')
		expect(forTheUser({ text: 'Chrome access was blocked. ::browser-complete{title="x"}' })).toBe(
			'Chrome access was blocked.',
		)
	})

	test('source links at the end are dropped; the sentence stays', () => {
		const reply =
			'Cheapest is ₹1,800 on Akasa Air. Sunday fares start around ₹5,100. [Trip.com](https://in.trip.com/f/) · ' +
			'[ixigo](https://www.ixigo.com/cheap-flights)'
		expect(forTheUser({ text: reply })).toBe('Cheapest is ₹1,800 on Akasa Air. Sunday fares start around ₹5,100.')
		// A reply that's only a link keeps it (the island still shows something).
		expect(forTheUser({ text: '[Trip.com](https://in.trip.com/)' })).toBe('[Trip.com](https://in.trip.com/)')
		// A link inside a sentence is left for the speech cleaner, which reads its words.
		expect(forTheUser({ text: 'See [the guide](https://x.com) first, then reply.' })).toBe(
			'See [the guide](https://x.com) first, then reply.',
		)
	})

	test('a long run of blanks takes no time', () => {
		const started = performance.now()
		const blanks = ' '.repeat(3000) + '\n'.repeat(3000) + ' '.repeat(3000)
		expect(forTheUser({ text: `a${blanks}b` })).toStartWith('a')
		expect(forTheUser({ text: `See${blanks}[Trip.com](https://trip.com) · [x](https://x.com)  ` })).toBe('See')
		expect(performance.now() - started).toBeLessThan(2000)
	})

	test("OpenAI's citation markers are dropped", () => {
		expect(forTheUser({ text: 'It opens at 9.citeturn0search0' })).toBe('It opens at 9.')
		expect(forTheUser({ text: 'It opens at 9. citeturn0search0turn1view0' })).toBe('It opens at 9.')
	})

	test('ordinary replies are untouched', () => {
		const reply = 'Done, Chrome is open on your Gmail inbox: 3 unread.'
		expect(forTheUser({ text: reply })).toBe(reply)
	})
})
