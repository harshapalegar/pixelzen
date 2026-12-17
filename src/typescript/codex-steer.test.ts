// Words added to a request ChatGPT is working on: the turn answers them too, so its reply goes by their number; and
// what couldn't be added before a stop isn't started after it.
import { expect, test } from 'bun:test'
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { createInterface } from 'node:readline'
import { Readable } from 'node:stream'
import { testHome } from './fixtures/desktop'

const CODEX = `#!/usr/bin/env bun
import {createInterface} from 'node:readline'
import {appendFileSync} from 'node:fs'
const say = (m) => console.log(JSON.stringify(m))
let turns = 0
for await (const line of createInterface({input:process.stdin})) {
	const msg=JSON.parse(line)
	if (msg.id == null) continue
	appendFileSync(process.env.TEST_CALLS, line+'\\n')
	const at={threadId:'thread-1'}
	const says = (turnId, text) => say({method:'item/agentMessage/delta',params:{...at,turnId,itemId:'a',delta:text}})
	const ends = (id, status, text) => {
		if (text) say({method:'item/completed',params:{...at,turnId:id,item:{type:'agentMessage',id:'a',text}}})
		say({method:'turn/completed',params:{...at,turn:{id,status}}})
	}
	switch (msg.method) {
		case 'account/read': say({id:msg.id,result:{account:{type:'chatgpt',planType:'plus'}}}); break
		case 'model/list': say({id:msg.id,result:{data:[{model:'m',isDefault:true,supportedReasoningEfforts:[]}]}}); break
		case 'thread/start': say({id:msg.id,result:{thread:{id:'thread-1'},model:'m'}}); break
		case 'turn/start': {
			const id = 'turn-' + (++turns)
			const isFirst = turns === 1
			say({id:msg.id,result:{turn:{id}}})
			setTimeout(() => {
				says(id, isFirst ? 'Looking. ' : 'Second. ')
				if (!isFirst) ends(id, 'completed', 'Second.')
			}, 30)
			break
		}
		case 'turn/steer': {
			const id = msg.params.expectedTurnId
			if (process.env.TEST_STEER === 'taken') {
				say({id:msg.id,result:{}})
				setTimeout(() => {
					says(id, 'Both are done. ')
					ends(id, 'completed', 'Looking. Both are done.')
				}, 30)
			} else {
				// The turn was ending: it can't be added any more.
				const fail = () => say({id:msg.id,error:{code:-32600,message:'no active turn to steer'}})
				if (process.env.TEST_STEER === 'late') { ends(id, 'completed', 'Looking.'); setTimeout(fail, 150) }
				else setTimeout(fail, 400)
			}
			break
		}
		case 'turn/interrupt':
			say({id:msg.id,result:{}})
			ends(msg.params.turnId, 'interrupted')
			break
		default: say({id:msg.id,result:{}})
	}
}
`

/** Runs the brain with a Codex that takes added words (or doesn't); `respond` answers what the brain sends. */
async function run({
	steer,
	respond,
	until,
}: {
	steer: 'taken' | 'late' | 'refused'
	respond: (heard: string[], send: (command: Record<string, unknown>) => void) => void
	until: (heard: string[]) => boolean
}) {
	const directory = await mkdtemp(join(tmpdir(), 'zen-steer-'))
	const calls = join(directory, 'calls')
	const codex = join(directory, 'codex.ts')
	await mkdir(join(directory, '.pixelzen', 'threads'), { recursive: true })
	await writeFile(codex, CODEX, { mode: 0o755 })
	const brain = Bun.spawn([process.execPath, join(import.meta.dir, 'index.ts')], {
		env: {
			...process.env,
			...testHome(directory),
			ZEN_ENGINE: 'chatgpt',
			ZEN_CLAUDE_PATH: '/usr/bin/false',
			ZEN_CODEX_PATH: codex,
			TEST_CALLS: calls,
			TEST_STEER: steer,
		},
		stdin: 'pipe',
		stdout: 'pipe',
		stderr: 'ignore',
	})
	const send = (command: Record<string, unknown>) => brain.stdin.write(JSON.stringify(command) + '\n')
	const heard: string[] = []
	try {
		send({ type: 'say', seq: 1, text: 'Find the report' })
		for await (const line of createInterface({ input: Readable.fromWeb(brain.stdout as any) })) {
			const event = JSON.parse(line)
			if (event.type === 'started' || event.type === 'idle') heard.push(`${event.type} ${event.seq}`)
			else if (event.type === 'speak') heard.push(`speak ${event.seq}: ${event.text}`)
			else if (event.type === 'result') {
				heard.push(event.isInterrupted === true ? 'stopped' : `result ${event.seq}: ${event.text}`)
			} else continue
			respond(heard, send)
			if (until(heard)) break
		}
		const trace = (await readFile(calls, 'utf8'))
			.trim()
			.split('\n')
			.map((l) => JSON.parse(l))
		const transcript = await readFile(join(directory, '.pixelzen', 'threads', 'thread-1.jsonl'), 'utf8').catch(() => '')
		const asked = transcript
			.split('\n')
			.filter((l) => l.trim() !== '')
			.map((l) => JSON.parse(l))
			.filter((l) => l.type === 'user' && typeof l.message.content === 'string')
			.map((l) => l.message.content)
		return { heard, asked, turns: trace.filter((c) => c.method === 'turn/start').length }
	} finally {
		brain.stdin.end()
		brain.kill()
		await brain.exited
		await rm(directory, { recursive: true, force: true })
	}
}

test('a turn that took added words answers by their number', async () => {
	const { heard, turns, asked } = await run({
		steer: 'taken',
		respond: (heard, send) => {
			if (heard.at(-1) === 'speak 1: Looking.') send({ type: 'steer', seq: 2, text: 'and print it' })
		},
		until: (heard) => heard.at(-1)?.startsWith('idle') === true,
	})
	expect(heard).toEqual([
		'started 1',
		'speak 1: Looking.',
		'started 2',
		'speak 2: Both are done.',
		'result 2: Looking. Both are done.',
		'idle 2',
	])
	expect(turns).toBe(1)
	expect(asked).toEqual(['Find the report', 'and print it'])
}, 20_000)

test("words that couldn't be added any more become a request of their own, written down once", async () => {
	const { heard, turns, asked } = await run({
		steer: 'late',
		respond: (heard, send) => {
			if (heard.at(-1) === 'speak 1: Looking.') send({ type: 'steer', seq: 2, text: 'and print it' })
		},
		until: (heard) => heard.at(-1) === 'idle 2',
	})
	expect(heard).toEqual([
		'started 1',
		'speak 1: Looking.',
		'result 1: Looking.',
		'idle 1', // not 2: that one is still to come
		'started 2',
		'speak 2: Second.',
		'result 2: Second.',
		'idle 2',
	])
	expect(turns).toBe(2)
	expect(asked).toEqual(['Find the report', 'and print it'])
}, 20_000)

test('a stop also takes words that were being added', async () => {
	let isSteered = false
	let settled: ReturnType<typeof setTimeout> | null = null
	let isSettled = false
	const { heard, turns } = await run({
		steer: 'refused',
		respond: (heard, send) => {
			if (heard.at(-1) === 'speak 1: Looking.' && !isSteered) {
				isSteered = true
				send({ type: 'steer', seq: 2, text: 'and print it' })
				send({ type: 'interrupt' })
				// By now the words came back unadded; something that answers comes after that.
				settled = setTimeout(() => {
					isSettled = true
					send({ type: 'say', seq: 3, text: 'Something else' })
				}, 1200)
			}
		},
		until: (heard) => heard.at(-1) === 'idle 3',
	})
	if (settled != null) clearTimeout(settled)
	expect(isSettled).toBe(true)
	expect(heard).toEqual([
		'started 1',
		'speak 1: Looking.',
		'stopped',
		'idle 1',
		'started 3',
		'speak 3: Second.',
		'result 3: Second.',
		'idle 3',
	])
	expect(turns).toBe(2)
}, 20_000)

test('talking over a reply keeps the request queued behind it', async () => {
	let isCut = false
	const { heard, turns } = await run({
		steer: 'refused',
		respond: (heard, send) => {
			if (heard.at(-1) === 'speak 1: Looking.' && !isCut) {
				isCut = true
				send({ type: 'say', seq: 2, text: 'Something else' })
				send({ type: 'interrupt', upTo: 1 })
			}
		},
		until: (heard) => heard.at(-1) === 'idle 2',
	})
	expect(heard).toEqual([
		'started 1',
		'speak 1: Looking.',
		'stopped',
		'started 2',
		'speak 2: Second.',
		'result 2: Second.',
		'idle 2',
	])
	expect(turns).toBe(2)
}, 20_000)
