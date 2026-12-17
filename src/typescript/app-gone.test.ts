// The app goes before the brain does: it quit and was gone before the brain's last words, crashed, or was killed. The
// brain must go too, with Codex's server, and never spin: a write to the app that was gone failed, the failure was
// logged, and the log line was another failed write, round and round. Two brains were left holding a core each for
// half an hour (2026-12-05).
import { expect, test } from 'bun:test'
import { spawn } from 'node:child_process'
import { once } from 'node:events'
import { appendFile, mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { createInterface } from 'node:readline'
import { Readable } from 'node:stream'
import { testHome } from './fixtures/desktop'

/** Enough of Codex's server to get ready; it notes its pid, so the test can see it go. */
const FAKE_CODEX = `#!/usr/bin/env bun
import {createInterface} from 'node:readline'
import {appendFileSync} from 'node:fs'
const say = (m) => console.log(JSON.stringify(m))
appendFileSync(process.env.TEST_CALLS, process.pid + '\\n')
for await (const line of createInterface({input:process.stdin})) {
	const msg=JSON.parse(line)
	if (msg.id == null) continue
	switch (msg.method) {
		case 'account/read': say({id:msg.id,result:{account:{type:'chatgpt',planType:'plus'}}}); break
		case 'model/list': say({id:msg.id,result:{data:[{model:'m',isDefault:true,supportedReasoningEfforts:[]}]}}); break
		default: say({id:msg.id,result:{}})
	}
}
`

function isRunning({ pid }: { pid: number }): boolean {
	try {
		process.kill(pid, 0)
		return true
	} catch {
		return false
	}
}

async function gone({ pid, seconds }: { pid: number; seconds: number }): Promise<boolean> {
	const until = Date.now() + seconds * 1000
	while (isRunning({ pid }) && Date.now() < until) await Bun.sleep(100)
	return !isRunning({ pid })
}

async function makeHome(): Promise<{ directory: string; codex: string; calls: string; env: Record<string, string> }> {
	const directory = await mkdtemp(join(tmpdir(), 'zen-app-gone-'))
	const codex = join(directory, 'codex.ts')
	const calls = join(directory, 'calls')
	await mkdir(join(directory, '.pixelzen'), { recursive: true })
	await writeFile(codex, FAKE_CODEX, { mode: 0o755 })
	const env = {
		...(process.env as Record<string, string>),
		...testHome(directory),
		ZEN_ENGINE: 'chatgpt',
		ZEN_CLAUDE_PATH: '/usr/bin/false',
		ZEN_CODEX_PATH: codex,
		TEST_CALLS: calls,
	}
	return { directory, codex, calls, env }
}

/** Starts the brain the way a stand-in for the app does: its input the FIFO `input` opened both ways (so it never
 * ends), its output `output`. With `isStaying` the stand-in waits for the brain; without it, it dies at once. */
async function startBrain({ env, input, output, isStaying }: {
	env: Record<string, string>
	input: string
	output: string
	isStaying: boolean
}): Promise<{ app: Bun.Subprocess<'ignore', 'pipe', 'ignore'>; pid: number }> {
	const script = `exec 3<>"$1"; "$2" "$3" <&3 >"$4" 2>/dev/null & echo $!${isStaying ? '; wait' : ''}`
	const brain = join(import.meta.dir, 'index.ts')
	const app = Bun.spawn(['/bin/sh', '-c', script, 'app', input, process.execPath, brain, output], {
		env,
		stdout: 'pipe',
		stderr: 'ignore',
	})
	const first = await app.stdout.getReader().read()
	return { app, pid: Number(new TextDecoder().decode(first.value).trim()) }
}

test.skipIf(process.platform === 'win32')('POSIX FIFO only: the app stops reading: the brain leaves, with Codex, instead of spinning', async () => {
	const { directory, calls, env } = await makeHome()
	const input = join(directory, 'input')
	const output = join(directory, 'output')
	await Bun.$`mkfifo ${input} ${output}`
	// The app's end of the brain's output.
	const reader = Bun.spawn(['/bin/cat', output], { stdout: 'pipe', stderr: 'ignore' })
	const { app, pid } = await startBrain({ env, input, output, isStaying: true })
	try {
		for await (const line of createInterface({ input: Readable.fromWeb(reader.stdout as any) })) {
			if (line.includes('app-server ready')) break
		}
		const codex = Number((await readFile(calls, 'utf8')).trim().split('\n')[0])
		// The app stops reading (it's gone; its parent process staying keeps the brain's other check out of this):
		// the next thing the brain has to say finds nobody there.
		reader.kill(9)
		await reader.exited
		await appendFile(input, JSON.stringify({ type: 'mcpStatus' }) + '\n')
		expect(await gone({ pid, seconds: 4 })).toBeTrue()
		expect(await gone({ pid: codex, seconds: 3 })).toBeTrue()
	} finally {
		if (pid > 0 && isRunning({ pid })) process.kill(pid, 9)
		reader.kill(9)
		app.kill(9)
		await rm(directory, { recursive: true, force: true })
	}
}, 20_000)

test.skipIf(process.platform === 'win32')('POSIX FIFO and reparenting only: the app dies and its input is never closed: the brain sees it was left and goes', async () => {
	const { directory, env } = await makeHome()
	const input = join(directory, 'input')
	await Bun.$`mkfifo ${input}`
	// The stand-in for the app starts the brain and dies at once; the brain's input never ends, and its output is
	// written fine: only its parent going says the app has.
	const { app, pid } = await startBrain({ env, input, output: '/dev/null', isStaying: false })
	try {
		await app.exited
		expect(pid).toBeGreaterThan(0)
		expect(await gone({ pid, seconds: 10 })).toBeTrue()
	} finally {
		if (pid > 0 && isRunning({ pid })) process.kill(pid, 9)
		await rm(directory, { recursive: true, force: true })
	}
}, 20_000)

test('a broken stdout pipe ends the brain even while stdin stays open', async () => {
	const { directory, env } = await makeHome()
	const child = spawn(process.execPath, [join(import.meta.dir, 'index.ts')], { env })
	const exited = once(child, 'exit')
	const timeout = setTimeout(() => child.kill('SIGKILL'), 10_000)
	try {
		const output = createInterface({ input: child.stdout })
		for await (const line of output) {
			if (JSON.parse(line).type !== 'ready') continue
			child.stdout.destroy()
			child.stdin.write('{"type":"mcpStatus"}\n')
			break
		}
		expect((await exited)[0]).toBe(0)
	} finally {
		clearTimeout(timeout)
		child.stdin.end()
		if (child.exitCode == null && child.signalCode == null) child.kill()
		await exited
		await rm(directory, { recursive: true, force: true, maxRetries: 5 })
	}
}, 15_000)
