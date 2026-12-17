// Exercise the same JSON-lines entry point used by the app, including Tools and Threads commands.
import { expect, test } from 'bun:test'
import { mkdtemp, writeFile, readFile, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { createInterface } from 'node:readline'
import { Readable } from 'node:stream'
import { testHome } from './fixtures/desktop'

test('ChatGPT handles new and resumed requests without starting Claude', async () => {
	const directory = await mkdtemp(join(tmpdir(), 'zen-routing-'))
	const calls = join(directory, 'calls')
	const codex = join(directory, 'codex.ts')
	const claude = join(directory, 'claude.ts')
	await writeFile(claude, `await Bun.write(process.env.HOME + '/claude-started', 'started'); process.exit(1)`, {mode:0o755})
	await writeFile(codex, `#!/usr/bin/env bun
import {createInterface} from 'node:readline'
import {appendFileSync} from 'node:fs'
for await (const line of createInterface({input:process.stdin})) {
	const msg=JSON.parse(line)
	if (msg.id == null) continue
	appendFileSync(process.env.TEST_CALLS, line+'\\n')
	const results={
		initialize:{}, 'account/read':{account:{type:'chatgpt',planType:'plus'}},
		'model/list':{data:[{model:'current',isDefault:true, supportedReasoningEfforts:[{reasoningEffort:'high'}]}]},
		'thread/start':{thread:{id:'test-thread'},model:'current'}, 'thread/resume':{thread:{id:'test-thread'},model:'current'},
		'turn/start':{turn:{id:'test-turn'}}
	}
	console.log(JSON.stringify({id:msg.id,result:results[msg.method]}))
	if(msg.method==='turn/start') {
		const at={threadId:'test-thread',turnId:'test-turn'}
		console.log(JSON.stringify({method:'turn/started',params:{...at,turn:{id:'test-turn'}}}))
		for (const delta of ['From ', 'Codex. ', 'Twice'])
			console.log(JSON.stringify({method:'item/agentMessage/delta',params:{...at,itemId:'m1',delta}}))
		console.log(JSON.stringify({method:'item/completed',params:{...at,item:{type:'agentMessage',id:'m1',text:'From Codex. Twice',phase:'final_answer'}}}))
		console.log(JSON.stringify({method:'turn/completed',params:{...at,turn:{id:'test-turn',status:'completed'}}}))
	}
}
`, {mode:0o755})
	const child = Bun.spawn([process.execPath, join(import.meta.dir, 'index.ts')], {
		env:{...process.env, ...testHome(directory), ZEN_ENGINE:'chatgpt',ZEN_CLAUDE_PATH:claude, ZEN_CODEX_PATH:codex, TEST_CALLS:calls},
		stdin:'pipe',stdout:'pipe',stderr:'ignore',
	})
	try {
		for(const command of [
			{type:'mcpStatus'}, {type:'mcpSignIn',name:'tools'},
			{type:'say',seq:1,text:'First'}, {type:'say',seq:2,text:'Second'},
		]) child.stdin.write(JSON.stringify(command)+'\n')
		let replies=0
		const spoken:string[]=[]
		const started:number[]=[]
		for await (const line of createInterface({input:Readable.fromWeb(child.stdout as any)})) {
			const event=JSON.parse(line)
			if(event.type==='result' && event.text==='From Codex. Twice') {
				replies++
				// The first sentence was spoken as it streamed; the rest is left for the result.
				expect(event.unspoken).toBe('Twice')
			}
			if(event.type==='speak') spoken.push(`${event.seq}:${event.text}`)
			if(event.type==='started') started.push(event.seq)
			if(event.type==='idle' && event.seq===2) break
		}
		expect(replies).toBe(2)
		expect(spoken).toEqual(['1:From Codex.','2:From Codex.'])
		expect(started).toEqual([1,2])
		expect(await Bun.file(join(directory,'claude-started')).exists()).toBe(false)
		const trace=(await readFile(calls,'utf8')).trim().split('\n').map(s=>JSON.parse(s))
		expect(trace.find(e=>e.method==='thread/start')?.params.modelProvider).toBe('openai')
		// The conversation shows up in Threads: a transcript in Claude's shape, listed with its first request.
		// The last append runs asynchronously after the reply. Wait for the four complete records.
		const file = join(directory, '.pixelzen', 'threads', 'test-thread.jsonl')
		let text = ''
		for (const end = Date.now() + 2000; Date.now() < end; await Bun.sleep(10)) {
			text = await readFile(file, 'utf8').catch(() => '')
			if (text.split('\n').length >= 5) break
		}
		const transcript = text.trim().split('\n').map((line) => JSON.parse(line))
		expect(transcript.filter(e=>e.type==='user').map(e=>e.message.content)).toEqual(['First','Second'])
		expect(transcript.filter(e=>e.type==='assistant').map(e=>e.message.content[0].text)).toEqual(['From Codex. Twice','From Codex. Twice'])
		// One Codex process for both requests: set up once, the thread started once and never resumed in it.
		const first=(await readFile(calls,'utf8')).trim().split('\n').map(s=>JSON.parse(s))
		expect(first.filter(e=>e.method==='initialize')).toHaveLength(1)
		expect(first.filter(e=>e.method==='account/read')).toHaveLength(1)
		expect(first.filter(e=>e.method==='thread/resume')).toHaveLength(0)
		expect(first.filter(e=>e.method==='turn/start')).toHaveLength(2)
		const index=(await readFile(join(directory,'.pixelzen','threads.jsonl'),'utf8')).trim().split('\n').map(s=>JSON.parse(s))
		expect(index.filter(e=>e.sessionId==='test-thread' && e.title==='First')).toHaveLength(1)
		expect((await readFile(join(directory,'.pixelzen','session_id'),'utf8')).trim()).toBe('test-thread')

		// Restarted (launch, a settings change): the next request carries on the same ChatGPT thread.
		child.stdin.end()
		child.kill()
		await child.exited
		const again = Bun.spawn([process.execPath, join(import.meta.dir, 'index.ts')], {
			env:{...process.env, ...testHome(directory), ZEN_ENGINE:'chatgpt',ZEN_CLAUDE_PATH:claude, ZEN_CODEX_PATH:codex, TEST_CALLS:calls},
			stdin:'pipe',stdout:'pipe',stderr:'ignore',
		})
		again.stdin.write(JSON.stringify({type:'say',seq:3,text:'Third'})+'\n')
		for await (const line of createInterface({input:Readable.fromWeb(again.stdout as any)})) {
			const event=JSON.parse(line)
			if(event.type==='idle' && event.seq===3) break
		}
		again.stdin.end()
		again.kill()
		await again.exited
		const all=(await readFile(calls,'utf8')).trim().split('\n').map(s=>JSON.parse(s))
		expect(all.filter(e=>e.method==='thread/start')).toHaveLength(1)
		// The restarted brain resumes the thread once, without its history.
		expect(all.filter(e=>e.method==='thread/resume').map(e=>e.params.threadId)).toEqual(['test-thread'])
		expect(all.find(e=>e.method==='thread/resume')?.params.excludeTurns).toBe(true)
	} finally {
		child.stdin.end()
		child.kill()
		await child.exited
		await rm(directory,{recursive:true,force:true})
	}
})
