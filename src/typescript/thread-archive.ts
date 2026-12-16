// Zen's own copy of every conversation, in ~/.pixelzen/threads/<session id>.jsonl, through the Agent SDK's
// sessionStore: each transcript line Claude Code writes is mirrored here, and resuming reads from here.
// Claude Code's cleanup (cleanupPeriodDays) never touches it, so Zen keeps its threads on its own terms,
// and any of them can be continued, whichever folder it ran in.

import type { SessionKey, SessionStore, SessionStoreEntry } from '@anthropic-ai/claude-agent-sdk'
import { mkdir, readdir, readFile, rm, stat, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { dirname, join, relative } from 'node:path'
import { CLAUDE_PROJECTS_DIR, SESSION_FILE, THREADS_DIR } from './constants'
import { appendLines, writeWhole } from './files'
import { log } from './protocol'

/** The main transcript is `<id>.jsonl`; a subagent's is `<id>/<subpath>.jsonl`. Projects don't matter: ids are unique. */
function fileOf({ sessionId, subpath, dir = THREADS_DIR }: { sessionId: string; subpath?: string; dir?: string }): string {
	const file = subpath == null ? join(dir, `${sessionId}.jsonl`) : join(dir, sessionId, `${subpath}.jsonl`)
	if (relative(dir, file).startsWith('..')) throw new Error(`bad session key ${sessionId}/${subpath}`)
	return file
}

function parseLines({ text }: { text: string }): SessionStoreEntry[] {
	const entries: SessionStoreEntry[] = []
	for (const line of text.split('\n')) {
		if (line.trim() === '') continue
		try {
			entries.push(JSON.parse(line))
		} catch {} // a line cut short by a crash
	}
	return entries
}

/** A session from before Zen kept its own copy: Claude Code's transcript, in whichever project folder it ran. */
async function findLegacy({ sessionId }: { sessionId: string }): Promise<string | null> {
	const projects = await readdir(CLAUDE_PROJECTS_DIR).catch(() => [] as string[])
	for (const project of projects) {
		const file = join(CLAUDE_PROJECTS_DIR, project, `${sessionId}.jsonl`)
		if ((await stat(file).catch(() => null)) != null) return file
	}
	return null
}

/** When the conversation last changed (Zen's copy, else Claude Code's), or null if it's nowhere. */
export async function lastActivity({ sessionId }: { sessionId: string }): Promise<Date | null> {
	const file =
		(await stat(fileOf({ sessionId })).catch(() => null)) != null
			? fileOf({ sessionId })
			: await findLegacy({ sessionId })
	if (file == null) return null
	return (await stat(file).catch(() => null))?.mtime ?? null
}

/** Which conversation a restart picks up again. One that can't be noted (a full disk) is better forgotten than mistaken. */
export async function saveCurrentSession({ sessionId }: { sessionId: string }) {
	await writeWhole({ file: SESSION_FILE, text: sessionId }).catch(async (e) => {
		log({ msg: `current session: ${e}` })
		await writeFile(SESSION_FILE, '').catch(() => {})
	})
}

export function makeThreadArchive({ dir = THREADS_DIR }: { dir?: string } = {}): SessionStore {
	/** uuids already in each file, so a retried batch isn't written twice. */
	const written = new Map<string, Set<string>>()
	/** Writes to one file run in order. */
	const queues = new Map<string, Promise<void>>()

	async function knownIds({ file }: { file: string }): Promise<Set<string>> {
		let ids = written.get(file)
		if (ids == null) {
			const text = await readFile(file, 'utf8').catch(() => '')
			ids = new Set(parseLines({ text }).flatMap((e) => (typeof e.uuid === 'string' ? [e.uuid] : [])))
			written.set(file, ids)
		}
		return ids
	}

	return {
		append(key: SessionKey, entries: SessionStoreEntry[]) {
			const file = fileOf({ ...key, dir })
			const previous = queues.get(file) ?? Promise.resolve()
			const next = previous.then(async () => {
				const ids = await knownIds({ file })
				const fresh = entries.filter((e) => typeof e.uuid !== 'string' || !ids.has(e.uuid))
				if (fresh.length === 0) return
				try {
					await mkdir(dirname(file), { recursive: true })
					await appendLines({ file, lines: fresh })
				} catch (e) {
					written.delete(file) // some of it may be there (a full disk): the retry looks again
					throw e
				}
				for (const e of fresh) if (typeof e.uuid === 'string') ids.add(e.uuid)
			})
			queues.set(
				file,
				next.catch((e) => log({ msg: `thread archive: ${e}` })),
			)
			return next
		},

		async load(key: SessionKey) {
			const file = fileOf({ ...key, dir })
			const text = await readFile(file, 'utf8').catch(() => null)
			if (text != null) return parseLines({ text })
			if (key.subpath != null) return null
			const legacy = await findLegacy({ sessionId: key.sessionId })
			const legacyText = legacy == null ? null : await readFile(legacy, 'utf8').catch(() => null)
			if (legacyText == null) return null
			// Adopt it, so what this resume adds lands after its history in Zen's copy. All of it or none: half of it
			// would be the whole conversation from then on.
			if ((await stat(file).catch(() => null)) == null) await writeWhole({ file, text: legacyText }).catch(() => {})
			return parseLines({ text: legacyText })
		},

		async listSessions() {
			const names = await readdir(dir).catch(() => [] as string[])
			const sessions = await Promise.all(
				names
					.filter((name) => name.endsWith('.jsonl'))
					.map(async (name) => {
						const info = await stat(join(dir, name)).catch(() => null)
						return { sessionId: name.slice(0, -'.jsonl'.length), mtime: Math.floor(info?.mtimeMs ?? 0) }
					}),
			)
			return sessions
		},

		async delete(key: SessionKey) {
			await rm(fileOf({ ...key, dir }), { force: true })
			if (key.subpath == null) await rm(join(dir, key.sessionId), { recursive: true, force: true })
		},

		async listSubkeys(key: { projectKey: string; sessionId: string }) {
			const names = await readdir(join(dir, key.sessionId), { recursive: true }).catch(() => [] as string[])
			return names.filter((name) => name.endsWith('.jsonl')).map((name) => name.slice(0, -'.jsonl'.length))
		},
	}
}

/**
 * A copy without a transcript made longer ago than this isn't being made (the SDK writes the transcript first, at
 * once): its removal was cut short.
 */
const CUT_SHORT_MS = 10_000

/**
 * To resume a session from this archive, the Agent SDK copies its transcript, with the Claude login, into a
 * `claude-resume-*` folder in the temporary folder, and removes it once that Claude Code has exited. A brain that quit
 * or crashed first left every one behind (77 on one Mac, 5 Dec, each with a copy of the login), and one that exited
 * while the SDK was removing one left what it hadn't got to yet. These are the folders Zen may remove: those holding
 * a session this archive keeps, and copies whose removal was cut short (no transcript left, and not new), whoever made
 * them, as they were meant to go. Another app's copy in use always holds its transcript. `before`: only folders made
 * before then (the brain's start), so the sessions this brain has begun keep theirs.
 */
export async function findLeftResumeFolders({
	dir = tmpdir(),
	threadsDir = THREADS_DIR,
	before = Number.POSITIVE_INFINITY,
	now = Date.now(),
}: { dir?: string; threadsDir?: string; before?: number; now?: number } = {}): Promise<string[]> {
	const names = await readdir(dir).catch(() => [] as string[])
	const found: string[] = []
	for (const name of names.filter((name) => name.startsWith('claude-resume-'))) {
		const folder = join(dir, name)
		const info = await stat(folder).catch(() => null)
		if (info == null || !info.isDirectory() || info.birthtimeMs >= before) continue
		const projects = await readdir(join(folder, 'projects')).catch(() => [] as string[])
		const files = (
			await Promise.all(projects.map((project) => readdir(join(folder, 'projects', project)).catch(() => [] as string[])))
		).flat()
		const sessions = files.filter((file) => file.endsWith('.jsonl')).map((file) => file.slice(0, -'.jsonl'.length))
		const isCutShort = sessions.length === 0 && info.birthtimeMs < now - CUT_SHORT_MS
		const kept = await Promise.all(
			sessions.map(async (sessionId) => {
				try {
					return (await stat(fileOf({ sessionId, dir: threadsDir }))).isFile()
				} catch {
					return false
				}
			}),
		)
		if (isCutShort || kept.includes(true)) found.push(name) // otherwise another app's, or not Zen's to judge
	}
	return found
}

/** Removes the resume folders `names` (gone already is fine). Returns how many it removed. */
async function removeResumeFolders({ dir, names }: { dir: string; names: string[] }): Promise<number> {
	let removed = 0
	for (const name of names) {
		// Twice more after a moment: the SDK may be removing the same folder (one Claude Code still writing into it fails
		// the removal too).
		for (let attempt = 1; ; attempt += 1) {
			try {
				await rm(join(dir, name), { recursive: true, force: true })
				removed += 1
				break
			} catch (e) {
				if (attempt === 3) {
					log({ msg: `resume folder ${name}: ${e}` })
					break
				}
				await Bun.sleep(100)
			}
		}
	}
	return removed
}

/** Removes the resume folders Zen may (`findLeftResumeFolders`). Returns how many went. */
export async function removeLeftResumeFolders({
	dir = tmpdir(),
	threadsDir = THREADS_DIR,
	before = Number.POSITIVE_INFINITY,
	now = Date.now(),
}: { dir?: string; threadsDir?: string; before?: number; now?: number } = {}): Promise<number> {
	return removeResumeFolders({ dir, names: await findLeftResumeFolders({ dir, threadsDir, before, now }) })
}

/**
 * As the brain closes: `names`, the copies its sessions had when it began closing, go. The SDK removes each once its
 * Claude Code has exited; this waits up to `ms` for that, then removes what's still there itself, so the brain doesn't
 * exit half-way through a removal (it had left a folder with no transcript but, with a real login, still its copy).
 * Returns how many it removed itself.
 */
export async function removeResumeFoldersOnClose({
	dir = tmpdir(),
	names,
	ms = 1_500,
}: { dir?: string; names: string[]; ms?: number }): Promise<number> {
	const end = Date.now() + ms
	const isThere = async (name: string) => (await stat(join(dir, name)).catch(() => null)) != null
	let left = names
	while (left.length > 0 && Date.now() < end) {
		await Bun.sleep(50)
		const there = await Promise.all(left.map(isThere))
		left = left.filter((_, index) => there[index])
	}
	return removeResumeFolders({ dir, names: left })
}
