import CoreGraphics
import Foundation
import Testing

@testable import PixelZen

/// Sent ledger contract and formatting (docs/zen/SHOW-ME-PLAN.md §1.2.1 L).
@Suite struct SentItemTests {
	private func jsonObject(_ encodable: some Encodable) throws -> [String: Any] {
		let data = try JSONEncoder().encode(encodable)
		return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
	}

	@Test func rawValuesMatchBrainContract() {
		#expect(SentItem.Kind.screenshot.rawValue == "screenshot")
		#expect(SentItem.Kind.zoom.rawValue == "zoom")
		#expect(SentItem.Kind.window.rawValue == "window")
		#expect(SentItem.Kind.crop.rawValue == "crop")
		#expect(SentItem.Kind.document.rawValue == "document")
		#expect(SentItem.Kind.file.rawValue == "file")
	}

	@Test func encodesExactKeysAndOmitsNilOptionals() throws {
		let minimal = SentItem(kind: .screenshot, app: "Safari", detail: nil, redactedFields: 2, redactedWindows: [])
		let minimalObj = try jsonObject(minimal)
		#expect(Set(minimalObj.keys) == ["kind", "app", "redactedFields", "redactedWindows"])
		#expect(minimalObj["kind"] as? String == "screenshot")
		#expect(minimalObj["app"] as? String == "Safari")
		#expect(minimalObj["detail"] == nil)
		#expect(minimalObj["redactedFields"] as? Int == 2)
		#expect(minimalObj["redactedWindows"] as? [String] == [])

		let dropped = SentItem(kind: .file, app: "  ", detail: "notes.txt", redactedFields: 0, redactedWindows: [])
		let droppedObj = try jsonObject(dropped)
		#expect(Set(droppedObj.keys) == ["kind", "detail", "redactedFields", "redactedWindows"])
		#expect(droppedObj["app"] == nil)
		#expect(droppedObj["detail"] as? String == "notes.txt")

		let full = SentItem(
			kind: .screenshot, app: "Safari", detail: "marks on", redactedFields: 1, redactedWindows: ["1Password"])
		let roundTrip = try JSONDecoder().decode(SentItem.self, from: JSONEncoder().encode(full))
		#expect(roundTrip == full)
	}

	@Test func buildsFromRedactionPlan() {
		let plan = Redaction.Plan(rects: [.zero, .zero], fields: 2, apps: ["1Password", "Bitwarden"])
		let item = SentItem.from(kind: .screenshot, plan: plan, app: "Safari", detail: "marks on")
		#expect(
			item
				== SentItem(
					kind: .screenshot, app: "Safari", detail: "marks on", redactedFields: 2,
					redactedWindows: ["1Password", "Bitwarden"]))

		let empty = SentItem.from(kind: .zoom, plan: Redaction.Plan(), app: "Figma")
		#expect(empty == SentItem(kind: .zoom, app: "Figma", detail: nil, redactedFields: 0, redactedWindows: []))
	}

	@Test func documentAndDroppedFileHelpersProduceExpectedItems() {
		let pdf = DocumentContent(
			title: "Q4-report.pdf", path: "~/Desktop/Q4-report.pdf", kind: .pdf, pageCount: 38,
			sections: [DocumentContent.Section(number: 1, title: "Intro", body: "Text")], app: "Preview")
		#expect(DocumentContext.summary(for: pdf) == "Q4-report.pdf, 38 pages")
		#expect(DocumentContext.islandLine(for: pdf) == "Read Q4-report.pdf, 38 pages.")
		#expect(
			DocumentContext.sentItem(for: pdf)
				== SentItem(kind: .document, app: "Preview", detail: "Q4-report.pdf, 38 pages"))
		#expect(
			DocumentContext.sentItem(for: pdf, section: 3)
				== SentItem(kind: .document, app: "Preview", detail: "Q4-report.pdf, section 3"))

		let crop = SentItem(kind: .crop, app: "Figma")
		let combined = Controller.sentItems(
			files: [URL(fileURLWithPath: "/tmp/notes.txt"), URL(fileURLWithPath: "/Users/me/budget.csv")],
			extra: [crop])
		#expect(
			combined == [
				crop,
				SentItem(kind: .file, detail: "notes.txt"),
				SentItem(kind: .file, detail: "budget.csv"),
			])
	}

	@Test func brainBridgeOmitsSentWhenEmptyAndIncludesItWhenPresent() throws {
		let emptyControl = try jsonObject(
			BrainBridge.Command.controlResult(id: "c1", text: "Done.", isError: false, images: []))
		#expect(emptyControl["sent"] == nil)

		let emptySay = try jsonObject(BrainBridge.Command.say(text: "Hi", seq: 1))
		#expect(emptySay["sent"] == nil)

		let emptySteer = try jsonObject(BrainBridge.Command.steer(text: "Wait", seq: 2))
		#expect(emptySteer["sent"] == nil)

		let shot = SentItem(kind: .screenshot, app: "Safari", detail: nil, redactedFields: 2, redactedWindows: [])
		let controlWithSent = try jsonObject(
			BrainBridge.Command.controlResult(
				id: "c2", text: "Screenshot.", isError: false, images: ["/tmp/shot.jpg"], sent: [shot]))
		let controlSent = try #require(controlWithSent["sent"] as? [[String: Any]])
		#expect(controlSent.count == 1)
		#expect(controlSent[0]["kind"] as? String == "screenshot")
		#expect(controlSent[0]["app"] as? String == "Safari")
		#expect(controlSent[0]["detail"] == nil)
		#expect(controlSent[0]["redactedFields"] as? Int == 2)
		#expect(controlSent[0]["redactedWindows"] as? [String] == [])

		let file = SentItem(kind: .file, detail: "notes.txt")
		let sayWithSent = try jsonObject(BrainBridge.Command.say(text: "Summarize", seq: 3, sent: [file]))
		let saySent = try #require(sayWithSent["sent"] as? [[String: Any]])
		#expect(saySent.count == 1)
		#expect(saySent[0]["kind"] as? String == "file")
		#expect(saySent[0]["detail"] as? String == "notes.txt")
		#expect(saySent[0]["app"] == nil)

		let crop = SentItem(kind: .crop, app: "Figma")
		let steerWithSent = try jsonObject(BrainBridge.Command.steer(text: "And this", seq: 4, sent: [crop]))
		let steerSent = try #require(steerWithSent["sent"] as? [[String: Any]])
		#expect(steerSent.count == 1)
		#expect(steerSent[0]["kind"] as? String == "crop")
		#expect(steerSent[0]["app"] as? String == "Figma")
	}
}

@Suite struct SentLedgerTests {
	@Test func parsesFiltersAndSkipsBadOrUnknownLines() {
		let text = """
			{"at":"2026-12-07T14:02:00.123Z","sessionId":"s1","kind":"screenshot","app":"Safari","redactedFields":2,"redactedWindows":[]}
			{"at":"2026-12-07T14:03:00Z","sessionId":"s2","kind":"window","app":"1Password","redactedFields":0,"redactedWindows":["1Password"]}
			not valid json
			[]
			{"at":"2026-12-07T14:04:00.000Z","sessionId":"s1","kind":"future_kind","redactedFields":0,"redactedWindows":[]}
			{"at":"not-a-date","sessionId":"s1","kind":"file","detail":"a.txt","redactedFields":0,"redactedWindows":[]}
			{"at":"2026-12-07T14:05:00Z","sessionId":"s1","job":"t1","kind":"document","app":null,"detail":"Q4-report.pdf, 38 pages","redactedFields":0,"redactedWindows":[]}
			{"at":"2026-12-07T14:06:00.500Z","sessionId":"s1","kind":"crop","app":"Figma"}
			"""
		let entries = SentLedger.entries(text: text, sessionId: "s1")
		#expect(entries.count == 3)
		#expect(entries[0].kind == .screenshot)
		#expect(entries[0].app == "Safari")
		#expect(entries[0].redactedFields == 2)
		#expect(entries[0].job == nil)

		#expect(entries[1].kind == .document)
		#expect(entries[1].job == "t1")
		#expect(entries[1].app == nil)
		#expect(entries[1].detail == "Q4-report.pdf, 38 pages")

		#expect(entries[2].kind == .crop)
		#expect(entries[2].app == "Figma")
		#expect(entries[2].redactedFields == 0)
		#expect(entries[2].redactedWindows == [])
	}

	@Test func removesOnlyDeletedSessionsLines() {
		let keep =
			#"{"at":"2026-12-07T14:03:00Z","sessionId":"s2","kind":"file","detail":"keep.txt","redactedFields":0,"redactedWindows":[]}"#
		let future = #"{"version":2,"unknown":true}"#
		let text =
			[
				#"{"at":"2026-12-07T14:01:00Z","sessionId":"s1","kind":"screenshot","app":"Safari","redactedFields":0,"redactedWindows":[]}"#,
				keep,
				#"{"at":"2026-12-07T14:02:00Z","sessionId":"task-1","kind":"zoom","app":"Preview","redactedFields":0,"redactedWindows":[]}"#,
				future,
			].joined(separator: "\n") + "\n"

		let pruned = SentLedger.removing(sessionIds: ["s1", "task-1"], from: text)
		#expect(pruned == "\(keep)\n\(future)\n")
		#expect(SentLedger.removing(sessionIds: ["s1", "s2", "task-1"], from: keep + "\n").isEmpty)
		#expect(SentLedger.removing(sessionIds: [], from: text) == text)
	}

	@Test func atomicRemoveUpdatesFileAndPreservesPermissions() throws {
		let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zen-sent-\(UUID().uuidString)")
		try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: dir) }
		let url = dir.appendingPathComponent("sent.jsonl")

		// Missing file is a quiet no-op.
		#expect(!SentLedger.remove(sessionIds: ["s1"], from: url))
		#expect(!FileManager.default.fileExists(atPath: url.path))

		let original = """
			{"at":"2026-12-07T14:01:00Z","sessionId":"s1","kind":"file","detail":"gone.txt","redactedFields":0,"redactedWindows":[]}
			{"at":"2026-12-07T14:02:00Z","sessionId":"s2","kind":"file","detail":"stay.txt","redactedFields":0,"redactedWindows":[]}
			""" + "\n"
		try Data(original.utf8).write(to: url)

		#expect(!SentLedger.remove(sessionIds: ["other"], from: url))
		#expect(SentLedger.remove(sessionIds: ["s1"], from: url))
		let after = LineFile.text(of: url)
		#expect(SentLedger.entries(text: after, sessionId: "s1").isEmpty)
		#expect(SentLedger.entries(text: after, sessionId: "s2").map(\.detail) == ["stay.txt"])

		let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
		#expect((attrs[.posixPermissions] as? Int) == 0o600)
		let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
		#expect(files == ["sent.jsonl"])
	}

	@Test func formatsRowTextForEveryKindAndRedactionCase() {
		func entry(_ item: SentItem) -> SentLedger.Entry {
			SentLedger.Entry(at: Date(timeIntervalSince1970: 0), sessionId: "s1", job: nil, item: item)
		}

		#expect(
			entry(SentItem(kind: .screenshot, app: "Safari", redactedFields: 2)).rowText(time: "14:02")
				== "Screenshot of Safari · 2 password fields hidden · 14:02")
		#expect(
			entry(
				SentItem(
					kind: .screenshot, app: "Safari", detail: "marks on", redactedFields: 1,
					redactedWindows: ["1Password", "1Password"])
			).rowText(time: "14:02")
				== "Screenshot of Safari · marks on · 1 password field hidden · 1Password blacked out · 14:02")
		#expect(
			entry(SentItem(kind: .window, app: "1Password", redactedWindows: ["1Password"])).rowText(time: "14:03")
				== "Window of 1Password · blacked out · 14:03")
		#expect(
			entry(SentItem(kind: .window, app: "Safari", redactedWindows: ["1Password", "Bitwarden"])).rowText(
				time: "14:04")
				== "Window of Safari · 1Password, Bitwarden blacked out · 14:04")
		#expect(
			entry(SentItem(kind: .document, app: "Preview", detail: "Q4-report.pdf, 38 pages")).rowText(time: "14:05")
				== "Q4-report.pdf, 38 pages · 14:05")
		#expect(
			entry(SentItem(kind: .crop, app: "Figma")).rowText(time: "14:06")
				== "Picture from Figma · 14:06")
		#expect(
			entry(SentItem(kind: .crop)).rowText(time: "14:06")
				== "Picture from screen · 14:06")
		#expect(
			entry(SentItem(kind: .file, detail: "notes.txt")).rowText(time: "14:07")
				== "Dropped file notes.txt · 14:07")
		#expect(
			entry(SentItem(kind: .zoom, app: "Safari")).rowText(time: "14:08")
				== "Zoomed view of Safari · 14:08")
		#expect(
			entry(SentItem(kind: .screenshot)).rowText(time: "")
				== "Screenshot")

		for kind in [SentItem.Kind.screenshot, .zoom, .window, .crop, .document, .file] {
			#expect(!entry(SentItem(kind: kind)).symbol.isEmpty)
		}
	}
}
