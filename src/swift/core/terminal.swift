import AppKit

/// Runs a shell command in a new Terminal window the user can see and interact with (sign-ins,
/// installers). Uses a temporary .command file, which needs no Automation permission.
enum Terminal {
	/// `done` is called on the main thread if the command succeeds (within `waitSeconds`).
	static func run(command: String, waitSeconds: TimeInterval = 15 * 60, done: (() -> Void)? = nil) {
		let id = UUID().uuidString
		let directory = FileManager.default.temporaryDirectory
		let file = directory.appendingPathComponent("zen-\(id).command")
		let marker = directory.appendingPathComponent("zen-\(id).done")
		do {
			try script(command: command, marker: marker).write(to: file, atomically: true, encoding: .utf8)
			try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
			NSWorkspace.shared.open(file)
		} catch {
			Log.info(message: "terminal: couldn't open \(command): \(error)")
			return
		}
		guard let done else { return }
		let deadline = Date().addingTimeInterval(waitSeconds)
		let timer = Timer(timeInterval: 1, repeats: true) { timer in
			let isDone = FileManager.default.fileExists(atPath: marker.path)
			guard isDone || Date() > deadline else { return }
			timer.invalidate()
			try? FileManager.default.removeItem(at: marker)
			if isDone { done() }
		}
		RunLoop.main.add(timer, forMode: .common)
	}

	/// What the window runs: the command, then whether it worked. It used to say "Done" also when it hadn't.
	static func script(command: String, marker: URL) -> String {
		"""
		#!/bin/zsh -l
		clear
		echo "Zen: running \\`\(command.replacingOccurrences(of: "`", with: "'"))\\`"
		echo
		\(command)
		zen_status=$?
		echo
		if [[ $zen_status -eq 0 ]]; then
			: > '\(marker.path)'
			echo "Done. You can close this window and return to Zen."
		else
			echo "That didn't work. Try again, or close this window and return to Zen."
		fi
		"""
	}
}
