// Recovery from real Codex edge cases seen in run logs:
// 1. `turn/interrupt` racing ahead of `turn/started` (or behind `turn/completed`) with "no active turn to interrupt".
// 2. Startup `account/read` failing transiently with "workspace routing discovery timed out".
// 3. Leaving a thread (idle reset or switching threads) while a cache warm-up is in flight.
import { expect, test } from 'bun:test'
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { createInterface } from 'node:readline'
import { Readable } from 'node:stream'
import { isNoActiveTurn, isTransientStartupError, isWarmUpNeeded, TOOLS_FINGERPRINT } from './codex'
import { IDLE_CONVERSATION_MS } from './constants'

async function spawnBrain({
	codexScript,
	setup,
}: {
	codexScript: string
	setup?: (directory: string) => Promise<void>
}) {
	const directory = await mkdtemp(join(tmpdir(), 'zen-codex-recovery-'))
	const calls = join(directory, 'calls')
	const codex = join(directory, 'codex')
	await mkdir(join(directory, '.pixelzen', 'threads'), { recursive: true })
	if (setup != null) await setup(directory)
	await writeFile(codex, codexScript, { mode: 0o755 })
	const brain = Bun.spawn([process.execPath, join(import.meta.dir, 'index.ts')], {
		env: {
			...process.env,
			PATH: `${dirname(process.execPath)}:/usr/bin:/bin`,
			HOME: directory,
			ZEN_ENGINE: 'chatgpt',
			ZEN_CLAUDE_PATH: '/usr/bin/false',
			ZEN_CODEX_PATH: codex,
			TEST_CALLS: calls,
		},
		stdin: 'pipe',
		stdout: 'pipe',
		stderr: 'ignore',
	})
	return {
		directory,
		calls,
		brain,
		send: (message: Record<string, unknown>) => brain.stdin.write(JSON.stringify(message) + '\n'),
		cleanup: async () => {
			brain.stdin.end()
			brain.kill()
			await brain.exited
			await rm(directory, { recursive: true, force: true })
		},
	}
}

test('interrupt before Codex activates the turn retries on turn/started without restarting Codex', async () => {
	const { brain, calls, send, cleanup } = await spawnBrain({
		codexScript: `#!/usr/bin/env bun
import {createInterface} from 'node:readline'
import {appendFileSync} from 'node:fs'
const say = (m) => console.log(JSON.stringify(m))
let activeTurnId = null
for await (const line of createInterface({input:process.stdin})) {
	const msg = JSON.parse(line)
	if (msg.id == null) continue
	appendFileSync(process.env.TEST_CALLS, line + '\\n')
	switch (msg.method) {
		case 'account/read': say({id:msg.id,result:{account:{type:'chatgpt',planType:'plus'}}}); break
		case 'model/list': say({id:msg.id,result:{data:[{model:'m',isDefault:true,supportedReasoningEfforts:[]}]}}); break
		case 'thread/start': case 'thread/resume': say({id:msg.id,result:{thread:{id:'t1'},model:'m'}}); break
		case 'turn/start': {
			const text = msg.params.input[0].text
			if (text.endsWith('Early partial')) {
				say({id:msg.id,result:{turn:{id:'early'}}})
				// Codex activates the turn asynchronously after returning turn/start.
				setTimeout(() => {
					activeTurnId = 'early'
					say({method:'turn/started',params:{threadId:'t1',turn:{id:'early'}}})
				}, 80)
				break
			}
			activeTurnId = 'real'
			say({id:msg.id,result:{turn:{id:'real'}}})
			say({method:'turn/started',params:{threadId:'t1',turn:{id:'real'}}})
			say({method:'item/completed',params:{threadId:'t1',turnId:'real',item:{type:'agentMessage',id:'a',text:'Final answer.'}}})
			say({method:'turn/completed',params:{threadId:'t1',turn:{id:'real',status:'completed'}}})
			activeTurnId = null
			break
		}
		case 'turn/interrupt': {
			if (activeTurnId !== msg.params.turnId) {
				say({id:msg.id,error:{code:-32600,message:'no active turn to interrupt'}})
				break
			}
			activeTurnId = null
			say({id:msg.id,result:{}})
			say({method:'turn/completed',params:{threadId:'t1',turn:{id:msg.params.turnId,status:'interrupted'}}})
			break
		}
		default: say({id:msg.id,result:{}})
	}
}
`,
	})
	try {
		const logs: string[] = []
		const answers: string[] = []
		let interruptedAt = 0
		send({ type: 'say', seq: 1, text: 'Early partial' })
		for await (const line of createInterface({ input: Readable.fromWeb(brain.stdout as any) })) {
			const event = JSON.parse(line)
			if (event.type === 'log') logs.push(String(event.msg))
			if (event.type === 'started' && event.seq === 1) {
				interruptedAt = performance.now()
				send({ type: 'interrupt', upTo: 1 })
				send({ type: 'say', seq: 2, text: 'Full request' })
			}
			if (event.type === 'result' && event.seq === 2) answers.push(event.text)
			if (event.type === 'idle' && event.seq === 2) break
		}
		const elapsedMs = performance.now() - interruptedAt
		const trace = (await readFile(calls, 'utf8'))
			.trim()
			.split('\n')
			.map((l) => JSON.parse(l))
		expect(answers).toEqual(['Final answer.'])
		expect(trace.filter((c) => c.method === 'initialize')).toHaveLength(1)
		expect(logs.some((m) => m.includes('interrupt failed'))).toBeFalse()
		expect(logs.some((m) => m.includes('restarting Codex'))).toBeFalse()
		expect(elapsedMs).toBeLessThan(2500)
	} finally {
		await cleanup()
	}
}, 15_000)

test('a turn Codex activates only after the retries is still interrupted, never left running unseen', async () => {
	const { brain, calls, send, cleanup } = await spawnBrain({
		codexScript: `#!/usr/bin/env bun
import {createInterface} from 'node:readline'
import {appendFileSync} from 'node:fs'
const say = (m) => console.log(JSON.stringify(m))
const record = (m) => appendFileSync(process.env.TEST_CALLS, JSON.stringify(m) + '\\n')
let activeTurnId = null
for await (const line of createInterface({input:process.stdin})) {
	const msg = JSON.parse(line)
	if (msg.id == null) continue
	record({method: msg.method, turnId: msg.params?.turnId, text: msg.params?.input?.[0]?.text, active: activeTurnId})
	switch (msg.method) {
		case 'account/read': say({id:msg.id,result:{account:{type:'chatgpt',planType:'plus'}}}); break
		case 'model/list': say({id:msg.id,result:{data:[{model:'m',isDefault:true,supportedReasoningEfforts:[]}]}}); break
		case 'thread/start': case 'thread/resume': say({id:msg.id,result:{thread:{id:'t1'},model:'m'}}); break
		case 'turn/start': {
			const text = msg.params.input[0].text
			if (text.endsWith('Slow partial')) {
				say({id:msg.id,result:{turn:{id:'slow'}}})
				// Activated well after every quick retry (150 + 350 + 700 ms), before the 4 s restart.
				setTimeout(() => {
					activeTurnId = 'slow'
					say({method:'turn/started',params:{threadId:'t1',turn:{id:'slow'}}})
				}, 2000)
				break
			}
			activeTurnId = 'real'
			say({id:msg.id,result:{turn:{id:'real'}}})
			say({method:'turn/started',params:{threadId:'t1',turn:{id:'real'}}})
			say({method:'item/completed',params:{threadId:'t1',turnId:'real',item:{type:'agentMessage',id:'a',text:'Final answer.'}}})
			say({method:'turn/completed',params:{threadId:'t1',turn:{id:'real',status:'completed'}}})
			activeTurnId = null
			break
		}
		case 'turn/interrupt': {
			if (activeTurnId !== msg.params.turnId) {
				say({id:msg.id,error:{code:-32600,message:'no active turn to interrupt'}})
				break
			}
			activeTurnId = null
			say({id:msg.id,result:{}})
			say({method:'turn/completed',params:{threadId:'t1',turn:{id:msg.params.turnId,status:'interrupted'}}})
			break
		}
		default: say({id:msg.id,result:{}})
	}
}
`,
	})
	try {
		const logs: string[] = []
		const answers: string[] = []
		send({ type: 'say', seq: 1, text: 'Slow partial' })
		for await (const line of createInterface({ input: Readable.fromWeb(brain.stdout as any) })) {
			const event = JSON.parse(line)
			if (event.type === 'log') logs.push(String(event.msg))
			if (event.type === 'started' && event.seq === 1) {
				send({ type: 'interrupt', upTo: 1 })
				send({ type: 'say', seq: 2, text: 'Full request' })
			}
			if (event.type === 'result' && event.seq === 2) answers.push(event.text)
			if (event.type === 'idle' && event.seq === 2) break
		}
		const trace = (await readFile(calls, 'utf8'))
			.trim()
			.split('\n')
			.map((l) => JSON.parse(l))
		const turnStarts = trace.filter((c) => c.method === 'turn/start')
		const next = turnStarts.find((c) => c.text?.endsWith('Full request'))
		expect(answers).toEqual(['Final answer.'])
		// The slow turn was stopped once Codex activated it, and the next request only went in after that.
		expect(trace.some((c) => c.method === 'turn/interrupt' && c.turnId === 'slow' && c.active === 'slow')).toBeTrue()
		expect(next?.active).toBeNull()
		expect(trace.filter((c) => c.method === 'initialize')).toHaveLength(1)
		expect(logs.some((m) => m.includes('restarting Codex'))).toBeFalse()
	} finally {
		await cleanup()
	}
}, 15_000)

test('interrupt after the turn already ended settles cleanly without restarting Codex', async () => {
	const { brain, calls, send, cleanup } = await spawnBrain({
		codexScript: `#!/usr/bin/env bun
import {createInterface} from 'node:readline'
import {appendFileSync} from 'node:fs'
const say = (m) => console.log(JSON.stringify(m))
for await (const line of createInterface({input:process.stdin})) {
	const msg = JSON.parse(line)
	if (msg.id == null) continue
	appendFileSync(process.env.TEST_CALLS, line + '\\n')
	switch (msg.method) {
		case 'account/read': say({id:msg.id,result:{account:{type:'chatgpt',planType:'plus'}}}); break
		case 'model/list': say({id:msg.id,result:{data:[{model:'m',isDefault:true,supportedReasoningEfforts:[]}]}}); break
		case 'thread/start': case 'thread/resume': say({id:msg.id,result:{thread:{id:'t1'},model:'m'}}); break
		case 'turn/start': {
			const text = msg.params.input[0].text
			if (text.endsWith('Already gone')) {
				say({id:msg.id,result:{turn:{id:'gone'}}})
				say({method:'turn/started',params:{threadId:'t1',turn:{id:'gone'}}})
				break
			}
			say({id:msg.id,result:{turn:{id:'next'}}})
			say({method:'turn/started',params:{threadId:'t1',turn:{id:'next'}}})
			say({method:'item/completed',params:{threadId:'t1',turnId:'next',item:{type:'agentMessage',id:'a',text:'After gone.'}}})
			say({method:'turn/completed',params:{threadId:'t1',turn:{id:'next',status:'completed'}}})
			break
		}
		case 'turn/interrupt':
			say({id:msg.id,error:{code:-32600,message:'no active turn to interrupt'}})
			break
		default: say({id:msg.id,result:{}})
	}
}
`,
	})
	try {
		const logs: string[] = []
		const answers: string[] = []
		let interruptedAt = 0
		send({ type: 'say', seq: 1, text: 'Already gone' })
		for await (const line of createInterface({ input: Readable.fromWeb(brain.stdout as any) })) {
			const event = JSON.parse(line)
			if (event.type === 'log') logs.push(String(event.msg))
			if (event.type === 'started' && event.seq === 1) {
				// Let turn/started arrive first so the turn is known active on the server.
				await Bun.sleep(40)
				interruptedAt = performance.now()
				send({ type: 'interrupt', upTo: 1 })
				send({ type: 'say', seq: 2, text: 'Next request' })
			}
			if (event.type === 'result' && event.seq === 2) answers.push(event.text)
			if (event.type === 'idle' && event.seq === 2) break
		}
		const elapsedMs = performance.now() - interruptedAt
		const trace = (await readFile(calls, 'utf8'))
			.trim()
			.split('\n')
			.map((l) => JSON.parse(l))
		expect(answers).toEqual(['After gone.'])
		expect(trace.filter((c) => c.method === 'initialize')).toHaveLength(1)
		expect(logs.some((m) => m.includes('interrupt failed'))).toBeFalse()
		expect(logs.some((m) => m.includes('restarting Codex'))).toBeFalse()
		expect(elapsedMs).toBeLessThan(2500)
	} finally {
		await cleanup()
	}
}, 15_000)

test('transient workspace routing discovery timeout at startup retries on the same Codex process', async () => {
	const { brain, calls, send, cleanup } = await spawnBrain({
		codexScript: `#!/usr/bin/env bun
import {createInterface} from 'node:readline'
import {appendFileSync} from 'node:fs'
const say = (m) => console.log(JSON.stringify(m))
let accountReads = 0
for await (const line of createInterface({input:process.stdin})) {
	const msg = JSON.parse(line)
	if (msg.id == null) continue
	appendFileSync(process.env.TEST_CALLS, line + '\\n')
	switch (msg.method) {
		case 'account/read':
			accountReads += 1
			if (accountReads === 1) {
				say({id:msg.id,error:{code:-32603,message:'workspace routing discovery timed out'}})
			} else {
				say({id:msg.id,result:{account:{type:'chatgpt',planType:'plus'}}})
			}
			break
		case 'model/list': say({id:msg.id,result:{data:[{model:'m',isDefault:true,supportedReasoningEfforts:[]}]}}); break
		case 'thread/start': say({id:msg.id,result:{thread:{id:'t1'},model:'m'}}); break
		case 'turn/start':
			say({id:msg.id,result:{turn:{id:'turn-1'}}})
			say({method:'item/completed',params:{threadId:'t1',turnId:'turn-1',item:{type:'agentMessage',id:'a',text:'Recovered.'}}})
			say({method:'turn/completed',params:{threadId:'t1',turn:{id:'turn-1',status:'completed'}}})
			break
		default: say({id:msg.id,result:{}})
	}
}
`,
	})
	try {
		const logs: string[] = []
		const answers: string[] = []
		send({ type: 'say', seq: 1, text: 'Hello' })
		for await (const line of createInterface({ input: Readable.fromWeb(brain.stdout as any) })) {
			const event = JSON.parse(line)
			if (event.type === 'log') logs.push(String(event.msg))
			if (event.type === 'result' && event.seq === 1) answers.push(event.text)
			if (event.type === 'idle' && event.seq === 1) break
		}
		const trace = (await readFile(calls, 'utf8'))
			.trim()
			.split('\n')
			.map((l) => JSON.parse(l))
		expect(answers).toEqual(['Recovered.'])
		expect(trace.filter((c) => c.method === 'initialize')).toHaveLength(1)
		expect(logs.some((m) => m.includes('warm-up failed'))).toBeFalse()
	} finally {
		await cleanup()
	}
}, 15_000)

test('switching threads while a warm-up is running does not stall 8 s waiting for the old thread', async () => {
	const oldThread = '11111111-1111-4111-8111-111111111111'
	const otherThread = '22222222-2222-4222-8222-222222222222'
	const { brain, calls, send, cleanup } = await spawnBrain({
		setup: async (directory) => {
			await writeFile(join(directory, '.pixelzen', 'session_id'), oldThread)
			await writeFile(
				join(directory, '.pixelzen', 'codex-tools.json'),
				JSON.stringify({ [oldThread]: TOOLS_FINGERPRINT, [otherThread]: TOOLS_FINGERPRINT }),
			)
			for (const id of [oldThread, otherThread]) {
				await writeFile(
					join(directory, '.pixelzen', 'threads', `${id}.jsonl`),
					JSON.stringify({ type: 'assistant', message: { model: 'gpt-x', content: [{ type: 'text', text: 'Hi' }] } }) + '\n',
				)
			}
		},
		codexScript: `#!/usr/bin/env bun
import {createInterface} from 'node:readline'
import {appendFileSync} from 'node:fs'
const say = (m) => console.log(JSON.stringify(m))
for await (const line of createInterface({input:process.stdin})) {
	const msg = JSON.parse(line)
	if (msg.id == null) continue
	appendFileSync(process.env.TEST_CALLS, line + '\\n')
	switch (msg.method) {
		case 'account/read': say({id:msg.id,result:{account:{type:'chatgpt',planType:'plus'}}}); break
		case 'model/list': say({id:msg.id,result:{data:[{model:'m',isDefault:true,supportedReasoningEfforts:[]}]}}); break
		case 'thread/resume': say({id:msg.id,result:{thread:{id:msg.params.threadId},model:'m'}}); break
		case 'turn/start': {
			const threadId = msg.params.threadId
			if (msg.params.input[0].text.includes('Warm-up')) {
				say({id:msg.id,result:{turn:{id:'warm-old'}}})
				say({method:'turn/started',params:{threadId,turn:{id:'warm-old'}}})
				break
			}
			say({id:msg.id,result:{turn:{id:'real'}}})
			say({method:'item/completed',params:{threadId,turnId:'real',item:{type:'agentMessage',id:'a',text:'Switched fast.'}}})
			say({method:'turn/completed',params:{threadId,turn:{id:'real',status:'completed'}}})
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
	})
	try {
		const answers: string[] = []
		let askedAt = 0
		for await (const line of createInterface({ input: Readable.fromWeb(brain.stdout as any) })) {
			const event = JSON.parse(line)
			if (event.type === 'log' && String(event.msg).includes(`thread ${oldThread} ready`)) {
				send({ type: 'warm' })
			}
			if (event.type === 'log' && String(event.msg).includes('warming the cache while you talk')) {
				askedAt = performance.now()
				send({ type: 'continue', sessionId: otherThread })
				send({ type: 'say', seq: 1, text: 'Quick check' })
			}
			if (event.type === 'result' && event.seq === 1) answers.push(event.text)
			if (event.type === 'idle' && event.seq === 1) break
		}
		const elapsedMs = performance.now() - askedAt
		const trace = (await readFile(calls, 'utf8'))
			.trim()
			.split('\n')
			.map((l) => JSON.parse(l))
		expect(answers).toEqual(['Switched fast.'])
		expect(elapsedMs).toBeLessThan(2500)
		expect(trace.some((c) => c.method === 'turn/interrupt' && c.params?.turnId === 'warm-old')).toBeTrue()
		expect(trace.some((c) => c.method === 'turn/start' && c.params?.threadId === otherThread)).toBeTrue()
	} finally {
		await cleanup()
	}
}, 20_000)

test('warm-up skips threads already past the idle conversation threshold', () => {
	const now = 10_000_000
	expect(isWarmUpNeeded({ lastActivityAt: now - 10 * 60_000, cacheWarmAt: now - 10 * 60_000, now })).toBeTrue()
	expect(isWarmUpNeeded({ lastActivityAt: now - 60_000, cacheWarmAt: now - 60_000, now })).toBeFalse()
	expect(
		isWarmUpNeeded({
			lastActivityAt: now - IDLE_CONVERSATION_MS - 1000,
			cacheWarmAt: now - IDLE_CONVERSATION_MS - 1000,
			now,
		}),
	).toBeFalse()
	expect(isNoActiveTurn({ error: new Error('no active turn to interrupt') })).toBeTrue()
	expect(isNoActiveTurn({ error: new Error('connection refused') })).toBeFalse()
	expect(isTransientStartupError({ error: new Error('workspace routing discovery timed out') })).toBeTrue()
	expect(isTransientStartupError({ error: new Error('unauthorized') })).toBeFalse()
})
