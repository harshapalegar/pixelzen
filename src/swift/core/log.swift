import Foundation

enum Log {
	private static let queue = DispatchQueue(label: "zen.log")
	private static let formatter: DateFormatter = {
		let formatter = DateFormatter()
		formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
		return formatter
	}()

	/// Only PixelZen.app writes the log file: tests and debug renders (`swift test`, `.build/debug/Zen`) log to
	/// stderr alone, so they never touch the user's ~/.pixelzen/zen.log.
	private static let writesToFile = Bundle.main.bundleURL.pathExtension == "app"

	/// The log is cut over to zen.log.1 past this size, so it never grows without end.
	static let maxBytes: UInt64 = 5_000_000

	/// Appends a timestamped line to ~/.pixelzen/zen.log (and stderr), off the calling thread.
	///
	/// Writes use the throwing `write(contentsOf:)`: the old `write(_:)` raised an exception on any failure (a full
	/// disk, a closed stderr) and took the app down with it, just for logging.
	static func info(message: String) {
		let line = Data("[\(formatter.string(from: Date()))] \(message)\n".utf8)
		queue.async {
			try? FileHandle.standardError.write(contentsOf: line)
			guard writesToFile else { return }
			if let handle = try? FileHandle(forWritingTo: Constants.logFile) {
				let size = (try? handle.seekToEnd()) ?? 0
				try? handle.write(contentsOf: line)
				try? handle.close()
				if size > maxBytes { rotate() }
			} else {
				// What the user says is in it: theirs to read alone.
				FileManager.default.createFile(
					atPath: Constants.logFile.path, contents: line, attributes: [.posixPermissions: 0o600])
			}
		}
	}

	/// Waits until every line so far is written: before the app exits on its own.
	static func flush() { queue.sync {} }

	private static func rotate() {
		let old = Constants.logFile.appendingPathExtension("1")
		try? FileManager.default.removeItem(at: old)
		try? FileManager.default.moveItem(at: Constants.logFile, to: old)
	}
}
