/** Compile-time proof that every case of a union is handled. */
export function exhaustiveGuard(arg: never): never {
	throw new Error(`Unhandled case: ${JSON.stringify(arg)}`)
}

/** What a message calls itself. The argument is whatever a switch over the known kinds had left: `never`, until it isn't. */
export function kindOf({ message }: { message: never }): string {
	return String((message as { type?: unknown } | null | undefined)?.type)
}

/**
 * `text` in at most `max` characters, ending in "…" if there was more of it. Never half an emoji: JSON with half a
 * character in it is refused, by the app (it dropped the whole message: a confirm card never came up) and by the
 * engines' APIs (every request of a conversation that has it fails from then on).
 */
export function cut({ text, max }: { text: string; max: number }): string {
	if (text.length <= max) return text
	return text.slice(0, max - 1).replace(/[\ud800-\udbff]$/, '') + '…'
}

/**
 * Without blank lines. A note sent ahead of a request is one paragraph, which is how it's told from what the user said:
 * a task's result with a blank line in it was shown in the Zen window as something they'd said, and named the thread.
 */
export function oneParagraph({ text }: { text: string }): string {
	return text.replace(/\s*\n\s*\n\s*/g, '\n').trim()
}

/** Run a command and return its trimmed stdout. */
export async function sh({ cmd }: { cmd: string[] }): Promise<string> {
	const p = Bun.spawn(cmd, { stdout: 'pipe', stderr: 'ignore' })
	const out = await new Response(p.stdout).text()
	await p.exited
	return out.trim()
}
