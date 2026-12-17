import { expect, spyOn, test } from 'bun:test'
import { mkdir, mkdtemp, rename, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { isConfigEvent, watchCustomServers } from './mcp-config'
import { emit } from './protocol'
import { cut, engineCommand, enginePath, oneParagraph, openCommand, userHome } from './utils'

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

test('Windows finds native engines and resolves npm launchers without interpreting the command', async () => {
	const dir = await mkdtemp(join(tmpdir(), 'Zen café $ [1] '))
	const env = { PATH: `"${dir}"`, USERPROFILE: dir }
	const platform = 'windows'
	try {
		expect(userHome(platform, env)).toBe(dir)
		for (const name of ['claude', 'codex'] as const) {
			const folder = join(dir, 'node_modules', '@vendor', name, 'bin')
			await mkdir(folder, { recursive: true })
			const entry = join(folder, name + '.js')
			await writeFile(entry, '')
			const cmd = join(dir, name + '.cmd')
			const ps = join(dir, name + '.ps1')
			await writeFile(cmd, `@echo off\r\n"%dp0%\\node.exe" "%dp0%\\node_modules\\@vendor\\${name}\\bin\\${name}.js" %*\r\n`)
			await writeFile(ps, `& "node$exe" "$basedir/node_modules/@vendor/${name}/bin/${name}.js" $args\r\n`)
			expect(enginePath({ platform, name, env })).toBe(entry)
			expect(enginePath({ platform, name, env, override: ps })).toBe(entry)
			expect(engineCommand({ platform, path: entry }).slice(1)).toEqual([entry])
			const native = join(dir, name + '.exe')
			await writeFile(native, '')
			expect(enginePath({ platform, name, env })).toBe(native)
			expect(engineCommand({ platform, path: native })).toEqual([native])
			await writeFile(cmd, '@echo off\r\n"%~dp0' + name + '.exe" %*')
			expect(enginePath({ platform, name, env, override: cmd })).toBe(native)
			await writeFile(ps, 'Write-Output unexpected')
			expect(enginePath({ platform, name, env, override: ps })).toBeNull()
		}
	} finally {
		await rm(dir, { recursive: true, force: true })
	}
})

test('Linux and Mac keep executable paths intact and web pages are separate from shell code', () => {
	for (const platform of ['mac', 'linux'] as const) {
		const override = '/home/猫 A/bin/claude'
		expect(enginePath({ platform, name: 'claude', override })).toBe(override)
		expect(engineCommand({ platform, path: override })).toEqual([override])
	}
	expect(engineCommand({ platform: 'mac', path: '/opt/lib/codex.js' })).toEqual(['/opt/lib/codex.js'])
	const url = "https://example.test/a?value='&x=$()"
	expect(openCommand({ platform: 'mac', url }).cmd).toEqual(['open', url])
	expect(openCommand({ platform: 'linux', url }).cmd).toEqual(['xdg-open', url])
	const windows = openCommand({ platform: 'windows', url })
	expect(windows.cmd.join(' ')).not.toContain(url)
	expect(windows.env?.ZEN_OPEN_URL).toBe(url)
})

test('config events respect case and missing names, including Windows paths', () => {
	expect(isConfigEvent({ platform: 'windows', file: 'C:\\Users\\A B\\.pixelzen\\MCP.JSON' })).toBe(true)
	expect(isConfigEvent({ platform: 'linux', file: 'MCP.JSON' })).toBe(false)
	expect(isConfigEvent({ platform: 'linux', file: 'mcp.json.tmp' })).toBe(false)
	expect(isConfigEvent({ platform: 'linux', file: null })).toBe(true)
})

for (const platform of ['windows', 'linux'] as const) {
	test(`${platform} reloads MCP once after an atomic editor save`, async () => {
		const dir = await mkdtemp(join(tmpdir(), 'zen-watch-'))
		const file = join(dir, 'mcp.json')
		await writeFile(file, '{}')
		let count = 0
		const close = watchCustomServers({ dir, platform, onChange: () => count++ })
		try {
			await writeFile(file + '.new', '{}\r\n')
			await rename(file + '.new', file)
			for (const end = Date.now() + 2500; count === 0 && Date.now() < end;) await Bun.sleep(50)
			expect(count).toBe(1)
		} finally {
			close?.()
			await rm(dir, { recursive: true, force: true })
		}
	})
}

test("other files in Zen's folder don't reload MCP, and a file next to it only does when mcp.json changed", async () => {
	const dir = await mkdtemp(join(tmpdir(), 'zen-watch-'))
	const file = join(dir, 'mcp.json')
	await writeFile(file, '{}')
	let count = 0
	const close = watchCustomServers({ dir, onChange: () => count++ })
	try {
		await Bun.sleep(500) // macOS may still report creating mcp.json after the watch starts
		count = 0
		await writeFile(join(dir, 'zen.log'), 'a line\n')
		await writeFile(file + '.swp', 'editor scratch')
		await Bun.sleep(800)
		expect(count).toBe(0)
	} finally {
		close?.()
		await rm(dir, { recursive: true, force: true })
	}
})
