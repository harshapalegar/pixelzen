// Which system Zen runs on. The app says so (ZEN_PLATFORM); run from source, it's this one. What differs between them
// (prompts, tools, shells, the trash) takes a `platform`, so each can be tested on any of them.

export type Platform = 'mac' | 'windows' | 'linux'

export function platformFrom({
	env,
	system,
}: {
	env: Record<string, string | undefined>
	system: NodeJS.Platform
}): Platform {
	const named = (['mac', 'windows', 'linux'] as const).find((p) => p === env.ZEN_PLATFORM)
	if (named != null) return named
	if (system === 'win32') return 'windows'
	return system === 'darwin' ? 'mac' : 'linux'
}

export const PLATFORM: Platform = platformFrom({ env: process.env, system: process.platform })
