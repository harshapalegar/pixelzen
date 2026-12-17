// Brains that earlier quits left running. Up to 1.0.18 a brain whose app had gone could hold a core at 100 % for good:
// its writes failed, and each failure's log line failed again, round and round (5a1e2c2 fixed that). Installing an
// update quits the app, so even the update that brings the fix could leave the old brain spinning. A brain only ever
// runs as its app's child: one of this user's that launchd (1) has taken over is such a leftover. The brain stops
// them as it starts: SIGTERM first (a brain with the fix closes within 5 s), then SIGKILL for any still there, since a
// spinning one never gets to handle SIGTERM.

import { readFile, readdir } from 'node:fs/promises'
import { join } from 'node:path'
import { PLATFORM, type Platform } from './platform'

// On Linux a user service manager or another subreaper can adopt the brain instead of PID 1.
// Missing or unreadable information (including a parent that just exited) is never grounds to signal a process.
export async function linuxLeftovers({
	name, uid, proc = '/proc', appName = 'pixelzen',
}: { name: string; uid: number; proc?: string; appName?: string }): Promise<number[]> {
	const found: number[] = []
	for (const entry of await readdir(proc).catch(() => [] as string[])) {
		const pid = Number(entry)
		if (!Number.isInteger(pid) || pid <= 1 || pid === process.pid) continue
		const status = await readFile(join(proc, entry, 'status'), 'utf8').catch(() => '')
		if (/^Name:\s+(.+)$/m.exec(status)?.[1] !== name) continue
		if (Number(/^Uid:\s+(\d+)/m.exec(status)?.[1]) !== uid) continue
		const parent = /^PPid:\s+(\d+)/m.exec(status)?.[1]
		if (parent == null || parent === '0') continue
		const app = await readFile(join(proc, parent, 'comm'), 'utf8').catch(() => '')
		if (app.trim() && !app.trim().toLowerCase().startsWith(appName.toLowerCase())) found.push(pid)
	}
	return found
}

/// This user's processes called `name` whose parent is launchd: brains whose app has gone.
async function leftovers({ name, platform, appName }: { name: string; platform: Platform; appName?: string }): Promise<number[]> {
	// The Windows app puts the brain in a Job Object that ends it when the app exits.
	if (platform === 'windows') return []
	const uid = process.getuid?.()
	if (uid == null) return []
	if (platform === 'linux') return linuxLeftovers({ name, uid, appName })
	try {
		// pgrep exits 1 when nothing matches.
		const text = await Bun.$`/usr/bin/pgrep -U ${uid} -P 1 -x ${name}`.nothrow().quiet().text()
		return text
			.split('\n')
			.map((line) => Number(line.trim()))
			.filter((pid) => Number.isInteger(pid) && pid > 1 && pid !== process.pid)
	} catch {
		return []
	}
}

function signal({ pid, name }: { pid: number; name: NodeJS.Signals }) {
	try {
		process.kill(pid, name)
	} catch {
		// Gone already.
	}
}

/// Stops the brains earlier quits left running; resolves to those it found. `name` and `graceMs` are for the test.
export async function stopLeftoverBrains({
	name = 'zen-brain',
	graceMs = 6_000,
	platform = PLATFORM,
	appName,
}: { name?: string; graceMs?: number; platform?: Platform; appName?: string } = {}): Promise<number[]> {
	const found = await leftovers({ name, platform, appName })
	if (found.length === 0) return []
	for (const pid of found) signal({ pid, name: 'SIGTERM' })
	await Bun.sleep(graceMs)
	// Only those still left over now: a number that went could already be another process's.
	const stuck = new Set(await leftovers({ name, platform, appName }))
	for (const pid of found) if (stuck.has(pid)) signal({ pid, name: 'SIGKILL' })
	return found
}
