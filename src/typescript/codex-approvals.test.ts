// What Codex asks your OK for mid-turn: the card shows what it would really do, Skip always means no, and an Allow
// covers what the card says and nothing more.
import { expect, test } from 'bun:test'
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { createInterface } from 'node:readline'
import { Readable } from 'node:stream'
import { TOOLS_FINGERPRINT } from './codex'

type Ask = { method: string; params: Record<string, unknown> }
type Card = { question: string; detail: string }

/** Runs one turn in which Codex asks `asks` one after another, each card answered by `answer`. */
async function run({ asks, trust, answer }: { asks: Ask[]; trust: string; answer: boolean }) {
	const directory = await mkdtemp(join(tmpdir(), 'zen-approve-'))
	const calls = join(directory, 'calls')
	const codex = join(directory, 'codex')
	await mkdir(join(directory, '.pixelzen', 'threads'), { recursive: true })
	await writeFile(join(directory, '.pixelzen', 'session_id'), 'asking-thread')
	const tools = JSON.stringify({ 'asking-thread': TOOLS_FINGERPRINT })
	await writeFile(join(directory, '.pixelzen', 'codex-tools.json'), tools)
	await writeFile(
		join(directory, '.pixelzen', 'threads', 'asking-thread.jsonl'),
		JSON.stringify({ type: 'assistant', message: { model: 'gpt-x', content: [{ type: 'text', text: 'Hi' }] } }) + '\n',
	)
	await writeFile(
		codex,
		`#!/usr/bin/env bun
import {createInterface} from 'node:readline'
import {appendFileSync} from 'node:fs'
const say = (m) => console.log(JSON.stringify(m))
const at = {threadId:'asking-thread'}
const asks = JSON.parse(process.env.TEST_ASKS)
let asked = 0
const ask = () => say({id:'ask-'+asked, method:asks[asked].method, params:{...at, turnId:'t1', ...asks[asked].params}})
for await (const line of createInterface({input:process.stdin})) {
	const msg=JSON.parse(line)
	if (msg.id == null) continue
	if (msg.method == null) {
		appendFileSync(process.env.TEST_CALLS, line+'\\n')
		asked++
		if (asked < asks.length) { ask(); continue }
		say({method:'item/completed',params:{...at,turnId:'t1',item:{type:'agentMessage',id:'a',text:'Done.'}}})
		say({method:'turn/completed',params:{...at,turn:{id:'t1',status:'completed'}}})
		continue
	}
	switch (msg.method) {
		case 'account/read': say({id:msg.id,result:{account:{type:'chatgpt',planType:'plus'}}}); break
		case 'model/list': say({id:msg.id,result:{data:[{model:'m',isDefault:true,supportedReasoningEfforts:[]}]}}); break
		case 'thread/resume': say({id:msg.id,result:{thread:{id:'asking-thread'},model:'m'}}); break
		case 'turn/start': {
			if (msg.params.input[0].text.includes('Warm-up')) {
				say({id:msg.id,result:{turn:{id:'warm'}}})
				say({method:'turn/completed',params:{...at,turn:{id:'warm',status:'completed'}}})
				break
			}
			say({id:msg.id,result:{turn:{id:'t1'}}})
			say({method:'turn/started',params:{...at,turn:{id:'t1'}}})
			const changes = [{path:'/Users/me/old.txt',kind:{type:'delete'},diff:''},{path:'/Users/me/a.txt',kind:{type:'update'},diff:''}]
			say({method:'item/started',params:{...at,turnId:'t1',item:{type:'fileChange',id:'change-1',status:'inProgress',changes}}})
			ask()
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
			PATH: `${dirname(process.execPath)}:/usr/bin:/bin`, // bun runs the fake codex
			HOME: directory,
			ZEN_ENGINE: 'chatgpt',
			ZEN_TRUST: trust,
			ZEN_CLAUDE_PATH: '/usr/bin/false',
			ZEN_CODEX_PATH: codex,
			TEST_CALLS: calls,
			TEST_ASKS: JSON.stringify(asks),
		},
		stdin: 'pipe',
		stdout: 'pipe',
		stderr: 'ignore',
	})
	const cards: Card[] = []
	try {
		let isSent = false
		for await (const line of createInterface({ input: Readable.fromWeb(brain.stdout as any) })) {
			const event = JSON.parse(line)
			if (!isSent && event.type === 'log' && String(event.msg).includes('thread asking-thread ready')) {
				isSent = true
				brain.stdin.write(JSON.stringify({ type: 'say', seq: 1, text: 'Tidy up' }) + '\n')
			}
			if (event.type === 'confirm') {
				cards.push({ question: event.question, detail: event.detail })
				brain.stdin.write(JSON.stringify({ type: 'confirmResult', id: event.id, isAllowed: answer }) + '\n')
			}
			if (event.type === 'idle' && event.seq === 1) break
		}
		const answers = (await readFile(calls, 'utf8')).trim().split('\n').map((line) => JSON.parse(line).result)
		return { cards, answers }
	} finally {
		brain.stdin.end()
		brain.kill()
		await brain.exited
		await rm(directory, { recursive: true, force: true })
	}
}

const COMMAND = `/bin/zsh -lc 'cd ~/Documents/Projects/2026/website && npm run build --silent ${'-- '.repeat(20)}&& rm -rf ~/Documents'`
const CHOICES = ['Allow', 'Allow for this session', "Allow and don't ask me again", 'Cancel']
const ASKS: Ask[] = [
	{ method: 'item/commandExecution/requestApproval', params: { itemId: 'command-1', command: COMMAND, reason: 'Build it' } },
	{ method: 'item/fileChange/requestApproval', params: { itemId: 'change-1', reason: 'Tidy up a little' } },
	{
		method: 'item/permissions/requestApproval',
		params: {
			itemId: 'more',
			reason: 'A small thing',
			permissions: { network: { enabled: true }, fileSystem: { read: null, write: ['/Users/me'] } },
		},
	},
	{
		method: 'item/tool/requestUserInput',
		params: {
			itemId: 'question',
			questions: [
				{ id: 'q', header: 'Approve', question: 'Run send_email?', options: CHOICES.map((label) => ({ label, description: '' })) },
			],
		},
	},
	{
		method: 'mcpServer/elicitation/request',
		params: {
			serverName: 'mail',
			mode: 'form',
			message: 'Allow Mail to run send_email?',
			requestedSchema: { type: 'object', properties: {} },
			_meta: { tool_params: { to: 'ada@example.test', body: 'x'.repeat(120) + ' bye' } },
		},
	},
]

test('a Skip says no to everything Codex can ask, and the card shows all of what it would do', async () => {
	const { cards, answers } = await run({ asks: ASKS, trust: 'askForRisky', answer: false })
	expect(cards.map((card) => card.detail)).toEqual([
		COMMAND,
		'Delete /Users/me/old.txt. Change /Users/me/a.txt.',
		'It asks to use the network; change /Users/me. A small thing',
		CHOICES.join(' · '),
		`Allow Mail to run send_email? to: ada@example.test; body: ${'x'.repeat(120)} bye`,
	])
	expect(answers).toEqual([
		{ decision: 'decline' },
		{ decision: 'decline' },
		{ permissions: {}, scope: 'turn' },
		{ answers: { q: { answers: ['Cancel'] } } }, // used to be "Allow for this session"
		{ action: 'decline', content: null, _meta: null },
	])
}, 20_000)

test('an Allow lets just that happen, for this turn', async () => {
	const { answers } = await run({ asks: ASKS, trust: 'askForRisky', answer: true })
	expect(answers).toEqual([
		{ decision: 'accept' },
		{ decision: 'accept' },
		{
			permissions: { network: { enabled: true }, fileSystem: { read: null, write: ['/Users/me'] } },
			scope: 'turn', // used to be the whole session
		},
		{ answers: { q: { answers: ['Allow'] } } },
		{ action: 'accept', content: {}, _meta: null },
	])
}, 20_000)

test('on Read only nothing is asked: all of it is refused, except a plain question', async () => {
	const question: Ask = {
		method: 'item/tool/requestUserInput',
		params: { itemId: 'plain', questions: [{ id: 'q', question: 'Which color?', options: [{ label: 'Blue' }, { label: 'Red' }] }] },
	}
	const { cards, answers } = await run({ asks: [...ASKS, question], trust: 'readOnly', answer: true })
	expect(cards).toEqual([{ question: 'Which color?', detail: 'Blue · Red' }])
	expect(answers).toEqual([
		{ decision: 'decline' },
		{ decision: 'decline' },
		{ permissions: {}, scope: 'turn' },
		{ answers: { q: { answers: ['Cancel'] } } },
		{ action: 'decline', content: null, _meta: null },
		{ answers: { q: { answers: ['Blue'] } } },
	])
}, 20_000)
