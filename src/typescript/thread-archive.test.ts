import { afterEach, expect, test } from 'bun:test'
import { chmod, mkdir, mkdtemp, readdir, readFile, rename, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { makeThreadArchive, removeLeftResumeFolders, removeResumeFoldersOnClose } from './thread-archive'

const key = { projectKey: 'p', sessionId: '01a236c7-0000-7a72-bd44-b71245d117e0' }
const entry = (uuid: string) => ({ type: 'user', uuid, message: { content: `said ${uuid}` } })
const folders: string[] = []
async function folder() {
	const dir = await mkdtemp(join(tmpdir(), 'zen-archive-'))
	folders.push(dir)
	return dir
}
afterEach(async () => {
	for (const dir of folders.splice(0)) {
		await chmod(dir, 0o700).catch(() => {})
		await rm(dir, { recursive: true, force: true })
	}
})

const ids = (entries: unknown) => (entries as { uuid: string }[] | null)?.map((e) => e.uuid)

test('what was said comes back, once each', async () => {
	const archive = makeThreadArchive({ dir: await folder() })
	await archive.append(key, [entry('a'), entry('b')])
	await archive.append(key, [entry('b'), entry('c')]) // a batch tried again
	expect(ids(await archive.load(key))).toEqual(['a', 'b', 'c'])
})

// The line after one cut short ran on from it, so both were lost: the resumed conversation's chain of lines broke
// there, and all before it was forgotten.
test('a line cut short by a crash takes nothing else with it', async () => {
	const dir = await folder()
	const file = join(dir, `${key.sessionId}.jsonl`)
	await writeFile(file, JSON.stringify(entry('a')) + '\n' + JSON.stringify(entry('b')).slice(0, 20))
	const archive = makeThreadArchive({ dir })
	await archive.append(key, [entry('b'), entry('c')])
	expect(ids(await archive.load(key))).toEqual(['a', 'b', 'c'])
})

test('a batch that failed halfway is finished when tried again', async () => {
	const dir = await folder()
	const file = join(dir, `${key.sessionId}.jsonl`)
	const archive = makeThreadArchive({ dir })
	await archive.append(key, [entry('a')])
	// Block the append even where chmod is ignored.
	if (process.platform === 'win32') {
		await rename(file, file + '.saved')
		await mkdir(file)
	} else await chmod(file, 0o400)
	await expect(archive.append(key, [entry('b'), entry('c')])).rejects.toThrow()
	if (process.platform === 'win32') {
		await rm(file, { recursive: true })
		await rename(file + '.saved', file)
	} else await chmod(file, 0o600)
	// Some of it had made it.
	await writeFile(file, (await readFile(file, 'utf8')) + JSON.stringify(entry('b')) + '\n' + JSON.stringify(entry('c')).slice(0, 12))
	await archive.append(key, [entry('b'), entry('c'), entry('d')])
	expect(ids(await archive.load(key))).toEqual(['a', 'b', 'c', 'd'])
})

test('a session from elsewhere never leaves the folder', async () => {
	const archive = makeThreadArchive({ dir: await folder() })
	expect(() => archive.append({ ...key, subpath: '../../../escape' }, [entry('a')])).toThrow('bad session key')
})

// MARK: Resume folders

/** A folder as the Agent SDK makes one to resume `sessionId`: its transcript, and a copy of the login. */
async function resumeFolder({ dir, name, sessionId }: { dir: string; name: string; sessionId?: string }) {
	const folder = join(dir, name)
	await mkdir(join(folder, 'projects', '-Users-someone--pixelzen-workspace'), { recursive: true })
	await writeFile(join(folder, '.credentials.json'), '{"claudeAiOauth":{}}')
	if (sessionId != null) {
		await writeFile(join(folder, 'projects', '-Users-someone--pixelzen-workspace', `${sessionId}.jsonl`), '{}\n')
	}
}

test("the folders Zen's resumed sessions left go, with their copy of the login; nothing else does", async () => {
	const [temp, threads] = [await folder(), await folder()]
	await writeFile(join(threads, `${key.sessionId}.jsonl`), '{}\n')
	await resumeFolder({ dir: temp, name: 'claude-resume-zen', sessionId: key.sessionId })
	await resumeFolder({ dir: temp, name: 'claude-resume-another-app', sessionId: 'not-in-the-archive' })
	await resumeFolder({ dir: temp, name: 'claude-resume-empty' })
	await resumeFolder({ dir: temp, name: 'someone-elses', sessionId: key.sessionId })
	await writeFile(join(temp, 'claude-resume-a-file'), 'not a folder')

	expect(await removeLeftResumeFolders({ dir: temp, threadsDir: threads })).toBe(1)
	expect((await readdir(temp)).sort()).toEqual([
		'claude-resume-a-file',
		'claude-resume-another-app',
		'claude-resume-empty',
		'someone-elses',
	])
	expect(await removeLeftResumeFolders({ dir: temp, threadsDir: threads })).toBe(0)
})

test("a session this brain began keeps its folder: only ones made before it started go", async () => {
	const [temp, threads] = [await folder(), await folder()]
	await writeFile(join(threads, `${key.sessionId}.jsonl`), '{}\n')
	const startedAt = Date.now() - 60_000
	await resumeFolder({ dir: temp, name: 'claude-resume-live', sessionId: key.sessionId })

	expect(await removeLeftResumeFolders({ dir: temp, threadsDir: threads, before: startedAt })).toBe(0)
	expect(await readdir(temp)).toEqual(['claude-resume-live'])
	expect(await removeLeftResumeFolders({ dir: temp, threadsDir: threads, before: Date.now() + 1 })).toBe(1)
	expect(await readdir(temp)).toEqual([])
})

test('a temporary folder that is missing or unreadable removes nothing and fails nothing', async () => {
	const threads = await folder()
	expect(await removeLeftResumeFolders({ dir: join(threads, 'missing'), threadsDir: threads })).toBe(0)
})

// A brain that exited while the SDK was removing its copy left what it hadn't got to: here the transcript had gone
// first, so nothing said whose it was any more (the Continue harness found an empty `projects` left, 5 Dec).
test('a copy whose removal was cut short goes, whoever made it; a new one without its transcript yet stays', async () => {
	const [temp, threads] = [await folder(), await folder()]
	await resumeFolder({ dir: temp, name: 'claude-resume-login-left' })
	await mkdir(join(temp, 'claude-resume-skeleton', 'projects'), { recursive: true })
	await resumeFolder({ dir: temp, name: 'claude-resume-another-app', sessionId: 'not-in-the-archive' })
	const now = Date.now()

	expect(await removeLeftResumeFolders({ dir: temp, threadsDir: threads, now })).toBe(0) // just made: being made
	expect(await removeLeftResumeFolders({ dir: temp, threadsDir: threads, now: now + 11_000 })).toBe(2)
	expect(await readdir(temp)).toEqual(['claude-resume-another-app'])
})

test('closing, the brain lets the SDK remove its copies, then removes what is still there', async () => {
	const temp = await folder()
	for (const name of ['claude-resume-a', 'claude-resume-b', 'claude-resume-c']) {
		await resumeFolder({ dir: temp, name, sessionId: key.sessionId })
	}
	await resumeFolder({ dir: temp, name: 'claude-resume-not-in-the-list', sessionId: key.sessionId })
	// The SDK removes two of them as their Claude Codes exit; the third one's is still going when the wait ends.
	setTimeout(() => void rm(join(temp, 'claude-resume-a'), { recursive: true, force: true }), 60)
	setTimeout(() => void rm(join(temp, 'claude-resume-b'), { recursive: true, force: true }), 120)
	const startedAt = Date.now()
	const names = ['claude-resume-a', 'claude-resume-b', 'claude-resume-c']
	expect(await removeResumeFoldersOnClose({ dir: temp, names, ms: 400 })).toBe(1)
	expect(Date.now() - startedAt).toBeGreaterThanOrEqual(400)
	expect(await readdir(temp)).toEqual(['claude-resume-not-in-the-list'])
})

test('closing, it waits no longer than it takes the SDK to remove them', async () => {
	const temp = await folder()
	await resumeFolder({ dir: temp, name: 'claude-resume-a', sessionId: key.sessionId })
	setTimeout(() => void rm(join(temp, 'claude-resume-a'), { recursive: true, force: true }), 60)
	const startedAt = Date.now()
	expect(await removeResumeFoldersOnClose({ dir: temp, names: ['claude-resume-a'], ms: 5_000 })).toBe(0)
	expect(Date.now() - startedAt).toBeLessThan(1_000)
	expect(await removeResumeFoldersOnClose({ dir: temp, names: [], ms: 5_000 })).toBe(0)
})

