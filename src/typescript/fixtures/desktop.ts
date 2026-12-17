import { dirname, delimiter, join } from 'node:path'

/** Keep both engines, the SDK's resume copies and Zen's files in this test's home on every host. */
export function testHome(home: string) {
	return {
		PATH: [dirname(process.execPath), process.env.PATH].join(delimiter),
		SystemRoot: process.env.SystemRoot ?? '',
		HOME: home,
		USERPROFILE: home,
		CODEX_HOME: join(home, '.codex'),
		TMPDIR: home,
		TEMP: home,
		TMP: home,
	}
}
