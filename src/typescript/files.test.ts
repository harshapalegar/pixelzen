import { afterEach, expect, test } from 'bun:test'
import { chmod, lstat, mkdtemp, readdir, readFile, rm, stat, symlink, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { appendLines, writeWhole } from './files'

const folders: string[] = []
async function folder() {
	const dir = await mkdtemp(join(tmpdir(), 'zen-files-'))
	folders.push(dir)
	return dir
}
afterEach(async () => {
	for (const dir of folders.splice(0)) {
		await chmod(dir, 0o700).catch(() => {})
		await rm(dir, { recursive: true, force: true })
	}
})

test('a whole file is written, private when new, its permissions kept when not', async () => {
	const dir = await folder()
	const file = join(dir, 'index.md')
	await writeWhole({ file, text: 'one' })
	if (process.platform !== 'win32') expect((await stat(file)).mode & 0o777).toBe(0o600)
	if (process.platform !== 'win32') await chmod(file, 0o644)
	await writeWhole({ file, text: 'two' })
	expect(await readFile(file, 'utf8')).toBe('two')
	if (process.platform !== 'win32') expect((await stat(file)).mode & 0o777).toBe(0o644)
	expect(await readdir(dir)).toEqual(['index.md'])
})

test.skipIf(process.platform === 'win32')("a file in a read-only folder keeps its contents (requires POSIX directory modes)", async () => {
	const dir = await folder()
	const file = join(dir, 'index.md')
	await writeWhole({ file, text: 'everything Zen remembers' })
	await chmod(dir, 0o500)
	await expect(writeWhole({ file, text: 'one line' })).rejects.toThrow()
	await chmod(dir, 0o700)
	expect(await readFile(file, 'utf8')).toBe('everything Zen remembers')
	expect(await readdir(dir)).toEqual(['index.md'])
})

test('a link to a file kept elsewhere stays a link', async () => {
	const dir = await folder()
	const real = join(await folder(), 'kept.md')
	await writeFile(real, 'old')
	await symlink(real, join(dir, 'MEMORY.md'))
	await writeWhole({ file: join(dir, 'MEMORY.md'), text: 'new' })
	expect((await lstat(join(dir, 'MEMORY.md'))).isSymbolicLink()).toBe(true)
	expect(await readFile(real, 'utf8')).toBe('new')
})

test('two writes at once leave one of them whole', async () => {
	const file = join(await folder(), 'session_id')
	const texts = Array.from({ length: 20 }, (_, i) => String(i).repeat(2000))
	await Promise.all(texts.map((text) => writeWhole({ file, text })))
	expect(texts).toContain(await readFile(file, 'utf8'))
})

test('each line starts on its own, also after one cut short', async () => {
	const file = join(await folder(), 'threads.jsonl')
	await appendLines({ file, lines: [{ id: 1 }, { id: 2 }] })
	expect(await readFile(file, 'utf8')).toBe('{"id":1}\n{"id":2}\n')
	if (process.platform !== 'win32') expect((await stat(file)).mode & 0o777).toBe(0o600)
	await writeFile(file, '{"id":1}\n{"id":2,"te')
	await appendLines({ file, lines: [{ id: 3 }] })
	await appendLines({ file, lines: [{ id: 4 }] })
	expect(await readFile(file, 'utf8')).toBe('{"id":1}\n{"id":2,"te\n{"id":3}\n{"id":4}\n')
})
