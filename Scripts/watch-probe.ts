// Prints what fs.watch reports for an editor-style save (write a temporary file, rename it onto the real one), right
// after the watch starts and again after a pause. For checking a system's watcher in CI.
import { watch } from 'node:fs'
import { mkdtemp, rename, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

const dir = await mkdtemp(join(tmpdir(), 'zen-probe-'))
const file = join(dir, 'mcp.json')
await writeFile(file, '{}')
const watcher = watch(dir, (event, name) => console.log(`${Date.now() % 100000} ${event} ${name}`))
for (const pause of [0, 500]) {
	await Bun.sleep(pause)
	console.log(`-- save after ${pause} ms`)
	await writeFile(`${file}.new`, `{"n":${pause}}`)
	await rename(`${file}.new`, file)
	await Bun.sleep(700)
}
watcher.close()
await rm(dir, { recursive: true, force: true })
