// Zen's own files, written so that a crash or a full disk can't take what they held.

import { appendFile, open, realpath, rename, rm, stat, writeFile } from 'node:fs/promises'

let temporaries = 0

/**
 * Writes a whole file, or leaves it as it was. Writing in place empties the file first: on a full disk that lost the
 * index of everything Zen remembers, and left half a JSON file every ChatGPT request then failed on.
 */
export async function writeWhole({ file, text }: { file: string; text: string }) {
	const target = await realpath(file).catch(() => file) // a link (dotfiles) stays a link
	const mode = ((await stat(target).catch(() => null))?.mode ?? 0o600) & 0o777
	const temporary = `${target}.${process.pid}-${(temporaries += 1)}.tmp`
	try {
		await writeFile(temporary, text, { mode })
		await replace({ temporary, target })
	} catch (e) {
		await rm(temporary, { force: true }).catch(() => {})
		throw e
	}
}

/**
 * Windows refuses to replace a file while another write is replacing it, or while a virus scanner or the search indexer
 * has it open, for a moment (EPERM, EACCES, EBUSY). Try again for about a second, as other tools do. Elsewhere a rename
 * either works or won't.
 */
async function replace({ temporary, target }: { temporary: string; target: string }) {
	for (let wait = 10; ; wait *= 2) {
		try {
			return await rename(temporary, target)
		} catch (e) {
			const code = (e as NodeJS.ErrnoException).code ?? ''
			if (process.platform !== 'win32' || !['EPERM', 'EACCES', 'EBUSY'].includes(code) || wait > 640) throw e
			await new Promise((done) => setTimeout(done, wait))
		}
	}
}

/**
 * Adds JSON lines to a file, each on a line of its own. After one cut short (a crash, a full disk) the next used to run
 * on from it, so both were lost: a conversation is resumed along the chain of its lines, and it broke there.
 */
export async function appendLines({ file, lines }: { file: string; lines: unknown[] }) {
	const text = lines.map((line) => JSON.stringify(line) + '\n').join('')
	await appendFile(file, ((await endsMidLine({ file })) ? '\n' : '') + text, { mode: 0o600 })
}

async function endsMidLine({ file }: { file: string }): Promise<boolean> {
	const handle = await open(file, 'r').catch(() => null)
	if (handle == null) return false // not there yet
	try {
		const { size } = await handle.stat()
		if (size === 0) return false
		const last = Buffer.alloc(1)
		await handle.read(last, 0, 1, size - 1)
		return last[0] !== 0x0a
	} finally {
		await handle.close()
	}
}
