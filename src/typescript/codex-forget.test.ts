// Deleting a ChatGPT conversation, and starting a new one: what's said next is a new conversation, also after a restart.
import { expect, test } from 'bun:test'
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { createInterface } from 'node:readline'
import { Readable } from 'node:stream'
import { TOOLS_FINGERPRINT } from './codex'

const CURRENT = '01a236c7-0000-7a72-bd44-b71245d117e0'
const OTHER = '01a236c7-0000-7a72-bd44-b71245d117e1'
const NEW = '01a236c7-0000-7a72-bd44-b71245d117e2'

const FAKE_CODEX = `#!/usr/bin/env bun
import {createInterface} from 'node:readline'
import {appendFileSync} from 'node:fs'
const say = (m) => console.log(JSON.stringify(m))
let thread = ''
for await (const line of createInterface({input:process.stdin})) {
	const msg=JSON.parse(line)
	if (msg.id == null) continue
	appendFileSync(process.env.TEST_CALLS, line+'\\n')
	switch (msg.method) {
		case 'account/read': say({id:msg.id,result:{account:{type:'chatgpt',planType:'plus'}}}); break
		case 'model/list': say({id:msg.id,result:{data:[{model:'m',isDefault:true,supportedReasoningEfforts:[]}]}}); break
		case 'thread/resume': thread = msg.params.threadId; say({id:msg.id,result:{thread:{id:thread},model:'m'}}); break
		case 'thread/start': thread = '${NEW}'; say({id:msg.id,result:{thread:{id:thread},model:'m'}}); break
		case 'turn/start': {
			const text = msg.params.input[0].text
			const id = text.includes('Warm-up') ? 'warm' : 't1'
			say({id:msg.id,result:{turn:{id}}})
			if (id !== 'warm') say({method:'item/completed',params:{threadId:thread,turnId:id,item:{type:'agentMessage',id:'a',text:'Hello.'}}})
			say({method:'turn/completed',params:{threadId:thread,turn:{id,status:'completed'}}})
			break
		}
		default: say({id:msg.id,result:{}})
	}
}
`

/** A brain in the conversation `CURRENT`: sends it `command`, then a request; what it did, and what's saved. */
async function run({ command }: { command: object }) {
	const directory = await mkdtemp(join(tmpdir(), 'zen-forget-'))
	const calls = join(directory, 'calls')
	const codex = join(directory, 'codex')
	const zen = join(directory, '.pixelzen')
	await mkdir(join(zen, 'threads'), { recursive: true })
	await writeFile(join(zen, 'session_id'), CURRENT)
	await writeFile(join(zen, 'codex-tools.json'), JSON.stringify({ [CURRENT]: TOOLS_FINGERPRINT }))
	await writeFile(
		join(zen, 'threads', `${CURRENT}.jsonl`),
		JSON.stringify({ type: 'assistant', message: { model: 'gpt-x', content: [{ type: 'text', text: 'A secret' }] } }) + '\n',
	)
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
	try {
		const send = (message: object) => brain.stdin.write(JSON.stringify(message) + '\n')
		let isSent = false
		let saved = ''
		for await (const line of createInterface({ input: Readable.fromWeb(brain.stdout as any) })) {
			const event = JSON.parse(line)
			if (!isSent && event.type === 'log' && String(event.msg).includes(`thread ${CURRENT} ready`)) {
				isSent = true
				send(command)
				await Bun.sleep(400)
				saved = (await readFile(join(zen, 'session_id'), 'utf8')).trim()
				send({ type: 'say', seq: 1, text: 'Hello again' })
			}
			if (event.type === 'idle' && event.seq === 1) break
		}
		const lines = (await readFile(calls, 'utf8')).trim().split('\n').map((line) => JSON.parse(line))
		const turn = lines.findLast((m) => m.method === 'turn/start' && !m.params.input[0].text.includes('Warm-up'))
		const deleted = lines.filter((m) => m.method === 'thread/delete').map((m) => m.params.threadId)
		return { saved, thread: turn?.params.threadId, text: turn?.params.input[0].text as string, deleted }
	} finally {
		brain.stdin.end()
		brain.kill()
		await brain.exited
		await rm(directory, { recursive: true, force: true })
	}
}

test('deleting the conversation you are in starts a new one, which knows nothing of it', async () => {
	const { saved, thread, text, deleted } = await run({ command: { type: 'forgetThread', sessionId: CURRENT } })
	expect({ saved, thread, deleted }).toEqual({ saved: '', thread: NEW, deleted: [CURRENT] })
	expect(text).toBe('Hello again')
}, 20_000)

test('deleting another leaves the one you are in alone', async () => {
	const { saved, thread, deleted } = await run({ command: { type: 'forgetThread', sessionId: OTHER } })
	expect({ saved, thread, deleted }).toEqual({ saved: CURRENT, thread: CURRENT, deleted: [OTHER] })
}, 20_000)

test('a new conversation stays one after a restart', async () => {
	const { saved, thread, deleted } = await run({ command: { type: 'reset' } })
	expect({ saved, thread, deleted }).toEqual({ saved: '', thread: NEW, deleted: [] })
}, 20_000)
