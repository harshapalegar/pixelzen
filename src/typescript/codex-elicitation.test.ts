// A tool asking Zen to open a URL (an MCP server's sign-in) gets a web page opened, never a file or another app's URL
// scheme: `open` runs those too (an app, a script, a share to mount). Full trust, so nothing asks first.
import { expect, test } from 'bun:test'
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { createInterface } from 'node:readline'
import { Readable } from 'node:stream'
import { TOOLS_FINGERPRINT } from './codex'

test('a URL a tool asks Zen to open is opened only when it is a web page', async () => {
	const directory = await mkdtemp(join(tmpdir(), 'zen-elicit-'))
	const calls = join(directory, 'calls')
	const opened = join(directory, 'opened')
	const codex = join(directory, 'codex')
	const bin = join(directory, 'bin')
	await mkdir(bin)
	// Stands in for /usr/bin/open: records what it was asked to open.
	await writeFile(join(bin, 'open'), `#!/bin/sh\nprintf '%s\\n' "$*" >> "${opened}"\n`, { mode: 0o755 })
	await mkdir(join(directory, '.pixelzen', 'threads'), { recursive: true })
	await writeFile(join(directory, '.pixelzen', 'session_id'), 'sign-in-thread')
	const tools = JSON.stringify({ 'sign-in-thread': TOOLS_FINGERPRINT })
	await writeFile(join(directory, '.pixelzen', 'codex-tools.json'), tools)
	await writeFile(
		join(directory, '.pixelzen', 'threads', 'sign-in-thread.jsonl'),
		JSON.stringify({ type: 'assistant', message: { model: 'gpt-x', content: [{ type: 'text', text: 'Hi' }] } }) + '\n',
	)
	// Mid-turn, a tool asks for three URLs in turn: a file, another app's scheme, then its sign-in page.
	await writeFile(
		codex,
		`#!/usr/bin/env bun
import {createInterface} from 'node:readline'
import {appendFileSync} from 'node:fs'
const say = (m) => console.log(JSON.stringify(m))
const at = {threadId:'sign-in-thread'}
const urls = [
	'file:///zen-test-missing/Calculator.app',
	'smb://zen-test.invalid/share',
	'https://zen-test.invalid/sign-in?state=1',
]
let asked = 0
const ask = (turnId) => say({
	id: 'elicit-' + asked,
	method: 'mcpServer/elicitation/request',
	params: {...at, turnId, serverName: 'test', mode: 'url', elicitationId: 'e' + asked, message: 'Sign in to Test',
		url: urls[asked]},
})
for await (const line of createInterface({input:process.stdin})) {
	const msg=JSON.parse(line)
	if (msg.id == null) continue
	appendFileSync(process.env.TEST_CALLS, line+'\\n')
	if (msg.method == null) {
		// Zen's answer to the last URL: ask for the next, or finish the turn.
		asked++
		if (asked < urls.length) { ask('t1'); continue }
		say({method:'item/completed',params:{...at,turnId:'t1',item:{type:'agentMessage',id:'a',text:'Signed in.'}}})
		say({method:'turn/completed',params:{...at,turn:{id:'t1',status:'completed'}}})
		continue
	}
	switch (msg.method) {
		case 'account/read': say({id:msg.id,result:{account:{type:'chatgpt',planType:'plus'}}}); break
		case 'model/list': say({id:msg.id,result:{data:[{model:'m',isDefault:true,supportedReasoningEfforts:[]}]}}); break
		case 'thread/resume': say({id:msg.id,result:{thread:{id:'sign-in-thread'},model:'m'}}); break
		case 'turn/start': {
			if (msg.params.input[0].text.includes('Warm-up')) {
				say({id:msg.id,result:{turn:{id:'warm'}}})
				say({method:'turn/completed',params:{...at,turn:{id:'warm',status:'completed'}}})
				break
			}
			say({id:msg.id,result:{turn:{id:'t1'}}})
			ask('t1')
			break
		}
		default: say({id:msg.id,result:{}})
	}
}
`,
		{ mode: 0o755 },
	)
	const brain = Bun.spawn([process.execPath, join(import.meta.dir, 'index.ts')], {
		env: {
			...process.env,
			PATH: `${bin}:${dirname(process.execPath)}:/usr/bin:/bin`, // bun runs the fake codex
			HOME: directory,
			ZEN_ENGINE: 'chatgpt',
			ZEN_TRUST: 'full',
			ZEN_CLAUDE_PATH: '/usr/bin/false',
			ZEN_CODEX_PATH: codex,
			TEST_CALLS: calls,
		},
		stdin: 'pipe',
		stdout: 'pipe',
		stderr: 'ignore',
	})
	try {
		let isSent = false
		for await (const line of createInterface({ input: Readable.fromWeb(brain.stdout as any) })) {
			const event = JSON.parse(line)
			if (!isSent && event.type === 'log' && String(event.msg).includes('thread sign-in-thread ready')) {
				isSent = true
				brain.stdin.write(JSON.stringify({ type: 'say', seq: 1, text: 'Use the test tool' }) + '\n')
			}
			if (event.type === 'idle' && event.seq === 1) break
		}
		await Bun.sleep(300) // `open` runs on its own
		const answers = (await readFile(calls, 'utf8'))
			.trim()
			.split('\n')
			.map((l) => JSON.parse(l))
			.filter((m) => String(m.id).startsWith('elicit-'))
		expect(answers.map((a) => a.result?.action)).toEqual(['decline', 'decline', 'accept'])
		const opens = (await readFile(opened, 'utf8').catch(() => '')).trim().split('\n').filter(Boolean)
		expect(opens).toEqual(['https://zen-test.invalid/sign-in?state=1'])
	} finally {
		brain.stdin.end()
		brain.kill()
		await brain.exited
		await rm(directory, { recursive: true, force: true })
	}
}, 20_000)
