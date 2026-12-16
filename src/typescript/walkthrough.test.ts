import { expect, spyOn, test } from 'bun:test'
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { createInterface } from 'node:readline'
import { Readable } from 'node:stream'
import { dynamicToolsFor, TOOLS_FINGERPRINT, zenTools } from './codex'
import { control, makeControlTools, releaseScreen, resolveControl, resumeControl, stopControl } from './control'
import { taskDynamicTools } from './tasks'
import { Command } from './protocol'
import { spoken } from './carry-over'
import {
	applyWalkthroughEvent,
	checkWalkthroughStep,
	forgetWalkthrough,
	rememberWalkthrough,
	walkthroughAt,
	walkthroughNote,
	walkthroughSteps,
} from './walkthrough'

const steps = [
	{ caption: 'Open Privacy & Security', say: 'Select Privacy & Security in System Settings.' },
	{ caption: 'Find FileVault', say: 'Scroll to the FileVault row.' },
	{ caption: 'Open FileVault details', say: 'Click FileVault to view its details.' },
]

test('6a.10 guide_steps accepts 1–20 caption and speech pairs', async () => {
	const instruction = steps[0]!
	for (const count of [1, 20]) {
		expect(walkthroughSteps.safeParse(Array(count).fill(instruction)).success).toBe(true)
	}
	for (const bad of [[], Array(21).fill(instruction), [{ caption: 'Only a caption' }], [{ caption: ' ', say: 'Word' }]]) {
		expect(walkthroughSteps.safeParse(bad).success).toBe(false)
		const tool = makeControlTools({ job: null }).find((candidate) => candidate.name === 'guide_steps')!
		expect((await tool.handler({ steps: bad } as never, {})).isError).toBe(true)
	}
})

test('6a.11 point_at with an absent or out-of-range plan errors before dispatch', async () => {
	const job = 'walkthrough-range'
	const make = () => makeControlTools({ job })
	const point = (step: { index: number; total: number }) =>
		make()
			.find((tool) => tool.name === 'point_at')!
			.handler({ element: 1, caption: 'FileVault', step } as never, {})
	const lines: string[] = []
	const out = spyOn(process.stdout, 'write').mockImplementation((chunk) => lines.push(String(chunk)) > 0)
	try {
		expect((await point({ index: 1, total: 3 })).isError).toBe(true)
		const plan = make()
			.find((tool) => tool.name === 'guide_steps')!
			.handler({ steps } as never, {})
		const request = JSON.parse(lines.at(-1)!)
		expect(request).toMatchObject({ type: 'control', job, action: { name: 'guide_steps', steps } })
		const answer = { text: 'OK', isError: false, images: [] }
		resolveControl({ id: request.id, ...answer })
		expect((await plan).isError).toBe(false)
		expect((await point({ index: 4, total: 3 })).isError).toBe(true)
		expect((await point({ index: 1, total: 4 })).isError).toBe(true)
		expect(lines).toHaveLength(1)
		const valid = point({ index: 1, total: 3 })
		const target = JSON.parse(lines.at(-1)!)
		expect(target.action).toMatchObject({
			name: 'point_at',
			step: { index: 1, total: 3 },
			walkthroughID: request.action.walkthroughID,
		})
		resolveControl({ id: target.id, ...answer })
		expect((await valid).isError).toBe(false)
	} finally {
		out.mockRestore()
		forgetWalkthrough(job)
	}
})

test('6a.12 scripted Claude follows three FileVault steps with fake Mac evidence', async () => {
	const home = await mkdtemp(join(tmpdir(), 'zen-walkthrough-'))
	const script = resolve(import.meta.dir, '../../Scripts/scripted-claude.ts')
	const launcher = join(home, 'claude')
	for (const folder of ['.pixelzen/threads', '.claude', 'tmp', 'files', 'scripted']) {
		await mkdir(join(home, folder), { recursive: true })
	}
	await writeFile(launcher, `#!/bin/sh\nexec "${process.execPath}" "${script}" "$@"\n`, { mode: 0o755 })
	const brain = Bun.spawn([process.execPath, join(import.meta.dir, 'index.ts')], {
		env: {
			PATH: process.env.PATH ?? '/usr/bin:/bin',
			HOME: home,
			TMPDIR: join(home, 'tmp'),
			ZEN_CWD: join(home, 'tmp'),
			ZEN_ENGINE: 'claude',
			ZEN_TRUST: 'readOnly',
			ZEN_SCREEN: 'auto',
			ZEN_CHROME: '0',
			ZEN_CLAUDE_PATH: launcher,
			ZEN_CODEX_PATH: '/nonexistent/codex',
			CLAUDE_CONFIG_DIR: join(home, '.claude'),
			ZEN_SCRIPTED_DIR: join(home, 'files'),
			ZEN_SCRIPTED_STATE: join(home, 'scripted'),
		},
		stdin: 'pipe',
		stdout: 'pipe',
		stderr: 'ignore',
	})
	const timeout = setTimeout(() => brain.kill('SIGKILL'), 12_000)
	const send = (message: object) => {
		brain.stdin.write(JSON.stringify(message) + '\n')
		brain.stdin.flush()
	}
	const ask = (index: number, prompt: string) => {
		const instruction = steps[index - 1]!
		const calls = [
			...(index === 1 ? [{ tool: 'guide_steps', arguments: { steps } }] : []),
			{ tool: 'ui_elements', arguments: {} },
			{
				tool: 'point_at',
				arguments: { element: index, ...instruction, step: { index, total: steps.length } },
			},
		]
		send({ type: 'say', seq: index, text: `${prompt} #script ${JSON.stringify({ calls, reply: instruction.say })}` })
	}
	let id = ''
	let current = 1
	let finished = false
	const requested: string[] = []
	try {
		for await (const line of createInterface({ input: Readable.fromWeb(brain.stdout) })) {
			const event = JSON.parse(line)
			if (event.type === 'ready') ask(1, 'Show me how to find FileVault.')
			if (event.type === 'confirm') throw new Error('Looking tools should not ask for approval')
			if (event.type === 'control') {
				const action = event.action
				requested.push(action.name)
				if (action.name === 'guide_steps') id = action.walkthroughID
				if (action.name === 'point_at') {
					expect(action.step).toEqual({ index: current, total: 3 })
					expect(action.walkthroughID).toBe(id)
				}
				const text = action.name === 'ui_elements' ? `[${current}] ${steps[current - 1]!.caption}` : 'Ready.'
				send({ type: 'controlResult', id: event.id, text, isError: false, images: [] })
			}
			if (event.type === 'idle' && event.seq === current) {
				// Simulate the app completing this step after the engine yielded to the person.
				const next = Math.min(current + 1, steps.length)
				const update = applyWalkthroughEvent({
					kind: current === steps.length ? 'finished' : 'stepDone',
					id,
					index: next,
					total: steps.length,
					previousIndex: current,
					...steps[next - 1]!,
					reread: current !== steps.length,
				})
				if (update == null) {
					finished = current === steps.length
					break
				}
				expect(update).toContain(`Re-read the screen for step ${next} of 3`)
				current = next
				ask(next, update)
			}
		}
		expect(finished).toBe(true)
		expect(requested).toEqual(['guide_steps', 'ui_elements', 'point_at', 'ui_elements', 'point_at', 'ui_elements', 'point_at'])
		const calls = (await readFile(join(home, 'files', 'calls.log'), 'utf8')).trim().split('\n')
		expect(calls).toHaveLength(7)
		expect(calls.every((line) => !JSON.parse(line).isError)).toBe(true)
	} finally {
		clearTimeout(timeout)
		brain.stdin.end()
		brain.kill()
		await brain.exited
		forgetWalkthrough(null)
		await rm(home, { recursive: true, force: true })
	}
}, 15_000)

test('6a.12 scripted Codex follows three FileVault steps with fake Mac evidence', async () => {
	const home = await mkdtemp(join(tmpdir(), 'zen-walkthrough-codex-'))
	const fake = join(import.meta.dir, 'fixtures', 'fake-codex.ts')
	const launcher = join(home, 'codex')
	const codexLog = join(home, 'codex.log')
	for (const folder of ['.pixelzen/threads', '.codex', 'tmp']) {
		await mkdir(join(home, folder), { recursive: true })
	}
	await writeFile(launcher, `#!/bin/sh\nexec "${process.execPath}" "${fake}" "$@"\n`, { mode: 0o755 })
	const brain = Bun.spawn([process.execPath, join(import.meta.dir, 'index.ts')], {
		env: {
			...process.env,
			PATH: `${dirname(process.execPath)}:/usr/bin:/bin`,
			HOME: home,
			TMPDIR: join(home, 'tmp'),
			CODEX_HOME: join(home, '.codex'),
			ZEN_CWD: join(home, 'tmp'),
			ZEN_ENGINE: 'chatgpt',
			ZEN_TRUST: 'readOnly',
			ZEN_SCREEN: 'auto',
			ZEN_CHROME: '0',
			ZEN_CLAUDE_PATH: '/usr/bin/false',
			ZEN_CODEX_PATH: launcher,
			FAKE_CODEX_LOG: codexLog,
		},
		stdin: 'pipe',
		stdout: 'pipe',
		stderr: 'ignore',
	})
	const timeout = setTimeout(() => brain.kill('SIGKILL'), 12_000)
	const send = (message: object) => {
		brain.stdin.write(JSON.stringify(message) + '\n')
		brain.stdin.flush()
	}
	const ask = (index: number, prompt: string) => {
		const instruction = steps[index - 1]!
		const calls = [
			...(index === 1 ? [{ tool: 'guide_steps', arguments: { steps } }] : []),
			{ tool: 'ui_elements', arguments: {} },
			{
				tool: 'point_at',
				arguments: { element: index, ...instruction, step: { index, total: steps.length } },
			},
		]
		send({ type: 'say', seq: index, text: `${prompt} #script ${JSON.stringify({ calls, reply: instruction.say })}` })
	}
	let id = ''
	let current = 1
	let finished = false
	const requested: string[] = []
	try {
		for await (const line of createInterface({ input: Readable.fromWeb(brain.stdout) })) {
			const event = JSON.parse(line)
			if (event.type === 'ready') ask(1, 'Show me how to find FileVault.')
			if (event.type === 'confirm') throw new Error('Looking tools should not ask for approval')
			if (event.type === 'control') {
				const action = event.action
				requested.push(action.name)
				if (action.name === 'guide_steps') id = action.walkthroughID
				if (action.name === 'point_at') {
					expect(action.step).toEqual({ index: current, total: 3 })
					expect(action.walkthroughID).toBe(id)
				}
				const text = action.name === 'ui_elements' ? `[${current}] ${steps[current - 1]!.caption}` : 'Ready.'
				send({ type: 'controlResult', id: event.id, text, isError: false, images: [] })
			}
			if (event.type === 'idle' && event.seq === current) {
				const next = Math.min(current + 1, steps.length)
				const update = applyWalkthroughEvent({
					kind: current === steps.length ? 'finished' : 'stepDone',
					id,
					index: next,
					total: steps.length,
					previousIndex: current,
					...steps[next - 1]!,
					reread: current !== steps.length,
				})
				if (update == null) {
					finished = current === steps.length
					break
				}
				expect(update).toContain(`Re-read the screen for step ${next} of 3`)
				current = next
				ask(next, update)
			}
		}
		expect(finished).toBe(true)
		expect(requested).toEqual(['guide_steps', 'ui_elements', 'point_at', 'ui_elements', 'point_at', 'ui_elements', 'point_at'])
		const entries = (await readFile(codexLog, 'utf8')).trim().split('\n').map((line) => JSON.parse(line))
		const toolCalls = entries.filter((entry) => entry.kind === 'toolCall')
		expect(toolCalls).toHaveLength(7)
		expect(toolCalls.every((entry) => entry.error == null && entry.result?.success === true)).toBe(true)
	} finally {
		clearTimeout(timeout)
		brain.stdin.end()
		brain.kill()
		await brain.exited
		forgetWalkthrough(null)
		await rm(home, { recursive: true, force: true })
	}
}, 15_000)

test('Codex advertises guide_steps in its dynamic tool list and fingerprint', () => {
	const native = dynamicToolsFor({ tools: zenTools({ job: null }) })
	const guide = native.find((tool) => tool.name === 'guide_steps')
	expect(guide).toMatchObject({
		type: 'function',
		inputSchema: {
			required: ['steps'],
			properties: {
				steps: { type: 'array', minItems: 1, maxItems: 20 },
			},
		},
	})
	const tasks = taskDynamicTools()
	const withoutGuide = [...native.filter((tool) => tool.name !== 'guide_steps'), ...tasks]
	expect(TOOLS_FINGERPRINT).not.toBe(String(Bun.hash(JSON.stringify(withoutGuide))))
})

test('guide_steps and stepped point_at do not wait for the screen lease', async () => {
	const holder = 'walkthrough-lease-holder'
	const watcher = 'walkthrough-lease-watcher'
	const events: { type: string; id: string; job?: string; action?: Record<string, unknown> }[] = []
	const stdout = spyOn(process.stdout, 'write').mockImplementation((chunk) => events.push(JSON.parse(String(chunk))) > 0)
	const pending = control({ action: { name: 'left_click', coordinate: [2, 3] }, job: holder })
	try {
		const click = events.find((event) => event.type === 'control' && event.job === holder)!
		resolveControl({ id: click.id, text: 'Clicked.', isError: false, images: [] })
		await pending

		const tools = makeControlTools({ job: watcher })
		const guideCall = tools.find((tool) => tool.name === 'guide_steps')!.handler({ steps } as never, {})
		const guideReq = events.find((event) => event.type === 'control' && event.job === watcher && event.action?.name === 'guide_steps')
		expect(guideReq).toBeDefined()
		resolveControl({ id: guideReq!.id, text: 'Walkthrough ready.', isError: false, images: [] })
		expect((await guideCall).isError).toBe(false)

		const pointCall = tools
			.find((tool) => tool.name === 'point_at')!
			.handler({ element: 1, caption: 'Open Privacy & Security', step: { index: 1, total: 3 } } as never, {})
		const pointReq = events.find((event) => event.type === 'control' && event.job === watcher && event.action?.name === 'point_at')
		expect(pointReq?.action).toMatchObject({
			name: 'point_at',
			step: { index: 1, total: 3 },
			walkthroughID: guideReq!.action!.walkthroughID,
		})
		resolveControl({ id: pointReq!.id, text: 'Pointing.', isError: false, images: [] })
		expect((await pointCall).isError).toBe(false)
	} finally {
		stopControl({ job: watcher })
		resumeControl({ job: watcher })
		releaseScreen({ job: holder })
		releaseScreen({ job: watcher })
		forgetWalkthrough(watcher)
		stdout.mockRestore()
	}
})

test('applyWalkthroughEvent tracks paused, resumed, failed, finished, and stale IDs', () => {
	const job = 'walkthrough-events'
	const id = '11111111-1111-1111-1111-111111111111'
	const other = '22222222-2222-2222-2222-222222222222'
	try {
		// Paused sync registers plan without triggering a re-read.
		expect(
			applyWalkthroughEvent({
				kind: 'paused',
				id,
				job,
				index: 2,
				total: 3,
				previousIndex: 2,
				...steps[1]!,
				reread: false,
			}),
		).toBeNull()
		expect(checkWalkthroughStep(job, { index: 2, total: 3 })).toEqual({ id })

		// Mismatched non-paused event is ignored.
		expect(
			applyWalkthroughEvent({
				kind: 'resumed',
				id: other,
				job,
				index: 1,
				total: 3,
				previousIndex: 1,
				...steps[0]!,
				reread: true,
			}),
		).toBeNull()

		// Resumed with matching ID requests a re-read for step 2.
		const resumed = applyWalkthroughEvent({
			kind: 'resumed',
			id,
			job,
			index: 2,
			total: 3,
			previousIndex: 2,
			...steps[1]!,
			reread: true,
		})
		expect(resumed).toContain('Re-read the screen for step 2 of 3')

		// Failed keeps the plan registered and does not auto-retry (reread: false).
		expect(
			applyWalkthroughEvent({
				kind: 'failed',
				id,
				job,
				index: 2,
				total: 3,
				previousIndex: 2,
				...steps[1]!,
				message: "That didn't work. Try again, or skip it?",
				reread: false,
			}),
		).toBeNull()
		expect(checkWalkthroughStep(job, { index: 2, total: 3 })).toEqual({ id })

		// A paused restore from another thread replaces the active plan.
		expect(
			applyWalkthroughEvent({
				kind: 'paused',
				id: other,
				job,
				index: 1,
				total: 2,
				previousIndex: 1,
				...steps[0]!,
				reread: false,
			}),
		).toBeNull()
		expect(checkWalkthroughStep(job, { index: 1, total: 2 })).toEqual({ id: other })

		// Finished clears the stored plan.
		expect(
			applyWalkthroughEvent({
				kind: 'finished',
				id: other,
				job,
				index: 2,
				total: 2,
				previousIndex: 2,
				...steps[1]!,
				message: '2 done, 0 skipped',
				reread: false,
			}),
		).toBeNull()
		expect(checkWalkthroughStep(job, { index: 1, total: 2 })).toEqual({
			error: 'Call guide_steps before using point_at with a step.',
		})
	} finally {
		forgetWalkthrough(job)
	}
})

test('a request that comes during a walkthrough says where it is, and the note follows it', () => {
	const job = 'walkthrough-note'
	const id = 'a1b2c3d4-0000-4000-8000-000000000001'
	const event = { id, job, total: 3, previousIndex: 1, reread: false }
	try {
		expect(walkthroughNote(job)).toBeNull()
		rememberWalkthrough(job, { id, total: 3, index: 1, state: 'running', captions: steps.map((step) => step.caption) })
		expect(walkthroughNote(job)).toContain('at step 1 of 3. Steps: 1 "Open Privacy & Security", 2 "Find FileVault", 3 ')

		applyWalkthroughEvent({ ...event, id: id.toUpperCase(), kind: 'failed', index: 1, ...steps[0]! })
		expect(walkthroughNote(job)).toContain("at step 1 of 3 (Zen couldn't see that it worked; it may have).")
		// It keeps the other steps' captions.
		expect(walkthroughNote(job)).toContain('3 "Open FileVault details"')

		// The engine went on to step 2 itself, after something the user said.
		walkthroughAt(job, { id: id.toUpperCase(), index: 2 })
		expect(walkthroughNote(job)).toContain('at step 2 of 3. Steps')
		applyWalkthroughEvent({ ...event, kind: 'paused', index: 2, ...steps[1]! })
		expect(walkthroughNote(job)).toContain('at step 2 of 3 (paused: they went to another app).')

		// One whole bracketed paragraph: what's shown as the user's words leaves it out.
		expect(spoken({ text: `${walkthroughNote(job)}\n\nOkay, continue others.` })).toBe('Okay, continue others.')
		applyWalkthroughEvent({ ...event, kind: 'finished', index: 2, ...steps[1]! })
		expect(walkthroughNote(job)).toBeNull()
	} finally {
		forgetWalkthrough(job)
	}
})

test('the app sends a walkthrough event as a command the brain reads', () => {
	const event = {
		kind: 'stepDone',
		id: 'A1B2C3D4-0000-4000-8000-000000000001',
		index: 2,
		total: 6,
		previousIndex: 1,
		caption: 'Click Security',
		say: 'Now click Security in the sidebar.',
		reread: true,
	}
	const cmd = Command.parse({ type: 'walkthroughEvent', seq: 7, event })
	expect(cmd.type).toBe('walkthroughEvent')
	expect(() => Command.parse({ type: 'walkthroughEvent', event: { ...event, kind: 'exploded' } })).toThrow()
})
