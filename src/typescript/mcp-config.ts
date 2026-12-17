// The user's own MCP servers, from ~/.pixelzen/mcp.json.
//
// The file uses the format Claude Code, Claude Desktop and Cursor share, so configs can be pasted
// in as they are:
//
//   { "mcpServers": { "github": { "command": "npx", "args": ["-y", "@modelcontextprotocol/server-github"],
//                                 "env": { "GITHUB_TOKEN": "…" } },
//                     "linear": { "type": "http", "url": "https://mcp.linear.app/mcp" } } }
//
// Each server is checked on its own, so one bad entry doesn't take the others down. `"disabled": true`
// keeps an entry without loading it. Servers added with `claude mcp add` load as well, through
// Claude Code's own settings.

import type { McpServerConfig } from '@anthropic-ai/claude-agent-sdk'
import { statSync, watch } from 'node:fs'
import { readFile } from 'node:fs/promises'
import { basename, join, win32 } from 'node:path'
import { z } from 'zod'
import { ZEN_DIR, MCP_FILE, RESERVED_MCP_NAMES } from './constants'
import { PLATFORM, type Platform } from './platform'
import { log } from './protocol'

const common = {
	timeout: z.number().optional(),
	alwaysLoad: z.boolean().optional(),
	disabled: z.boolean().optional(),
}

const Stdio = z.object({
	type: z.literal('stdio').optional(),
	command: z.string().min(1, 'needs a command'),
	args: z.array(z.string()).optional(),
	env: z.record(z.string(), z.string()).optional(),
	...common,
})

const Remote = z.object({
	// "streamable-http" is what some clients call http; a url with no type is http too.
	type: z.enum(['http', 'sse', 'streamable-http']).optional(),
	url: z.url('needs a valid url'),
	headers: z.record(z.string(), z.string()).optional(),
	...common,
})

const NAME = /^[A-Za-z0-9_-]{1,64}$/

export type CustomServers = {
	servers: Record<string, McpServerConfig>
	/** Entries that couldn't be used, with why: shown in Settings. */
	problems: { name: string; error: string }[]
}

function toConfig(entry: z.infer<typeof Stdio> | z.infer<typeof Remote>): McpServerConfig {
	if ('command' in entry) {
		const { disabled: _, type: __, ...rest } = entry
		return { type: 'stdio', ...rest }
	}
	const { disabled: _, type, ...rest } = entry
	return type === 'sse' ? { type: 'sse', ...rest } : { type: 'http', ...rest }
}

export async function loadCustomServers(): Promise<CustomServers> {
	const result: CustomServers = { servers: {}, problems: [] }
	let raw: string
	try {
		raw = await readFile(MCP_FILE, 'utf8')
	} catch {
		return result // no file: no custom servers
	}
	let parsed: unknown
	try {
		parsed = JSON.parse(raw.replace(/^\uFEFF/, ''))
	} catch (e) {
		result.problems.push({ name: 'mcp.json', error: `isn't valid JSON: ${(e as Error).message}` })
		return result
	}
	const entries = (parsed as { mcpServers?: unknown })?.mcpServers
	if (entries == null || typeof entries !== 'object' || Array.isArray(entries)) {
		result.problems.push({ name: 'mcp.json', error: 'needs a top-level "mcpServers" object' })
		return result
	}
	for (const [name, value] of Object.entries(entries)) {
		if (!NAME.test(name)) {
			result.problems.push({ name, error: 'names can only use letters, digits, - and _' })
			continue
		}
		if (RESERVED_MCP_NAMES.includes(name)) {
			result.problems.push({ name, error: 'this name is used by Zen itself; pick another' })
			continue
		}
		const isRemote = typeof value === 'object' && value != null && 'url' in value
		const entry = (isRemote ? Remote : Stdio).safeParse(value)
		if (!entry.success) {
			result.problems.push({ name, error: entry.error.issues.map((i) => i.message).join('; ') })
			continue
		}
		if (entry.data.disabled === true) continue
		result.servers[name] = toConfig(entry.data)
	}
	return result
}

export function isConfigEvent({ file, platform = PLATFORM }: { file: string | null; platform?: Platform }) {
	// Some backends omit the name or report a relative or absolute path. Windows also folds case.
	if (!file) return true
	return platform === 'windows' ? win32.basename(file).toLowerCase() === 'mcp.json' : basename(file) === 'mcp.json'
}

/**
 * A file next to mcp.json that an editor saves through (`mcp.json.new`, `.mcp.json.swp`, `mcp.json~`). Bun on Linux
 * reports the temporary file but not the rename onto mcp.json, so a save there was never noticed.
 */
function isNeighbourEvent({ file, platform }: { file: string; platform: Platform }) {
	const name = platform === 'windows' ? win32.basename(file).toLowerCase() : basename(file)
	return name.includes('mcp.json')
}

/**
 * Watch the directory, since editors replace the file on save. Coalesce rename and write events. An event for mcp.json
 * itself reloads, as it always did; one for a file next to it reloads only if mcp.json is no longer the same file.
 */
export function watchCustomServers({ onChange, dir = ZEN_DIR, platform = PLATFORM }: {
	onChange: () => void
	dir?: string
	platform?: Platform
}) {
	let timer: ReturnType<typeof setTimeout> | undefined
	const failed = (error: unknown) => log({ msg: `can't watch ${MCP_FILE}: ${error}` })
	const stamp = () => {
		const it = statSync(join(dir, 'mcp.json'), { throwIfNoEntry: false })
		return it == null ? 'none' : `${it.ino}:${it.size}:${it.mtimeMs}`
	}
	let last = stamp()
	let named = false
	const settle = () => {
		const now = stamp()
		if (named || now !== last) onChange()
		named = false
		last = now
	}
	try {
		const watcher = watch(dir, (_event, file) => {
			if (isConfigEvent({ file, platform })) named = true
			else if (!isNeighbourEvent({ file: file as string, platform })) return
			clearTimeout(timer)
			timer = setTimeout(settle, 300)
		})
		watcher.on('error', failed)
		return () => {
			clearTimeout(timer)
			watcher.close()
		}
	} catch (error) {
		failed(error)
	}
}
