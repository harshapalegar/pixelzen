// A Codex that hangs: it answers neither a stop nor being told to quit. Zen moves on to a new one at once, and doesn't
// leave the old one running.
import { expect, test } from 'bun:test'
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { createInterface } from 'node:readline'
import { Readable } from 'node:stream'

/** The first one hangs in its turn; the next answers. */
const FAKE_CODEX = `#!/usr/bin/env bun
import {createInterface} from 'node:readline'
import {appendFileSync, readFileSync} from 'node:fs'
const say = (m) => console.log(JSON.stringify(m))
appendFileSync(process.env.TEST_CALLS, process.pid + '\\n')
const isFirst = readFileSync(process.env.TEST_CALLS, 'utf8').trim().split('\\n').length === 1
if (isFirst) process.on('SIGTERM', () => {})
for await (const line of createInterface({input:process.stdin})) {
	const msg=JSON.parse(line)
	if (msg.id == null) continue
	switch (msg.method) {
		case 'account/read': say({id:msg.id,result:{account:{type:'chatgpt',planType:'plus'}}}); break
		case 'model/list': say({id:msg.id,result:{data:[{model:'m',isDefault:true,supportedReasoningEfforts:[]}]}}); break
		case 'thread/start': case 'thread/resume': say({id:msg.id,result:{thread:{id:'t'},model:'m'}}); break
		case 'turn/start': {
			if (msg.params.input[0].text.includes('Warm-up')) {
				say({id:msg.id,result:{turn:{id:'warm'}}})
				say({method:'turn/completed',params:{threadId:'t',turn:{id:'warm',status:'completed'}}})
				break
			}
			say({id:msg.id,result:{turn:{id:'t1'}}})
			if (isFirst) { await new Promise(() => setInterval(() => {}, 1000)) }
			say({method:'item/completed',params:{threadId:'t',turnId:'t1',item:{type:'agentMessage',id:'a',text:'Hello.'}}})
			say({method:'turn/completed',params:{threadId:'t',turn:{id:'t1',status:'completed'}}})
			break
		}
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

test('a hung Codex is left behind: what you ask after stopping is answered, and it is gone', async () => {
	const directory = await mkdtemp(join(tmpdir(), 'zen-hung-'))
	const calls = join(directory, 'calls')
	const codex = join(directory, 'codex')
	await mkdir(join(directory, '.pixelzen', 'threads'), { recursive: true })
	await writeFile(codex, FAKE_CODEX, { mode: 0o755 })
	const brain = Bun.spawn([process.execPath, join(import.meta.dir, 'index.ts')], {
		env: {
			...process.env,
			PATH: `${dirname(process.execPath)}:/usr/bin:/bin`, // bun runs the fake codex
			HOME: directory,
			ZEN_ENGINE: 'chatgpt',
			ZEN_TRUST: 'askForRisky',
			ZEN_CLAUDE_PATH: '/usr/bin/false',
			ZEN_CODEX_PATH: codex,
			TEST_CALLS: calls,
		},
		stdin: 'pipe',
		stdout: 'pipe',
		stderr: 'ignore',
	})
	const answers: string[] = []
	try {
		const send = (message: object) => brain.stdin.write(JSON.stringify(message) + '\n')
		send({ type: 'say', seq: 1, text: 'Hang' })
		for await (const line of createInterface({ input: Readable.fromWeb(brain.stdout as any) })) {
			const event = JSON.parse(line)
			if (event.type === 'started' && event.seq === 1) {
				send({ type: 'interrupt' })
				send({ type: 'say', seq: 2, text: 'Hello' })
			}
			if (event.type === 'result' && event.text !== '') answers.push(event.text)
			if (event.type === 'idle' && event.seq === 2) break
		}
		expect(answers).toEqual(['Hello.'])
		const pids = (await readFile(calls, 'utf8')).trim().split('\n').map(Number)
		expect(pids).toHaveLength(2)
		const until = Date.now() + 6000
		while (isRunning({ pid: pids[0]! }) && Date.now() < until) await Bun.sleep(100)
		expect(isRunning({ pid: pids[0]! })).toBeFalse()
	} finally {
		brain.stdin.end()
		brain.kill()
		await brain.exited
		await rm(directory, { recursive: true, force: true })
	}
}, 40_000)
