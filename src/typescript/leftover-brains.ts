// Brains that earlier quits left running. Up to 1.0.18 a brain whose app had gone could hold a core at 100 % for good:
// its writes failed, and each failure's log line failed again, round and round (5a1e2c2 fixed that). Installing an
// update quits the app, so even the update that brings the fix could leave the old brain spinning. A brain only ever
// runs as its app's child: one of this user's that launchd (1) has taken over is such a leftover. The brain stops
// them as it starts: SIGTERM first (a brain with the fix closes within 5 s), then SIGKILL for any still there, since a
// spinning one never gets to handle SIGTERM.

/// This user's processes called `name` whose parent is launchd: brains whose app has gone.
async function leftovers({ name }: { name: string }): Promise<number[]> {
	const uid = process.getuid?.()
	if (uid == null) return []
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
}: { name?: string; graceMs?: number } = {}): Promise<number[]> {
	const found = await leftovers({ name })
	if (found.length === 0) return []
	for (const pid of found) signal({ pid, name: 'SIGTERM' })
	await Bun.sleep(graceMs)
	// Only those still left over now: a number that went could already be another process's.
	const stuck = new Set(await leftovers({ name }))
	for (const pid of found) if (stuck.has(pid)) signal({ pid, name: 'SIGKILL' })
	return found
}
