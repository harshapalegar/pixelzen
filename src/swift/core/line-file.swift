import Foundation

/// The files Zen keeps as one JSON object per line: threads.jsonl, tasks.jsonl, dictations.jsonl.
enum LineFile {
	private static let newline = UInt8(ascii: "\n")

	/// The file's text, whatever it holds. Read as strict UTF-8, one character cut in half (a line cut short by a crash
	/// or a full disk) made the whole file unreadable, and every thread and task in it disappeared.
	static func text(of url: URL) -> String {
		(try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) } ?? ""
	}

	/// Its lines. Only "\n" ends one: a title or a dictation can hold another kind of line break, as JSON allows.
	static func lines(in text: String) -> [Substring] {
		text.split(separator: "\n")
	}

	/// Adds a line on a line of its own: after one cut short it ran on from it, and both were lost. O_APPEND keeps it
	/// from landing inside one the brain is adding. Whether all of it was written.
	@discardableResult static func append(_ line: Data, to url: URL) -> Bool {
		let fd = open(url.path, O_RDWR | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
		guard fd >= 0 else { return false }
		defer { close(fd) }
		let end = lseek(fd, 0, SEEK_END)
		var last = newline
		let isMidLine = end > 0 && pread(fd, &last, 1, end - 1) == 1 && last != newline
		let bytes = Array((isMidLine ? Data([newline]) : Data()) + line + Data([newline]))
		return write(fd, bytes, bytes.count) == bytes.count
	}
}
