// Drive the compiled brain with each scripted engine, in an empty home. No accounts, app or network.
import { mkdir, mkdtemp, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { createInterface } from 'node:readline'
import { Readable } from 'node:stream'
import { testHome } from '../src/typescript/fixtures/desktop'

const binary = resolve(process.argv[2] ?? (process.platform === 'win32' ? 'out/zen-brain.exe' : 'out/zen-brain'))

for (const engine of ['claude', 'chatgpt']) {
	const home = await mkdtemp(join(tmpdir(), 'Zen café '))
	try {
		for (const dir of ['.claude', 'files', 'state']) await mkdir(join(home, dir))
		const child = Bun.spawn([binary], {
			cwd: home,
			env: {
				...testHome(home),
				ZEN_ENGINE: engine,
				ZEN_PLATFORM: process.env.ZEN_PLATFORM,
				ZEN_CHROME: '0',
				ZEN_SCREEN: 'off',
				ZEN_CLAUDE_PATH: join(import.meta.dir, 'scripted-claude.ts'),
				ZEN_CODEX_PATH: join(import.meta.dir, 'scripted-codex.ts'),
				CLAUDE_CONFIG_DIR: join(home, '.claude'),
				ZEN_SCRIPTED_DIR: join(home, 'files'),
				ZEN_SCRIPTED_STATE: join(home, 'state'),
			},
			stdin: 'pipe', stdout: 'pipe', stderr: 'inherit',
		})
		let timedOut = false
		const expire = () => {
			timedOut = true
			child.kill('SIGKILL')
		}
		let timer = setTimeout(expire, 30_000)
		// Codex streams firstText, Claude sends the text itself. Both end with a result and idle for our seq.
		const expected = ['ready', engine === 'claude' ? 'text' : 'firstText', 'result', 'idle']
		try {
			const lines = createInterface({ input: Readable.fromWeb(child.stdout as any), crlfDelay: Infinity })
			for await (const line of lines) {
				const event = JSON.parse(line)
				if (event.type === 'log') continue
				console.log(engine, line)
				if (event.type === 'result' && (event.isError || event.text !== 'OK.' || event.seq !== 1)) {
					throw new Error(`${engine} gave an unexpected result`)
				}
				if (event.type !== expected[0]) continue
				if (event.type === 'ready') {
					child.stdin.write(JSON.stringify({ type: 'say', seq: 1, text: 'Hello' }) + '\r\n')
					await child.stdin.flush()
				}
				if (event.type === 'text' && event.text !== 'OK.') throw new Error('Unexpected Claude text')
				if (event.type === 'idle') {
					if (event.seq !== 1) continue
					clearTimeout(timer)
					timer = setTimeout(expire, 10_000)
					await child.stdin.end()
				}
				expected.shift()
			}
			const code = await child.exited
			if (timedOut) throw new Error(`${engine} timed out waiting for ${expected[0] ?? 'exit within 10 seconds'}`)
			if (code !== 0 || expected.length) throw new Error(`${engine} exited with ${code}, waiting for ${expected.join(', ')}`)
			console.log(`${engine} exited cleanly after stdin closed`)
		} finally {
			clearTimeout(timer)
			if (child.exitCode == null && child.signalCode == null) child.kill()
			await child.exited
		}
	} finally {
		await rm(home, { recursive: true, force: true, maxRetries: 5 })
	}
}
