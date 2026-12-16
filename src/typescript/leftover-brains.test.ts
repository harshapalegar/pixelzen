// Brains that earlier quits left running are stopped when a brain starts (leftover-brains.ts): one that launchd took
// over goes, even if it ignores SIGTERM as a spinning one does, and one whose app is still there is left alone.
import { afterAll, expect, test } from 'bun:test'
import { mkdtemp, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { stopLeftoverBrains } from './leftover-brains'

// Stand-ins for brains, under a name of their own so no real brain on this Mac is touched: a program that ignores
// SIGTERM, as a spinning brain does, and waits. (A copy of /bin/sleep won't do: macOS kills a system program copied
// out of the system volume.)
const NAME = 'zen-brain-test'
const directory = await mkdtemp(join(tmpdir(), 'zen-leftover-'))
const binary = join(directory, NAME)
await Bun.write(
	join(directory, 'stand-in.c'),
	'#include <signal.h>\n#include <unistd.h>\nint main(void) { signal(SIGTERM, SIG_IGN); sleep(30); return 0; }\n',
)
await Bun.$`/usr/bin/cc -o ${binary} ${join(directory, 'stand-in.c')}`.quiet()
const started: number[] = []
afterAll(async () => {
	for (const pid of started) {
		try {
			process.kill(pid, 'SIGKILL')
		} catch {}
	}
	await rm(directory, { recursive: true, force: true })
})

async function psField({ pid, field }: { pid: number; field: string }): Promise<string> {
	return (await Bun.$`/bin/ps -o ${`${field}=`} -p ${pid}`.nothrow().quiet().text()).trim()
}

async function isRunning({ pid }: { pid: number }): Promise<boolean> {
	const stat = await psField({ pid, field: 'stat' })
	return stat !== '' && !stat.startsWith('Z')
}

async function until({ check, ms = 3_000 }: { check: () => Promise<boolean>; ms?: number }): Promise<boolean> {
	for (const end = Date.now() + ms; Date.now() < end; await Bun.sleep(50)) if (await check()) return true
	return check()
}

/// A stand-in whose parent has gone, so launchd (1) took it over.
async function leftover(): Promise<number> {
	const text = await Bun.$`/bin/sh -c ${`"${binary}" >/dev/null 2>&1 & echo $!`}`.quiet().text()
	const pid = Number(text.trim())
	started.push(pid)
	return pid
}

test('a brain left running by an app that has gone is stopped, even one that ignores SIGTERM', async () => {
	const pid = await leftover()
	expect(await until({ check: async () => (await psField({ pid, field: 'ppid' })) === '1' })).toBe(true)
	const stopped = await stopLeftoverBrains({ name: NAME, graceMs: 300 })
	expect(stopped).toContain(pid)
	expect(await until({ check: async () => !(await isRunning({ pid })) })).toBe(true)
})

test("a brain whose app is still there isn't touched", async () => {
	const child = Bun.spawn([binary])
	started.push(child.pid)
	expect(await until({ check: () => isRunning({ pid: child.pid }) })).toBe(true)
	const stopped = await stopLeftoverBrains({ name: NAME, graceMs: 100 })
	expect(stopped).not.toContain(child.pid)
	expect(await isRunning({ pid: child.pid })).toBe(true)
	child.kill()
})

test('nothing left over: nothing to stop', async () => {
	expect(await stopLeftoverBrains({ name: 'zen-brain-none', graceMs: 0 })).toEqual([])
})
