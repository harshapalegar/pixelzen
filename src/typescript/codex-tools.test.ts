// The note of which tools each ChatGPT thread has, cut short (a full disk): every request failed on reading it.
import { expect, test } from 'bun:test'
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { createInterface } from 'node:readline'
import { Readable } from 'node:stream'
import { TOOLS_FINGERPRINT } from './codex'

const CURRENT = '01a236c7-0000-7a72-bd44-b71245d117e0'
const NEW = '01a236c7-0000-7a72-bd44-b71245d117e2'

const FAKE_CODEX = `#!/usr/bin/env bun
import {createInterface} from 'node:readline'
const say = (m) => console.log(JSON.stringify(m))
let thread = ''
for await (const line of createInterface({input:process.stdin})) {
	const msg=JSON.parse(line)
	if (msg.id == null) continue
	switch (msg.method) {
		case 'account/read': say({id:msg.id,result:{account:{type:'chatgpt',planType:'plus'}}}); break
		case 'model/list': say({id:msg.id,result:{data:[{model:'m',isDefault:true,supportedReasoningEfforts:[]}]}}); break
		case 'thread/resume': thread = msg.params.threadId; say({id:msg.id,result:{thread:{id:thread},model:'m'}}); break
		case 'thread/start': thread = '${NEW}'; say({id:msg.id,result:{thread:{id:thread},model:'m'}}); break
		case 'turn/start': {
			const id = msg.params.input[0].text.includes('Warm-up') ? 'warm' : 't1'
			say({id:msg.id,result:{turn:{id}}})
			if (id !== 'warm') say({method:'item/completed',params:{threadId:thread,turnId:id,item:{type:'agentMessage',id:'a',text:'From '+thread}}})
			say({method:'turn/completed',params:{threadId:thread,turn:{id,status:'completed'}}})
			break
		}
		default: say({id:msg.id,result:{}})
	}
}
`

for (const [name, tools, thread] of [
	['as it should be', JSON.stringify({ [CURRENT]: TOOLS_FINGERPRINT }), CURRENT],
	['cut short', `{"${CURRENT}":"`, NEW],
	['emptied', '', NEW],
	['not an object', '[1]', NEW],
] as const) {
	test(`a request is answered with the file ${name}`, async () => {
		const directory = await mkdtemp(join(tmpdir(), 'zen-tools-'))
		const codex = join(directory, 'codex')
		const zen = join(directory, '.pixelzen')
		await mkdir(join(zen, 'threads'), { recursive: true })
		await writeFile(join(zen, 'session_id'), CURRENT)
		await writeFile(join(zen, 'codex-tools.json'), tools)
		await writeFile(join(zen, 'threads', `${CURRENT}.jsonl`), JSON.stringify({ type: 'assistant', message: { model: 'gpt-x', content: [] } }) + '\n')
		await writeFile(codex, FAKE_CODEX, { mode: 0o755 })
		const brain = Bun.spawn([process.execPath, join(import.meta.dir, 'index.ts')], {
			env: {
				...process.env,
				PATH: `${dirname(process.execPath)}:/usr/bin:/bin`, // bun runs the fake codex
				HOME: directory,
				ZEN_ENGINE: 'chatgpt',
				ZEN_CLAUDE_PATH: '/usr/bin/false',
				ZEN_CODEX_PATH: codex,
			},
			stdin: 'pipe',
			stdout: 'pipe',
			stderr: 'ignore',
		})
		try {
			brain.stdin.write(JSON.stringify({ type: 'say', seq: 1, text: 'Hello' }) + '\n')
			let answer: { text: string; isError: boolean } | null = null
			for await (const line of createInterface({ input: Readable.fromWeb(brain.stdout as any) })) {
				const event = JSON.parse(line)
				if (event.type !== 'result' || event.seq !== 1) continue
				answer = { text: event.text, isError: event.isError }
				break
			}
			expect(answer).toEqual({ text: `From ${thread}`, isError: false })
			expect(JSON.parse(await readFile(join(zen, 'codex-tools.json'), 'utf8'))[thread]).toBe(TOOLS_FINGERPRINT)
			expect(await readFile(join(zen, 'session_id'), 'utf8')).toBe(thread)
		} finally {
			brain.stdin.end()
			brain.kill()
			await brain.exited
			await rm(directory, { recursive: true, force: true })
		}
	}, 20_000)
}
