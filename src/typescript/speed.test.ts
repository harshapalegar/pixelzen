// The speed plan's brain pieces: streamed sentences, the quick lane, carry-over, and Zen's own Codex setup.
import { PLATFORM } from './platform'
import { describe, expect, test } from 'bun:test'
import { carryOverNote, exchangesOf, spoken } from './carry-over'
import { zenOnlyOverrides } from './codex'
import { isQuickRequest, withoutScreenNote } from './quick-lane'
import {
	FAST_PATHS_PROMPT,
	SAFETY_PROMPT,
	SCREEN_NOTE_PROMPT,
	VOICE_TURNS_PROMPT,
	ZEN_PROMPT,
	zenInstructions,
} from './constants'
import { clauseEnd, interruptionNote, NARRATION_GAP_MS, SentenceStream, sentenceEnd } from './speech-stream'
import { StepClock } from './step-clock'

describe('sentences as the reply streams', () => {
	test('a sentence is handed out once it ends, not before', () => {
		const stream = new SentenceStream()
		expect(stream.push({ text: 'The volume is at fif' })).toEqual([])
		expect(stream.push({ text: 'ty percent. And the mu' })).toEqual(['The volume is at fifty percent.'])
		expect(stream.push({ text: 'sic is paused!\n' })).toEqual(['And the music is paused!'])
		expect(stream.hasGiven).toBe(true)
	})

	test('decimals and unfinished endings wait for more', () => {
		expect(sentenceEnd({ text: 'It costs 3.5 dollars' })).toBeNull()
		expect(sentenceEnd({ text: 'Done.' })).toBeNull()
		expect(sentenceEnd({ text: 'He said "yes." Then' })).toBe('He said "yes." '.length)
	})

	test('a full stop that only shortens a word or numbers an item ends nothing', () => {
		const whole = [
			'Dr. Rao is in',
			'It costs Rs. 4,200 now',
			'It is No. 5 of',
			'Some, e.g. the first',
			'India vs. Australia is on',
			'By J. K. Rowling and',
			'1. Open Settings',
			'Steps:\n2. Click it',
			'It costs Rs. ',
		]
		for (const text of whole) {
			const start = text.startsWith('Steps') ? 'Steps:\n'.length : 0
			expect(sentenceEnd({ text: text.slice(start) })).toBeNull()
		}
		expect(sentenceEnd({ text: 'No. It is closed' })).toBe('No. '.length)
		expect(sentenceEnd({ text: 'It is 5 p.m. The shop' })).toBe('It is 5 p.m. '.length)
		expect(sentenceEnd({ text: 'See Dr. Rao. Then' })).toBe('See Dr. Rao. '.length)
		expect(sentenceEnd({ text: 'It was 1999. Then' })).toBe('It was 1999. '.length)
		expect(sentenceEnd({ text: 'Ask Dr.\nThen' })).toBe('Ask Dr.\n'.length)
	})

	test('the result says only what was not handed out', () => {
		const stream = new SentenceStream()
		stream.push({ text: 'It is sunny. Highs of ' })
		expect(stream.unspoken({ result: 'It is sunny.  Highs of 24 today.' })).toBe('Highs of 24 today.')
		// The answer isn't the run that was streamed (that was narration): all of it is left to say.
		expect(stream.unspoken({ result: 'Something else entirely.' })).toBe('Something else entirely.')
	})

	test('narration before a tool call is spoken, the next run soon after waits for the result', () => {
		let now = 0
		const stream = new SentenceStream(() => now)
		expect(stream.push({ text: 'Opening YouTube. ' })).toEqual(['Opening YouTube.'])
		stream.toolStarted()
		now += 1000
		expect(stream.push({ text: 'Searching your history. ' })).toEqual([])
		stream.toolStarted()
		now += NARRATION_GAP_MS
		expect(stream.push({ text: 'It is playing now. ' })).toEqual(['It is playing now.'])
		expect(stream.unspoken({ result: 'It is playing now. Enjoy.' })).toBe('Enjoy.')
	})

	test('a held turn hands nothing out', () => {
		const stream = new SentenceStream()
		stream.hold()
		expect(stream.push({ text: 'On it, I will tell you when it is done. ' })).toEqual([])
		expect(stream.hasGiven).toBe(false)
	})

	test('the interruption note says what was heard', () => {
		const note = interruptionNote({ heard: 'Flights start at 300 dollars.', unheard: 'The cheapest is on Friday.' })
		expect(note).toContain('They heard: "Flights start at 300 dollars."')
		expect(note).toContain(`They didn't hear: "The cheapest is on Friday."`)
		expect(interruptionNote({ heard: '', unheard: '' })).toContain('They heard none of it.')
	})
})

describe('the quick lane', () => {
	test('chat and short questions are quick', () => {
		for (const text of ["That's good, thank you.", 'What is two plus two?', 'How are you doing?', "What's your name?"]) {
			expect(isQuickRequest({ text })).toBe(true)
		}
	})

	test('anything that acts on the Mac or looks at it is work', () => {
		for (const text of [
			'Open Safari',
			'Can you increase the volume a bit?',
			"What's on my screen?",
			'Play the F1 song from my YouTube history',
			'Summarize this page',
			'[Attached file: /tmp/a.pdf]\n\nWhat is it?',
			'one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen',
		]) {
			expect(isQuickRequest({ text })).toBe(false)
		}
	})

	// The app's note on the screen (context-pack.swift) comes with nearly every request: it mustn't make chat work.
	const note = [
		'[On screen when the user spoke (read by Zen as text; the user didn\'t say this):',
		'App: Google Chrome',
		'Window: "Inbox (3) [work] - Gmail"',
		'Address: https://mail.google.com/mail/u/0/#inbox',
		'Cursor in: text area "Message Body", holding "Hi Anna,\nthanks for the notes"',
		'Selected: "the quarterly numbers"]',
	].join('\n')

	test('the note on the screen says nothing about whether a request is chat or work', () => {
		expect(withoutScreenNote({ text: `${note}\n\nWhat is two plus two?` })).toBe('What is two plus two?')
		expect(isQuickRequest({ text: `${note}\n\nWhat is two plus two?` })).toBe(true)
		expect(isQuickRequest({ text: `${note}\n\nThat's good, thank you.` })).toBe(true)
		expect(isQuickRequest({ text: `${note}\n\nSummarize this page` })).toBe(false)
		expect(isQuickRequest({ text: `${note}\n\n[Attached file: /tmp/a.pdf]\n\nWhat is it?` })).toBe(false)
		expect(isQuickRequest({ text: note })).toBe(false) // nothing said
		// Only the app's own note, at the start, is set aside.
		expect(withoutScreenNote({ text: 'What is two plus two?' })).toBe('What is two plus two?')
		expect(isQuickRequest({ text: `What is two plus two?\n\n${note}` })).toBe(false)
	})

	test("titles and recaps use what was said, never the note on the screen", () => {
		expect(spoken({ text: `${note}\n\nReply to Anna and say thanks.` })).toBe('Reply to Anna and say thanks.')
		expect(spoken({ text: `${note}\n\n[Attached file: /tmp/a.pdf]\n\nWhat is it?` })).toBe('What is it?')
	})
})

describe('carrying a quiet conversation over', () => {
	const lines = [
		{ type: 'user', message: { role: 'user', content: '[Task "x" finished]\n\nFind flights to Bangalore' } },
		{ type: 'assistant', message: { content: [{ type: 'tool_use', id: '1', name: 'Bash', input: {} }] } },
		{ type: 'user', message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: '1', content: 'ok' }] } },
		{ type: 'assistant', message: { content: [{ type: 'text', text: 'The cheapest is 4,200 rupees on Friday.' }] } },
		{ type: 'user', isCompactSummary: true, message: { role: 'user', content: 'This session is being continued…' } },
		{ type: 'user', message: { role: 'user', content: '<command-name>/compact</command-name>' } },
		{ type: 'user', message: { role: 'user', content: 'Thanks' } },
		{ type: 'assistant', message: { content: [{ type: 'text', text: 'Anytime.' }] } },
	]
		.map((l) => JSON.stringify(l))
		.join('\n')

	test('the last exchanges, without notes, tool calls or compaction', () => {
		expect(exchangesOf({ text: lines, count: 3 })).toEqual([
			{ request: 'Find flights to Bangalore', reply: 'The cheapest is 4,200 rupees on Friday.' },
			{ request: 'Thanks', reply: 'Anytime.' },
		])
		expect(exchangesOf({ text: lines, count: 1 })).toEqual([{ request: 'Thanks', reply: 'Anytime.' }])
	})

	test('what you said, without the notes ahead of it', () => {
		expect(spoken({ text: '[Attached file: /a.png]\n[Attached file: /b.png]\n\nWhat are these?' })).toBe('What are these?')
		expect(spoken({ text: '[One]\n\n[Two]\n\n  \n\nBook it.\n\n[x] the early one' })).toBe('Book it. [x] the early one')
		expect(spoken({ text: '[Zen turned the volume down]' })).toBe('')
		// Their own words can start with a bracket.
		expect(spoken({ text: '[1] is cheaper, isn’t it?\n\nAnd [2]' })).toBe('[1] is cheaper, isn’t it? And [2]')
	})

	test('a reply cut off is one note, however many paragraphs it had', () => {
		const note = interruptionNote({ heard: 'First.\n\nSecond.', unheard: 'Third.\n\nFourth.' })
		expect(note).not.toContain('\n\n')
		expect(spoken({ text: `${note}\n\nNo, the other one` })).toBe('No, the other one')
	})

	test('a conversation from before notes were one paragraph is recapped without them', () => {
		const old = '[Task "x" finished; the user was already told. Result: One.\n\nTwo.\n\nThree.]\n\nThanks, book it'
		expect(spoken({ text: old })).toBe('Thanks, book it')
		expect(spoken({ text: '[Task "x" finished. Result: See [1]\n\nor [2]\n\nThree.]\n\nThe first' })).toBe('The first')
		expect(spoken({ text: '[Task "x" finished. Result: a [ b\n\nc]\n\nOkay' })).toBe('Okay') // one never closed
		expect(spoken({ text: '[Task "x" finished. Result: One.\n\nTwo' })).toBe('[Task "x" finished. Result: One. Two')
	})

	test('the note frames them as context only', () => {
		const note = carryOverNote({ exchanges: exchangesOf({ text: lines, count: 3 }) })!
		expect(note).toStartWith('[This is a new conversation')
		expect(note).toContain('User: Find flights to Bangalore\nYou: The cheapest is 4,200 rupees on Friday.')
		expect(carryOverNote({ exchanges: [] })).toBeNull()
	})
})

describe("Zen's own Codex setup", () => {
	const featuresOff = [
		'-c',
		'features.computer_use=false',
		'-c',
		'features.browser_use=false',
		'-c',
		'features.browser_use_external=false',
		'-c',
		'features.in_app_browser=false',
		'-c',
		'features.plugins=false',
	]

	test("the user's MCP servers and plugins are off, Codex's own Computer Use and Chrome included", () => {
		const configText = [
			'model = "gpt-6.2-sol"',
			'[mcp_servers.lean-ctx]',
			'command = "lean-ctx"',
			'[mcp_servers.lean-ctx.env]',
			'[mcp_servers."my.server"]',
			'[plugins."documents@openai-primary-runtime"]',
			'[plugins."chrome@openai-bundled"]',
			'[plugins."computer-use@openai-bundled"]',
		].join('\n')
		expect(zenOnlyOverrides({ configText })).toEqual([
			...featuresOff,
			'-c',
			'mcp_servers.lean-ctx.enabled=false',
			'-c',
			'mcp_servers={"my.server"={enabled=false}}',
			'-c',
			'plugins={"documents@openai-primary-runtime"={enabled=false}}',
			'-c',
			'plugins={"chrome@openai-bundled"={enabled=false}}',
			'-c',
			'plugins={"computer-use@openai-bundled"={enabled=false}}',
		])
		expect(zenOnlyOverrides({ configText: '' })).toEqual(featuresOff)
	})
})

describe('round 2', () => {
	test('a long first sentence starts at its first clause; later ones wait for whole sentences', () => {
		const stream = new SentenceStream()
		expect(stream.push({ text: 'Flights to Bangalore next Friday start at 4,200 rupees, ' })).toEqual([
			'Flights to Bangalore next Friday start at 4,200 rupees,',
		])
		expect(stream.push({ text: 'and the cheapest is IndiGo, at 6 am. Later ones, ' })).toEqual([
			'and the cheapest is IndiGo, at 6 am.',
		])
		expect(clauseEnd({ text: 'Sure, ' })).toBeNull() // too short to say on its own
	})

	test('the step clock splits a request into thinking and tools', () => {
		let now = 0
		const clock = new StepClock(() => now)
		expect(clock.summary()).toBeNull()
		clock.start()
		now = 2000
		clock.toolStarted({ id: 'a', name: 'screenshot' })
		now = 2300
		clock.toolFinished({ id: 'a' })
		now = 5000
		clock.toolStarted({ id: 'b', name: 'exec_command' })
		now = 22800
		clock.toolFinished({ id: 'b' })
		clock.toolFinished({ id: 'never started' })
		now = 25000
		expect(clock.summary()).toBe('steps: 2 tools in 25.0 s · model 6.9 s · tools 18.1 s · longest 17.8 s (exec_command)')
	})

	test('both engines are told when to ask, even with custom Instructions (docs/zen/EXIT-PLAN.md)', () => {
		for (const prompt of [ZEN_PROMPT, '\nYou are my butler. Be formal.\n']) {
			const told = zenInstructions({ prompt })
			expect(told.startsWith(prompt)).toBe(true)
			expect(told).toContain(VOICE_TURNS_PROMPT)
			expect(told).toContain(SAFETY_PROMPT)
			expect(told).toContain(FAST_PATHS_PROMPT)
		}
		expect(VOICE_TURNS_PROMPT).toContain('only when you can')
		expect(VOICE_TURNS_PROMPT).toContain('Anything else?')
	})

	test('with screen access on, both engines are told what the note on the screen is, whatever the Instructions', () => {
		for (const prompt of [ZEN_PROMPT, '\nYou are my butler. Be formal.\n']) {
			expect(zenInstructions({ prompt, isScreenOn: true })).toContain(SCREEN_NOTE_PROMPT)
			expect(zenInstructions({ prompt, isScreenOn: false })).not.toContain(SCREEN_NOTE_PROMPT)
		}
		expect(SCREEN_NOTE_PROMPT).toContain('[On screen when the user spoke')
		expect(SCREEN_NOTE_PROMPT).toContain("The user didn't say it")
		expect(SCREEN_NOTE_PROMPT).toContain('screenshot only')
	})

	test('both engines are told the fast paths', () => {
		expect(FAST_PATHS_PROMPT).toContain('ui_elements')
		expect(FAST_PATHS_PROMPT).toContain(PLATFORM === 'mac' ? 'mac_control' : 'computer_control')
		expect(FAST_PATHS_PROMPT).toContain('Never')
	})
})

test('questions about the desktop need the work lane', () => {
	expect(isQuickRequest({ platform: 'windows', text: 'What is on my taskbar?' })).toBe(false)
	expect(isQuickRequest({ platform: 'linux', text: 'Am I using Wayland?' })).toBe(false)
})
