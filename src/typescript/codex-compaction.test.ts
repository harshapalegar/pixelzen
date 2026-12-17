// A big ChatGPT thread found at launch is compacted right away, and a request that comes in meanwhile stops the
// compaction instead of waiting for it (it took 31 s on a 128K thread, and the request waited 14 s of it).
import { expect, test } from 'bun:test'
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { createInterface } from 'node:readline'
import { Readable } from 'node:stream'
import { testHome } from './fixtures/desktop'
import { PLATFORM } from './platform'
import { TOOLS_FINGERPRINT } from './codex'

test('a request stops a compaction in progress instead of waiting for it', async () => {
	const directory = await mkdtemp(join(tmpdir(), 'zen-compact-'))
	const calls = join(directory, 'calls')
	const codex = join(directory, 'codex.ts')
	const rollout = join(directory, 'rollout.jsonl')
	await writeFile(
		rollout,
		JSON.stringify({ type: 'event_msg', payload: { type: 'token_count', info: { last_token_usage: { input_tokens: 100_000, output_tokens: 20 } } } }) + '\n',
	)
	// Zen's own record of the conversation, so the brain resumes it at launch.
	await mkdir(join(directory, '.pixelzen', 'threads'), { recursive: true })
	await writeFile(join(directory, '.pixelzen', 'session_id'), 'big-thread')
	await writeFile(join(directory, '.pixelzen', 'codex-tools.json'), JSON.stringify({ 'big-thread': TOOLS_FINGERPRINT }))
	await writeFile(
		join(directory, '.pixelzen', 'threads', 'big-thread.jsonl'),
		JSON.stringify({ type: 'assistant', message: { model: 'gpt-x', content: [{ type: 'text', text: 'Hi' }] } }) + '\n',
	)
	await writeFile(
		codex,
		`#!/usr/bin/env bun
import {createInterface} from 'node:readline'
import {appendFileSync} from 'node:fs'
const say = (m) => console.log(JSON.stringify(m))
for await (const line of createInterface({input:process.stdin})) {
	const msg=JSON.parse(line)
	if (msg.id == null) continue
	appendFileSync(process.env.TEST_CALLS, line+'\\n')
	const at={threadId:'big-thread'}
	switch (msg.method) {
		case 'initialize': say({id:msg.id,result:{}}); break
		case 'account/read': say({id:msg.id,result:{account:{type:'chatgpt',planType:'plus'}}}); break
		case 'model/list': say({id:msg.id,result:{data:[{model:'m',isDefault:true,supportedReasoningEfforts:[]}]}}); break
		case 'thread/resume': say({id:msg.id,result:{thread:{id:'big-thread',path:process.env.TEST_ROLLOUT},model:'m'}}); break
		case 'thread/compact/start':
			say({id:msg.id,result:{}})
			say({method:'turn/started',params:{...at,turn:{id:'compaction'}}})
			break // it never finishes on its own
		case 'turn/interrupt':
			say({id:msg.id,result:{}})
			say({method:'turn/completed',params:{...at,turn:{id:msg.params.turnId,status:'interrupted'}}})
			break
		case 'turn/start':
			say({id:msg.id,result:{turn:{id:'t1'}}})
			say({method:'item/completed',params:{...at,turnId:'t1',item:{type:'agentMessage',id:'a',text:'Done quickly.'}}})
			say({method:'turn/completed',params:{...at,turn:{id:'t1',status:'completed'}}})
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
			TEST_ROLLOUT: rollout,
		},
		stdin: 'pipe',
		stdout: 'pipe',
		stderr: 'ignore',
	})
	try {
		let sentAt = 0
		let repliedAfter = -1
		for await (const line of createInterface({ input: Readable.fromWeb(brain.stdout as any) })) {
			const event = JSON.parse(line)
			// The compaction has started (5 s after launch): now a request comes in.
			if (event.type === 'log' && String(event.msg).startsWith('codex: compacting')) {
				sentAt = performance.now()
				brain.stdin.write(JSON.stringify({ type: 'say', seq: 1, text: 'Hello' }) + '\n')
			}
			if (event.type === 'result' && event.text === 'Done quickly.') repliedAfter = performance.now() - sentAt
			if (event.type === 'idle' && event.seq === 1) break
		}
		expect(repliedAfter).toBeGreaterThan(0)
		expect(repliedAfter).toBeLessThan(2000)
		const trace = (await readFile(calls, 'utf8'))
			.trim()
			.split('\n')
			.map((l) => JSON.parse(l))
		expect(trace.find((c) => c.method === 'turn/interrupt')?.params.turnId).toBe('compaction')
		expect(trace.findIndex((c) => c.method === 'turn/interrupt')).toBeLessThan(trace.findIndex((c) => c.method === 'turn/start'))
	} finally {
		brain.stdin.end()
		brain.kill()
		await brain.exited
		await rm(directory, { recursive: true, force: true })
	}
}, 20_000)

test('talking after a quiet spell warms the cache with a turn that is undone before the request', async () => {
	const directory = await mkdtemp(join(tmpdir(), 'zen-warm-'))
	const calls = join(directory, 'calls')
	const codex = join(directory, 'codex.ts')
	await mkdir(join(directory, '.pixelzen', 'threads'), { recursive: true })
	await writeFile(join(directory, '.pixelzen', 'session_id'), 'quiet-thread')
	await writeFile(join(directory, '.pixelzen', 'codex-tools.json'), JSON.stringify({ 'quiet-thread': TOOLS_FINGERPRINT }))
	await writeFile(
		join(directory, '.pixelzen', 'threads', 'quiet-thread.jsonl'),
		JSON.stringify({ type: 'assistant', message: { model: 'gpt-x', content: [{ type: 'text', text: 'Hi' }] } }) + '\n',
	)
	await writeFile(
		codex,
		`#!/usr/bin/env bun
import {createInterface} from 'node:readline'
import {appendFileSync} from 'node:fs'
const say = (m) => console.log(JSON.stringify(m))
let turns = 0
for await (const line of createInterface({input:process.stdin})) {
	const msg=JSON.parse(line)
	if (msg.id == null) continue
	appendFileSync(process.env.TEST_CALLS, line+'\\n')
	const at={threadId:'quiet-thread'}
	switch (msg.method) {
		case 'account/read': say({id:msg.id,result:{account:{type:'chatgpt',planType:'plus'}}}); break
		case 'model/list': say({id:msg.id,result:{data:[{model:'m',isDefault:true,supportedReasoningEfforts:[]}]}}); break
		case 'thread/resume': say({id:msg.id,result:{thread:{id:'quiet-thread'},model:'m'}}); break
		case 'turn/start': {
			const id = 'turn-' + (++turns)
			const text = msg.params.input[0].text
			say({id:msg.id,result:{turn:{id}}})
			say({method:'item/completed',params:{...at,turnId:id,item:{type:'agentMessage',id:'a'+id,text: text.includes('Warm-up') ? 'ok' : 'The real answer.'}}})
			say({method:'turn/completed',params:{...at,turn:{id,status:'completed'}}})
			break
		}
		default: say({id:msg.id,result:{}})
	}
}
`,
		{ mode: 0o755 },
	)
	const brain = Bun.spawn([process.execPath, join(import.meta.dir, 'index.ts')], {
		env: { ...process.env, ...testHome(directory), ZEN_ENGINE: 'chatgpt', ZEN_CLAUDE_PATH: '/usr/bin/false', ZEN_CODEX_PATH: codex, TEST_CALLS: calls },
		stdin: 'pipe',
		stdout: 'pipe',
		stderr: 'ignore',
	})
	try {
		const results: string[] = []
		for await (const line of createInterface({ input: Readable.fromWeb(brain.stdout as any) })) {
			const event = JSON.parse(line)
			if (event.type === 'log' && String(event.msg).includes('thread quiet-thread ready')) {
				brain.stdin.write(JSON.stringify({ type: 'warm' }) + '\n')
				await Bun.sleep(300)
				brain.stdin.write(JSON.stringify({ type: 'say', seq: 1, text: 'What is up?' }) + '\n')
			}
			if (event.type === 'result') results.push(event.text)
			if (event.type === 'idle' && event.seq === 1) break
		}
		// Only the real answer reaches the app; the warm-up's "ok" never does.
		expect(results).toEqual(['The real answer.'])
		const trace = (await readFile(calls, 'utf8'))
			.trim()
			.split('\n')
			.map((l) => JSON.parse(l))
		const order = trace.map((c) => (c.method === 'turn/start' ? `turn:${c.params.input[0].text.slice(0, 7)}` : c.method))
		const warm = order.indexOf('turn:(Warm-u')
		const revert = order.indexOf('thread/revert')
		const real = order.indexOf('turn:What is')
		expect(warm).toBeGreaterThan(-1)
		expect(revert).toBeGreaterThan(warm)
		expect(real).toBeGreaterThan(revert)
		expect(trace.find((c) => c.method === 'thread/revert')?.params.beforeTurnId).toBe('turn-1')
	} finally {
		brain.stdin.end()
		brain.kill()
		await brain.exited
		await rm(directory, { recursive: true, force: true })
	}
}, 20_000)

// A cold cache can keep the warm-up going past the 8 s a request waits for it (4.5–10 s to a first word). It used to be
// left running: undone while still going, beside your request, and its late "ok" was taken for your reply.
test('a warm-up still going when you ask is stopped first, and its late "ok" is never taken for the reply', async () => {
	const directory = await mkdtemp(join(tmpdir(), 'zen-cold-'))
	const calls = join(directory, 'calls')
	const codex = join(directory, 'codex.ts')
	await mkdir(join(directory, '.pixelzen', 'threads'), { recursive: true })
	await writeFile(join(directory, '.pixelzen', 'session_id'), 'cold-thread')
	await writeFile(join(directory, '.pixelzen', 'codex-tools.json'), JSON.stringify({ 'cold-thread': TOOLS_FINGERPRINT }))
	await writeFile(
		join(directory, '.pixelzen', 'threads', 'cold-thread.jsonl'),
		JSON.stringify({ type: 'assistant', message: { model: 'gpt-x', content: [{ type: 'text', text: 'Hi' }] } }) + '\n',
	)
	await writeFile(
		codex,
		`#!/usr/bin/env bun
import {createInterface} from 'node:readline'
import {appendFileSync} from 'node:fs'
const say = (m) => console.log(JSON.stringify(m))
const at = {threadId:'cold-thread'}
let isWarmUpOver = false
// The warm-up's answer, when it ends: stopped, or on its own long after.
const endWarmUp = (status) => {
	if (isWarmUpOver) return
	isWarmUpOver = true
	say({method:'item/completed',params:{...at,turnId:'warm',item:{type:'agentMessage',id:'a-warm',text:'ok'}}})
	say({method:'turn/completed',params:{...at,turn:{id:'warm',status}}})
}
for await (const line of createInterface({input:process.stdin})) {
	const msg=JSON.parse(line)
	if (msg.id == null) continue
	appendFileSync(process.env.TEST_CALLS, line+'\\n')
	switch (msg.method) {
		case 'account/read': say({id:msg.id,result:{account:{type:'chatgpt',planType:'plus'}}}); break
		case 'model/list': say({id:msg.id,result:{data:[{model:'m',isDefault:true,supportedReasoningEfforts:[]}]}}); break
		case 'thread/resume': say({id:msg.id,result:{thread:{id:'cold-thread'},model:'m'}}); break
		case 'turn/start':
			if (msg.params.input[0].text.includes('Warm-up')) {
				say({id:msg.id,result:{turn:{id:'warm'}}})
				say({method:'turn/started',params:{...at,turn:{id:'warm'}}})
				break // a cold cache: it takes its time
			}
			endWarmUp('completed') // still going, it answers just as your turn starts
			say({id:msg.id,result:{turn:{id:'real'}}})
			say({method:'item/completed',params:{...at,turnId:'real',item:{type:'agentMessage',id:'a-real',text:'The real answer.'}}})
			say({method:'turn/completed',params:{...at,turn:{id:'real',status:'completed'}}})
			break
		case 'turn/interrupt':
			say({id:msg.id,result:{}})
			endWarmUp('interrupted')
			break
		default: say({id:msg.id,result:{}})
	}
}
`,
		{ mode: 0o755 },
	)
	const brain = Bun.spawn([process.execPath, join(import.meta.dir, 'index.ts')], {
		env: { ...process.env, ...testHome(directory), ZEN_ENGINE: 'chatgpt', ZEN_CLAUDE_PATH: '/usr/bin/false', ZEN_CODEX_PATH: codex, TEST_CALLS: calls },
		stdin: 'pipe',
		stdout: 'pipe',
		stderr: 'ignore',
	})
	try {
		const results: string[] = []
		for await (const line of createInterface({ input: Readable.fromWeb(brain.stdout as any) })) {
			const event = JSON.parse(line)
			if (event.type === 'log' && String(event.msg).includes('thread cold-thread ready')) {
				brain.stdin.write(JSON.stringify({ type: 'warm' }) + '\n')
				await Bun.sleep(300)
				brain.stdin.write(JSON.stringify({ type: 'say', seq: 1, text: 'What is up?' }) + '\n')
			}
			if (event.type === 'result') results.push(event.text)
			if (event.type === 'idle' && event.seq === 1) break
		}
		expect(results).toEqual(['The real answer.'])
		const trace = (await readFile(calls, 'utf8'))
			.trim()
			.split('\n')
			.map((l) => JSON.parse(l))
		const order = trace.map((c) => (c.method === 'turn/start' ? `turn:${c.params.input[0].text.slice(0, 7)}` : c.method))
		const interrupt = order.indexOf('turn/interrupt')
		expect(trace[interrupt]?.params.turnId).toBe('warm')
		expect(interrupt).toBeGreaterThan(order.indexOf('turn:(Warm-u'))
		expect(order.indexOf('thread/revert')).toBeGreaterThan(interrupt)
		expect(order.indexOf('turn:What is')).toBeGreaterThan(order.indexOf('thread/revert'))
	} finally {
		brain.stdin.end()
		brain.kill()
		await brain.exited
		await rm(directory, { recursive: true, force: true })
	}
}, 30_000)

test('a ChatGPT thread started with older tools is replaced by one that has the current tools', async () => {
	const directory = await mkdtemp(join(tmpdir(), 'zen-tools-'))
	const calls = join(directory, 'calls')
	const codex = join(directory, 'codex.ts')
	await mkdir(join(directory, '.pixelzen', 'threads'), { recursive: true })
	await writeFile(join(directory, '.pixelzen', 'session_id'), 'old-thread')
	await writeFile(join(directory, '.pixelzen', 'codex-tools.json'), JSON.stringify({ 'old-thread': 'older' }))
	await writeFile(
		join(directory, '.pixelzen', 'threads', 'old-thread.jsonl'),
		[
			{ type: 'user', message: { role: 'user', content: 'Play the F1 song' } },
			{ type: 'assistant', message: { model: 'gpt-x', content: [{ type: 'text', text: 'It is playing.' }] } },
		]
			.map((l) => JSON.stringify(l))
			.join('\n') + '\n',
	)
	await writeFile(
		codex,
		`#!/usr/bin/env bun
import {createInterface} from 'node:readline'
import {appendFileSync} from 'node:fs'
const say = (m) => console.log(JSON.stringify(m))
for await (const line of createInterface({input:process.stdin})) {
	const msg=JSON.parse(line)
	if (msg.id == null) continue
	appendFileSync(process.env.TEST_CALLS, line+'\\n')
	const at={threadId:'new-thread'}
	switch (msg.method) {
		case 'account/read': say({id:msg.id,result:{account:{type:'chatgpt',planType:'plus'}}}); break
		case 'model/list': say({id:msg.id,result:{data:[{model:'m',isDefault:true,supportedReasoningEfforts:[]}]}}); break
		case 'thread/start': say({id:msg.id,result:{thread:{id:'new-thread'},model:'m'}}); break
		case 'turn/start':
			say({id:msg.id,result:{turn:{id:'t1'}}})
			say({method:'item/completed',params:{...at,turnId:'t1',item:{type:'agentMessage',id:'a',text:'Hi again.'}}})
			say({method:'turn/completed',params:{...at,turn:{id:'t1',status:'completed'}}})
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
			ZEN_CAPABILITIES: PLATFORM === 'mac' ? undefined : 'ui_elements',
			TEST_CALLS: calls,
		},
		stdin: 'pipe',
		stdout: 'pipe',
		stderr: 'ignore',
	})
	try {
		brain.stdin.write(JSON.stringify({ type: 'say', seq: 1, text: 'Hello' }) + '\n')
		for await (const line of createInterface({ input: Readable.fromWeb(brain.stdout as any) })) {
			if (JSON.parse(line).type === 'idle') break
		}
		const trace = (await readFile(calls, 'utf8'))
			.trim()
			.split('\n')
			.map((l) => JSON.parse(l))
		expect(trace.filter((c) => c.method === 'thread/resume')).toHaveLength(0)
		const offered = trace.find((c) => c.method === 'thread/start')?.params.dynamicTools
		expect(offered.map((t: any) => t.name)).toContain('ui_elements')
		// The new thread hears how the old one ended, and is the one listed and recorded now.
		const sent = trace.find((c) => c.method === 'turn/start')?.params.input[0].text
		expect(sent).toContain('User: Play the F1 song')
		expect(sent).toEndWith('Hello')
		const tools = JSON.parse(await readFile(join(directory, '.pixelzen', 'codex-tools.json'), 'utf8'))
		expect(tools['new-thread']).toBe(String(Bun.hash(JSON.stringify(offered))))
		if (PLATFORM === 'mac') expect(tools['new-thread']).toBe(TOOLS_FINGERPRINT)
		const index = await readFile(join(directory, '.pixelzen', 'threads.jsonl'), 'utf8')
		expect(index).toContain('"title":"Hello"')
	} finally {
		brain.stdin.end()
		brain.kill()
		await brain.exited
		await rm(directory, { recursive: true, force: true })
	}
}, 20_000)
