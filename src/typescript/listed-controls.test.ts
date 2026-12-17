// The brain reads the lists the app writes (listed-controls.ts): what both must agree on.

import { expect, test } from 'bun:test'
import { readFile } from 'node:fs/promises'
import { join } from 'node:path'
import { forgetLists, LIST_INTROS, listedControl, listedWindow, noteControlResult } from './listed-controls'

const ROOT = join(import.meta.dir, '..', '..')

test("the app introduces its lists with the brain's words", async () => {
	const swift = await readFile(join(ROOT, 'src/swift/control/ui-elements.swift'), 'utf8')
	const intros = [...swift.matchAll(/static let \w+Intro = "(.+)"/g)].map((match) => match[1])
	expect(intros).toEqual(LIST_INTROS)
})

test('the app keeps as many lists as the brain', async () => {
	const swift = await readFile(join(ROOT, 'src/swift/control/control-lists.swift'), 'utf8')
	const kept = /static let kept = (\d+)/.exec(swift)?.[1]
	const brain = await readFile(join(ROOT, 'src/typescript/listed-controls.ts'), 'utf8')
	expect(/const KEPT_LISTS = (\d+)/.exec(brain)?.[1]).toBe(kept!)
})

// tests/fixtures/control-list.txt is also what screen-control-tests.swift expects the app to write.
test("every control of the app's list is read", async () => {
	forgetLists()
	const text = (await readFile(join(ROOT, 'tests/fixtures/control-list.txt'), 'utf8')).replaceAll('\r\n', '\n').trimEnd()
	noteControlResult({ action: { name: 'ui_elements' }, text, isError: false })
	const window = { app: 'Google Chrome', site: 'mail.google.com/mail/u/0/#inbox' }
	expect(listedWindow()).toEqual(window)
	const read = [...Array(8).keys()].map((index) => listedControl({ number: 41 + index }))
	expect(read).toEqual([
		{ ...window, kind: 'button', label: 'Discard "Trip" draft' },
		{ ...window, kind: 'button', label: 'Send' },
		{ ...window, kind: 'text field', label: 'Search' },
		{ ...window, kind: 'checkbox', label: 'Autoplay' },
		{ ...window, kind: 'text area', label: '' },
		{ ...window, kind: 'link', label: 'Episode 150' },
		{ ...window, kind: 'tab', label: 'Inbox' },
		{ ...window, kind: 'text field', label: 'Address and search bar' },
	])
	expect(listedControl({ number: 40 })).toBeNull()
	expect(listedControl({ number: 49 })).toBeNull()
})
