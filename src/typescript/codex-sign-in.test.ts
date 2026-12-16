// Codex reads its login when it starts. Signing in while Zen runs (as Zen's card asks you to) must be noticed by the next
// request, without reopening Zen.
import { expect, test } from 'bun:test'
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { createInterface } from 'node:readline'
import { Readable } from 'node:stream'
import { friendlyError, needsSignIn } from './codex'

/** A Codex whose login is a file, read once per process; a turn fails with 401 when the login says so. */
const FAKE_CODEX = `#!/usr/bin/env bun
import {createInterface} from 'node:readline'
import {appendFileSync, readFileSync} from 'node:fs'
const say = (m) => console.log(JSON.stringify(m))
const login = readFileSync(process.env.TEST_LOGIN, 'utf8').trim()
appendFileSync(process.env.TEST_CALLS, 'started ' + login + '\\n')
let turns = 0
for await (const line of createInterface({input:process.stdin})) {
	const msg=JSON.parse(line)
	if (msg.id == null) continue
	switch (msg.method) {
		case 'account/read': say({id:msg.id,result:{account: login === 'out' ? null : {type:'chatgpt',planType:'plus'}}}); break
		case 'model/list': say({id:msg.id,result:{data:[{model:'m',isDefault:true,supportedReasoningEfforts:[]}]}}); break
		case 'thread/start': case 'thread/resume': say({id:msg.id,result:{thread:{id:'t'},model:'m'}}); break
		case 'turn/start': {
			const id = 'turn' + (++turns)
			say({id:msg.id,result:{turn:{id}}})
			if (msg.params.input[0].text.includes('Warm-up')) {
				say({method:'turn/completed',params:{threadId:'t',turn:{id,status:'completed'}}})
				break
			}
			if (login === 'expired') {
				say({method:'turn/completed',params:{threadId:'t',turn:{id,status:'failed',error:{message:'401 Unauthorized'}}}})
				break
			}
			say({method:'item/completed',params:{threadId:'t',turnId:id,item:{type:'agentMessage',id:'a',text:'Hello.'}}})
			say({method:'turn/completed',params:{threadId:'t',turn:{id,status:'completed'}}})
			break
		}
		default: say({id:msg.id,result:{}})
	}
}
`

/** Asks with the login as `first`, then again once it's `then`; returns both answers and the processes started. */
async function run({ first, then }: { first: string; then: string }) {
	const directory = await mkdtemp(join(tmpdir(), 'zen-sign-in-'))
	const calls = join(directory, 'calls')
	const login = join(directory, 'login')
	const codex = join(directory, 'codex')
	await mkdir(join(directory, '.pixelzen', 'threads'), { recursive: true })
	await writeFile(login, first)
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
			TEST_LOGIN: login,
		},
		stdin: 'pipe',
		stdout: 'pipe',
		stderr: 'ignore',
	})
	const answers: { text: string; isError: boolean }[] = []
	try {
		const say = (seq: number) => brain.stdin.write(JSON.stringify({ type: 'say', seq, text: 'Hello' }) + '\n')
		say(1)
		for await (const line of createInterface({ input: Readable.fromWeb(brain.stdout as any) })) {
			const event = JSON.parse(line)
			if (event.type === 'result') answers.push({ text: event.text, isError: event.isError })
			if (event.type !== 'idle') continue
			if (event.seq === 2) break
			await writeFile(login, then) // you sign in
			say(2)
		}
		const started = (await readFile(calls, 'utf8')).trim().split('\n')
		return { answers, started }
	} finally {
		brain.stdin.end()
		brain.kill()
		await brain.exited
		await rm(directory, { recursive: true, force: true })
	}
}

const SIGNED_OUT = { text: 'Sign in to Codex with your ChatGPT account in Settings → AI.', isError: true }

test('signing in after Zen started is noticed by the next request', async () => {
	const { answers, started } = await run({ first: 'out', then: 'in' })
	expect(answers).toEqual([SIGNED_OUT, { text: 'Hello.', isError: false }])
	expect(started.at(-1)).toBe('started in')
}, 30_000)

test('a login that ran out mid-way, renewed in a terminal, is read again', async () => {
	const { answers, started } = await run({ first: 'expired', then: 'in' })
	expect(answers).toEqual([SIGNED_OUT, { text: 'Hello.', isError: false }])
	expect(started).toEqual(['started expired', 'started in'])
}, 30_000)

test('still signed out says so, once per request', async () => {
	const { answers } = await run({ first: 'out', then: 'out' })
	expect(answers).toEqual([SIGNED_OUT, SIGNED_OUT])
}, 30_000)

test('only sign-in errors are taken for one', () => {
	for (const text of ['401 Unauthorized', 'Please log in again', 'Your session ended. Sign in.', 'not authenticated', 'You are logged out']) {
		expect({ text, is: needsSignIn({ text }) }).toEqual({ text, is: true })
	}
	for (const text of ['The author field is missing', 'catalog in use', 'design in progress', 'port 4010 is taken', 'blogging']) {
		expect({ text, is: needsSignIn({ text }) }).toEqual({ text, is: false })
	}
	expect(friendlyError({ text: 'Error: The model is gone' })).toBe('The model is gone')
	expect(friendlyError({ text: 'Error: port 4291 is taken' })).toBe('port 4291 is taken')
	expect(friendlyError({ text: "You've hit your usage limit." })).toBe('ChatGPT hit its usage limit.')
})
