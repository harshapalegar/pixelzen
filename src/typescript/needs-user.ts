// needs_user: the tool a task calls when only the user can do the next step (your-turn.ts), on either engine: the Agent
// SDK's `tool()` on Claude, a dynamic tool on ChatGPT (codex.ts `dynamicToolsFor`).

import { tool } from '@anthropic-ai/claude-agent-sdk'
import { z } from 'zod'
import { PLATFORM, type Platform } from './platform'
import { needsUser } from './task-board'

const DESCRIPTION =
	'Ask the user to do something only they can, then wait for them: sign in, give a verification or 2FA code, solve a ' +
	"CAPTCHA, pay, or grant a system permission you can't give yourself. Zen shows them a card with what you need and " +
	'an Open button to where they do it (open). You get their answer when they press Done or tell you; after an hour ' +
	"you're told they didn't come back. Never type a password or code you weren't given, never pay yourself."

/** needs_user for the task `job`. */
export function makeNeedsUserTool({ job }: { job: string }) {
	return tool(
		'needs_user',
		DESCRIPTION,
		{
			what: z
				.string()
				.min(1)
				.describe('What they need to do, in one short sentence, e.g. "Sign in to GitHub" or "Approve the code on your phone"'),
			open: z
				.string()
				.optional()
				.describe(
					'Where they do it, for the Open button: the web page (https://…), or an app by name. If you opened the ' +
						'page in a browser yourself, give that browser (e.g. "Google Chrome"): they must sign in there for you ' +
						'to see it. Never a file.',
				),
		},
		async ({ what, open }) => {
			const { text, isError } = await needsUser({ job, what, open })
			return { content: [{ type: 'text' as const, text }], isError }
		},
	)
}

/** What a task's prompt says of it, on either engine. */
export function needsUserPrompt(platform: Platform = PLATFORM) {
	const permission = {
		mac: 'a system permission',
		windows: 'a system permission (including an administrator prompt)',
		linux: 'a system permission (including a desktop portal or pkexec prompt)',
	}
	return `
# When only the user can do it
If you meet a sign-in, a verification or 2FA code, a CAPTCHA, a payment, or ${permission[platform]} you can't give yourself, call needs_user with what they must do and open: where they do it (the page; the browser you opened it in, if you did; or the app). Wait for their answer; then check it worked and carry on. Never type a password or code you weren't given, never pay, and never guess your way past a sign-in.
`
}

export const NEEDS_USER_PROMPT = needsUserPrompt()
