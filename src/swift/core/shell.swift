import Foundation

enum Shell {
	struct Result {
		let status: Int32
		let output: String
		var isSuccess: Bool { status == 0 }
	}

	/// PATH that GUI apps don't get by default.
	/// Where command-line tools live. An app opened from the Dock gets a bare PATH, not your shell's, so `claude`
	/// and `codex` installed through nvm, npm's global folder, Volta, asdf, mise, pnpm or fnm looked missing, even
	/// though they worked in Terminal. The usual places, those version managers' folders, and your login shell's own
	/// PATH (read once in the background, see `loadLoginShellPath`).
	static var augmentedPath: String {
		let home = NSHomeDirectory()
		let extra = [
			"\(home)/.local/bin", "\(home)/.claude/local", "\(home)/.bun/bin", "/opt/homebrew/bin", "/usr/local/bin",
		]
		let system = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
		let existing = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
		var seen = Set<String>()
		return (extra + versionManagerBins(home: home) + LoginPath.shared.value + system + existing)
			.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: ":")
	}

	/// Version managers' bin folders that exist, newest Node first for those that keep one folder per version.
	static func versionManagerBins(home: String) -> [String] {
		let manager = FileManager.default
		var dirs = [
			"\(home)/.npm-global/bin", "\(home)/.npm/bin", "\(home)/.volta/bin", "\(home)/.asdf/shims",
			"\(home)/.local/share/mise/shims", "\(home)/Library/pnpm", "\(home)/.yarn/bin",
		]
		let perVersion = [
			("\(home)/.nvm/versions/node", "bin"),
			("\(home)/Library/Application Support/fnm/node-versions", "installation/bin"),
			("\(home)/.local/share/fnm/node-versions", "installation/bin"),
		]
		for (root, bin) in perVersion {
			let versions = (try? manager.contentsOfDirectory(atPath: root)) ?? []
			for version in versions.sorted(by: { $0.compare($1, options: .numeric) == .orderedDescending }) {
				dirs.append("\(root)/\(version)/\(bin)")
			}
		}
		return dirs.filter { manager.fileExists(atPath: $0) }
	}

	/// Reads the PATH your login shell sets up (zsh/bash/fish, with your rc files), once, off the main thread.
	/// Anything there that the list above missed is found from then on.
	static func loadLoginShellPath() {
		let shell = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh")
		let marker = "__ZEN_PATH__"
		Task.detached(priority: .utility) {
			// An rc file waiting for input (an update prompt) must not hang this.
			let result = await run(
				executable: shell, arguments: ["-ilc", "printf '\(marker)%s\(marker)' \"$PATH\""], timeoutSeconds: 5,
				environment: ProcessInfo.processInfo.environment)
			let parts = result.output.components(separatedBy: marker)
			guard parts.count >= 3 else { return }
			let dirs = parts[1].split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
			LoginPath.shared.value = dirs
			Log.info(message: "shell: login PATH has \(dirs.count) folders")
		}
	}

	private final class LoginPath: @unchecked Sendable {
		static let shared = LoginPath()
		private let lock = NSLock()
		private var dirs: [String] = []
		var value: [String] {
			get {
				lock.lock()
				defer { lock.unlock() }
				return dirs
			}
			set {
				lock.lock()
				dirs = newValue
				lock.unlock()
			}
		}
	}

	static var environment: [String: String] {
		var env = ProcessInfo.processInfo.environment
		env["PATH"] = augmentedPath
		return env
	}

	/// Runs a program to completion (or until the timeout kills it) and returns its stdout. It's killed when it won't
	/// quit, and something it leaves running with its output (a helper, a background job) isn't waited for: both used to
	/// leave whoever asked waiting forever.
	@discardableResult
	static func run(
		executable: URL, arguments: [String], timeoutSeconds: TimeInterval = 60,
		environment: [String: String] = Shell.environment
	) async -> Result {
		await withCheckedContinuation { continuation in
			let process = Process()
			process.executableURL = executable
			process.arguments = arguments
			process.environment = environment
			let pipe = Pipe()
			process.standardInput = FileHandle.nullDevice
			process.standardOutput = pipe
			process.standardError = FileHandle.nullDevice
			let run = Run { continuation.resume(returning: $0) }
			let queue = DispatchQueue.global()
			pipe.fileHandleForReading.readabilityHandler = { handle in
				let chunk = handle.availableData
				if chunk.isEmpty { handle.readabilityHandler = nil }  // the end
				run.read(chunk: chunk)
			}
			process.terminationHandler = { finished in
				run.exited(status: finished.terminationStatus)
				queue.asyncAfter(deadline: .now() + outputSeconds) {
					pipe.fileHandleForReading.readabilityHandler = nil
					run.finish()
				}
			}
			do {
				try process.run()
			} catch {
				pipe.fileHandleForReading.readabilityHandler = nil
				run.exited(status: -1)
				run.finish()
				return
			}
			queue.asyncAfter(deadline: .now() + timeoutSeconds) {
				guard process.isRunning else { return }
				process.terminate()
				queue.asyncAfter(deadline: .now() + killSeconds) {
					if process.isRunning { kill(process.processIdentifier, SIGKILL) }
				}
			}
		}
	}

	/// How long a program that has ended is given for the rest of its output.
	private static let outputSeconds: TimeInterval = 1
	/// How long a program told to quit has to do so.
	private static let killSeconds: TimeInterval = 2

	static func which(name: String) -> URL? {
		augmentedPath.split(separator: ":")
			.map { URL(fileURLWithPath: String($0)).appendingPathComponent(name) }
			.first { FileManager.default.isExecutableFile(atPath: $0.path) }
	}

	/// One program's run: its output as it comes, and the result once it has ended and its output is all there.
	private final class Run: @unchecked Sendable {
		private let lock = NSLock()
		private var data = Data()
		private var status: Int32?
		private var isAtEnd = false
		private var completion: ((Result) -> Void)?

		init(completion: @escaping (Result) -> Void) { self.completion = completion }

		/// Empty: the end of it.
		func read(chunk: Data) {
			lock.withLock {
				data.append(chunk)
				if chunk.isEmpty { isAtEnd = true }
			}
			finishIfDone()
		}

		func exited(status: Int32) {
			lock.withLock { self.status = status }
			finishIfDone()
		}

		private func finishIfDone() {
			if lock.withLock({ isAtEnd && status != nil }) { finish() }
		}

		/// Returns what there is, once.
		func finish() {
			let (completion, result) = lock.withLock {
				defer { self.completion = nil }
				return (
					self.completion, Result(status: status ?? -1, output: String(decoding: data, as: UTF8.self))
				)
			}
			completion?(result)
		}
	}
}
