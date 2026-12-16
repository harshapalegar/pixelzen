import AppKit
import CoreGraphics
import Foundation
import Testing

@testable import PixelZen

@Suite struct SketchStoreTests {
	private func tempRoot() throws -> URL {
		let url = FileManager.default.temporaryDirectory
			.appendingPathComponent("zen-sketch-store-tests-\(UUID().uuidString)", isDirectory: true)
		try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
		return url
	}

	private func sampleDrawing(label: String = "Circle around Inspector", drawSeconds: Double = 0.35) -> CanvasDrawing {
		CanvasDrawing(
			strokes: [
				CanvasStroke(
					points: [CGPoint(x: 100, y: 120), CGPoint(x: 200, y: 120), CGPoint(x: 150, y: 210)],
					closed: true, width: 3.5, fill: .line, colour: .sky, opacity: 0.95, style: .ink,
					drawSeconds: drawSeconds),
				CanvasStroke(
					points: [CGPoint(x: 10, y: 20), CGPoint(x: 90, y: 20)],
					closed: false, width: 12, fill: .marker, colour: .sun, opacity: 0.4, style: .pixel,
					drawSeconds: 0.2),
				CanvasStroke(
					points: [CGPoint(x: 300, y: 300), CGPoint(x: 320, y: 300), CGPoint(x: 310, y: 320)],
					closed: true, width: 1, fill: .solid, colour: .mint, opacity: 1, style: .neon,
					drawSeconds: 0.1),
			],
			texts: [
				CanvasText(
					text: "Inspector", frame: CGRect(x: 100, y: 80, width: 110, height: 24),
					fontSize: 15, isBold: true, bare: false, colour: .paper, isCentred: false),
				CanvasText(
					text: "1", frame: CGRect(x: 40, y: 40, width: 26, height: 26),
					fontSize: 14, isBold: true, bare: true, colour: .coral, isCentred: true),
			],
			accessibilityLabel: label)
	}

	private func sampleSketch(
		id: String = "sketch-1", sessionId: String = "11111111-2222-3333-4444-555555555555",
		createdAt: Date = Date(timeIntervalSince1970: 1_700_000_000),
		steps: [SavedSketch.Step]? = nil
	) -> SavedSketch {
		SavedSketch(
			id: id,
			sessionId: sessionId,
			createdAt: createdAt,
			caption: "Look here",
			summary: "circle around \"Inspector\", arrow to \"Timeline\"",
			displayFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
			screenshotFilename: "\(id).jpg",
			steps: steps ?? [
				SavedSketch.Step(drawing: sampleDrawing(label: "Circle around Inspector"), say: 0, revealOffset: 0),
				SavedSketch.Step(
					drawing: sampleDrawing(label: "Arrow to Timeline", drawSeconds: 0.4), say: 1, revealOffset: 1.4),
			])
	}

	// MARK: - Codable

	@Test func canvasDrawingAndSavedSketchRoundTrip() throws {
		let original = sampleSketch()
		let encoder = JSONEncoder()
		encoder.dateEncodingStrategy = .iso8601
		let data = try encoder.encode(original)

		let decoder = JSONDecoder()
		decoder.dateDecodingStrategy = .iso8601
		let decoded = try decoder.decode(SavedSketch.self, from: data)
		#expect(decoded == original)
		#expect(decoded.steps.count == 2)
		#expect(decoded.steps[0].drawing.strokes.map(\.fill) == [.line, .marker, .solid])
		#expect(decoded.steps[0].drawing.strokes.map(\.style) == [.ink, .pixel, .neon])
		#expect(decoded.steps[0].drawing.texts[1].bare == true)
		#expect(decoded.steps[0].drawing.texts[1].isCentred == true)
	}

	// MARK: - Persistence & deletion

	@Test func saveLoadUpdateAndPermissionsInPrivateFolder() throws {
		let root = try tempRoot()
		defer { try? FileManager.default.removeItem(at: root) }

		let sessionId = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
		let first = sampleSketch(id: "s-1", sessionId: sessionId, createdAt: Date(timeIntervalSince1970: 1_700_000_010))
		let second = sampleSketch(
			id: "s-2", sessionId: sessionId, createdAt: Date(timeIntervalSince1970: 1_700_000_020))
		let fakeJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])

		// Save out of chronological order; load should return oldest first.
		#expect(SketchStore.save(second, screenshotJPEG: fakeJPEG, root: root))
		#expect(SketchStore.save(first, screenshotJPEG: fakeJPEG, root: root))

		let loaded = SketchStore.load(sessionId: sessionId, root: root)
		#expect(loaded.map(\.id) == ["s-1", "s-2"])
		#expect(loaded[0] == first)

		let imageURL = try #require(SketchStore.screenshotURL(for: first, root: root))
		#expect(try Data(contentsOf: imageURL) == fakeJPEG)

		// Verify 0o600 permissions on JSON and JPEG and 0o700 on the sketches directory.
		let dir = try #require(SketchStore.directory(for: sessionId, root: root))
		let jsonURL = dir.appendingPathComponent("s-1.json")
		let dirMode = (try FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int) ?? 0
		let jpgMode = (try FileManager.default.attributesOfItem(atPath: imageURL.path)[.posixPermissions] as? Int) ?? 0
		let jsonMode = (try FileManager.default.attributesOfItem(atPath: jsonURL.path)[.posixPermissions] as? Int) ?? 0
		#expect((dirMode & 0o777) == 0o700)
		#expect((jpgMode & 0o777) == 0o600)
		#expect((jsonMode & 0o777) == 0o600)

		// Updating JSON with screenshotJPEG: nil preserves the existing JPEG while updating reveal offsets.
		var updated = first
		updated.steps[1].revealOffset = 2.75
		#expect(SketchStore.save(updated, screenshotJPEG: nil, root: root))
		let reloaded = SketchStore.load(sessionId: sessionId, root: root)
		#expect(reloaded[0].steps[1].revealOffset == 2.75)
		#expect(try Data(contentsOf: imageURL) == fakeJPEG)

		// Signature reflects file count.
		let sig = SketchStore.directorySignature(sessionId: sessionId, root: root)
		#expect(sig.count == 2)
		#expect(sig.modified != nil)
	}

	@Test func rejectsPathTraversalIdentifiers() throws {
		let root = try tempRoot()
		defer { try? FileManager.default.removeItem(at: root) }

		#expect(SketchStore.directory(for: "../escape", root: root) == nil)
		#expect(SketchStore.directory(for: "a/b", root: root) == nil)
		#expect(SketchStore.directory(for: "", root: root) == nil)

		let bad = SavedSketch(
			id: "../bad", sessionId: "good-session", createdAt: Date(), caption: nil, summary: "",
			displayFrame: CGRect(x: 0, y: 0, width: 100, height: 100), screenshotFilename: "ok.jpg", steps: [])
		#expect(!SketchStore.save(bad, screenshotJPEG: Data([1, 2, 3]), root: root))
	}

	@Test func deleteRemovesThreadSketchesAndLeavesOthersIntact() throws {
		let root = try tempRoot()
		defer { try? FileManager.default.removeItem(at: root) }

		let goneId = "11111111-1111-1111-1111-111111111111"
		let keptId = "22222222-2222-2222-2222-222222222222"
		#expect(SketchStore.save(sampleSketch(id: "s1", sessionId: goneId), screenshotJPEG: Data([1]), root: root))
		#expect(SketchStore.save(sampleSketch(id: "s2", sessionId: keptId), screenshotJPEG: Data([2]), root: root))

		SketchStore.delete(sessionIds: [goneId], root: root)

		#expect(SketchStore.load(sessionId: goneId, root: root).isEmpty)
		#expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(goneId).path))
		#expect(SketchStore.load(sessionId: keptId, root: root).map(\.id) == ["s2"])
	}

	@Test func currentSessionIdResolvesForegroundAndBackgroundTask() throws {
		let root = try tempRoot()
		defer { try? FileManager.default.removeItem(at: root) }

		let sessionFile = root.appendingPathComponent("session")
		let tasksFile = root.appendingPathComponent("tasks.jsonl")
		try "main-session-123\n".write(to: sessionFile, atomically: true, encoding: .utf8)
		let taskLine =
			#"{"taskId":"t-9","sessionId":"task-session-999","name":"Inspect","at":"2026-12-01T10:00:00.000Z"}"#
		try "\(taskLine)\n".write(to: tasksFile, atomically: true, encoding: .utf8)

		#expect(
			SketchStore.currentSessionId(job: nil, sessionFile: sessionFile, tasksFile: tasksFile) == "main-session-123"
		)
		#expect(
			SketchStore.currentSessionId(job: "t-9", sessionFile: sessionFile, tasksFile: tasksFile)
				== "task-session-999")
		#expect(
			SketchStore.currentSessionId(job: "unknown", sessionFile: sessionFile, tasksFile: tasksFile)
				== "main-session-123")
	}

	// MARK: - Replay timing

	@Test func replayTimingPreservesOrderClampsGapsAndHonoursReduceMotion() {
		let steps = [
			SavedSketch.Step(drawing: sampleDrawing(drawSeconds: 0.35), say: 0, revealOffset: 0),
			SavedSketch.Step(drawing: sampleDrawing(drawSeconds: 0.35), say: 1, revealOffset: 0.05),
			SavedSketch.Step(drawing: sampleDrawing(drawSeconds: 0.35), say: 2, revealOffset: 8.5),
		]
		let offsets = SketchReplayTiming.schedule(for: steps, reduceMotion: false)
		#expect(offsets.count == 3)
		#expect(offsets[0] == 0)
		// Second step respects natural/minimum gap rather than piling up at 0.05 s.
		#expect(offsets[1] >= SketchReplayTiming.minimumStepGap)
		// Third step clamps the huge 8.45 s recorded gap to maximumStepGap.
		#expect(abs((offsets[2] - offsets[1]) - SketchReplayTiming.maximumStepGap) < 0.001)

		let reduced = SketchReplayTiming.schedule(for: steps, reduceMotion: true)
		#expect(reduced == [0, 0, 0])
	}

	// MARK: - Thread timeline integration

	@Test func timelineInsertsSketchesChronologicallyWithoutBreakingExistingTurns() {
		let t0 = Date(timeIntervalSinceReferenceDate: 5000)
		let items: [TranscriptItem] = [
			TranscriptItem(id: "u1", date: t0, isInherited: false, kind: .user(text: "Explain this", notes: [])),
			TranscriptItem(
				id: "tool1", date: t0.addingTimeInterval(1), isInherited: false,
				kind: .tool(
					ToolCall(
						id: "tool1", name: "mcp__zen__sketch", input: "",
						result: ToolResult(text: "Drew 2 shapes", images: [], isError: false), summary: ""))),
			TranscriptItem(
				id: "a1", date: t0.addingTimeInterval(6), isInherited: false,
				kind: .assistant(text: "Start with the Inspector, then look at the Timeline.")),
			TranscriptItem(
				id: "u2", date: t0.addingTimeInterval(20), isInherited: false, kind: .user(text: "Thanks", notes: [])),
			TranscriptItem(
				id: "a2", date: t0.addingTimeInterval(22), isInherited: false, kind: .assistant(text: "Anytime.")),
		]
		let sketch = sampleSketch(id: "sk-1", createdAt: t0.addingTimeInterval(2))

		// Empty sketches keeps original entries unchanged.
		let withoutSketches = TimelineEntry.make(items: items, isLive: false, isShowingInherited: false)
		#expect(withoutSketches.map(\.id) == ["u1", "work-tool1", "a1", "u2", "a2"])

		// With sketch at t+2, it sits between work (t+0) and reply (t+6).
		let withSketches = TimelineEntry.make(
			items: items, isLive: false, isShowingInherited: false, sketches: [sketch])
		#expect(withSketches.map(\.id) == ["u1", "work-tool1", "sketch-sk-1", "a1", "u2", "a2"])

		// In a live turn (no reply yet), the sketch appears right after the running work block.
		let liveItems = Array(items.prefix(2))
		let liveEntries = TimelineEntry.make(
			items: liveItems, isLive: true, isShowingInherited: false, sketches: [sketch])
		#expect(liveEntries.map(\.id) == ["u1", "work-tool1", "sketch-sk-1"])
	}

	// MARK: - Replay view using ScreenCanvas.build

	@MainActor @Test func overlayViewBuildsScreenCanvasLayersForThumbnailAndReplay() {
		let sketch = sampleSketch()
		let view = SketchOverlayNSView(frame: NSRect(x: 0, y: 0, width: 480, height: 300))

		// Thumbnail (replayToken == 0) renders every step immediately via ScreenCanvas.build.
		view.configure(sketchID: sketch.id, steps: sketch.steps, displayFrame: sketch.displayFrame, replayToken: 0)
		let canvasLayer = view.layer?.sublayers?.first
		#expect(canvasLayer?.sublayers?.count == 2)

		// Replay (replayToken == 1) starts at step 0 immediately and schedules step 1.
		view.configure(sketchID: sketch.id, steps: sketch.steps, displayFrame: sketch.displayFrame, replayToken: 1)
		let initialCount = canvasLayer?.sublayers?.count ?? 0
		#expect(initialCount >= 1)
	}

	// MARK: - SketchSession archiving never writes to SentLedger

	@MainActor @Test func sketchSessionArchivesLocallyWithoutTouchingSentLedger() async throws {
		let root = try tempRoot()
		defer { try? FileManager.default.removeItem(at: root) }

		let sessionId = "33333333-4444-5555-6666-777777777777"
		let sentFile = root.appendingPathComponent("sent.jsonl")
		let fakeJPEG = Data([0xFF, 0xD8, 0xFF, 0xD9])

		var now: TimeInterval = 100
		let session = SketchSession(observesMac: false, clock: { now })
		session.isSilent = { false }

		let displayFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
		let resolved = SketchTarget.ResolvedSketch(
			shapes: [
				SketchTarget.ResolvedShape(
					index: 0,
					shape: .circle,
					target: SketchTarget.ResolvedTarget(
						frame: CGRect(x: 120, y: 120, width: 60, height: 60),
						anchor: .region(rect: CGRect(x: 120, y: 120, width: 60, height: 60), window: nil),
						label: "Inspector",
						app: "Final Cut Pro",
						displayFrame: displayFrame,
						windowID: nil),
					to: nil,
					say: 0,
					style: .ink,
					colour: .sky,
					seed: 1,
					drawing: sampleDrawing(label: "Circle around Inspector"),
					description: "circle around \"Inspector\""),
				SketchTarget.ResolvedShape(
					index: 1,
					shape: .underline,
					target: SketchTarget.ResolvedTarget(
						frame: CGRect(x: 300, y: 120, width: 100, height: 30),
						anchor: .region(rect: CGRect(x: 300, y: 120, width: 100, height: 30), window: nil),
						label: "Timeline",
						app: "Final Cut Pro",
						displayFrame: displayFrame,
						windowID: nil),
					to: nil,
					say: 1,
					style: .ink,
					colour: .sky,
					seed: 2,
					drawing: sampleDrawing(label: "Underline on Timeline"),
					description: "underline on \"Timeline\""),
			],
			caption: "Two spots",
			add: false,
			displayFrame: displayFrame,
			answer: "Drew 2 shapes: circle around \"Inspector\", underline on \"Timeline\".",
			logLine: "sketch: 2 shapes")

		let archive = SketchSession.ArchiveContext(
			sessionId: sessionId, screenshotJPEG: fakeJPEG, createdAt: Date(timeIntervalSince1970: 1_700_000_100),
			root: root)
		session.show(resolved, archive: archive, at: now)
		session.sentenceStarted(0, at: now)
		now = 102.5
		session.sentenceStarted(1, at: now)

		// Wait briefly for SketchStore's serial utility queue to flush both writes.
		var loaded: [SavedSketch] = []
		for _ in 0..<40 {
			loaded = SketchStore.load(sessionId: sessionId, root: root)
			if loaded.first?.steps.count == 2, abs((loaded.first?.steps[1].revealOffset ?? 0) - 2.5) < 0.01 {
				break
			}
			try await Task.sleep(for: .milliseconds(25))
		}

		#expect(loaded.count == 1)
		let saved = try #require(loaded.first)
		#expect(saved.caption == "Two spots")
		#expect(saved.steps.count == 2)
		#expect(saved.steps[0].revealOffset == 0)
		#expect(abs(saved.steps[1].revealOffset - 2.5) < 0.01)
		let jpgURL = try #require(SketchStore.screenshotURL(for: saved, root: root))
		#expect(try Data(contentsOf: jpgURL) == fakeJPEG)

		// Saving a local replay never records anything in SentLedger.
		#expect(SentLedger.entries(text: LineFile.text(of: sentFile), sessionId: sessionId).isEmpty)
	}
}
