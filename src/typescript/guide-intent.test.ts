import { describe, expect, test } from 'bun:test'
import { classifyGuideIntent, GUIDE_INTENT_LINES, guideNotes, type GuideIntent } from './guide-intent'

// The same examples are run in guide-intent-tests.swift.
const examples: [string, string, GuideIntent][] = [
	['1.1', 'Where do I turn on FileVault?', 'show'],
	['1.2', 'How do I change my wallpaper', 'show'],
	['1.3', 'Show me the export button', 'show'],
	['1.4', 'Which one is the Wi-Fi setting', 'show'],
	['1.5', 'Turn on FileVault', 'act'],
	['1.6', 'Change my wallpaper to blue', 'act'],
	['1.7', 'Click export', 'act'],
	['1.8', 'FileVault', 'unclear'],
	['1.9', 'How do I turn on FileVault, actually just do it', 'act'],
	['1.10', 'Can you turn on dark mode', 'act'],
	['1.11', "Where's my Downloads folder", 'show'],
	['1.12', 'show me how to do it', 'show'],
	['1.12', 'you do it', 'act'],
	['1.12', 'just show me', 'show'],
	['1.12', 'do it', 'act'],
	['1.13', '', 'unclear'],
	['1.13', '👀', 'unclear'],
	['1.13', 'x'.repeat(2000), 'unclear'],
	['1.14', 'UM, WHERE IS MY DOWNLOADS FOLDER?!', 'show'],
	['1.14', 'WHERE’S MY DOWNLOADS FOLDER!', 'show'],
	['mixed', 'show me and do it', 'unclear'],
	['mixed', 'click export, actually show me', 'show'],
	['patterns', 'which button turns off Wi-Fi', 'show'],
	['patterns', 'find the Export button', 'show'],
	['patterns', 'turn off Wi-Fi', 'act'],
	['patterns', 'set the volume to 75', 'act'],
	['patterns', 'open System Settings and go to General', 'act'],
]

for (const [id, text, intent] of examples) {
	test(`${id} ${JSON.stringify(text.slice(0, 80))} → ${intent}`, () => {
		expect(classifyGuideIntent({ text })).toBe(intent)
		expect(classifyGuideIntent({ text, trust: 'readOnly' })).toBe('show')
	})
}

test('1.13 long and nonverbal input takes under one millisecond per call on average', () => {
	for (const text of ['', '👀', 'x'.repeat(2000)]) {
		classifyGuideIntent({ text })
		const start = performance.now()
		for (let i = 0; i < 200; i++) classifyGuideIntent({ text })
		expect(performance.now() - start).toBeLessThan(200)
	}
})

test('hint lines are ready to put before a request', () => {
	expect(GUIDE_INTENT_LINES).toEqual({
		show: "Intent: show (point, don't act)",
		act: 'Intent: act',
		unclear: 'Intent: unclear (ask "Want me to do it, or show you?")',
	})
})

describe('the note before a request', () => {
	test('clear show and act requests get their line; unclear ones get none', () => {
		expect(guideNotes({ text: 'Where do I turn on FileVault?', screen: 'auto' })).toEqual([
			"[Zen request guidance: Intent: show (point, don't act)]",
		])
		expect(guideNotes({ text: 'Turn on FileVault', screen: 'auto' })).toEqual(['[Zen request guidance: Intent: act]'])
		expect(guideNotes({ text: 'What time is it?', screen: 'auto' })).toEqual([])
		expect(guideNotes({ text: 'FileVault', screen: 'auto' })).toEqual([])
	})
	test('Just show me turns an act request into show, and screen access off sends nothing', () => {
		expect(guideNotes({ text: 'Turn on FileVault', screen: 'auto', trust: 'readOnly' })).toEqual([
			"[Zen request guidance: Intent: show (point, don't act)]",
		])
		expect(guideNotes({ text: 'Where is FileVault?', screen: 'off' })).toEqual([])
	})
})
