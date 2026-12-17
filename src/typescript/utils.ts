import { existsSync, readFileSync, statSync } from 'node:fs'
import { homedir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { PLATFORM, type Platform } from './platform'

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

export function userHome(platform: Platform = PLATFORM, env = process.env) {
	return (platform === 'windows' && env.USERPROFILE) || homedir()
}

function isFile(path: string) {
	try {
		return statSync(path).isFile()
	} catch {
		// PATH can include inaccessible shares or paths that are too long.
		return false
	}
}

/** An npm shim names its entry point relative to its own folder. Never run the shim in a shell. */
export function npmEntry({ shim }: { shim: string }): string | null {
	const dir = dirname(shim)
	try {
		const body = readFileSync(shim, 'utf8')
		// npm's cmd-shim uses %dp0%, %~dp0 or $basedir, with either kind of slash.
		for (const match of body.matchAll(/(?:%dp0%|%~dp0|\$basedir)[\\/]*([^"\r\n]+?\.(?:[cm]?js|exe))(?=["'\s]|$)/gi)) {
			const file = resolve(dir, match[1]!.replaceAll('\\', '/'))
			if (!/[\\/]node\.exe$/i.test(file) && isFile(file)) return file
		}
	} catch {
		// Unknown or unreadable shim: never pass it to CreateProcess.
	}
	return null
}

export function enginePath({
	name, override, platform = PLATFORM, env = process.env,
}: { name: 'claude' | 'codex'; override?: string; platform?: Platform; env?: NodeJS.ProcessEnv }): string | null {
	const home = userHome(platform, env)
	const specified = override?.replace(/^~[\\/]/, () => home + '/')
	if (platform !== 'windows') {
		const path = platform === 'linux' ? [env.PATH, join(home, '.local', 'bin')].filter(Boolean).join(':') : env.PATH
		return specified ?? Bun.which(name, { PATH: path })
	}
	const npm = env.APPDATA && join(env.APPDATA, 'npm')
	const path = env.PATH ?? ''
	const paths = [...path.split(path.startsWith('/') && !path.includes(';') ? ':' : ';'), join(home, '.local', 'bin'), npm]
	const candidates = specified && /[\\/]/.test(specified)
		? [specified]
		: paths.filter((dir): dir is string => !!dir).map((dir) => join(dir.replace(/^"|"$/g, ''), specified || name))
	for (const base of candidates) {
		const suffixes = /\.(exe|cmd|ps1|[cm]?js|ts)$/i.test(base) ? [''] : ['.exe', '.cmd', '.ps1']
		for (const ext of suffixes) {
			const path = base + ext
			if (!isFile(path)) continue
			if (!/\.(cmd|ps1)$/i.test(path)) return path
			const entry = npmEntry({ shim: path })
			if (entry != null) return entry
		}
	}
	if (specified && !/\.(cmd|ps1)$/i.test(specified)) return specified
	return null
}

/** Script paths stay one argument. The SDK and Codex both get the same executable and argument list. */
export function engineCommand({ path, platform = PLATFORM }: { path: string; platform?: Platform }): [string, ...string[]] {
	if (/\.ts$/i.test(path)) return [Bun.which('bun') ?? 'bun', path]
	// The Mac runs whatever the app found, as it always has: a script there starts by its own first line.
	if (platform === 'mac') return [path]
	if (!/\.[cm]?js$/i.test(path)) return [path]
	const local = join(dirname(path), 'node.exe')
	const runtime = platform === 'windows' && existsSync(local) ? local : Bun.which('node') ?? 'node'
	return [runtime, path]
}

/** The sign-in URL is data, even when it contains quotes or shell metacharacters. */
export function openCommand({ url, platform = PLATFORM }: { url: string; platform?: Platform }) {
	if (platform === 'windows') {
		return {
			cmd: ['powershell.exe', '-NoProfile', '-NonInteractive', '-Command', 'Start-Process -FilePath $env:ZEN_OPEN_URL'],
			env: { ...process.env, ZEN_OPEN_URL: url },
		}
	}
	return { cmd: [platform === 'linux' ? 'xdg-open' : 'open', url] }
}

/** Run a command and return its trimmed stdout. */
export async function sh({ cmd }: { cmd: string[] }): Promise<string> {
	const command = cmd[0] === 'open' && cmd[1] != null ? openCommand({ url: cmd[1] }) : { cmd }
	const p = Bun.spawn({ ...command, stdout: 'pipe', stderr: 'ignore' })
	const out = await new Response(p.stdout).text()
	if (await p.exited !== 0) throw new Error(`${command.cmd[0]} failed`)
	return out.trim()
}
