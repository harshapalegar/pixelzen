import { afterAll, describe, expect, test } from 'bun:test'
import { chmod, mkdir, mkdtemp, readdir, readFile, rename, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import {
	answerStyle,
	answerStylePrompt,
	forgetMemory,
	homeTrash,
	recycleCommand,
	memoryFileName,
	memoryPrompt,
	memoryTools,
	saveAnswerStyle,
	saveMemory,
} from './memory'

const made: string[] = []

async function folders() {
	const root = await mkdtemp(join(tmpdir(), 'zen-memory-'))
	made.push(root)
	return { dir: join(root, 'memory'), trash: join(root, 'Trash') }
}

afterAll(async () => {
	for (const root of made) await rm(root, { recursive: true, force: true })
})

describe('memory for ChatGPT', () => {
	test('file names are short slugs', () => {
		expect(memoryFileName({ name: 'Prefers Chrome for work' })).toBe('prefers-chrome-for-work.md')
		expect(memoryFileName({ name: "Mom's birthday: 9 March!" })).toBe('moms-birthday-9-march.md')
		expect(memoryFileName({ name: 'Café plans' })).toBe('cafe-plans.md') // accents go, as before
		expect(memoryFileName({ name: '???' })).toMatch(/^memory-[0-9a-f]{8}\.md$/)
		expect(memoryFileName({ name: 'x'.repeat(200) }).length).toBeLessThanOrEqual(63)
	})

	test('names in other scripts keep their own file each', async () => {
		const names = ['माँ का जन्मदिन', 'ಅಮ್ಮನ ಹುಟ್ಟುಹಬ್ಬ', '妈妈的生日', '!!!', '???']
		const files = names.map((name) => memoryFileName({ name }))
		expect(new Set(files).size).toBe(names.length)
		expect(files[2]).toBe('妈妈的生日.md')
		expect(memoryFileName({ name: '😀'.repeat(70) })).toMatch(/^memory-/) // no letters: a hash, never half an emoji
		const dir = await mkdtemp(join(tmpdir(), 'zen-memory-scripts-'))
		try {
			for (const name of names) await saveMemory({ dir, name, description: name, type: 'user', content: name })
			const index = await readFile(join(dir, 'MEMORY.md'), 'utf8')
			for (const name of names) expect(index).toContain(`[${name}]`)
		} finally {
			await rm(dir, { recursive: true, force: true })
		}
	})

	test('saving writes the file Settings lists, and a line in MEMORY.md', async () => {
		const { dir } = await folders()
		const file = await saveMemory({
			dir,
			name: 'Prefers Chrome',
			description: 'Opens links in Chrome, not Safari',
			type: 'feedback',
			content: 'The user wants web pages opened in Google Chrome.',
		})
		expect(file).toBe('prefers-chrome.md')
		const body = await readFile(join(dir, file), 'utf8')
		// The fields Settings → Memory reads (settings-model.swift readMemories).
		expect(body).toMatch(/^---\nname: Prefers Chrome\ndescription: Opens links in Chrome, not Safari\ntype: feedback\n---\n/)
		expect(body).toContain('opened in Google Chrome.')
		expect(await readFile(join(dir, 'MEMORY.md'), 'utf8')).toBe(
			'- [Prefers Chrome](prefers-chrome.md) — Opens links in Chrome, not Safari\n',
		)
	})

	test('saving under the same name replaces the memory, with one index line', async () => {
		const { dir } = await folders()
		await saveMemory({ dir, name: 'Coffee', description: 'Takes it black', type: 'user', content: 'Black coffee.' })
		await saveMemory({ dir, name: 'Coffee', description: 'Oat flat white now', type: 'user', content: 'Oat flat white.' })
		expect(await readFile(join(dir, 'coffee.md'), 'utf8')).toContain('Oat flat white.')
		const index = await readFile(join(dir, 'MEMORY.md'), 'utf8')
		expect(index.match(/coffee\.md/g)?.length).toBe(1)
		expect(index).toContain('Oat flat white now')
	})

	// "C++ style" and "C style" are both c-style.md: the second overwrote the first, which was gone for good.
	test('a memory never overwrites another that only shares its file name', async () => {
		const { dir } = await folders()
		const names = ['C style', 'C++ style', 'C# style', 'Ravi', 'Ravi ರವಿ']
		const files: string[] = []
		for (const name of names) files.push(await saveMemory({ dir, name, description: name, type: 'user', content: `About ${name}.` }))
		expect(new Set(files).size).toBe(names.length)
		expect(files[0]).toBe('c-style.md')
		for (const [i, name] of names.entries()) expect(await readFile(join(dir, files[i]!), 'utf8')).toContain(`About ${name}.`)
		// Each is still replaced under its own name, and once only in the index.
		expect(await saveMemory({ dir, name: 'C++ style', description: 'new', type: 'user', content: 'Newer.' })).toBe(files[1]!)
		expect(await readFile(join(dir, 'c-style.md'), 'utf8')).toContain('About C style.')
		const index = (await readFile(join(dir, 'MEMORY.md'), 'utf8')).trim().split('\n')
		expect(index.length).toBe(names.length)
	})

	test('a name written another way is the same memory, as Claude writes it or ChatGPT', async () => {
		const { dir } = await folders()
		await mkdir(dir, { recursive: true })
		for (const front of ['name: prefers-chrome', 'name: "Prefers Chrome"', 'description: no name at all', 'name: prefers chrome!']) {
			await writeFile(join(dir, 'prefers-chrome.md'), `---\n${front}\n---\n\nOld.\n`)
			expect(await saveMemory({ dir, name: 'Prefers Chrome', description: 'd', type: 'user', content: front })).toBe('prefers-chrome.md')
			expect(await readFile(join(dir, 'prefers-chrome.md'), 'utf8')).toContain(`\n${front}\n`)
		}
	})

	test('memories saved at once all stay in the index', async () => {
		const { dir } = await folders()
		const names = Array.from({ length: 12 }, (_, i) => `Fact ${i}`)
		await Promise.all(names.map((name) => saveMemory({ dir, name, description: name, type: 'user', content: name })))
		const index = await readFile(join(dir, 'MEMORY.md'), 'utf8')
		for (const name of names) expect(index).toContain(`[${name}]`)
	})

	// The index counted as empty when it couldn't be read, and was written back with one line in it.
	test("an index that can't be read or written is left as it is", async () => {
		const { dir, trash } = await folders()
		await saveMemory({ dir, name: 'One', description: 'first', type: 'user', content: '1' })
		const index = join(dir, 'MEMORY.md')
		const before = await readFile(index, 'utf8')
		const hidden = index + '.saved'
		if (process.platform === 'win32') {
			await rename(index, hidden)
			await mkdir(index)
		} else await chmod(index, 0o000)
		try {
			await expect(saveMemory({ dir, name: 'Two', description: 'second', type: 'user', content: '2' })).rejects.toThrow()
			await expect(forgetMemory({ platform: 'mac', dir, file: 'one.md', trash })).rejects.toThrow()
		} finally {
			if (process.platform === 'win32') {
				await rm(index, { recursive: true })
				await rename(hidden, index)
			} else await chmod(index, 0o600)
		}
		expect(await readFile(index, 'utf8')).toBe(before)
		expect(await readdir(dir)).toEqual(expect.arrayContaining(['one.md']))
		// The next one isn't held up by the one that failed.
		expect(await saveMemory({ dir, name: 'Two', description: 'second', type: 'user', content: '2' })).toBe('two.md')
	})

	test('a description over several lines stays on one', async () => {
		const { dir } = await folders()
		await saveMemory({ dir, name: 'Team', description: 'Priya leads\ndesign', type: 'reference', content: 'x' })
		expect(await readFile(join(dir, 'team.md'), 'utf8')).toContain('description: Priya leads design\n')
	})

	// The Mac's disk ignores case: memory.md is MEMORY.md. A memory named "Memory" overwrote the index (the others
	// dropped out of what Zen reads), and forgetting "memory.md" put the whole index in the Trash.
	test('no memory is ever the index, however it is spelled', async () => {
		for (const name of ['Memory', 'MEMORY', 'memory', ' Memory! ']) {
			expect(memoryFileName({ name })).toMatch(/^memory-[0-9a-f]{8}\.md$/)
		}
		const { dir, trash } = await folders()
		await saveMemory({ dir, name: 'Coffee', description: 'Takes it black', type: 'user', content: 'Black.' })
		const file = await saveMemory({ dir, name: 'Memory', description: 'Likes reminders', type: 'user', content: 'x' })
		const index = await readFile(join(dir, 'MEMORY.md'), 'utf8')
		expect(index).toBe(`- [Coffee](coffee.md) — Takes it black\n- [Memory](${file}) — Likes reminders\n`)
		for (const spelling of ['memory.md', 'Memory.md', 'MEMORY.md']) {
			expect(await forgetMemory({ platform: 'mac', dir, file: spelling, trash })).toBe(false)
		}
		expect(await readFile(join(dir, 'MEMORY.md'), 'utf8')).toBe(index)
	})

	test('forgetting moves the file to the Trash and drops its index line', async () => {
		const { dir, trash } = await folders()
		await saveMemory({ dir, name: 'One', description: 'first', type: 'user', content: '1' })
		await saveMemory({ dir, name: 'Two', description: 'second', type: 'user', content: '2' })
		expect(await forgetMemory({ platform: 'mac', dir, file: 'one.md', trash })).toBe(true)
		expect(await readdir(dir)).toEqual(expect.not.arrayContaining(['one.md']))
		expect((await readdir(trash)).some((f) => f.startsWith('one '))).toBe(true)
		expect(await readFile(join(dir, 'MEMORY.md'), 'utf8')).toBe('- [Two](two.md) — second\n')
	})

	test('forget never leaves the folder or touches the index', async () => {
		const { dir, trash } = await folders()
		await saveMemory({ dir, name: 'Keep', description: 'stays', type: 'user', content: 'k' })
		for (const file of ['../memory/keep.md', '/etc/hosts', 'MEMORY.md', 'keep.txt', 'missing.md', '']) {
			expect(await forgetMemory({ platform: 'mac', dir, file, trash })).toBe(false)
		}
		expect(await readdir(dir)).toEqual(expect.arrayContaining(['keep.md', 'MEMORY.md']))
	})

	test('the prompt names the folder and carries the index', async () => {
		const { dir } = await folders()
		expect(await memoryPrompt({ dir })).toContain('MEMORY.md is empty so far.')
		await saveMemory({ dir, name: 'Prefers Chrome', description: 'Chrome, not Safari', type: 'feedback', content: 'x' })
		const prompt = await memoryPrompt({ dir })
		expect(prompt).toContain(dir)
		expect(prompt).toContain('- [Prefers Chrome](prefers-chrome.md) — Chrome, not Safari')
	})

	test('the tools are named for ChatGPT and accept what the prompt describes', () => {
		expect(memoryTools.map((t) => t.name)).toEqual(['remember', 'forget', 'answer_style'])
	})
})

describe('the answer style, for both engines', () => {
	test('kept as one memory both engines share, listed like the others', async () => {
		const { dir } = await folders()
		expect(await answerStyle({ dir })).toBe('')
		expect(await saveAnswerStyle({ dir, style: ' Short answers, one sentence. The yes or no first. ' })).toStartWith(
			'Saved',
		)
		expect(await answerStyle({ dir })).toBe('Short answers, one sentence. The yes or no first.')
		const body = await readFile(join(dir, 'answer-style.md'), 'utf8')
		expect(body).toContain('name: Answer style\n')
		expect(body).toContain('type: feedback\n')
		expect(await readFile(join(dir, 'MEMORY.md'), 'utf8')).toBe(
			'- [Answer style](answer-style.md) — How the user wants every answer: Short answers, one sentence. The yes or ' +
				'no first.\n',
		)
	})

	test('saved again, the whole style is replaced, and other memories stay', async () => {
		const { dir } = await folders()
		await saveMemory({ dir, name: 'Prefers Chrome', description: 'Chrome', type: 'user', content: 'x' })
		await saveAnswerStyle({ dir, style: 'Short answers.' })
		await saveAnswerStyle({ dir, style: 'Short answers. Simpler words.' })
		expect(await answerStyle({ dir })).toBe('Short answers. Simpler words.')
		const index = await readFile(join(dir, 'MEMORY.md'), 'utf8')
		expect(index.match(/answer-style\.md/g)?.length).toBe(1)
		expect(index).toContain('(prefers-chrome.md)')
	})

	test('empty goes back to the usual style, and the memory goes to the Trash', async () => {
		const { dir, trash } = await folders()
		expect(await saveAnswerStyle({ platform: 'mac', dir, style: '', trash })).toStartWith('There was no answer style saved')
		await saveAnswerStyle({ dir, style: 'Short answers.' })
		expect(await saveAnswerStyle({ platform: 'mac', dir, style: '  ', trash })).toBe('Done: back to the usual style.')
		expect(await answerStyle({ dir })).toBe('')
		expect(await readFile(join(dir, 'MEMORY.md'), 'utf8')).not.toContain('answer-style.md')
		expect((await readdir(trash)).some((file) => file.startsWith('answer-style '))).toBe(true)
	})

	test("remembered by name with ChatGPT's remember, it is the same memory", async () => {
		const { dir } = await folders()
		await saveMemory({ dir, name: 'answer style', description: 'x', type: 'feedback', content: 'Yes or no first.' })
		expect(await answerStyle({ dir })).toBe('Yes or no first.')
	})

	test('another memory whose name makes the same file name keeps it', async () => {
		const { dir } = await folders()
		await saveMemory({ dir, name: 'Answer & style', description: 'x', type: 'project', content: 'Not a style.' })
		await saveAnswerStyle({ dir, style: 'Short answers.' })
		expect(await answerStyle({ dir })).toBe('Short answers.')
		expect(await readFile(join(dir, 'answer-style.md'), 'utf8')).toContain('Not a style.')
	})

	test('a file written by hand, without the header, reads too', async () => {
		const { dir } = await folders()
		await mkdir(dir, { recursive: true })
		await writeFile(join(dir, 'answer-style.md'), 'Plain words, no jargon.\n')
		expect(await answerStyle({ dir })).toBe('Plain words, no jargon.')
	})

	test('the instructions say how to keep it, and carry it when there is one', async () => {
		const { dir } = await folders()
		const without = await answerStylePrompt({ dir })
		expect(without).toContain('save it with the answer_style tool')
		expect(without).toContain('is for that answer alone')
		expect(without).not.toContain("The user's answer style")
		await saveAnswerStyle({ dir, style: 'The yes or no first, then one reason.' })
		const prompt = await answerStylePrompt({ dir })
		expect(prompt).toContain("The user's answer style, which comes before the rules above on how long replies are")
		expect(prompt.trimEnd()).toEndWith('The yes or no first, then one reason.')
		// A style far too long is cut, so it can't crowd the instructions.
		await saveAnswerStyle({ dir, style: 'Shorter. '.repeat(500) })
		const long = await answerStylePrompt({ dir })
		expect(long.length).toBeLessThan(without.length + 1_200)
		expect(long.trimEnd()).toEndWith('…')
	})
})

test('Linux trash records the escaped original path and local deletion date', async () => {
	const { dir, trash } = await folders()
	expect(homeTrash({ data: dir })).toBe(join(dir, 'Trash'))
	expect(homeTrash({ data: 'relative', home: dir })).toBe(join(dir, '.local', 'share', 'Trash'))
	await mkdir(dir)
	const file = 'café #1 [draft] %.md'
	await writeFile(join(dir, file), 'kept')
	await writeFile(join(dir, 'MEMORY.md'), `- [Draft](${file})\r\n- [Other](other.md)\r\n`)
	expect(await forgetMemory({ platform: 'linux', dir, file, trash })).toBe(true)
	const [name] = await readdir(join(trash, 'files'))
	expect(await readFile(join(trash, 'files', name!), 'utf8')).toBe('kept')
	const record = await readFile(join(trash, 'info', name + '.trashinfo'), 'utf8')
	expect(record).toMatch(/^\[Trash Info\]\nPath=.*caf%C3%A9%20%231%20%5Bdraft%5D%20%25.md\nDeletionDate=\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\n$/)
	expect(decodeURIComponent(record.split('\n')[1]!.slice(5))).toBe(join(dir, file))
	expect(await readFile(join(dir, 'MEMORY.md'), 'utf8')).toBe('- [Other](other.md)\n')
})

test('Linux leaves the memory and index when the trash is unavailable', async () => {
	const { dir, trash } = await folders()
	await writeFile(trash, 'blocked')
	const file = await saveMemory({ dir, name: 'One', description: 'first', type: 'user', content: '1' })
	const before = await readFile(join(dir, 'MEMORY.md'), 'utf8')
	expect(await forgetMemory({ platform: 'linux', dir, file, trash })).toBe(false)
	expect(await readFile(join(dir, 'MEMORY.md'), 'utf8')).toBe(before)
	expect(await readFile(join(dir, file), 'utf8')).toContain('first')
})

test('Windows uses literal Recycle Bin paths and avoids reserved device names', async () => {
	const path = String.raw`C:\Users\café\O'Brien $() [1].md`
	const { cmd, env } = recycleCommand({ path })
	expect(cmd).toEqual(recycleCommand({ path: 'different.md' }).cmd)
	expect(cmd.at(-1)).toContain("DeleteFile($env:ZEN_RECYCLE_FILE, 'OnlyErrorDialogs', 'SendToRecycleBin')")
	expect(env.ZEN_RECYCLE_FILE).toBe(path)
	expect(memoryFileName({ platform: 'windows', name: 'CON' })).toMatch(/^memory-/)
	expect(memoryFileName({ platform: 'linux', name: 'CON' })).toBe('con.md')
	const { dir } = await folders()
	for (const file of ['..\\other.md', 'C:other.md', 'MEMORY.md', 'missing.md']) {
		expect(await forgetMemory({ platform: 'windows', dir, file })).toBe(false)
	}
})
