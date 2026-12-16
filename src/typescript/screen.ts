// look_at_screen: an in-process MCP tool that screenshots the frontmost window.

import { createSdkMcpServer, tool } from '@anthropic-ai/claude-agent-sdk'
import { z } from 'zod'
import { SCREEN_MODE } from './constants'
import { control, makeControlTools } from './control'
import { answerStyleTool } from './memory'

const makeLookAtScreen = ({
	job,
	onScreen,
}: {
	job: string | null
	onScreen: (event: { reason: string }) => void
}) =>
	tool(
		'look_at_screen',
		'See what the user is looking at on their Mac right now: returns a screenshot with app and window context. ' +
			"Use it when the request refers to something on screen or needs visual context. Prefer scope 'window' (the frontmost window); use 'screen' for the whole display.",
		{
			reason: z.string().describe('A few words on why you need to look, shown to the user'),
			scope: z.enum(['window', 'screen']).optional().describe('Default: window'),
		},
		({ reason, scope }) => {
			onScreen({ reason })
			return control({ action: { name: scope === 'screen' ? 'screenshot' : 'front_window' }, job })
		},
	)

/**
 * The screen tools a request reaches for first: loaded with the session, so Claude doesn't spend a ToolSearch step
 * (a model round trip) before its first look or press. The rest stay deferred behind tool search. Also answer_style:
 * deferred, Claude would sooner write a memory file of its own than look the tool up.
 */
const ALWAYS_LOADED = new Set([
	'answer_style',
	'look_at_screen',
	'ui_elements',
	'press',
	'type_into',
	'read_text',
	'read_document',
	'mac_control',
	'screenshot',
	'left_click',
	'type',
	'key',
	'scroll',
	'computer_batch',
])

function loadedUpFront<T extends { name: string; _meta?: Record<string, unknown> }>(tool: T): T {
	return ALWAYS_LOADED.has(tool.name) ? { ...tool, _meta: { ...tool._meta, 'anthropic/alwaysLoad': true } } : tool
}

/** Zen's own tools. An SDK MCP server serves one query at a time, so each conversation makes its own. */
export function makeZenTools({
	job,
	onScreen,
	extraTools,
}: {
	/** The task they're for, or null for the conversation. */
	job: string | null
	onScreen: (event: { reason: string }) => void
	/** The thread's task tools. */
	extraTools: ReturnType<typeof tool<any>>[]
}) {
	const server = createSdkMcpServer({
		name: 'zen',
		version: '1.0.0',
		tools: [
			...(SCREEN_MODE === 'off'
				? []
				: [makeLookAtScreen({ job, onScreen }), ...makeControlTools({ job })].map(loadedUpFront)),
			// How the user wants answers, kept in the memory both engines share (memory.ts).
			loadedUpFront(answerStyleTool),
			...extraTools,
		],
	})
	// Always waited for. Claude Code (2.1.337) moves a call still running after 2 minutes, or one running when a message
	// comes in, to a background task and tells the model to carry on, which would end a task's turn while needs_user
	// still waits (up to an hour) for the user. The SDK passes this on at the start; its types leave it out.
	return { ...server, disableAutoBackground: true }
}
