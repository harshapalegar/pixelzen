// Zen's memory, for ChatGPT. Claude Code has a memory system of its own, pointed at ~/.pixelzen/memory (session.ts).
// Codex has none: told only that it "has a memory", ChatGPT could neither save nor recall anything. It now gets the
// same folder through two tools, and the folder's index in its instructions, so both engines share one memory, in the
// format Settings → Memory lists (one Markdown file per memory, its name, description and type up front).
// One memory both engines get whole, with a tool of its own for each: the answer style (below).

import { tool } from '@anthropic-ai/claude-agent-sdk'
import { createHash } from 'node:crypto'
import { mkdir, readFile, rename } from 'node:fs/promises'
import { homedir } from 'node:os'
import { basename, join } from 'node:path'
import { z } from 'zod'
import { MEMORY_DIR } from './constants'
import { writeWhole } from './files'
import { cut } from './utils'

const INDEX = 'MEMORY.md'
export const MEMORY_TYPES = ['user', 'feedback', 'project', 'reference'] as const
/** The index sent with ChatGPT's instructions: enough for hundreds of one-line pointers. */
const INDEX_LIMIT = 8_000

/** One line, for frontmatter and the index. */
function oneLine({ text }: { text: string }): string {
	return text.replace(/\s+/g, ' ').trim()
}

/** "Prefers Chrome for work" → "prefers-chrome-for-work.md". */
export function memoryFileName({ name }: { name: string }): string {
	const latin = slug({ text: name.toLowerCase().normalize('NFKD').replace(/[^\w\s-]/g, '') })
	// \w is Latin only: a name in Hindi, Kannada or Chinese came out empty, so all of them were memory.md and each new
	// one overwrote the last. Their own letters make the file name; a name of symbols alone, a hash of it.
	const native = slug({ text: name.toLowerCase().normalize('NFC').replace(/[^\p{L}\p{M}\p{N}\s_-]/gu, '') })
	const file = latin !== '' ? `${latin}.md` : native !== '' ? `${native}.md` : ''
	// A memory named "Memory" was memory.md: on the Mac's case-insensitive disk, the index itself, which it overwrote.
	if (file !== '' && !isIndex({ file })) return file
	return `memory-${createHash('sha256').update(name).digest('hex').slice(0, 8)}.md`
}

/** MEMORY.md however it's spelled: memory.md is the same file on the Mac's case-insensitive disk. */
function isIndex({ file }: { file: string }): boolean {
	return file.toLowerCase() === INDEX.toLowerCase()
}

/** Words joined by dashes, at most 60 characters (whole characters: never half an emoji or a rare CJK one). */
function slug({ text }: { text: string }): string {
	return Array.from(text.trim().replace(/[\s_]+/g, '-').replace(/-+/g, '-'))
		.slice(0, 60)
		.join('')
		.replace(/-$/, '')
}

/** A file's text; empty when there's none. Any other failure is one: an index that can't be read isn't an empty one. */
async function textOf({ file }: { file: string }): Promise<string> {
	try {
		return await readFile(file, 'utf8')
	} catch (e) {
		if ((e as NodeJS.ErrnoException).code === 'ENOENT') return ''
		throw e
	}
}

/** One change at a time: two memories saved at once each wrote the index without the other's line. */
let changing: Promise<unknown> = Promise.resolve()
function inTurn<T>(change: () => Promise<T>): Promise<T> {
	const next = changing.then(change, change)
	changing = next.catch(() => {})
	return next
}

/** The name in a memory file's frontmatter, or null without one. */
function nameIn({ body }: { body: string }): string | null {
	const front = /^---\r?\n([\s\S]*?)\r?\n---/.exec(body)?.[1] ?? ''
	const name = /^name:[ \t]*(.+)$/m.exec(front)?.[1]?.trim()
	return name == null ? null : name.replace(/^(["'])(.*)\1$/, '$2')
}

/** Names that differ only in case, spacing or punctuation name one memory ("Prefers Chrome", prefers-chrome). */
function sameName({ a, b }: { a: string; b: string }): boolean {
	const plain = (name: string) =>
		name
			.normalize('NFKD')
			.toLowerCase()
			.replace(/\p{M}/gu, '')
			.replace(/[\s_\-–—'’‘"“”.,:;!?()]/g, '')
	return plain(a) === plain(b)
}

/**
 * The file for a memory of this name: its slug's, unless that one holds another memory ("C++ style" and "C style" are
 * both c-style.md), which it would have overwritten.
 */
async function fileFor({ dir, name }: { dir: string; name: string }): Promise<string> {
	const file = memoryFileName({ name })
	const there = nameIn({ body: await textOf({ file: join(dir, file) }) })
	if (there == null || sameName({ a: there, b: name })) return file
	return `${file.slice(0, -3)}-${createHash('sha256').update(oneLine({ text: name }).toLowerCase()).digest('hex').slice(0, 8)}.md`
}

/** Saves a memory (replacing one of the same name) and points to it from MEMORY.md. Returns its file name. */
export function saveMemory(memory: Memory): Promise<string> {
	return inTurn(() => save(memory))
}

type Memory = {
	dir?: string
	name: string
	description: string
	type: (typeof MEMORY_TYPES)[number]
	content: string
}

async function save({ dir = MEMORY_DIR, name, description, type, content }: Memory): Promise<string> {
	await mkdir(dir, { recursive: true })
	const index = await textOf({ file: join(dir, INDEX) })
	const file = await fileFor({ dir, name })
	const body = `---\nname: ${oneLine({ text: name })}\ndescription: ${oneLine({ text: description })}\ntype: ${type}\n---\n\n${content.trim()}\n`
	await writeWhole({ file: join(dir, file), text: body })
	const kept = index.split('\n').filter((line) => line.trim() !== '' && !line.includes(`](${file})`))
	const line = `- [${oneLine({ text: name })}](${file}) — ${oneLine({ text: description })}`
	await writeWhole({ file: join(dir, INDEX), text: [...kept, line].join('\n') + '\n' })
	return file
}

/**
 * Forgets a memory: its file goes to the Trash (as in Settings → Memory, so it can be put back) and its line leaves
 * MEMORY.md. Only a memory file in the folder, by name: never a path elsewhere, never the index.
 */
export function forgetMemory(memory: { dir?: string; file: string; trash?: string }): Promise<boolean> {
	return inTurn(() => forget(memory))
}

async function forget({
	dir = MEMORY_DIR,
	file,
	trash = join(homedir(), '.Trash'),
}: {
	dir?: string
	file: string
	trash?: string
}): Promise<boolean> {
	const name = basename(file.trim())
	if (name !== file.trim() || !name.endsWith('.md') || isIndex({ file: name })) return false
	const index = await textOf({ file: join(dir, INDEX) })
	try {
		await mkdir(trash, { recursive: true })
		await rename(join(dir, name), join(trash, `${name.slice(0, -3)} ${Date.now()}.md`))
	} catch {
		return false
	}
	const kept = index.split('\n').filter((line) => line.trim() !== '' && !line.includes(`](${name})`))
	await writeWhole({ file: join(dir, INDEX), text: kept.length > 0 ? kept.join('\n') + '\n' : '' })
	return true
}

/** What ChatGPT is told about its memory, with the index as it is now. */
export async function memoryPrompt({ dir = MEMORY_DIR }: { dir?: string } = {}): Promise<string> {
	const index = (await readFile(join(dir, INDEX), 'utf8').catch(() => '')).trim()
	const shown = cut({ text: index, max: INDEX_LIMIT })
	return `
# Your memory
You share a persistent memory with the user's other assistant, in \`${dir}\`: one Markdown file per memory, listed in
MEMORY.md.
- When the user asks you to remember something, or mentions a durable fact worth keeping (about them, their preferences,
  people, accounts, or how they like things done), save it with the remember tool. Saving under an existing name
  updates that memory.
- When they ask you to forget something, use the forget tool with the memory's file name from MEMORY.md.
- Read a memory's file (cat it) only when it's relevant to the request.
${shown ? `\nMEMORY.md now:\n${shown}\n` : '\nMEMORY.md is empty so far.\n'}`
}

/**
 * How the user wants answers ("shorter answers", "the yes or no first", "simpler words"; FOUNDATION-PLAN §11): one
 * memory, kept with the others so both engines share it and Settings → Memory lists it. Other memories are read when
 * they're relevant; this one applies to every reply, so it goes whole into the instructions of every conversation and
 * task (`answerStylePrompt`).
 */
export const ANSWER_STYLE = 'Answer style'
/** A few sentences. A longer style is cut, so it can't crowd the instructions. */
const ANSWER_STYLE_LIMIT = 1_000

/** The user's answer style, without its frontmatter; empty when there's none or it can't be read. */
export async function answerStyle({ dir = MEMORY_DIR }: { dir?: string } = {}): Promise<string> {
	try {
		const body = await textOf({ file: join(dir, await fileFor({ dir, name: ANSWER_STYLE })) })
		return body.replace(/^---\r?\n[\s\S]*?\r?\n---[ \t]*(\r?\n|$)/, '').trim()
	} catch {
		return ''
	}
}

/**
 * Keeps the answer style: the whole of it, as it should be from now on. An empty one goes back to Zen's usual style
 * (the memory goes to the Trash, as forget does). Returns what the engine is told.
 */
export async function saveAnswerStyle({
	dir = MEMORY_DIR,
	style,
	trash,
}: {
	dir?: string
	style: string
	trash?: string
}): Promise<string> {
	const text = style.trim()
	if (text === '') {
		const file = await fileFor({ dir, name: ANSWER_STYLE })
		return (await forgetMemory({ dir, file, trash }))
			? 'Done: back to the usual style.'
			: 'There was no answer style saved: the usual style it is.'
	}
	const description = `How the user wants every answer: ${cut({ text: oneLine({ text }), max: 90 })}`
	await saveMemory({ dir, name: ANSWER_STYLE, description, type: 'feedback', content: text })
	return 'Saved: every answer follows it from now on, with either engine.'
}

/**
 * Sent after Zen's instructions to both engines, in every conversation and task: how to keep the answer style, and
 * the style itself when there is one, ahead of the rules on length and wording it changes. A style saved during a
 * conversation is in it already (the user asked for it); the instructions carry it from the next one on.
 */
export async function answerStylePrompt({ dir = MEMORY_DIR }: { dir?: string } = {}): Promise<string> {
	const style = cut({ text: await answerStyle({ dir }), max: ANSWER_STYLE_LIMIT })
	return `
# How the user wants answers
When the user tells you how they want your answers from now on (shorter or fuller, simpler words, the yes or no first,
another tone), save it with the answer_style tool, then answer that way. Save the whole style as it should be from then
on: what still holds, with the change. To go back to your usual style, save it empty. A request about one answer ("say
that more simply") is for that answer alone. Keep the style only with that tool, never as a memory of your own.
${style === '' ? '' : `\nThe user's answer style, which comes before the rules above on how long replies are and how they're worded:\n${style}\n`}`
}

/** Saves the answer style, for both engines (ChatGPT's in `memoryTools`, Claude's on Zen's MCP server, screen.ts). */
export const answerStyleTool = tool(
	'answer_style',
	'Save how the user wants every answer from now on (shared with the other engine, and sent with every ' +
		'conversation): the whole style as it should be, what still holds with the change. Empty goes back to the usual ' +
		'style.',
	{
		style: z
			.string()
			.describe('A sentence or a few, e.g. "Short answers, one sentence. The yes or no first." Empty: the usual.'),
	},
	async ({ style }) => ({ content: [{ type: 'text' as const, text: await saveAnswerStyle({ style }) }] }),
)

export const memoryTools = [
	tool(
		'remember',
		'Save something to remember across conversations (shared with the other engine). Saving under an existing name ' +
			'replaces that memory.',
		{
			name: z.string().min(1).describe('A short title, e.g. "Prefers Chrome"'),
			description: z.string().min(1).describe('One line: what it is and when it matters'),
			type: z.enum(MEMORY_TYPES).describe('user: about them; feedback: how they like things done; project; reference'),
			content: z.string().min(1).describe('The memory itself, in a sentence or a few'),
		},
		async (args) => {
			const file = await saveMemory(args)
			return { content: [{ type: 'text' as const, text: `Saved as ${file}.` }] }
		},
	),
	tool(
		'forget',
		'Forget a saved memory, by its file name from MEMORY.md. It goes to the Trash.',
		{ file: z.string().min(1).describe('The file name, e.g. "prefers-chrome.md"') },
		async ({ file }) => {
			const isForgotten = await forgetMemory({ file })
			return {
				content: [{ type: 'text' as const, text: isForgotten ? `Forgot ${file}.` : `There's no memory called ${file}.` }],
				isError: !isForgotten,
			}
		},
	),
	answerStyleTool,
]
