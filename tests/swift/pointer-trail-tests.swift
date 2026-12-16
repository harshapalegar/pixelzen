import AppKit
import Testing

@testable import PixelZen

@Suite struct PointerTrailTests {
	private let audioStart = Date(timeIntervalSinceReferenceDate: 2000)
	private let a = PointerTrail.Control(
		id: 1, kind: "button", label: "Export…", app: "Keynote", frame: CGRect(x: 0, y: 0, width: 30, height: 20),
		window: "Q4 deck", place: "toolbar")
	private let b = PointerTrail.Control(
		id: 2, kind: "button", label: "Share", app: "Keynote", frame: CGRect(x: 50, y: 0, width: 30, height: 20),
		window: "Q4 deck", place: "toolbar")

	private func at(_ milliseconds: Int) -> Date {
		audioStart.addingTimeInterval(Double(milliseconds) / 1000)
	}

	private func word(_ word: String, at start: Double) -> PointerTrail.WordTiming {
		(word, start, start + 0.08)
	}

	private func record(_ control: PointerTrail.Control, in trail: inout PointerTrail, from: Int, through end: Int) {
		for ms in stride(from: from, through: end, by: 50) {
			trail.record(.control(control), point: CGPoint(x: control.frame?.midX ?? 0, y: 10), at: at(ms))
		}
	}

	@Test("9.15 A pointing word picks the resting button") func restingAtWord() {
		var trail = PointerTrail()
		record(a, in: &trail, from: 800, through: 1400)
		record(b, in: &trail, from: 1450, through: 1700)
		let items = trail.items(words: [word("this", at: 1.2)], audioStartedAt: audioStart)
		#expect(items.count == 1)
		#expect(items.first?.contextLine.contains("Export…") == true)
	}

	@Test("9.16 Look back to before the pointer left the first button") func looksBack150ms() {
		var trail = PointerTrail()
		record(a, in: &trail, from: 0, through: 950)
		record(b, in: &trail, from: 1000, through: 1400)
		let items = trail.items(words: [word("THIS?", at: 1.1)], audioStartedAt: audioStart)
		#expect(items.count == 1)
		#expect(items.first?.contextLine.contains("Export…") == true)
	}

	@Test("9.17 At 2,000 pt/s the closest rest within 400 ms wins") func fastPointerLooksForRest() {
		var trail = PointerTrail()
		record(a, in: &trail, from: 750, through: 1000)
		for ms in stride(from: 1050, through: 1250, by: 50) {
			trail.record(.area, point: CGPoint(x: 15 + (ms - 1000) * 2, y: 10), at: at(ms))
		}
		record(b, in: &trail, from: 1300, through: 1600)
		let items = trail.items(words: [word("this", at: 1.25)], audioStartedAt: audioStart)
		#expect(items.count == 1)
		#expect(items.first?.contextLine.contains("Export…") == true)

		var noRest = PointerTrail()
		record(a, in: &noRest, from: 0, through: 200)
		for ms in stride(from: 250, through: 1000, by: 50) {
			noRest.record(.area, point: CGPoint(x: 15 + (ms - 200) * 2, y: 10), at: at(ms))
		}
		let crops = noRest.items(words: [word("this", at: 0.9)], audioStartedAt: audioStart)
		#expect(crops.first?.content == .crop(CGRect(x: 955, y: -150, width: 320, height: 320)))
	}

	@Test("9.18 Distinct targets follow the order of the words") func numberedTargets() {
		var trail = PointerTrail()
		record(a, in: &trail, from: 0, through: 950)
		record(b, in: &trail, from: 1000, through: 2000)
		let items = trail.items(
			words: [word("compare", at: 0.4), word("this", at: 0.7), word("with", at: 1.3), word("this.", at: 1.7)],
			audioStartedAt: audioStart)
		#expect(items.map(\.reference) == ["This (1)", "This (2)"])
		#expect(
			items.map(\.contextLine) == [
				#"Shown with the pointer (1): the "Export…" button in Keynote's toolbar, window "Q4 deck""#,
				#"Shown with the pointer (2): the "Share" button in Keynote's toolbar, window "Q4 deck""#,
			])
	}

	@Test("9.19 Repeated mentions of one control collapse") func repeatTarget() {
		var trail = PointerTrail()
		record(a, in: &trail, from: 0, through: 800)
		record(b, in: &trail, from: 850, through: 1150)
		var moved = a
		moved.frame = a.frame?.offsetBy(dx: 200, dy: 0)
		record(moved, in: &trail, from: 1200, through: 2000)
		let items = trail.items(words: [word("this", at: 0.5), word("this", at: 1.8)], audioStartedAt: audioStart)
		#expect(items.map(\.reference) == ["This (1)"])
	}

	@Test("9.20 No pointing word picks the release control") func noPointingWord() {
		var trail = PointerTrail()
		record(a, in: &trail, from: 0, through: 1000)
		record(b, in: &trail, from: 1050, through: 1100)
		let items = trail.items(words: [word("explain", at: 0.4)], audioStartedAt: audioStart)
		#expect(items.first?.contextLine.contains("Share") == true)
	}

	@Test("9.21 Apple fallback with no timings picks the release control") func noWordTimings() {
		var trail = PointerTrail()
		record(a, in: &trail, from: 0, through: 1000)
		record(b, in: &trail, from: 1050, through: 1100)
		let items = trail.items(words: [], audioStartedAt: audioStart)
		#expect(items.count == 1)
		#expect(items.first?.contextLine.contains("Share") == true)
	}

	@Test("9.22 A selection under the pointer takes precedence") func selectionWins() {
		var trail = PointerTrail()
		var selection = a
		selection.selection = "net revenue"
		record(selection, in: &trail, from: 0, through: 400)
		let items = trail.items(words: [word("it", at: 0.35)], audioStartedAt: audioStart)
		#expect(
			items.first?.contextLine
				== #"Shown with the pointer (1): selected text "net revenue" in Keynote's toolbar, window "Q4 deck""#)
	}

	@Test("9.23–9.24 Private pointer positions never become samples or crops", arguments: ["passwords", "1Password"])
	func privateObservationIsNeverStored(_ subject: String) {
		var trail = PointerTrail()
		let reason = "Zen doesn't look at \(subject)"
		let point = CGPoint(x: 240, y: 300)
		let first = trail.record(.off(reason: reason), point: point, at: at(0))
		#expect(first?.thing == .off(reason: reason))
		#expect(first?.logLine == nil)
		for ms in stride(from: 50, through: 500, by: 50) {
			trail.record(.off(reason: reason), point: point, at: at(ms))
		}
		#expect(trail.sampleCount == 0)
		#expect(trail.items(words: [word("this", at: 0.3)], audioStartedAt: audioStart).isEmpty)
		#expect(trail.items(words: [], audioStartedAt: audioStart).isEmpty)
	}

	@Test func privateGapIsNotBridgedByMatching() {
		var trail = PointerTrail()
		record(a, in: &trail, from: 0, through: 300)
		for ms in stride(from: 350, through: 600, by: 50) {
			trail.record(.off(reason: "Zen doesn't look at passwords"), point: CGPoint(x: 99, y: 5), at: at(ms))
		}
		record(b, in: &trail, from: 650, through: 1000)
		#expect(trail.items(words: [word("this", at: 0.65)], audioStartedAt: audioStart).isEmpty)
	}

	@Test("9.25 A sweep needs a continuous 120 ms rest before snap") func toolbarRest() {
		var trail = PointerTrail()
		for i in 0..<5 {
			let button = PointerTrail.Control(
				id: i, kind: "button", label: "Action \(i)", app: "Finder", frame: a.frame)
			let sample = trail.record(.control(button), point: CGPoint(x: i * 10, y: 5), at: at(i * 60))
			#expect(sample == nil)
		}
		let resting = CGPoint(x: 15, y: 10)
		#expect(trail.record(.control(a), point: resting, at: at(300)) == nil)
		#expect(trail.record(.control(a), point: resting, at: at(419)) == nil)
		let snap = trail.record(.control(a), point: resting, at: at(421))
		#expect(snap?.thing == .control(frame: a.frame ?? .zero, kind: "button", label: "Export…"))
		#expect(snap?.logLine == #"show: snapped to button "Export…" in Keynote"#)
		#expect(trail.record(.control(b), point: CGPoint(x: 65, y: 10), at: at(450))?.thing == .area)
	}

	@Test("9.26 A 40 second hold keeps 600 samples") func boundedTrail() {
		var trail = PointerTrail()
		for i in 0..<800 { trail.record(.area, point: CGPoint(x: i, y: 0), at: at(i * 50)) }
		#expect(trail.sampleCount == 600)
		#expect(trail.oldestSampleAt == at(10_000))
	}

	@Test("9.27 Exact context lines and crop geometry") func contextPackLines() {
		var trail = PointerTrail()
		record(a, in: &trail, from: 0, through: 450)
		let checkbox = PointerTrail.Control(
			id: 3, kind: "checkbox", label: "Show legend", app: "Numbers", value: "checked")
		record(checkbox, in: &trail, from: 500, through: 950)
		let field = PointerTrail.Control(
			id: 4, kind: "text field", label: "Title", app: "Numbers", window: "Q4 forecast", value: "Forecast")
		record(field, in: &trail, from: 1000, through: 1450)
		let link = PointerTrail.Control(
			id: 5, kind: "link", label: "Help", app: "Safari", window: "Docs", address: "https://example.com/help")
		record(link, in: &trail, from: 1500, through: 1950)
		for ms in stride(from: 2000, through: 2450, by: 50) {
			trail.record(.area, point: CGPoint(x: 800, y: 420), at: at(ms))
		}
		let items = trail.items(
			words: [
				word("this", at: 0.4), word("that", at: 0.9), word("there", at: 1.4), word("it", at: 1.9),
				word("here", at: 2.4),
			],
			audioStartedAt: audioStart)
		#expect(
			items.map(\.contextLine) == [
				#"Shown with the pointer (1): the "Export…" button in Keynote's toolbar, window "Q4 deck""#,
				#"Shown with the pointer (2): the "Show legend" checkbox in Numbers, checked"#,
				#"Shown with the pointer (3): the "Title" text field in Numbers, holding "Forecast", window "Q4 forecast""#,
				#"Shown with the pointer (4): the "Help" link in Safari, address "https://example.com/help", window "Docs""#,
				"Shown with the pointer (5): a screen crop",
			])
		#expect(items.last?.content == .crop(CGRect(x: 640, y: 260, width: 320, height: 320)))
		#expect(ShowLog.sent(items) == "show: sent 5 items (1 crop)")
		#expect(ShowLog.started == "show: started")
		#expect(ShowLog.cancelled(.key) == "show: cancelled (key)")
		#expect(ShowLog.cancelled(.escape) == "show: cancelled (escape)")
		#expect(ShowLog.cancelled(.tap) == "show: cancelled (tap)")
		#expect(ShowLog.sent(Array(items.prefix(1))) == "show: sent 1 item (0 crops)")
		#expect(PointerTrail.contextNote(for: []) == nil)
		let note = PointerTrail.contextNote(for: Array(items.prefix(1)))
		#expect(
			note
				== #"""
				The user showed things with the pointer; "this" means the shown item.
				Shown with the pointer (1): the "Export…" button in Keynote's toolbar, window "Q4 deck"
				"""#)
	}

	@Test func switchValueAndWhitespacePaddedWordsFormatCleanly() {
		var trail = PointerTrail()
		let toggle = PointerTrail.Control(
			id: 9, kind: "switch", label: "FileVault", app: "System Settings", value: "on")
		record(toggle, in: &trail, from: 0, through: 400)
		let items = trail.items(words: [word(" this ", at: 0.35)], audioStartedAt: audioStart)
		#expect(
			items.map(\.contextLine) == [
				#"Shown with the pointer (1): the "FileVault" switch in System Settings, on"#
			])
	}

	@MainActor private final class FakeOverlay: ShowOverlay {
		var shownFrame: CGRect? { nil }
		private(set) var pointChanges: [ShownThing] = []
		func ignite(at pointer: CGPoint) {}
		func follow(pointer: CGPoint) {}
		func point(at thing: ShownThing) { pointChanges.append(thing) }
		func end(_ ending: ShowEnding) {}
	}

	@MainActor @Test("9.28 Release tears down the sampler's timer and sample storage")
	func samplerReleasesLiveResources() async throws {
		let overlay: any ShowOverlay = FakeOverlay()
		let control = a
		let sampler = PointerSampler(pointer: { CGPoint(x: 15, y: 10) }, makeRead: { { _ in .control(control) } })
		sampler.start(onPointer: { overlay.follow(pointer: $0) }, onPoint: { overlay.point(at: $0.thing) })
		weak var timer = sampler.session?.timer
		weak var samples = sampler.session
		for _ in 0..<30 where (sampler.session?.sampleCount ?? 0) == 0 {
			try await Task.sleep(for: .milliseconds(10))
		}
		#expect((samples?.sampleCount ?? 0) > 0)
		#expect(timer?.isValid == true)
		let snapshot = await withCheckedContinuation { continuation in
			sampler.finish { continuation.resume(returning: $0) }
		}
		#expect(sampler.session == nil)
		#expect(samples == nil)
		#expect(timer == nil)
		#expect(snapshot.items(words: [], audioStartedAt: audioStart).first?.contextLine.contains("Export…") == true)
	}

	@Test func hitTestThrottleProbesOnStartMovementOverThresholdAndSettle() {
		var throttle = PointerHitThrottle()
		let samples: [(CGPoint, TimeInterval, Bool)] = [
			// Initial sample always probes.
			(CGPoint(x: 100, y: 100), 0.00, true),
			// Still pointer never re-probes.
			(CGPoint(x: 100, y: 100), 0.05, false),
			(CGPoint(x: 100, y: 100), 0.25, false),
			(CGPoint(x: 100, y: 100), 1.00, false),
			// Gradual 3 pt/tick drift: waits until > 6 pt from last probe (and >= 100 ms).
			(CGPoint(x: 103, y: 100), 1.05, false),
			(CGPoint(x: 106, y: 100), 1.10, false),
			(CGPoint(x: 109, y: 100), 1.15, true),
			// Big jump within 100 ms is throttled until 100 ms elapses, then probes once.
			(CGPoint(x: 160, y: 100), 1.20, false),
			(CGPoint(x: 160, y: 100), 1.25, true),
			// Staying still after probing does not probe again.
			(CGPoint(x: 160, y: 100), 1.40, false),
			// Small nudge (4 pt <= 6 pt) triggers a single settle probe after 100 ms, then goes quiet.
			(CGPoint(x: 164, y: 100), 1.45, false),
			(CGPoint(x: 164, y: 100), 1.50, false),
			(CGPoint(x: 164, y: 100), 1.55, true),
			(CGPoint(x: 164, y: 100), 1.75, false),
		]
		for (index, (point, time, expected)) in samples.enumerated() {
			let triggered = throttle.shouldHitTest(point: point, at: time)
			#expect(triggered == expected, "sample #\(index) at \(point) t=\(time)")
		}
	}

	@MainActor @Test func pointerSamplerThrottlesStillReadsWhileStillSnappingAfterRest() async throws {
		let overlay = FakeOverlay()
		let control = a
		let counter = ReadCounter()
		let sampler = PointerSampler(
			pointer: { CGPoint(x: 15, y: 10) },
			makeRead: {
				{ _ in
					counter.increment()
					return .control(control)
				}
			})
		sampler.start(onPointer: { overlay.follow(pointer: $0) }, onPoint: { overlay.point(at: $0.thing) })
		for _ in 0..<40 where overlay.pointChanges.isEmpty {
			try await Task.sleep(for: .milliseconds(15))
		}
		let readsWhileStill = counter.value
		sampler.stop()
		#expect(readsWhileStill == 1)
		#expect(overlay.pointChanges == [.control(frame: control.frame ?? .zero, kind: "button", label: "Export…")])
	}
}

private final class ReadCounter: @unchecked Sendable {
	private let lock = NSLock()
	private var count = 0

	var value: Int {
		lock.lock()
		defer { lock.unlock() }
		return count
	}

	func increment() {
		lock.lock()
		count += 1
		lock.unlock()
	}
}
