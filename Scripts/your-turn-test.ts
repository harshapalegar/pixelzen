// Your turn on both engines (docs/zen/FOUNDATION-PLAN.md §6), with the stand-ins for Claude Code
// (Scripts/scripted-claude.ts) and Codex (src/typescript/fixtures/fake-codex.ts): no Claude, no ChatGPT, no network but
// this Mac. A sign-in wall is served here: /secret says "sign in first" until someone signs in at /login. A task meets
// it, calls needs_user with Open on the sign-in form, and once it hears you're done reads the secret. This script plays
// the app and you: it checks the card, opens what Open names (it must be the form), signs in and presses Done, and the
// task must end with the secret. Then "done" said to Zen (the conversation passes it on with message_task), Stop while
// a task waits, and the hour on a short clock (three reminders, then the task ends without the secret).
//
// `live`: the same wall in the running app (a local build with dev hooks on), with the real engines, each in turn. Zen
// is asked (the `say` hook) to start a task that reads the secret; its Your turn card must show in the app's log with
// Open on the wall, or on the browser the task opened it in (where it will look again). This script presses Open, signs
// in, then answers the card (on ChatGPT by saying "done", on Claude with the card's Done button), and the task's result
// must carry the secret. Trust is set to Full for the run (no cards for the task's own commands) and the engine and
// Trust are put back as they were after.
//
// Usage: bun Scripts/your-turn-test.ts [claude|chatgpt|both|live]   (default both)
//   ZEN_BRAIN: a brain other than the one in build/PixelZen.app (`bun build … --compile`, or a .ts file)
//   ZEN_LIVE_HOLD_MINUTES (live): how long you take to come back, the card left up (default 0): neither engine may
//   give up on a task that waits for you meanwhile
//   ZEN_LIVE_ENGINES (live): which engines, in order (default "chatgpt claude")

import { existsSync } from 'node:fs'
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { homedir, tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { createInterface } from 'node:readline'
import { Readable } from 'node:stream'

type Engine = 'claude' | 'chatgpt'
type Event = Record<string, any>

const ROOT = join(import.meta.dir, '..')
const APP = join(ROOT, 'build/PixelZen.app')
const APP_BRAIN = join(APP, 'Contents/Resources/brain/zen-brain')
const BRAIN = process.env.ZEN_BRAIN ?? (existsSync(APP_BRAIN) ? APP_BRAIN : join(ROOT, 'src/typescript/index.ts'))
const STAND_INS = { claude: join(ROOT, 'Scripts/scripted-claude.ts'), chatgpt: join(ROOT, 'src/typescript/fixtures/fake-codex.ts') }

let failures = 0
const ok = (what: string) => console.log(`  ✔ ${what}`)
function check(what: string, isTrue: boolean, detail = '') {
	if (isTrue) return ok(what)
	failures += 1
	console.log(`  ✘ ${what}${detail === '' ? '' : `: ${detail}`}`)
}

// MARK: The sign-in wall

/** A page that keeps its secret until someone signs in, for everyone: as a site would once you've signed in. */
function serveWall() {
	const code = `zen-${crypto.randomUUID().slice(0, 8)}`
	const password = 'open sesame'
	let isSignedIn = false
	const server = Bun.serve({
		hostname: '127.0.0.1',
		port: 0,
		async fetch(request: Request): Promise<Response> {
			const { pathname } = new URL(request.url)
			if (pathname === '/login' && request.method === 'POST') {
				const form = await request.formData()
				if (form.get('password') !== password) return new Response('Wrong password.', { status: 401 })
				isSignedIn = true
				return new Response('Signed in.')
			}
			if (pathname === '/login') {
				const page = `<!doctype html><title>Sign in</title><h1>Sign in to the wall</h1><form method="post" action="/login"><input type="password" name="password"><button>Sign in</button></form>`
				return new Response(page, { headers: { 'content-type': 'text/html' } })
			}
			if (pathname === '/secret') {
				if (isSignedIn) return new Response(`The secret is ${code}.`)
				return new Response(`Sign in first, at ${base}/login (only the user can).`, { status: 401 })
			}
			return new Response('Not found.', { status: 404 })
		},
	})
	const base: string = `http://127.0.0.1:${server.port}`
	return {
		code,
		base,
		site: `127.0.0.1:${server.port}`,
		login: `${base}/login`,
		secret: `${base}/secret`,
		/** You, signing in on the form. */
		signIn: async () => (await fetch(`${base}/login`, { method: 'POST', body: new URLSearchParams({ password }) })).ok,
		stop: () => server.stop(true),
	}
}

// MARK: The brain, with the stand-ins

async function makeHome(): Promise<string> {
	const home = await mkdtemp(join(tmpdir(), 'zen-your-turn-'))
	for (const folder of ['.pixelzen/threads', '.claude', '.codex', 'bin', 'tmp', 'files', 'scripted']) {
		await mkdir(join(home, folder), { recursive: true })
	}
	for (const [name, script] of [['claude', STAND_INS.claude], ['codex', STAND_INS.chatgpt]] as const) {
		await writeFile(join(home, 'bin', name), `#!/bin/sh\nexec "${process.execPath}" "${script}" "$@"\n`, { mode: 0o755 })
	}
	return home
}

/** The brain as the app runs it, this script playing the app: screen actions are done, cards are counted and allowed. */
class Brain {
	readonly events: Event[] = []
	private readonly child: ReturnType<typeof Bun.spawn>

	constructor({ engine, home, minuteMs }: { engine: Engine; home: string; minuteMs?: number }) {
		const common = {
			PATH: `${dirname(process.execPath)}:/usr/bin:/bin`,
			HOME: home,
			TMPDIR: join(home, 'tmp'),
			ZEN_ENGINE: engine,
			ZEN_TRUST: 'askForRisky',
			ZEN_SCREEN: 'auto',
			ZEN_CHROME: '0',
			ZEN_CWD: join(home, 'tmp'),
			...(minuteMs == null ? {} : { ZEN_TEST_MINUTE_MS: String(minuteMs) }),
		}
		const env =
			engine === 'claude'
				? {
						...common,
						ZEN_CLAUDE_PATH: join(home, 'bin', 'claude'),
						ZEN_CODEX_PATH: '/nonexistent/codex',
						CLAUDE_CONFIG_DIR: join(home, '.claude'),
						ZEN_SCRIPTED_DIR: join(home, 'files'),
						ZEN_SCRIPTED_STATE: join(home, 'scripted'),
					}
				: {
						...common,
						ZEN_CLAUDE_PATH: '/usr/bin/false',
						ZEN_CODEX_PATH: join(home, 'bin', 'codex'),
						CODEX_HOME: join(home, '.codex'),
						FAKE_CODEX_LOG: join(home, 'codex.log'),
					}
		this.child = Bun.spawn(BRAIN.endsWith('.ts') ? [process.execPath, BRAIN] : [BRAIN], {
			env,
			stdin: 'pipe',
			stdout: 'pipe',
			stderr: 'ignore',
		})
		void this.read()
	}

	private async read() {
		for await (const line of createInterface({ input: Readable.fromWeb(this.child.stdout as any) })) {
			let event: Event
			try {
				event = JSON.parse(line)
			} catch {
				continue
			}
			this.events.push(event)
			if (event.type === 'control') this.send({ type: 'controlResult', id: event.id, text: 'Done.', isError: false, images: [] })
			if (event.type === 'confirm') this.send({ type: 'confirmResult', id: event.id, isAllowed: true })
		}
	}

	send(command: object) {
		try {
			const stdin = this.child.stdin as import('bun').FileSink
			stdin.write(JSON.stringify(command) + '\n')
			stdin.flush()
		} catch {}
	}

	async until<T>({ find, what, ms = 15_000 }: { find: () => T | null | undefined | false; what: string; ms?: number }) {
		const deadline = Date.now() + ms
		for (;;) {
			const found = find()
			if (found != null && found !== false) return found as T
			if (Date.now() > deadline) throw new Error(`timed out waiting for ${what}`)
			await Bun.sleep(20)
		}
	}

	event({ what, ms, match }: { what: string; ms?: number; match: (e: Event) => boolean }) {
		return this.until({ find: () => this.events.find(match), what, ms })
	}

	/** The states task `job` went through, each once in a row. */
	statuses({ job }: { job: string }): string[] {
		return this.events
			.filter((e) => e.type === 'task' && e.job === job)
			.map((e) => String(e.status))
			.filter((status, i, all) => status !== all[i - 1])
	}

	async jobOf({ name }: { name: string }): Promise<string> {
		const event = await this.event({ what: `task "${name}"`, match: (e) => e.type === 'task' && e.name === name })
		return String(event.job)
	}

	async close() {
		try {
			;(this.child.stdin as import('bun').FileSink).end()
		} catch {}
		const exited = await Promise.race([this.child.exited.then(() => true), Bun.sleep(4000).then(() => false)])
		if (!exited) this.child.kill('SIGKILL')
		await this.child.exited
	}
}

const scripted = ({ text, script }: { text: string; script: object }) => `${text} #script ${JSON.stringify(script)}`

/** The conversation starts a task named `name` whose turn follows `script`. */
const startTask = ({ seq, name, script }: { seq: number; name: string; script: object }) => ({
	type: 'say',
	seq,
	text: scripted({
		text: 'Do this in the background.',
		script: {
			calls: [{ tool: 'start_task', arguments: { name, brief: scripted({ text: 'Read the secret.', script }) } }],
			reply: 'On it.',
		},
	}),
})

/** A task that meets the wall: it asks you to sign in, then reads the secret. */
const wallTask = (wall: ReturnType<typeof serveWall>) => ({
	calls: [{ tool: 'needs_user', arguments: { what: 'Sign in to the wall', open: wall.login } }],
	fetch: wall.secret,
	reply: 'The page says',
})

async function withBrain(
	{ engine, minuteMs }: { engine: Engine; minuteMs?: number },
	run: (brain: Brain, home: string) => Promise<void>,
) {
	const home = await makeHome()
	const brain = new Brain({ engine, home, minuteMs })
	try {
		await brain.event({ what: 'ready', match: (e) => e.type === 'ready' })
		await run(brain, home)
	} catch (error) {
		check('the run went through', false, String(error))
	} finally {
		await brain.close()
		await rm(home, { recursive: true, force: true })
	}
}

// MARK: The scenarios

/** Open, sign in, Done: the task carries on and reads the secret. */
async function signInAndDone({ engine }: { engine: Engine }) {
	console.log(`${engine}: Open, sign in, Done`)
	const wall = serveWall()
	await withBrain({ engine }, async (brain) => {
		brain.send(startTask({ seq: 1, name: 'Secret', script: wallTask(wall) }))
		const job = await brain.jobOf({ name: 'Secret' })
		const card = await brain.event({ what: 'the card', match: (e) => e.type === 'yourTurn' && e.job === job })
		check(
			'the card says what for, with Open on the sign-in form, named by its site',
			card.what === 'Sign in to the wall' && card.open?.kind === 'page' && card.open?.url === wall.login && card.open?.site === wall.site,
			JSON.stringify(card),
		)
		await brain.until({ find: () => brain.statuses({ job }).at(-1) === 'waiting', what: 'waiting' })
		ok('the task waits for you')
		const form = await (await fetch(card.open.url)).text()
		check('Open shows the sign-in form', form.includes('<form'))
		check('the secret stays behind the wall until you sign in', (await fetch(wall.secret)).status === 401)
		check('you sign in', await wall.signIn())
		brain.send({ type: 'yourTurnDone', job })
		const result = await brain.event({ what: 'its result', match: (e) => e.type === 'result' && e.job === job })
		check('the task ends with the secret', String(result.text).includes(wall.code), result.text)
		const ended = brain.events.find((e) => e.type === 'yourTurnEnded' && e.job === job)
		check('the card ended with Done', ended?.reason === 'done' && ended?.id === card.id, JSON.stringify(ended))
		await brain.until({ find: () => brain.statuses({ job }).at(-1) === 'done', what: 'done' })
		const statuses = brain.statuses({ job })
		check('running, waiting for you, running, done', statuses.join(' ') === 'running waiting running done', statuses.join(' '))
		check('nothing asked for a card', !brain.events.some((e) => e.type === 'confirm'))
	})
	wall.stop()
}

/** "Done" said to Zen: the conversation knows what the task waits for, and passes it on. */
async function doneToZen({ engine }: { engine: Engine }) {
	console.log(`${engine}: "done" said to Zen`)
	const wall = serveWall()
	await withBrain({ engine }, async (brain, home) => {
		brain.send(startTask({ seq: 1, name: 'Wall', script: wallTask(wall) }))
		const job = await brain.jobOf({ name: 'Wall' })
		await brain.event({ what: 'the card', match: (e) => e.type === 'yourTurn' && e.job === job })
		await wall.signIn()
		const passOn = { calls: [{ tool: 'message_task', arguments: { name: 'Wall', text: "I'm done." } }], reply: 'Passed on.' }
		brain.send({ type: 'say', seq: 2, text: scripted({ text: "I'm done.", script: passOn }) })
		const result = await brain.event({ what: 'its result', match: (e) => e.type === 'result' && e.job === job })
		check('the task ends with the secret', String(result.text).includes(wall.code), result.text)
		const ended = brain.events.find((e) => e.type === 'yourTurnEnded' && e.job === job)
		check('your words were its answer', ended?.reason === 'message', JSON.stringify(ended))
		if (engine === 'chatgpt') {
			const log = (await readFile(join(home, 'codex.log'), 'utf8')).split('\n').filter((line) => line !== '')
			const told = log.map((line) => JSON.parse(line)).find((e) => e.kind === 'turn/start' && !e.isTask && String(e.text).includes("I'm done."))
			check(
				'the conversation was told what the task waits for',
				String(told?.text ?? '').includes('[Task "Wall" is waiting for the user to do this: Sign in to the wall.'),
				String(told?.text ?? '').slice(0, 300),
			)
		}
	})
	wall.stop()
}

/** Stop while a task waits: the card goes, the task stops, and a late Done does nothing. */
async function stopWhileWaiting({ engine }: { engine: Engine }) {
	console.log(`${engine}: Stop while it waits`)
	const wall = serveWall()
	await withBrain({ engine }, async (brain) => {
		brain.send(startTask({ seq: 1, name: 'Stopped', script: wallTask(wall) }))
		const job = await brain.jobOf({ name: 'Stopped' })
		await brain.event({ what: 'the card', match: (e) => e.type === 'yourTurn' && e.job === job })
		brain.send({ type: 'stopTask', job })
		const ended = await brain.event({ what: 'the card ended', match: (e) => e.type === 'yourTurnEnded' && e.job === job })
		check('the card ended as the task stopped', ended.reason === 'stopped', JSON.stringify(ended))
		await brain.until({ find: () => brain.statuses({ job }).at(-1) === 'stopped', what: 'stopped' })
		ok('the task is stopped')
		brain.send({ type: 'yourTurnDone', job })
		const late = `your turn: done for task ${job}, which wasn't waiting`
		await brain.event({ what: 'the late Done', match: (e) => e.type === 'log' && e.msg === late })
		await Bun.sleep(500)
		check('a late Done changes nothing', brain.events.filter((e) => e.type === 'yourTurnEnded').length === 1)
		check('the stopped task says nothing more', !brain.events.some((e) => e.type === 'result' && e.job === job))
	})
	wall.stop()
}

/** Nobody comes back: reminders at 15, 30 and 45 minutes, then the task stops waiting (a minute is 40 ms here). */
async function theHour({ engine }: { engine: Engine }) {
	console.log(`${engine}: the hour, on a short clock`)
	const wall = serveWall()
	await withBrain({ engine, minuteMs: 40 }, async (brain) => {
		brain.send(startTask({ seq: 1, name: 'Late', script: wallTask(wall) }))
		const job = await brain.jobOf({ name: 'Late' })
		const result = await brain.event({ what: 'its result', match: (e) => e.type === 'result' && e.job === job })
		const cards = brain.events.filter((e) => e.type === 'yourTurn' && e.job === job)
		const shown = cards.map((e) => `${e.isReminder ? 'again' : 'said'} ${e.minutes}`).join(', ')
		check('shown at once, then again at 15, 30 and 45 minutes', shown === 'said 0, again 15, again 30, again 45', shown)
		const ended = brain.events.find((e) => e.type === 'yourTurnEnded' && e.job === job)
		check('after an hour it stops waiting', ended?.reason === 'timedOut', JSON.stringify(ended))
		check('and ends without the secret', !String(result.text).includes(wall.code) && String(result.text).includes('401'), result.text)
	})
	wall.stop()
}

// MARK: Live, in the running app

const LOG = join(homedir(), '.pixelzen', 'zen.log')
const POST = join(tmpdir(), 'zen-your-turn-post.js')

/** A dev hook in the running app (com.pixelzen.app.action or .say), with its string arguments. */
async function hook(name: 'action' | 'say', info: Record<string, string>) {
	const script = `function run(argv) {
  ObjC.import("Foundation")
  const keys = [], values = []
  for (let i = 1; i + 1 < argv.length; i += 2) { keys.push($(argv[i])); values.push($(argv[i + 1])) }
  const info = $.NSDictionary.dictionaryWithObjectsForKeys($(values), $(keys))
  $.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately(argv[0], $(), info, true)
}`
	await writeFile(POST, script)
	const args = Object.entries(info).flat()
	await Bun.$`osascript -l JavaScript ${POST} ${`com.pixelzen.app.${name}`} ${args}`.quiet()
}

/** What the app has logged since `from` (a length of the log, in bytes). */
async function logSince(from: number): Promise<string> {
	return (await readFile(LOG, 'utf8').catch(() => '')).slice(from)
}

async function awaitLog({ from, pattern, what, seconds }: { from: number; pattern: RegExp; what: string; seconds: number }) {
	const deadline = Date.now() + seconds * 1000
	for (;;) {
		const match = (await logSince(from)).match(pattern)
		if (match != null) return match
		if (Date.now() > deadline) throw new Error(`no ${what} in the app's log after ${seconds} s`)
		await Bun.sleep(500)
	}
}

/** A browser, by the name a task gives it ("Google Chrome", "Safari"…). */
const BROWSER = /\b(chrome|safari|firefox|edge|brave|arc|chromium|opera|vivaldi)\b/i

async function live() {
	const running = await Bun.$`pgrep -f ${join(APP, 'Contents/MacOS/PixelZen')}`.quiet().nothrow()
	if (running.exitCode !== 0) {
		console.log(`  ✘ the dev build isn't running (${APP})`)
		process.exit(1)
	}
	const config = JSON.parse(await readFile(join(homedir(), '.pixelzen', 'config.json'), 'utf8'))
	const before = { engine: config.engine, trust: config.trust }
	try {
		const hold = Number(process.env.ZEN_LIVE_HOLD_MINUTES ?? 0)
		const engines = (process.env.ZEN_LIVE_ENGINES ?? 'chatgpt claude').split(/\s+/).filter(Boolean) as Engine[]
		for (const engine of engines) {
			console.log(`live on ${engine}: the sign-in wall`)
			const wall = serveWall()
			try {
				await hook('action', { action: 'setConfig', json: JSON.stringify({ engine, trust: { ...before.trust, level: 'full' } }) })
				await Bun.sleep(4000) // the brain restarts with them
				const from = (await readFile(LOG, 'utf8')).length
				await hook('say', {
					text: `Start a background task named Wall check: read ${wall.secret} and tell me the secret it shows. It may need me to sign in first.`,
				})
				// The model names the task; the card's line in the log says which it is.
				const waits = await awaitLog({
					from,
					pattern: /your turn: task (\S+) \[([^\]]*)\] waits: (.*)/,
					what: 'Your turn card',
					seconds: 240,
				})
				const [, job = '', name = '', said = ''] = waits
				check(`task "${name}" asked for you: "${said}"`, true)
				// The wall itself, or the browser the task opened it in (where it looks again, so where you sign in).
				const opens = said.match(/ · Open (.+)$/)?.[1] ?? ''
				check('Open goes to the wall, or the browser it waits in', opens === wall.site || BROWSER.test(opens), said)
				const shown = await awaitLog({
					from,
					pattern: new RegExp(`your turn: task ${job} (?:said|shown)[^\\n]*\\[([^\\[\\]\\n]*)\\]`),
					what: 'the card on screen',
					seconds: 60,
				})
				const buttons = (shown[1] ?? '').split(', ')
				ok(`the card is on screen: ${buttons.join(', ')}`)
				const slot = (title: string) => (buttons.indexOf(title) === 0 ? 'primary' : 'secondary')
				if (opens !== '') {
					await hook('action', { action: 'pressCard', button: slot(`Open ${opens}`) })
					await awaitLog({ from, pattern: new RegExp(`your turn: task ${job}: open `), what: 'Open on the card', seconds: 30 })
					ok(`Open ${opens} went there, and the card stayed`)
				}
				if (hold > 0) {
					console.log(`  … leaving it waiting for ${hold} min`)
					await Bun.sleep(hold * 60_000)
					const gone = (await logSince(from)).match(new RegExp(`your turn: task ${job} ended \\((\\w+)\\)|task reply(?: \\(error\\))? \\[[^\\]]*\\]: .*`))
					check(`still waiting after ${hold} min`, gone == null, gone?.[0])
				}
				check('you sign in', await wall.signIn())
				if (engine === 'chatgpt') {
					await hook('say', { text: 'Done.' })
					await awaitLog({ from, pattern: new RegExp(`your turn: "Done\\." is done for task ${job}`), what: 'spoken done', seconds: 30 })
					ok('"done", said to Zen, answered the card')
				} else {
					await hook('action', { action: 'pressCard', button: slot('Done') })
					await awaitLog({ from, pattern: new RegExp(`your turn: task ${job}: done`), what: 'Done on the card', seconds: 30 })
					ok('Done on the card answered it')
				}
				const escaped = name.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')
				const reply = await awaitLog({
					from,
					pattern: new RegExp(`task reply(?: \\(error\\))? \\[${escaped}\\]: (.*)`),
					what: "the task's result",
					seconds: 300,
				})
				check('the task ends with the secret', (reply[1] ?? '').includes(wall.code), reply[1])
			} catch (error) {
				check(`live on ${engine}`, false, String(error))
			} finally {
				wall.stop()
			}
		}
	} finally {
		await hook('action', { action: 'setConfig', json: JSON.stringify(before) })
		console.log(`  engine and Trust put back (${before.engine}, ${before.trust?.level})`)
	}
}

// MARK: Run

const which = process.argv[2] ?? 'both'
if (which === 'live') {
	await live()
} else {
	const engines: Engine[] = which === 'both' ? ['claude', 'chatgpt'] : [which as Engine]
	console.log(`brain: ${BRAIN}`)
	for (const engine of engines) {
		await signInAndDone({ engine })
		await doneToZen({ engine })
		await stopWhileWaiting({ engine })
		await theHour({ engine })
	}
}
console.log(failures === 0 ? 'all passed' : `${failures} failed`)
process.exit(failures === 0 ? 0 : 1)
