// A new conversation started while ChatGPT is still working: the old one's stopped turn must not restart the shared
// Codex server under the new one. It did, 4 s later (the interrupt's fallback), failing the request just made.
import { expect, test } from 'bun:test'
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { createInterface } from 'node:readline'
import { Readable } from 'node:stream'
import { testHome } from './fixtures/desktop'

test('a new conversation mid-reply keeps the Codex server its next request runs on', async () => {
	const directory = await mkdtemp(join(tmpdir(), 'zen-new-conversation-'))
	const calls = join(directory, 'calls')
	const codex = join(directory, 'codex.ts')
	await mkdir(join(directory, '.pixelzen', 'threads'), { recursive: true })
	// The first request's turn never ends on its own; the second one's takes longer than the interrupt's fallback.
	await writeFile(
		codex,
		`#!/usr/bin/env bun
import {createInterface} from 'node:readline'
import {appendFileSync} from 'node:fs'
const say = (m) => console.log(JSON.stringify(m))
let threads = 0
for await (const line of createInterface({input:process.stdin})) {
	const msg=JSON.parse(line)
	if (msg.id == null) continue
	appendFileSync(process.env.TEST_CALLS, line+'\\n')
	switch (msg.method) {
		case 'account/read': say({id:msg.id,result:{account:{type:'chatgpt',planType:'plus'}}}); break
		case 'model/list': say({id:msg.id,result:{data:[{model:'m',isDefault:true,supportedReasoningEfforts:[]}]}}); break
		case 'thread/start': threads += 1; say({id:msg.id,result:{thread:{id:'thread-'+threads},model:'m'}}); break
		case 'turn/start': {
			const at = {threadId: msg.params.threadId}
			if (msg.params.input[0].text.endsWith('Slow request')) {
				say({id:msg.id,result:{turn:{id:'slow'}}})
				break
			}
			say({id:msg.id,result:{turn:{id:'fresh'}}})
			setTimeout(() => {
				say({method:'item/completed',params:{...at,turnId:'fresh',item:{type:'agentMessage',id:'a',text:'Fresh answer.'}}})
				say({method:'turn/completed',params:{...at,turn:{id:'fresh',status:'completed'}}})
			}, 4800)
			break
		}
		case 'turn/interrupt':
			say({id:msg.id,result:{}})
			say({method:'turn/completed',params:{threadId:msg.params.threadId,turn:{id:msg.params.turnId,status:'interrupted'}}})
			break
		default: say({id:msg.id,result:{}})
	}
}
`,
		{ mode: 0o755 },
	)
	const brain = Bun.spawn([process.execPath, join(import.meta.dir, 'index.ts')], {
		env: {
			...process.env,
			...testHome(directory),
			ZEN_ENGINE: 'chatgpt',
			ZEN_CLAUDE_PATH: '/usr/bin/false',
			ZEN_CODEX_PATH: codex,
			TEST_CALLS: calls,
		},
		stdin: 'pipe',
		stdout: 'pipe',
		stderr: 'ignore',
	})
	const send = (command: Record<string, unknown>) => brain.stdin.write(JSON.stringify(command) + '\n')
	try {
		send({ type: 'say', seq: 1, text: 'Slow request' })
		let answer: { text: string; isError: boolean } | null = null
		for await (const line of createInterface({ input: Readable.fromWeb(brain.stdout as any) })) {
			const event = JSON.parse(line)
			if (event.type === 'started' && event.seq === 1) {
				send({ type: 'reset' })
				send({ type: 'say', seq: 2, text: 'Hello again' })
			}
			if (event.type === 'result' && event.seq === 2) {
				answer = { text: event.text, isError: event.isError }
				break
			}
		}
		expect(answer).toEqual({ text: 'Fresh answer.', isError: false })
		const trace = (await readFile(calls, 'utf8'))
			.trim()
			.split('\n')
			.map((l) => JSON.parse(l))
		// One Codex process throughout: a restart would have started (and initialized) a second one.
		expect(trace.filter((c) => c.method === 'initialize')).toHaveLength(1)
		expect(trace.find((c) => c.method === 'turn/interrupt')?.params.turnId).toBe('slow')
	} finally {
		brain.stdin.end()
		brain.kill()
		await brain.exited
		await rm(directory, { recursive: true, force: true })
	}
}, 20_000)
