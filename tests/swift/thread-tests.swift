import Foundation
import Testing

@testable import PixelZen

@Suite struct ThreadTranscriptTests {
	private func jsonl(_ entries: [[String: Any]]) -> Data {
		Data(
			entries.map { String(data: try! JSONSerialization.data(withJSONObject: $0), encoding: .utf8)! }
				.joined(separator: "\n").utf8)
	}

	@Test func splitsZenNotesFromTheRequest() {
		let (request, notes) = TranscriptParser.splitNotes(
			text: "[A background task finished.]\n\n[You are running this as a task.]\n\nOpen Notes [please]")
		#expect(request == "Open Notes [please]")
		#expect(notes == ["A background task finished.", "You are running this as a task."])
	}

	/// A note whose task answered in several paragraphs was shown as something you'd said, and could name the thread.
	@Test func aNoteThatQuotesParagraphsIsStillANote() {
		let note =
			"Task \"Hotels\" finished; the user was already told. Last request: \"x\". Result: One.\n\nTwo [1]\n\nThree."
		let (request, notes) = TranscriptParser.splitNotes(
			text: "[Two]\n\n[\(note)]\n\nBook the first\n\n[x] with breakfast")
		#expect(request == "Book the first\n\n[x] with breakfast")
		#expect(notes.count == 2 && notes.last?.hasPrefix("Task \"Hotels\"") == true)
		#expect(TranscriptParser.splitNotes(text: "[1] is cheaper\n\nAnd [2]").request == "[1] is cheaper\n\nAnd [2]")
		#expect(TranscriptParser.splitNotes(text: "[Task \"x\" is mine\n\nstill mine").notes.isEmpty)
		#expect(TranscriptParser.splitNotes(text: "").request == "")
	}

	/// The window shows what happened, not what Zen told the engine about it.
	@Test(arguments: [
		(
			"Task \"Find the \"best\" hotel\" finished; the user was already told. Result: x",
			"Find the \"best\" hotel finished"
		),
		("Task \"Hotels\" failed; the user was already told. Result: \"a\" finished", "Hotels failed"),
		(
			"The user sent task \"Hotels\" a message from the Threads window: \"only \"cheap\" ones\"",
			"You messaged Hotels: only \"cheap\" ones"
		),
		(
			"The user cut you off while you were answering. They heard none of it. Take what they say now as a correction",
			"You cut in"
		),
		(
			"Added by the user while you were working on their last request: take it into account.",
			"Added while Zen was working"
		),
		(
			"This is a new conversation: the last one went quiet. How it ended, for context only;\nUser: x\nYou: y",
			"New conversation, with a recap of the last one"
		),
		(
			"Zen did this on its own, without you: the user said \"mute\" and Zen answered \"Muted.\".",
			"Zen did this on its own: mute"
		),
		(
			"Zen answered small talk on its own: the user said \"hi\" and Zen said \"Hey!\".",
			"Zen answered on its own: hi"
		),
		("The user ended the conversation with \"bye\"; Zen went quiet on its own.", "You ended the conversation: bye"),
		("Attached file: /Users/me/a b.png", "a b.png"),
		("Attached file: /Users/me/a.png]\n[Attached file: /tmp/b.pdf", "a.png, b.pdf"),
		("Something new", "Something new"),
	])
	func notesReadAsWhatHappened(note: String, shown: String) {
		#expect(TranscriptParser.describe(note: note)?.text == shown)
	}

	@Test func whatZenAppendsIsOneOfItsNotes() {
		let files = [URL(fileURLWithPath: "/tmp/a [1].png"), URL(fileURLWithPath: "/tmp/b.pdf")]
		let (request, notes) = TranscriptParser.splitNotes(
			text: Controller.message(text: "What are these?", files: files))
		#expect(request == "What are these?")
		#expect(notes.compactMap { TranscriptParser.describe(note: $0)?.text } == ["a [1].png, b.pdf"])
	}

	@Test func namesTools() {
		#expect(TranscriptParser.displayName(tool: "mcp__zen__look_at_screen") == "look at screen")
		#expect(TranscriptParser.displayName(tool: "mcp__github__get_issue") == "github · get_issue")
		#expect(TranscriptParser.displayName(tool: "Bash") == "Bash")
	}

	@Test func parsesATurnWithToolsAndUsage() {
		let data = jsonl([
			["type": "attachment", "uuid": "a0"],
			[
				"type": "user", "uuid": "u1", "timestamp": "2026-11-17T08:40:50.924Z",
				"message": ["role": "user", "content": "[Note]\n\nWhat's on my calendar?"],
			],
			[
				"type": "assistant", "uuid": "a1", "timestamp": "2026-11-17T08:40:52.000Z",
				"message": [
					"model": "claude-opus-5-5",
					"usage": ["input_tokens": 2, "cache_read_input_tokens": 1000, "cache_creation_input_tokens": 500],
					"content": [
						["type": "thinking", "thinking": ""],
						[
							"type": "tool_use", "id": "t1", "name": "Bash",
							"input": ["command": "icalBuddy", "description": "List today's events"],
						],
					],
				],
			],
			[
				"type": "user", "uuid": "u2", "timestamp": "2026-11-17T08:40:53.000Z",
				"message": [
					"role": "user",
					"content": [
						["type": "tool_result", "tool_use_id": "t1", "content": "10:00 Standup", "is_error": false]
					],
				],
			],
			[
				"type": "assistant", "uuid": "s1", "isSidechain": true,
				"message": ["content": [["type": "text", "text": "subagent chatter"]]],
			],
			[
				"type": "assistant", "uuid": "a2", "timestamp": "2026-11-17T08:40:55.000Z",
				"message": [
					"model": "claude-opus-5-5", "content": [["type": "text", "text": "Just standup at ten."]],
				],
			],
		])
		let transcript = TranscriptParser.parse(data: data)
		#expect(transcript.title == "What's on my calendar?")
		#expect(transcript.model == "claude-opus-5-5")
		#expect(transcript.contextTokens == 1502)
		#expect(transcript.items.count == 3)
		#expect(transcript.items[0].kind == .user(text: "What's on my calendar?", notes: ["Note"]))
		guard case .tool(let call) = transcript.items[1].kind else {
			Issue.record("expected a tool call")
			return
		}
		#expect(call.summary == "List today's events")
		#expect(call.result == ToolResult(text: "10:00 Standup", images: [], isError: false))
		#expect(transcript.items[2].kind == .assistant(text: "Just standup at ten."))
		#expect(TranscriptParser.title(data: data) == "What's on my calendar?")
	}

	@Test func showsCompactionAndMarksForkedHistory() {
		let data = jsonl([
			[
				"type": "user", "uuid": "u1", "timestamp": "2026-11-17T08:00:00.000Z",
				"message": ["content": "Earlier request"],
			],
			[
				"type": "system", "subtype": "compact_boundary", "uuid": "c1", "timestamp": "2026-11-17T09:00:00.000Z",
				"compactMetadata": ["trigger": "auto", "preTokens": 167_000],
			],
			[
				"type": "user", "uuid": "u2", "isCompactSummary": true, "timestamp": "2026-11-17T09:00:01.000Z",
				"message": ["content": "Summary of what happened"],
			],
		])
		let since = TranscriptParser.parseDate("2026-11-17T08:30:00.000Z")
		let transcript = TranscriptParser.parse(data: data, since: since)
		#expect(transcript.items.map(\.isInherited) == [true, false, false])
		#expect(transcript.items[1].kind == .compaction(trigger: "auto", tokensBefore: 167_000))
		#expect(transcript.items[2].kind == .summary(text: "Summary of what happened"))
	}
}

@Suite struct ThreadIndexTests {
	@Test func mergesStartsAndMoves() {
		let records = ThreadIndex.records(
			indexText: """
				{"sessionId":"s1","job":null,"forkedFrom":null,"at":"2026-11-17T08:00:00.000Z"}
				{"sessionId":"s2","job":"j2","forkedFrom":"s1","at":"2026-11-17T08:05:00.000Z"}
				{"sessionId":"s1","job":"j9","forkedFrom":null,"at":"2026-11-17T08:10:00.000Z"}
				not json
				""")
		let merged = ThreadIndex.merge(records: records)
		#expect(merged.count == 2)
		#expect(merged["s1"]?.job == "j9")
		#expect(merged["s1"]?.at == TranscriptParser.parseDate("2026-11-17T08:00:00.000Z"))
		#expect(merged["s2"]?.forkedFrom == "s1")
	}

	@Test func readsSessionsFromTheLog() {
		let records = ThreadIndex.records(
			logText: """
				[2026-11-17 14:10:11.342] brain: session cb5dce2e-4c48-4f6e-8c51-117f4561f528 model=claude-opus-5-5 effort=medium job=j07754f71
				[2026-11-15 19:39:52.548] brain: session 0a192b00-c306-4887-aba6-629f83bb48be model=claude-fable-5-2
				[2026-11-15 19:39:52.600] brain: mcp servers: zen=connected
				""")
		#expect(
			records.map(\.sessionId) == [
				"cb5dce2e-4c48-4f6e-8c51-117f4561f528", "0a192b00-c306-4887-aba6-629f83bb48be",
			])
		#expect(records.map(\.job) == ["j07754f71", nil])
	}
}

@Suite struct ThreadRemovalTests {
	private let thread = "01a236c7-aaaa-7a72-bd44-b71245d117e0"
	private let other = "01a236c7-bbbb-7a72-bd44-b71245d117e1"

	private func summary(id: String) -> ThreadSummary {
		ThreadSummary(
			id: id, startedAt: .distantPast, transcriptURL: URL(fileURLWithPath: "/tmp/\(id).jsonl"), title: id,
			lastActivity: .distantPast)
	}

	private func task(id: String, threadId: String?, sessionId: String) -> TaskSummary {
		TaskSummary(id: id, name: id, threadId: threadId, sessionId: sessionId, startedAt: .distantPast)
	}

	@Test func aDeletedThreadDoesNotComeBackBeforeItsFilesGo() {
		let (threads, tasks) = ThreadStore.shown(
			threads: [summary(id: thread), summary(id: other), summary(id: "task-session"), summary(id: "other-task")],
			tasks: [
				task(id: "t1", threadId: thread, sessionId: "task-session"),
				task(id: "t2", threadId: other, sessionId: "other-task"),
				task(id: "t3", threadId: nil, sessionId: "loose"),
			], without: [thread])
		#expect(threads.map(\.id) == [other])  // nor its task's session as a thread of its own
		#expect(tasks.map(\.id) == ["t2", "t3"])
	}

	@Test func findsCodexsOwnTranscripts() throws {
		let home = FileManager.default.temporaryDirectory.appendingPathComponent("zen-codex-\(UUID().uuidString)")
		defer { try? FileManager.default.removeItem(at: home) }
		func add(_ path: String) throws -> String {
			let file = home.appendingPathComponent(path)
			try FileManager.default.createDirectory(
				at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
			try Data("{}".utf8).write(to: file)
			return path
		}
		let wanted = try [
			add("sessions/2026/12/03/rollout-2026-12-03T10-00-00-\(thread).jsonl"),
			add("archived_sessions/rollout-2026-12-01T10-00-00-\(thread).jsonl"),
		]
		_ = try add("sessions/2026/12/03/rollout-2026-12-03T11-00-00-\(other).jsonl")
		_ = try add("sessions/2026/12/03/\(thread).txt")
		_ = try add("auth.json")
		func found(_ ids: [String]) -> Set<String> {
			Set(
				ThreadStore.codexTranscripts(sessionIds: ids, home: home)
					.map {
						String(
							$0.resolvingSymlinksInPath().path.dropFirst(home.resolvingSymlinksInPath().path.count + 1))
					})
		}
		#expect(found([thread]) == Set(wanted))
		#expect(found(["2026", "", "rollout-", "../.."]).isEmpty)  // only a whole session id
		#expect(ThreadStore.codexTranscripts(sessionIds: [thread], home: home.appendingPathComponent("none")).isEmpty)
	}
}

@Suite struct AgoTests {
	@Test func saysWhen() {
		let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
		#expect(Format.ago(date: now.addingTimeInterval(-20), now: now) == "just now")
		#expect(Format.ago(date: now.addingTimeInterval(-300), now: now) == "5m ago")
	}
}
