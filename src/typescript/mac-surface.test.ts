// What the Mac's engines are told must not change because of Windows and Linux (docs/zen/CROSS-PLATFORM-PLAN.md §5).
// When a change is meant for the Mac: UPDATE_MAC_SURFACE=1 bun test src/typescript/mac-surface.test.ts, and review the diff.

import { expect, test } from 'bun:test'
import { mkdtemp, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { platformFrom } from './platform'

const GOLDEN = join(import.meta.dir, '../../tests/shared/mac-engine-surface.json')

test("the Mac's prompts and tools are what they were, word for word", async () => {
	const home = await mkdtemp(join(tmpdir(), 'zen-surface-'))
	try {
		const env = { PATH: process.env.PATH ?? '', SystemRoot: process.env.SystemRoot ?? '', HOME: home, USERPROFILE: home }
		const child = Bun.spawn([process.execPath, join(import.meta.dir, 'engine-surface.ts')], {
			env: { ...env, ZEN_PLATFORM: 'mac', ZEN_CLAUDE_PATH: '/x/claude', ZEN_CODEX_PATH: '/x/codex', ZEN_SCREEN: 'auto' },
			stdout: 'pipe',
			stderr: 'pipe',
		})
		const [text, problems] = await Promise.all([new Response(child.stdout).text(), new Response(child.stderr).text()])
		expect(problems).toBe('')
		if (process.env.UPDATE_MAC_SURFACE === '1') await Bun.write(GOLDEN, text)
		expect(text).toBe((await Bun.file(GOLDEN).text()).replaceAll('\r\n', '\n'))
	} finally {
		await rm(home, { recursive: true, force: true })
	}
}, 30_000)

test('the system is the one the app names, or the one it runs on', () => {
	expect(platformFrom({ env: { ZEN_PLATFORM: 'windows' }, system: 'darwin' })).toBe('windows')
	expect(platformFrom({ env: {}, system: 'darwin' })).toBe('mac')
	expect(platformFrom({ env: {}, system: 'win32' })).toBe('windows')
	expect(platformFrom({ env: { ZEN_PLATFORM: 'beos' }, system: 'linux' })).toBe('linux')
})

for (const platform of ['windows', 'linux'] as const) {
	test(`${platform} gives both engines only desktop instructions and supported tools`, async () => {
		const mac = JSON.parse(await Bun.file(GOLDEN).text())
		const capabilities = mac.tools.conversation.map((tool: { name: string }) => tool.name).join(',')
		const child = Bun.spawn([process.execPath, join(import.meta.dir, 'engine-surface.ts')], {
			env: {
				PATH: process.env.PATH, SystemRoot: process.env.SystemRoot, ZEN_PLATFORM: platform,
				ZEN_CLAUDE_PATH: '/x/claude', ZEN_CODEX_PATH: '/x/codex', ZEN_CAPABILITIES: capabilities,
			},
			stdout: 'pipe',
		})
		const text = await new Response(child.stdout).text()
		expect(await child.exited).toBe(0)
		expect(text).not.toMatch(/Mac|AppleScript|Finder|⌘|osascript|macOS|mac_control|point_at|sketch|guide_steps|cmd\+|FileVault|bundle identifier/)
		const { prompts, tools } = JSON.parse(text)
		for (const list of [tools.conversation, tools.task]) {
			const names = list.map((entry: { name: string }) => entry.name)
			expect(names).toContain('computer_control')
			expect(names.includes('open_settings_pane')).toBe(platform === 'windows')
		}
		const expected = platform === 'windows'
			? ['PowerShell', 'Git Bash', 'Start-Process', 'Start menu', 'Ctrl', 'Win', 'SendToRecycleBin',
				'Remove-Item', 'Clear-RecycleBin', 'DeleteFile', 'DeleteDirectory', 'ms-settings:']
			: ['xdg-open', 'gio trash', 'pkexec', 'Wayland', 'session type']
		for (const phrase of expected) expect(text).toContain(phrase)
		expect(prompts.codexTools).toContain('computer_control')
	}, 30_000)
}
