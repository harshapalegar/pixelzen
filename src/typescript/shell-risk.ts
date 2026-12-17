// Only the text sent for approval is available. Read command positions and literal arguments, never run a shell
// to expand them. The Mac rule stays in sync with TrustPolicy (Swift).
import type { Platform } from './platform'
import type { RiskyAction } from './trust'

type Shell = 'sh' | 'cmd' | 'powershell'
type Risk = RiskyAction | null

/** Python's temporary-file flags delete nothing of the user's. */
const TEMP_FILE_FLAGS = /\bdelete(_on_close)?\s*=\s*(false|true)\b/g
const DELETING = /(^|[\s;&|(`/])(rm|rmdir|unlink|trash)(\s|$)/

/**
 * sudo and git push, whatever the spacing: a tab after sudo or two spaces before push asked nothing before. Also git's
 * own options before push (`git -C ~/repo push`, `git --no-pager push`). Mirrored in TrustPolicy (Swift).
 */
const SUDO = /sudo\s/
const GIT_PUSH = /git\s+(-\S+\s+([^\s-]\S*\s+)?)*push/

function macRisk(command: string): Risk {
	const s = command.toLowerCase()
	if (SUDO.test(s)) return 'sudo'
	if (GIT_PUSH.test(s)) return 'gitPush'
	if (DELETING.test(s) || s.includes('move to trash') || s.replace(TEMP_FILE_FLAGS, '').includes('delete')) {
		return 'moveToTrash'
	}
	if (s.includes('tell application "messages"') || s.includes('imessage')) return 'sendMessages'
	if (s.includes('tell application "mail"') || s.includes('sendmail')) return 'email'
	return null
}

// Prefer a known action elsewhere in a pipeline to a guess about an unreadable part of it.
const UNKNOWN = Symbol()
type Finding = Risk | typeof UNKNOWN

/**
 * Each dialect has its own word quoting and escapes. Keep the surrounding word when entering a substitution:
 * echo "$(rm x)" runs rm, whereas echo '$(rm x)' just prints it. Groups, blocks and pipelines start fresh commands.
 */
function tokenize(source: string, shell: Shell) {
	const ps = shell === 'powershell'
	const sh = shell === 'sh'
	const cmd = shell === 'cmd'
	const escape = ps ? '`' : cmd ? '^' : '\\'
	const commands: string[][] = []
	const stack: { close: string; quote: string; word?: string; words: string[]; redirect: boolean }[] = []
	let words: string[] = []
	let word: string | undefined
	let redirect = false
	let quote = ''
	let uncertain = false
	const append = (c: string) => {
		word = (word ?? '') + c
	}
	const endWord = () => {
		if (word == null) return
		if (!redirect) words.push(word)
		redirect = false
		word = undefined
	}
	const endCommand = () => {
		endWord()
		redirect = false
		if (words.length > 0) commands.push(words)
		words = []
	}

	for (let i = 0; i < source.length; i++) {
		const c = source[i]!
		const next = source[i + 1] ?? ''
		if (c === escape && quote !== "'" && !(cmd && quote)) {
			// Inside double quotes sh keeps a backslash before ordinary letters, e.g. a Windows path.
			if (sh && ((quote && !'\\$"`\r\n'.includes(next)) || (word && /^[a-z]:/i.test(word)))) append(c)
			else if (!next) uncertain = true
			else {
				i++
				if (next === '\r' && source[i + 1] === '\n') i++
				else if (next !== '\n') append(next)
			}
			continue
		}
		if (c === quote) {
			if (ps && next === c) {
				append(c)
				i++
			} else quote = ''
			continue
		}
		if (!quote && (c === '"' || (!cmd && c === "'"))) {
			quote = c
			append('')
			continue
		}
		if (!quote && !cmd && c === '#' && word == null) {
			while (i + 1 < source.length && !/[\r\n]/.test(source[i + 1]!)) i++
			continue
		}
		if (ps && !quote && c === '<' && next === '#') {
			const end = source.indexOf('#>', i + 2)
			if (end < 0) return { commands, uncertain: true }
			endWord()
			i = end + 1
			continue
		}

		const backtick = sh && c === '`' && quote !== "'"
		if ((!quote || backtick) && c === stack.at(-1)?.close) {
			endCommand()
			;({ word, words, quote, redirect } = stack.pop()!)
			continue
		}
		if (backtick || (!cmd && quote !== "'" && c === '$' && next === '(')) {
			append('$()')
			stack.push({ close: backtick ? '`' : ')', quote, word, words, redirect })
			redirect = false
			if (!backtick) i++
			word = undefined
			words = []
			quote = ''
			continue
		}
		if (quote) {
			append(c)
			continue
		}
		// A redirect can precede a command, or touch its name (2>log rm x, del>nul x).
		if ((c === '>' || c === '<') && next !== '(') {
			if (word && /^\d+$/.test(word)) word = undefined
			endWord()
			while (source[i + 1] === c) i++
			if (source[i + 1] === '&') i++
			redirect = true
		} else if (c === '(' || (ps && c === '{')) {
			if (ps && word?.endsWith('.')) uncertain = true
			endCommand()
			stack.push({ close: c === '(' ? ')' : '}', quote, words, redirect })
			words = []
		} else if (c === ')' || (ps && c === '}')) {
			uncertain = true
			endCommand()
		} else if ('\r\n|&'.includes(c) || (!cmd && c === ';')) {
			endCommand()
			if (ps && c === '&' && /^\s*"?[($]/.test(source.slice(i + 1))) uncertain = true
		} else if (/\s/.test(c)) endWord()
		else append(c)
	}
	endCommand()
	return { commands, uncertain: uncertain || quote !== '' || stack.length > 0 }
}

/** Buffer accepts broken base64 and silently drops partial UTF-16 characters. Neither is safe here. */
function decodePowerShell(value: string): string | null {
	const encoded = value.replace(/\s/g, '')
	if (!encoded || encoded.length % 4 !== 0 || !/^[A-Za-z0-9+/]+={0,2}$/.test(encoded)) return null
	const bytes = Buffer.from(encoded, 'base64')
	if (bytes.length % 2 || bytes.toString('base64') !== encoded) return null
	try {
		return new TextDecoder('utf-16le', { fatal: true }).decode(bytes)
	} catch {
		return null
	}
}

function executable(word: string) {
	return word.toLowerCase().split(/[\\/]/).at(-1)!.replace(/\.(exe|com|cmd|bat)$/, '')
}

function gitPush(args: string[]) {
	// An option's value can itself be "push". Stop at the first subcommand, e.g. git branch push.
	for (let i = 0; i < args.length; i++) {
		const arg = args[i]!
		if (!arg.startsWith('-')) return arg === 'push'
		if (['-c', '--git-dir', '--work-tree', '--namespace', '--config-env'].includes(arg)) i++
	}
	return false
}

// Removals, uninstalls, overwrites and disk operations destroy data, even when there is no Trash to recover it from.
const REMOVALS = new Set([
	'rm', 'rmdir', 'unlink', 'trash', 'trash-put', 'trash-empty', 'shred', 'wipefs', 'delete',
	'remove-item', 'ri', 'del', 'erase', 'rd', 'clear-content', 'clc', 'clear-recyclebin', 'format-volume',
	'clear-item', 'rimraf', 'srm', 'clear-disk', 'format', 'diskpart', 'uninstall-package', 'remove-itemproperty', 'remove-partition',
])
// Policy, account, service and power changes affect the whole system, like a privileged command.
const ADMIN = new Set([
	'sudo', 'gsudo', 'pkexec', 'doas', 'su', 'run0', 'runas', 'set-executionpolicy', 'stop-computer',
	'restart-computer', 'shutdown', 'reboot', 'poweroff', 'halt', 'userdel', 'deluser', 'groupdel', 'delgroup', 'passwd',
])
// Every other Remove-… and Uninstall-… cmdlet takes something away (a user, an app, a service). These only tidy the session.
const SESSION_ONLY = /^remove-(?:variable|module|alias|job|event|psdrive|pssession|typedata|psbreakpoint)$/
// Commands whose words are text to them, not a command to run: "grep -r delete .", "man rm", "which sudo".
const TAKES_TEXT = new Set([
	'echo', 'printf', 'write-output', 'write-host', 'write-verbose', 'out-string', 'grep', 'egrep', 'fgrep', 'rg', 'ag', 'ack',
	'findstr', 'select-string', 'sls', 'man', 'help', 'get-help', 'which', 'whereis', 'where', 'where.exe', 'type', 'whatis',
	'apropos', 'get-command', 'gcm', 'get-alias', 'gal', 'tldr', 'set-clipboard', 'wl-copy', 'notify-send', 'mkdir', 'cd', 'ls',
	'git', 'npm', 'pnpm', 'yarn', 'bun', 'cargo', 'apt', 'dnf', 'winget', 'cat', 'head', 'tail', 'touch', 'test', '[', '[[',
])
// Named as a word of its own to a command not known here, one of these is most likely what it runs: "strace rm a",
// "parallel rm ::: a", "Set-Alias x Remove-Item". Plain words ("format", "mail") are left out.
const RUN_BY_ANOTHER = new Set([
	'rm', 'rmdir', 'unlink', 'shred', 'trash', 'remove-item', 'ri', 'del', 'erase', 'rd', 'clear-recyclebin', 'rimraf',
	'sudo', 'gsudo', 'pkexec', 'doas', 'run0', 'runas',
])
// What these run is read on its own (`invocation`), so a word further in isn't judged here: "cmd /c echo del file".
const READ_INSIDE =
	/^(?:(?:ba|z|da|k|a)?sh|powershell|pwsh|cmd|wsl|start-process|saps|start|iex|invoke-expression|eval|find|xargs|env|exec|command|nohup|time|nice|busybox|setsid|timeout|stdbuf|builtin|do|call|if|for|set)$/
const INTERPRETER = /^(?:python(?:\d+(?:\.\d+)?)?|py|node|nodejs|deno|bun|perl|ruby|php|lua)$/
const CODE_FLAG = /^(?:-[a-z]*[cepr]|--eval|--print|eval)$/
const PACKAGES = new Set(['apt', 'apt-get', 'dnf', 'dnf5', 'yum', 'pacman', 'zypper', 'flatpak', 'snap', 'winget'])
const MAIL = new Set(['send-mailmessage', 'sendmail', 'mail', 'mailx', 'mutt', 'neomutt'])

function action(name: string, args: string[], original: string[]): Risk {
	if (ADMIN.has(name)) return 'sudo'
	if (REMOVALS.has(name) || name.startsWith('mkfs.') || name === 'mkfs') return 'moveToTrash'
	if (/^(?:remove|uninstall)-\w/.test(name) && !SESSION_ONLY.test(name)) return 'moveToTrash'
	if (MAIL.has(name)) return 'email'
	if (name === 'git' && (gitPush(args) || args.some((a) => /^alias\..+=!?push\b/.test(a)))) return 'gitPush'
	if (name === 'systemctl' && args.some((a) => ['poweroff', 'reboot', 'disable', 'mask', 'halt'].includes(a))) return 'sudo'
	if (name === 'loginctl' && args.some((a) => ['poweroff', 'reboot', 'halt', 'suspend', 'hibernate'].includes(a))) return 'sudo'
	if (name === 'net' && args.includes('user')) return 'sudo'
	if (name === 'crontab' && args.includes('-r')) return 'moveToTrash'
	if (name === 'docker' && args.includes('prune')) return 'moveToTrash'
	if (name === 'tar' && args.includes('--remove-files')) return 'moveToTrash'
	if (PACKAGES.has(name)) {
		if (args.some((a) => ['remove', 'rm', 'purge', 'autoremove', 'autopurge', 'erase', 'uninstall', '--remove'].includes(a))) {
			return 'moveToTrash'
		}
		if (name === 'pacman' && original.some((a) => /^-[a-zA-Z]*R/.test(a))) return 'moveToTrash'
	}
	if (['sc', 'reg', 'vssadmin'].includes(name) && args.includes('delete')) return 'moveToTrash'
	if (name === 'schtasks' && args.includes('/delete')) return 'moveToTrash'
	if (name === 'msiexec' && args.some((a) => /^[-/](x|uninstall)/.test(a))) return 'moveToTrash'
	if (name === 'cipher' && args.some((a) => /^\/w(:|$)/.test(a))) return 'moveToTrash'
	if (name === 'robocopy' && args.some((a) => ['/mir', '/purge', '/move', '/mov'].includes(a))) return 'moveToTrash'
	if (name === 'gio' && ['trash', 'remove'].includes(args[0] ?? '')) return 'moveToTrash'
	if (/^kioclient\d*$/.test(name) && args.includes('move') && args.some((a) => a.startsWith('trash:'))) return 'moveToTrash'
	if (name === 'dd' && args.some((a) => /^of=(?:\/dev\/|\$)/.test(a))) return 'moveToTrash'
	if (name === 'truncate' && /(?:^| )(?:-s ?|--size[= ])0+[a-z]*(?: |$)/.test(args.join(' '))) return 'moveToTrash'
	if (INTERPRETER.test(name)) {
		const flag = args.findIndex((a) => CODE_FLAG.test(a))
		const code = flag < 0 ? '' : args.slice(flag + 1).join(' ').replace(TEMP_FILE_FLAGS, '')
		if (/\b(?:unlink|rmtree|rmdir|rimraf|rm(?:dir)?sync|unlinksync|removedirs)\b|\.(?:rm|remove|delete)\w*\s*\(/.test(code)) return 'moveToTrash'
		if (/\b(?:os\.(?:system|popen|exec\w*)|subprocess|child_process|execsync|spawnsync)\b|\bsystem\s*\(/.test(code)) return 'sudo'
	}
	if (['foreach-object', '%', 'foreach'].includes(name) && args[0] === 'delete') return 'moveToTrash'
	if (['trap', 'watch'].includes(name)) {
		const inner = inspect(original[0] === '-n' ? original.slice(2).join(' ') : original.join(' '), 'sh', 11)
		if (inner != null && inner !== UNKNOWN) return inner
	}
	if (!TAKES_TEXT.has(name) && !READ_INSIDE.test(name)) {
		// "alias x=rm" names it after the equals sign.
		const run = args.map((a) => executable(a.replace(/^[\w:]+=/, ''))).find((a) => RUN_BY_ANOTHER.has(a))
		if (run != null) return ADMIN.has(run) ? 'sudo' : 'moveToTrash'
		if (args.some((a) => /^(?:[-/]{0,2}delete|--del)$/.test(a) || a.startsWith('--delete-'))) return 'moveToTrash'
	}
	if (args.includes('-delete') || args.includes('--delete')) return 'moveToTrash'
	if (name === 'osascript') return macRisk(args.join(' '))
	return null
}

const SH = /^(?:ba|z|da|k|a)?sh$/
const PS = /^(?:powershell|pwsh)$/

/** Codex may quote the entire native command line, including an already quoted executable with spaces. */
export function windowsScript(command: string): { shell: Shell; body: string } | null {
	const launch = command.trim().match(/^(?:&\s*)?(?:"([^"]+)"|'([^']+)'|(\S+))\s+([\s\S]+)$/)
	if (!launch) return null
	const name = executable(launch[1] ?? launch[2] ?? launch[3]!)
	const args = launch[4]!
	const shell = name === 'cmd' ? 'cmd' : PS.test(name) ? 'powershell' : null
	if (!shell) return null
	const match = shell === 'cmd' ? /(?:^|\s)\/[ck]\s*/i : /(?:^|\s)[-/](?:command|c)\s+/i
	const flag = match.exec(args)
	if (!flag) return null
	const body = args.slice(flag.index + flag[0].length)
	const quote = body[0]
	if ((quote !== "'" && quote !== '"') || body.length < 2 || !body.endsWith(quote)) return { shell, body }
	const inner = body.slice(1, -1)
	const script = quote === "'" ? inner.replaceAll("''", "'") : inner.replace(/\\"|""/g, '"')
	return { shell, body: script }
}

/** Inspect a literal script in its own language. An unreadable script or unbounded nesting must ask. */
function inspect(command: string, shell: Shell, depth: number): Finding {
	if (depth > 12 || command.includes('\0')) return UNKNOWN
	// These native Windows quoting conventions would lose the token boundary in a PowerShell lexer.
	if (shell !== 'sh' && (command.includes('""') || command.includes('\\"'))) {
		const script = windowsScript(command)
		if (script) {
			const risk = inspect(script.body, script.shell, depth + 1)
			if (risk != null) return risk
		}
	}
	const { commands, uncertain } = tokenize(command, shell)
	let unknown = uncertain
	for (const words of commands) {
		const risk = invocation(words, shell, depth)
		if (risk === UNKNOWN) unknown = true
		else if (risk != null) return risk
	}
	return unknown ? UNKNOWN : null
}

function invocation(words: string[], shell: Shell, depth: number): Finding {
	if (depth > 12) return UNKNOWN
	const ps = shell === 'powershell'
	const sh = shell === 'sh'
	let first = 0
	while (first < words.length) {
		const prefix = words[first]!
		const assignment = /^\$[\w:]+$/.test(prefix) && words[first + 1] === '='
		if (sh && (/^\w+\+?=/.test(prefix) || /^(?:if|then|else|elif|do|while|until|!|\{)$/.test(prefix))) first++
		else if (ps && (assignment || /^(?:\.|return|throw|=)$/i.test(prefix))) first++
		else break
	}
	if (first === words.length) return null
	let head = words[first]!
	if (ps) head = head.replace(/^\$[\w:]+=/, '')
	if (!sh) head = head.replace(/^@/, '').replace(/^(del|erase|rd|rmdir|format)[/.].*/i, '$1')
	const name = executable(head.replaceAll('^', ''))
	const raw = words.slice(first + 1)
	const args = raw.map((word) => word.toLowerCase().replaceAll('^', ''))
	const nested = (body: string | undefined, language: Shell) =>
		body?.trim() && body !== '-' && !/^\s*\$[\w:]+\s*$/.test(body) ? inspect(body, language, depth + 1) : UNKNOWN
	const run = (index: number) => invocation(raw.slice(index), shell, depth + 1)

	if (ps) {
		const expression = words.join(' ').toLowerCase()
		if (/(?:\.|::)\s*delete(?:file|folder|directory)?$/.test(expression)) return 'moveToTrash'
		if (/(?:\.|::)\s*send$/.test(expression) || expression.includes('outlook.application')) return 'email'
	}
	const risk = action(name, args, raw)
	if (risk) return risk
	if (['start-process', 'saps', 'start'].includes(name)) {
		if (/-v(?:e(?:rb?)?)?[: ]+(?:runas\b|\$)/.test(args.join(' '))) return 'sudo'
		if (shell === 'cmd') {
			const index = args.findIndex((a) => a !== '' && !a.startsWith('/'))
			return index < 0 ? UNKNOWN : run(index)
		}
		// Start-Process accepts a positional executable and a comma-separated argument list.
		const file = args.indexOf('-filepath')
		const program = raw[file >= 0 ? file + 1 : args[0] === '-verb' ? 2 : 0]
		const list = args.findIndex((a) => /^-(?:args|arg(?:umentlist)?)$/.test(a))
		if (!program || program.startsWith('-')) return UNKNOWN
		const parameters = raw.slice(list < 0 ? raw.indexOf(program) + 1 : list + 1).join(' ').replaceAll(',', ' ')
		return nested('"' + program + '" ' + parameters, 'powershell')
	}
	if (PS.test(name)) {
		for (let i = 0; i < args.length; i++) {
			const flag = args[i]!
			if (!/^[-/]./.test(flag)) continue
			const option = flag.slice(1)
			if (option === 'ec' || 'encodedcommand'.startsWith(option)) {
				return nested(decodePowerShell(raw[i + 1] ?? '') ?? undefined, 'powershell')
			}
			if ('command'.startsWith(option) || option === 'commandwithargs') return nested(raw.slice(i + 1).join(' '), 'powershell')
		}
		return UNKNOWN
	}
	if (SH.test(name)) {
		const i = args.findIndex((a) => /^-[a-z]*c[a-z]*$/.test(a) || a === '--command')
		return i < 0 ? UNKNOWN : nested(raw[i + 1], 'sh')
	}
	if (name === 'cmd') {
		const i = args.findIndex((a) => /^\/[ck]/.test(a))
		return i < 0 ? UNKNOWN : nested([raw[i]!.slice(2), ...raw.slice(i + 1)].join(' ').trim(), 'cmd')
	}
	if (name === 'wsl') {
		let i = 0
		while (args[i]?.startsWith('-')) {
			const flag = args[i++]!
			if (['-e', '--exec', '--'].includes(flag)) break
			if (['-u', '--user'].includes(flag) && args[i] === 'root') return 'sudo'
			if (['-d', '--distribution', '-u', '--user', '--cd', '--shell-type'].includes(flag)) i++
		}
		return invocation(raw.slice(i), 'sh', depth + 1)
	}
	if (['iex', 'invoke-expression', 'eval'].includes(name)) {
		const body = raw.join(' ').replace(/^-command[: ]+/i, '')
		return nested(body, name === 'eval' ? 'sh' : 'powershell')
	}
	if (name === 'find') {
		for (let i = 0; i < args.length; i++) {
			if (/^-(?:exec|ok)(?:dir)?$/.test(args[i]!)) {
				const start = ++i
				while (i < args.length && args[i] !== ';' && args[i] !== '+') i++
				const risk = invocation(raw.slice(start, i), shell, depth + 1)
				if (risk != null) return risk
			}
		}
	}
	if (['xargs', 'env', 'exec', 'command', 'nohup', 'time', 'nice', 'busybox', 'setsid', 'timeout', 'stdbuf', 'builtin'].includes(name)) {
		let i = 0
		while (args[i]?.startsWith('-') || (name === 'env' && /^\w+=/.test(args[i] ?? ''))) {
			const opt = raw[i++]!
			if (opt === '--') break
			if (name === 'env' && ['-S', '--split-string'].includes(opt)) return nested(raw[i], 'sh')
			if (/^-(?:[aEILnPsud]|-max-args|-replace|-max-procs|-max-lines)$/.test(opt)) i++
		}
		if (name === 'timeout') i++
		return run(i)
	}
	// cmd's FOR (…) DO may already have split at the parentheses in a surrounding PowerShell command.
	if (name === 'do') return run(0)
	if (shell === 'cmd') {
		// FOR /F runs the command inside single quotes in its IN (...) group.
		if (head.startsWith("'") && words.at(-1)?.endsWith("'")) return nested(words.join(' ').slice(1, -1), 'cmd')
		if (name === 'call') return run(0)
		if (name === 'if') {
			let i = args[0] === '/i' ? 1 : 0
			if (args[i] === 'not') i++
			if (args[i]?.includes('==')) return run(i + 1)
			return run(i + (['exist', 'defined', 'errorlevel', 'cmdextversion'].includes(args[i] ?? '') ? 2 : 3))
		}
	}
	if (sh && (name === 'source' || name === '.' || /[*?]/.test(head))) return UNKNOWN
	// A quoted whole command can be the payload of another shell. An ordinary quoted argument is just data.
	if (raw.length === 0 && /\s/.test(head) && !/^[a-z]:\\/i.test(head)) return nested(head, shell)
	// $HOME/bin/tool: the part that names it is there to read.
	if (sh && /^\$\{?\w+\}?(?:\/[\w.+-]+)+$/.test(head)) return null
	if (head !== '%' && /[$%!]/.test(head) && (!ps || !/^\$[\w:]+(?:\.\w+)+$/.test(head))) return UNKNOWN
	return null
}

export function shellRisk({ command, platform, shell }: {
	command: string
	platform: Platform
	shell?: Shell | 'bash' | 'pwsh'
}): Risk {
	if (platform === 'mac') return macRisk(command)
	const language = shell === 'bash' ? 'sh' : shell === 'pwsh' ? 'powershell' : shell
	const risk = inspect(command, language ?? (platform === 'windows' ? 'powershell' : 'sh'), 0)
	// No separate setting for unknown code. Use the privilege check since it could exercise any of the user's rights.
	return risk === UNKNOWN ? 'sudo' : risk
}
