// Signing in to MCP servers that need OAuth ("needs-auth"), without a trip to Claude Code's /mcp:
// Claude Code starts the OAuth flow and listens for its callback; Zen opens the sign-in page in the
// browser. Also answers servers that ask for a browser sign-in mid-call (URL elicitation).

import type { ElicitationRequest, ElicitationResult, Query } from '@anthropic-ai/claude-agent-sdk'
import { TRUST } from './constants'
import { emit, log } from './protocol'
import { askUser } from './trust'
import { sh } from './utils'

/**
 * Claude Code serves `mcp_authenticate` to SDK sessions, and the SDK's query has the method, but it isn't
 * in the SDK's published types yet; checked for at runtime.
 */
type SignInCapable = { mcpAuthenticate: (serverName: string) => Promise<unknown> }

function canSignIn(query: Query): query is Query & SignInCapable {
	return typeof (query as Partial<SignInCapable>).mcpAuthenticate === 'function'
}

/** The first http(s) URL anywhere in a reply whose exact shape isn't published. */
export function findUrl(value: unknown): string | null {
	if (typeof value === 'string') return /^https?:\/\//.test(value) ? value : null
	if (Array.isArray(value)) {
		for (const item of value) {
			const url = findUrl(item)
			if (url != null) return url
		}
		return null
	}
	if (value != null && typeof value === 'object') {
		for (const item of Object.values(value)) {
			const url = findUrl(item)
			if (url != null) return url
		}
	}
	return null
}

/** The site a web page is on ("mcp.example.com"); null for a file, another app's URL scheme or anything else. */
export function webPageSite({ url }: { url: unknown }): string | null {
	if (typeof url !== 'string' || !/^https?:\/\//.test(url)) return null
	try {
		return new URL(url).host || null
	} catch {
		return null
	}
}

/** Opens a sign-in page in the default browser. Only web pages: never a file or another app's URL scheme. */
export async function openInBrowser({ url }: { url: string }): Promise<boolean> {
	if (webPageSite({ url }) == null) return false
	await sh({ cmd: ['open', url] })
	return true
}

/** Starts the server's sign-in and opens its page. Returns what to tell the user (or the model). */
export async function signIn({ query, server }: { query: Query; server: string }): Promise<string> {
	if (!canSignIn(query)) {
		const error = "This version of Claude Code can't sign in to MCP servers from Zen. Run /mcp in Claude Code."
		emit({ type: 'mcpSignIn', name: server, url: null, error })
		return error
	}
	try {
		const reply = await query.mcpAuthenticate(server)
		log({ msg: `mcp sign-in ${server}: ${JSON.stringify(reply).slice(0, 400)}` })
		const url = findUrl(reply)
		if (url != null) await openInBrowser({ url })
		emit({ type: 'mcpSignIn', name: server, url, error: null })
		void watchSignIn({ query, server })
		return url == null
			? `Signing in to ${server}; it may already be done.`
			: `Opened ${server}'s sign-in page in the browser. It connects once the user finishes there.`
	} catch (e) {
		const error = e instanceof Error ? e.message : String(e)
		log({ msg: `mcp sign-in ${server} failed: ${error}` })
		emit({ type: 'mcpSignIn', name: server, url: null, error })
		return `Couldn't start signing in to ${server}: ${error}`
	}
}

/** Waits (up to five minutes) for the server to connect after the browser sign-in, nudging it now and then. */
async function watchSignIn({ query, server }: { query: Query; server: string }) {
	for (let tick = 1; tick <= 100; tick++) {
		await Bun.sleep(3000)
		const statuses = await query.mcpServerStatus().catch(() => null)
		const status = statuses?.find((s) => s.name === server)?.status
		if (status == null || status === 'connected' || status === 'failed' || status === 'disabled') {
			log({ msg: `mcp sign-in ${server}: ${status ?? 'gone'}` })
			emit({ type: 'mcpSignInDone', name: server, status: status ?? 'gone' })
			return
		}
		// The tokens land when the browser comes back; a reconnect picks them up.
		if (tick % 5 === 0) await query.reconnectMcpServer(server).catch(() => {})
	}
	log({ msg: `mcp sign-in ${server}: timed out` })
	emit({ type: 'mcpSignInDone', name: server, status: 'needs-auth' })
}

/**
 * A tool asks for a page to be opened before it goes on (its sign-in, as a rule). A web page only, and the card names
 * its site: `open` also runs files and other apps' URL schemes, which a tool could otherwise have opened with an OK given
 * to its message alone. Under Claude any server's page used to open with no OK at all. Full trust opens it straight away.
 */
export async function openPageToContinue({
	url,
	message,
	job,
}: {
	url: unknown
	message: string
	job?: string | null
}): Promise<boolean> {
	const site = webPageSite({ url })
	if (site == null) {
		const scheme = (String(url ?? '').split(':')[0] ?? '').slice(0, 20)
		log({ msg: `declined opening a URL that isn't a web page (${scheme})` })
		return false
	}
	const card = { question: 'Open this to continue?', detail: `${message} (${site})` }
	const isAllowed = TRUST === 'full' || (await askUser({ ...card, ...(job != null ? { job } : {}) }))
	return isAllowed && (await openInBrowser({ url: String(url) }))
}

/** A server asks for something mid-call: its page is opened, with your OK; a form is declined (Zen can't fill one in yet). */
export async function answerElicitation({
	request,
	job,
}: {
	request: ElicitationRequest
	job: string | null
}): Promise<ElicitationResult> {
	if (request.mode !== 'url') {
		log({ msg: `mcp ${request.serverName} asked for input Zen can't give: ${request.message.slice(0, 200)}` })
		return { action: 'decline' }
	}
	const isOpened = await openPageToContinue({ url: request.url, message: request.message, job })
	log({ msg: `mcp ${request.serverName} asked for a page to be opened: ${isOpened ? 'opened' : 'declined'}` })
	if (!isOpened) return { action: 'decline' }
	emit({ type: 'mcpSignIn', name: request.serverName, url: request.url ?? null, error: null })
	return { action: 'accept' }
}
