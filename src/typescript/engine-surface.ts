// Prints everything fixed that Zen's brain tells the engines: the prompts and the tools with their descriptions. Run by
// mac-surface.test.ts; never part of the app. `ZEN_PLATFORM=windows bun src/typescript/engine-surface.ts` shows another
// system's.

import { CODEX_TOOLS_PROMPT, dynamicToolsFor, zenTools } from './codex'
import { SCREEN_NOTE_PROMPT, ZEN_PROMPT, zenInstructions } from './constants'
import { makeNeedsUserTool, NEEDS_USER_PROMPT } from './needs-user'
import { taskDynamicTools, taskPrompt, TASKS_PROMPT, THREAD_TASK_PROMPT } from './tasks'

const prompts = {
	conversation: zenInstructions({ prompt: ZEN_PROMPT, isScreenOn: true }),
	conversationWithoutScreen: zenInstructions({ prompt: ZEN_PROMPT, isScreenOn: false }),
	screenNote: SCREEN_NOTE_PROMPT,
	codexTools: CODEX_TOOLS_PROMPT,
	tasks: TASKS_PROMPT,
	threadTasks: THREAD_TASK_PROMPT,
	task: taskPrompt({ name: 'Example' }),
	needsUser: NEEDS_USER_PROMPT,
}
const tools = {
	conversation: dynamicToolsFor({ tools: zenTools({ job: null }) }),
	task: dynamicToolsFor({ tools: [...zenTools({ job: 'job' }), makeNeedsUserTool({ job: 'job' })] }),
	taskTools: taskDynamicTools(),
}
// Leaves once all of it is written: an exit straight after a write to a pipe cut it at 64 KB.
process.stdout.write(JSON.stringify({ prompts, tools }, null, '\t') + '\n', () => process.exit(0))
