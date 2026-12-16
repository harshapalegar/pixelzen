import Foundation
import Testing

@testable import PixelZen

/// The files kept as one JSON object per line: what a crash or a full disk leaves in one mustn't take the rest along.
@Suite final class LineFileTests {
	private let folder: URL

	init() throws {
		folder = FileManager.default.temporaryDirectory.appendingPathComponent("zen-lines-\(UUID().uuidString)")
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
	}

	deinit { try? FileManager.default.removeItem(at: folder) }

	private func file(_ name: String, bytes: Data? = nil) throws -> URL {
		let url = folder.appendingPathComponent(name)
		if let bytes { try bytes.write(to: url) }
		return url
	}

	@Test func aNewFileIsOnlyYours() throws {
		let url = try file("new.jsonl")
		#expect(LineFile.append(Data(#"{"a":1}"#.utf8), to: url))
		#expect(LineFile.append(Data(#"{"a":2}"#.utf8), to: url))
		#expect(LineFile.text(of: url) == "{\"a\":1}\n{\"a\":2}\n")
		let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
		#expect(mode == 0o600)
	}

	/// A line cut short keeps to itself: the next one ran on from it, and both were lost.
	@Test func aLineAfterOneCutShortStartsAfresh() throws {
		let url = try file("cut.jsonl", bytes: Data("{\"a\":1}\n{\"a\":".utf8))
		#expect(LineFile.append(Data(#"{"a":3}"#.utf8), to: url))
		#expect(LineFile.lines(in: LineFile.text(of: url)).map(String.init) == [#"{"a":1}"#, #"{"a":"#, #"{"a":3}"#])
	}

	@Test func aFolderThatIsNotThereIsNotWrittenTo() throws {
		let url = folder.appendingPathComponent("missing/file.jsonl")
		#expect(!LineFile.append(Data("{}".utf8), to: url))
		#expect(LineFile.text(of: url) == "")
	}

	/// Half a character (the cut fell inside one) made the whole file unreadable, and every thread and task vanished.
	@Test func halfACharacterHidesOnlyItsOwnLine() throws {
		let id = "11111111-2222-3333-4444-555555555555"
		let other = "66666666-2222-3333-4444-555555555555"
		var bytes = Data(
			"{\"sessionId\":\"\(id)\",\"at\":\"2026-12-01T10:00:00.000Z\"}\n{\"sessionId\":\"x\",\"title\":\"".utf8)
		bytes.append(0xE2)  // the first third of a "…"
		let url = try file("threads.jsonl", bytes: bytes)
		#expect((try? String(contentsOf: url, encoding: .utf8)) == nil)
		LineFile.append(Data(#"{"sessionId":"\#(other)","at":"2026-12-02T10:00:00.000Z"}"#.utf8), to: url)
		#expect(ThreadIndex.records(indexText: LineFile.text(of: url)).map(\.sessionId) == [id, other])
	}

	/// A title can hold another kind of line break, as JSON allows; the line was split there and lost.
	@Test func onlyANewlineEndsALine() {
		let line =
			"{\"taskId\":\"t1\",\"name\":\"Plan\u{2028}B\u{85}C\",\"sessionId\":\"s1\",\"at\":\"2026-12-01T10:00:00.000Z\"}"
		#expect(LineFile.lines(in: line + "\n" + line + "\n\n").count == 2)
		#expect(TaskIndex.records(text: line).map(\.taskId) == ["t1"])
	}
}

/// Dictations, kept for a week in their own file.
@Suite @MainActor struct DictationHistoryTests {
	private let file = FileManager.default.temporaryDirectory
		.appendingPathComponent("zen-dictations-\(UUID().uuidString).jsonl")

	private func loaded() async -> DictationHistory {
		let history = DictationHistory(file: file)
		history.load()
		history.settle()
		// What it read arrives in the main queue's next turn.
		await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
		return history
	}

	/// Another launch's dictations, all in the file.
	private func dictated(_ texts: String...) {
		let history = DictationHistory(file: file)
		for text in texts { history.add(text: text, app: nil) }
		history.settle()
	}

	private func daysAgo(_ days: Double) -> Date { Date().addingTimeInterval(-days * 86_400) }

	@Test func dictationsComeBackNewestFirst() async {
		defer { try? FileManager.default.removeItem(at: file) }
		let history = DictationHistory(file: file)
		history.add(text: "one", app: "Notes")
		history.add(text: "two", app: nil)
		#expect(history.records.map(\.text) == ["two", "one"])
		history.settle()
		let again = await loaded()
		#expect(again.records.map(\.text) == ["two", "one"])
		#expect(again.last?.app == nil)
	}

	/// A line break that isn't "\n" inside a dictation split its line, and the next launch dropped it for good.
	@Test func aDictationWithAnotherKindOfLineBreakIsKept() async {
		defer { try? FileManager.default.removeItem(at: file) }
		dictated("first\u{2028}second\nthird")
		let history = await loaded()
		#expect(history.records.map(\.text) == ["first\u{2028}second\nthird"])
	}

	/// One damaged line hid every dictation, and what was past its week stayed in the file.
	@Test func aDamagedLineGoesAloneAndOldOnesStillGo() async throws {
		defer { try? FileManager.default.removeItem(at: file) }
		let writer = DictationHistory(file: file)
		writer.add(text: "old", app: nil, at: daysAgo(8))
		writer.add(text: "recent", app: nil, at: daysAgo(6))
		writer.settle()
		let handle = try FileHandle(forWritingTo: file)
		try handle.seekToEnd()
		try handle.write(contentsOf: Data([0x7B, 0xE2]))
		try handle.close()
		writer.add(text: "new", app: nil)
		writer.settle()
		let history = await loaded()
		#expect(history.records.map(\.text) == ["new", "recent"])
		let kept = try String(contentsOf: file, encoding: .utf8)
		#expect(!kept.contains("old") && kept.split(separator: "\n").count == 2)
	}

	/// Zen stays open for weeks; the week was only kept to at launch.
	@Test func oldOnesGoWhileZenStaysOpen() async throws {
		defer { try? FileManager.default.removeItem(at: file) }
		let history = DictationHistory(file: file)
		history.add(text: "monday", app: nil, at: daysAgo(5))
		history.add(text: "today", app: nil)
		history.prune()
		#expect(history.records.count == 2)
		history.prune(now: Date().addingTimeInterval(3 * 86_400))
		#expect(history.records.map(\.text) == ["today"])
		history.settle()
		#expect(try !String(contentsOf: file, encoding: .utf8).contains("monday"))
		#expect(await loaded().records.map(\.text) == ["today"])
	}

	@Test func clearingLeavesNoFile() async {
		defer { try? FileManager.default.removeItem(at: file) }
		let history = DictationHistory(file: file)
		history.add(text: "secret", app: nil)
		history.clear()
		history.settle()
		#expect(history.records.isEmpty && !FileManager.default.fileExists(atPath: file.path))
		history.add(text: "after", app: nil)
		history.settle()
		#expect(await loaded().records.map(\.text) == ["after"])
	}

	/// Dictated before the file was read: it stayed first, and what was read used to replace it.
	@Test func oneDictatedBeforeTheFileWasReadStaysFirst() async {
		defer { try? FileManager.default.removeItem(at: file) }
		dictated("earlier")
		let history = DictationHistory(file: file)
		history.load()
		history.add(text: "just now", app: nil)
		history.settle()
		await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
		#expect(history.records.map(\.text) == ["just now", "earlier"])
	}
}
