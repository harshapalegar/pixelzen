// Preloaded only by sign-in tests. Capture the actual opener arguments without launching a browser.
import { appendFileSync } from 'node:fs'
import { join } from 'node:path'

const spawn = Bun.spawn
Bun.spawn = ((...args: any[]) => {
	const { cmd, env } = args[0]
	if (['open', 'xdg-open', 'powershell.exe'].includes(cmd?.[0])) {
		const url = cmd[0] === 'powershell.exe' ? env.ZEN_OPEN_URL : cmd[1]
		appendFileSync(join(process.env.HOME!, 'opened'), url + '\n')
		return spawn([process.execPath, '--version'], { stdout: 'pipe' })
	}
	return Reflect.apply(spawn, Bun, args)
}) as typeof Bun.spawn
