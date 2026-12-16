import {afterEach,describe,expect,test} from 'bun:test'
import {
	acceptContent,
	accessAsked,
	approvalDetail,
	approvalQuestion,
	chosenAnswer,
	codexToolEvent,
	elicitationDetail,
	fileChanges,
	friendlyError,
	modelChoice,
	refuses,
} from './codex'
import { forgetLists, noteControlResult } from './listed-controls'

const models = ['current','hidden','chosen'].map((model, i) => ({
	model, hidden:i === 1, isDefault:i === 0, supportedReasoningEfforts:[{reasoningEffort:'ultra'}],
}))
test('retired and hidden models resolve to the Codex catalog default', () => {
	for (const id of ['retired','hidden',undefined]) expect(modelChoice(models,id).model).toBe('current')
})
test('the runtime uses the selected model and its supported effort', () => {
	expect(modelChoice(models,'chosen','ultra')).toEqual({model:'chosen',effort:'ultra'})
	expect(modelChoice(models,'chosen','unsupported').effort).toBeUndefined()
})
test('Codex reports its own sign-in and limits', () => {
	expect(friendlyError({text:'401 unauthorized'})).toContain('ChatGPT')
	expect(friendlyError({text:'rate limit'})).toContain('ChatGPT')
})


describe('approvals from ChatGPT tools', () => {
	test('names the app the Computer Use plugin wants', () => {
		expect(approvalQuestion({ message: 'Allow Computer Use to use Google Chrome?' })).toBe('Let ChatGPT use Google Chrome?')
		expect(approvalQuestion({ message: 'Proceed with this action' })).toBe('Allow this?')
	})

	test('allowing a form grants it lastingly when it can', () => {
		const schema = {
			properties: {
				decision: { type: 'string', enum: ['deny', 'allow_once', 'allow_always'] },
				remember: { type: 'boolean' },
				note: { type: 'string' },
			},
		}
		expect(acceptContent({ schema })).toEqual({ decision: 'allow_always', remember: true, note: '' })
		expect(acceptContent({ schema: { properties: { choice: { oneOf: [{ const: 'no' }, { const: 'yes' }] } } } })).toEqual({
			choice: 'yes',
		})
		expect(acceptContent({ schema: null })).toEqual({})
	})

	test('a lasting no is never taken for a lasting yes', () => {
		const accepted = (choices: string[]) =>
			acceptContent({ schema: { properties: { decision: { type: 'string', enum: choices } } } }).decision
		expect(accepted(['deny_always', 'allow_once', 'deny_once'])).toBe('allow_once')
		expect(accepted(['disallow', 'not now', 'allow-for-session', 'always'])).toBe('allow-for-session')
		expect(accepted(['never', 'go ahead'])).toBe('go ahead')
	})
})

describe('choices Codex offers', () => {
	const tool = ['Allow', 'Allow for this session', "Allow and don't ask me again", 'Cancel']
	const older = ['Approve Once', 'Approve this Session', 'Deny', 'Cancel']

	test('Skip always says no, Allow the least that says yes', () => {
		expect(chosenAnswer({ options: tool, isAllowed: true })).toBe('Allow')
		expect(chosenAnswer({ options: tool, isAllowed: false })).toBe('Cancel')
		expect(chosenAnswer({ options: older, isAllowed: true })).toBe('Approve Once')
		expect(chosenAnswer({ options: older, isAllowed: false })).toBe('Deny')
		expect(chosenAnswer({ options: ['No (Recommended)', 'Yes'], isAllowed: true })).toBe('Yes')
		expect(chosenAnswer({ options: ['No (Recommended)', 'Yes'], isAllowed: false })).toBe('No (Recommended)')
		expect(chosenAnswer({ options: ['**Yes**', 'No, keep it'], isAllowed: false })).toBe('No, keep it')
	})

	test("with no choice that says no, Skip answers nothing; with none that says yes, so does Allow", () => {
		expect(chosenAnswer({ options: ['Blue', 'Green'], isAllowed: true })).toBe('Blue')
		expect(chosenAnswer({ options: ['Blue', 'Green'], isAllowed: false })).toBeNull()
		expect(chosenAnswer({ options: ['Cancel', 'Deny'], isAllowed: true })).toBeNull()
		expect(chosenAnswer({ options: [], isAllowed: true })).toBeNull()
	})

	test('a choice that does something is not a no, whatever verb it starts with', () => {
		const options = ['Cancel the order', 'Stop the server', 'Block Ada', 'Skip the tests', "Don't ask again", 'Nobody']
		for (const choice of options) expect({ choice, no: refuses({ choice }) }).toEqual({ choice, no: false })
		// So a Skip can't cancel the order.
		expect(chosenAnswer({ options: ['Cancel the order', 'Leave it'], isAllowed: false })).toBeNull()
		for (const choice of ['Deny', 'deny_always', 'Cancel it', 'Don’t allow', 'Do not run it', 'Never', 'Not now']) {
			expect({ choice, no: refuses({ choice }) }).toEqual({ choice, no: true })
		}
	})
})

describe('what a Codex approval would do, on the card', () => {
	test('names the access asked for, not just the reason given for it', () => {
		expect(accessAsked({ permissions: { network: { enabled: true } } })).toBe('use the network')
		expect(accessAsked({ permissions: { network: { enabled: false } } })).toBeNull()
		const fileSystem = {
			read: ['/Users/me/.ssh', '/tmp/a'],
			write: ['/tmp/a'],
			entries: [
				{ path: { type: 'path', path: '/Users/me/Documents' }, access: 'write' },
				{ path: { type: 'glob_pattern', pattern: '/etc/**' }, access: 'read' },
				{ path: { type: 'special', value: { kind: 'root' } }, access: 'read' },
				{ path: { type: 'path', path: '/Users/me/secret' }, access: 'deny' },
			],
		}
		expect(accessAsked({ permissions: { network: {}, fileSystem } })).toBe(
			'use the network; change /tmp/a, /Users/me/Documents; read /Users/me/.ssh, /etc/**, root',
		)
		expect(accessAsked({ permissions: null })).toBeNull()
		expect(accessAsked({ permissions: { fileSystem: {} } })).toBeNull()
	})

	test('names the files a change touches, and which go', () => {
		const changes = [
			{ path: '/a/new.txt', kind: { type: 'add' }, diff: '' },
			{ path: '/a/old.txt', kind: { type: 'delete' }, diff: '' },
			{ path: '/a/both.txt', kind: { type: 'update', move_path: null }, diff: '' },
			{ path: '', kind: 'update' },
			null,
		]
		const detail = approvalDetail({ params: { reason: 'Tidy up' }, files: fileChanges({ changes }) })
		expect(detail).toBe('Delete /a/old.txt. Change /a/both.txt. Create /a/new.txt.')
		expect(approvalDetail({ params: { reason: 'Tidy up' }, files: [] })).toBe('Tidy up')
		expect(approvalDetail({ params: {}, files: [] })).toBe('Change files in the working directory.')
	})

	test('names the command, the site, and access that comes with it', () => {
		const params = {
			command: "/bin/zsh -lc 'curl example.test'",
			reason: 'Look something up',
			networkApprovalContext: { host: 'example.test', protocol: 'https' },
			additionalPermissions: { fileSystem: { write: ['/Users/me'] } },
		}
		expect(approvalDetail({ params, files: [] })).toBe(
			"/bin/zsh -lc 'curl example.test' Connect to example.test. It asks to change /Users/me.",
		)
	})

	test('names what a tool would be called with', () => {
		const meta = { tool_params_display: [{ name: 'to', value: 'ada@x.test', display_name: 'To' }, { name: 'n', value: 2 }] }
		expect(elicitationDetail({ message: 'Allow Mail to send?', meta })).toBe('Allow Mail to send? To: ada@x.test; n: 2')
		expect(elicitationDetail({ message: 'OK?', meta: { tool_params: { path: '/a', all: true } } })).toBe(
			'OK? path: /a; all: true',
		)
		expect(elicitationDetail({ message: 'OK?', meta: { tool_params: {} } })).toBe('OK?')
		expect(elicitationDetail({ message: 'OK?', meta: null })).toBe('OK?')
	})
})

describe('codexToolEvent', () => {
	afterEach(() => forgetLists())

	test('summarizes dynamic tool calls like Claude and never leaks typed text or passwords', () => {
		noteControlResult({
			action: { name: 'ui_elements' },
			text: ['Mail — "New Message"', '[21] button "Send"', '[22] text field "To"', '[23] password field "Password"'].join('\n'),
			isError: false,
		})
		expect(codexToolEvent({ item: { type: 'dynamicToolCall', tool: 'press', arguments: { element: 21 } } })).toMatchObject({
			name: 'mcp__zen__press',
			summary: 'Send',
		})
		expect(
			codexToolEvent({ item: { type: 'dynamicToolCall', tool: 'type_into', arguments: { element: 22, text: 'ada@example.com' } } }),
		).toMatchObject({
			name: 'mcp__zen__type_into',
			summary: 'To',
		})
		expect(
			codexToolEvent({ item: { type: 'dynamicToolCall', tool: 'type_into', arguments: { element: 23, text: 'hunter2' } } }),
		).toMatchObject({
			name: 'mcp__zen__type_into',
			summary: '',
		})
		expect(
			codexToolEvent({
				item: { type: 'dynamicToolCall', tool: 'open_settings_pane', arguments: JSON.stringify({ pane: 'FileVault' }) },
			}),
		).toMatchObject({
			name: 'mcp__zen__open_settings_pane',
			summary: 'FileVault',
		})
		expect(
			codexToolEvent({ item: { type: 'dynamicToolCall', tool: 'ui_elements', arguments: { app: 'Safari' } } }),
		).toMatchObject({
			name: 'mcp__zen__ui_elements',
			summary: 'Safari',
		})
	})

	test('summarizes shell, file change, and web search items cleanly', () => {
		expect(
			codexToolEvent({ item: { type: 'commandExecution', command: "/bin/zsh -lc 'bun test'" } }),
		).toMatchObject({
			name: 'Bash',
			summary: 'bun test',
		})
		expect(codexToolEvent({ item: { type: 'webSearch', query: 'pixelzen' } })).toMatchObject({
			name: 'WebSearch',
			summary: 'pixelzen',
		})
		expect(
			codexToolEvent({ item: { type: 'fileChange', changes: [{ path: '/tmp/a.swift' }] } }),
		).toMatchObject({
			name: 'Edit',
			summary: '/tmp/a.swift',
		})
	})
})
