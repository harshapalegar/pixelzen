import { expect, test } from 'bun:test'
import fixtures from '../../tests/shared/trust-shell.json'
import { riskyCodexAction, shellBody } from './codex'
import { stepSummary } from './codex-task'
import type { Platform } from './platform'
import { shellRisk } from './shell-risk'
import { summarizeTool } from './tasks'
import { classify, decide, isReadOnlyCommand, type RiskyAction, trustFromEnv } from './trust'

type Example = { platform: Platform; tool: string; command: string; expect: RiskyAction | null }
const cases = fixtures as Example[]
const language = ({ tool, platform }: Example): 'sh' | 'powershell' =>
	tool === 'Bash' || (tool !== 'PowerShell' && platform === 'linux') ? 'sh' : 'powershell'

test('the shell risks shared with the desktop app', () => {
	expect(cases.length).toBeGreaterThanOrEqual(250)
	const settings = trustFromEnv({ env: {} })
	for (const row of cases) {
		const action = shellRisk({ ...row, shell: language(row) })
		expect({ row, action }).toEqual({ row, action: row.expect })
		const call = { platform: row.platform, tool: row.tool, input: row.command }
		expect({ row, action: classify(call) }).toEqual({ row, action: row.expect })
		const decision = decide({ ...call, settings })
		expect({ row, decision }).toEqual({ row, decision: action == null ? { kind: 'allow' } : { kind: 'ask', action } })
	}
})

// Frozen independently of the implementation so broadening the new rules cannot silently change a Mac decision.
// Changed on purpose once, with TrustPolicy (Swift): sudo and git push match however they are spaced.
function oldRule(tool: string, command: string) {
	const s = command.toLowerCase()
	if (tool === 'Bash' || tool.endsWith('run_shell') || tool.endsWith('applescript')) {
		if (/sudo\s/.test(s)) return 'sudo'
		if (/git\s+(-\S+\s+([^\s-]\S*\s+)?)*push/.test(s)) return 'gitPush'
		const deleting = /(^|[\s;&|(`/])(rm|rmdir|unlink|trash)(\s|$)/
		const temp = /\bdelete(_on_close)?\s*=\s*(false|true)\b/g
		if (deleting.test(s) || s.includes('move to trash') || s.replace(temp, '').includes('delete')) return 'moveToTrash'
		if (s.includes('tell application "messages"') || s.includes('imessage')) return 'sendMessages'
		if (s.includes('tell application "mail"') || s.includes('sendmail')) return 'email'
	}
	if (s.includes('send message') || (s.includes('slack') && s.includes('send'))) return 'sendMessages'
	if (s.includes('send email') || (s.includes('gmail') && s.includes('send'))) return 'email'
	if (['checkout', 'purchase', 'pay now', 'place order', 'buy now'].some((w) => s.includes(w))) return 'payments'
	return null
}

test('the Mac classifies the whole table as before, including its old tool names and precedence', () => {
	const commands = cases.map((row) => row.command).concat([
		'', 'sudo git push; rm x', 'git push; rm y', 'move to trash', 'imessage', 'send message',
		'send email', 'send on Slack', 'send in gmail', 'checkout', 'purchase', 'pay now', 'place order', 'buy now',
		'delete_on_close = False', 'delete=true', 'echo rm', 'ls -la', 'sw_vers', 'ls; touch x',
	])
	for (const input of commands) {
		const simple = /^(ls|pwd|whoami|sw_vers|uptime)( +[-a-zA-Z0-9_./~]+)*$/.test(input.trim())
		expect(isReadOnlyCommand({ command: input, platform: 'mac' })).toBe(simple)
		for (const tool of ['Bash', 'PowerShell', 'mcp__zen__run_shell', 'mcp__zen__applescript', 'Other']) {
			const action = classify({ tool, input, platform: 'mac' })
			expect({ tool, input, action }).toEqual({ tool, input, action: oldRule(tool, input) })
		}
	}
	expect(shellBody({ command: 'pwsh -c "rm x"', platform: 'mac' })).toBe('pwsh -c "rm x"')
})

test('read-only accepts only simple readers on the new platforms', () => {
	const settings = trustFromEnv({ env: { ZEN_TRUST: 'readOnly' } })
	for (const platform of ['windows', 'linux'] as const) {
		const tool = platform === 'windows' ? 'PowerShell' : 'Bash'
		const check = (input: string) => decide({ tool, input, platform, settings }).kind
		const readers = platform === 'windows' ? ['dir', 'Get-ChildItem -Force', 'Get-Process', 'Get-Location'] : ['uname -a', 'id']
		for (const reader of ['ls -la', 'whoami', 'pwd', ...readers]) {
			expect(check(reader)).toBe('allow')
			for (const suffix of ['; touch x', ' | sort', ' && rm x', ' > file', ' $(id)', ' `id`', ' $x', ' %PATH%', '\nls', ' *']) {
				expect(check(reader + suffix)).toBe('deny')
			}
		}
		for (const command of ['hostname newname', 'touch x', 'git status', 'npm run format', 'pwsh -c dir']) {
			expect(check(command)).toBe('deny')
		}
		for (const row of cases.filter((row) => row.platform === platform && row.expect != null)) {
			expect(check(row.command)).toBe('deny')
		}
	}
})

test('custom phrases, per-action settings and carried-on tasks apply to both shells', () => {
	const settings = trustFromEnv({ env: { ZEN_TRUST_ASK: '', ZEN_TRUST_CUSTOM: '["Invoice"]' } })
	for (const platform of ['windows', 'linux'] as const) {
		const call = { tool: platform === 'windows' ? 'PowerShell' : 'Bash', platform, settings, input: 'rm file' }
		expect(decide(call)).toEqual({ kind: 'allow' })
		expect(decide({ ...call, input: 'echo INVOICE' })).toEqual({ kind: 'ask', action: null, phrase: 'Invoice' })
		expect(decide({ ...call, isResuming: true })).toEqual({ kind: 'ask', action: 'moveToTrash' })
		expect(decide({ ...call, settings: { ...settings, level: 'full' }, isResuming: true })).toEqual({
			kind: 'ask', action: 'moveToTrash',
		})
	}
})

test('Codex shows the body and checks the original shell, including its paths, flags and separate actions', () => {
	const platform = 'windows'
	const wrappers = [
		['powershell -Command "Remove-Item x"', 'Remove-Item x', 'moveToTrash'],
		['pwsh.exe -NoProfile -NonInteractive -c "git -C x push"', 'git -C x push', 'gitPush'],
		['"C:\\Program Files\\PowerShell\\7\\pwsh.exe" -NoLogo -c "Get-Date"', 'Get-Date', null],
		["& 'C:\\Program Files\\PowerShell\\7\\pwsh.exe' -NoProfile -Command 'ri x'", 'ri x', 'moveToTrash'],
		['C:\\Windows\\System32\\cmd.exe /d /s /c "d^el x"', 'd^el x', 'moveToTrash'],
		['cmd /c dir', 'dir', null],
		['cmd.exe /c "pwsh -c \'Remove-Item x\'"', "pwsh -c 'Remove-Item x'", 'moveToTrash'],
		['bash -lc "rm x"', 'rm x', 'moveToTrash'],
	] as const
	for (const [command, body, risk] of wrappers) {
		expect(shellBody({ command, platform })).toBe(body)
		expect(riskyCodexAction({ params: { command }, files: [], platform })).toBe(risk)
		const params = { command: 'dir', commandActions: [{ command }] }
		expect(riskyCodexAction({ params, files: [], platform })).toBe(risk)
	}
	const params = { command: "bash -lc 'find . -delete'" }
	expect(riskyCodexAction({ params, files: [], platform: 'linux' })).toBe('moveToTrash')
	expect(riskyCodexAction({ params: {}, files: [{ kind: 'delete', path: 'x' }], platform })).toBe('moveToTrash')
	expect(summarizeTool({ name: 'PowerShell', input: { command: 'Get-Date', description: 'Check date' } })).toBe('Check date')
	expect(stepSummary({ name: 'PowerShell', input: { command: 'Get-Date' } })).toBe('Get-Date')
})

test('quoting, piping, grouping and crossing shells never hide a risky command', () => {
	// Seeded so the exact sequence of wrappers can be reproduced. Commands are only strings, never executed.
	let seed = 7321
	const random = () => (seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0)
	for (const row of cases) {
		if (row.expect == null) continue
		let shell = language(row)
		let command = row.command
		for (let i = 0; i < 5; i++) {
			const inner = shell === 'sh' ? 'bash -lc ' : 'pwsh -NoProfile -Command '
			shell = random() % 3 === 0 ? 'sh' : 'powershell'
			const quoted = "'" + command.replaceAll("'", shell === 'sh' ? "'\\''" : "''") + "'"
			command = inner + quoted
			if (random() % 3 === 0) command = '(' + command + ')'
			if (random() % 3 === 0) command = 'echo ok | ' + command
			if (random() % 3 === 0) command += ' | sort'
			const action = shellRisk({ command, shell, platform: row.platform })
			expect({ command, action }).not.toEqual({ command, action: null })
		}
	}
})
