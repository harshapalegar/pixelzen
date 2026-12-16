import { expect, spyOn, test } from 'bun:test'
import { emit } from './protocol'
import { cut, oneParagraph } from './utils'

test('text cut short never ends in half an emoji', () => {
	expect(cut({ text: 'short', max: 10 })).toBe('short')
	expect(cut({ text: '0123456789', max: 10 })).toBe('0123456789')
	expect(cut({ text: '0123456789a', max: 10 })).toBe('012345678…')
	for (let max = 2; max < 12; max++) {
		const shown = cut({ text: 'ab😀😀😀😀😀😀', max })
		expect({ max, ok: shown.isWellFormed() && shown.length <= max && shown.endsWith('…') }).toEqual({ max, ok: true })
	}
})

test('a note is one paragraph, however long what it quotes is', () => {
	const text = '[Task "x" finished. Result: First.\n\nSecond:\n- a\n- b\r\n\r\n \n\nThird.]'
	expect(oneParagraph({ text })).toBe('[Task "x" finished. Result: First.\nSecond:\n- a\n- b\nThird.]')
	expect(oneParagraph({ text: 'one line' })).toBe('one line')
})

test('a message with half a character in it still reaches the app', () => {
	// The app's JSON reader refuses the whole line: a reply never said, a card never shown.
	const lines: string[] = []
	const out = spyOn(process.stdout, 'write').mockImplementation((chunk) => lines.push(String(chunk)) > 0)
	try {
		emit({ type: 'tool', label: 'Run \ud83d', nested: { list: ['\ude00', '😀'] } })
	} finally {
		out.mockRestore()
	}
	expect(lines).toHaveLength(1)
	expect(lines[0]).not.toContain('\\ud')
	expect(JSON.parse(lines[0] ?? '')).toEqual({ type: 'tool', label: 'Run \ufffd', nested: { list: ['\ufffd', '😀'] } })
})
