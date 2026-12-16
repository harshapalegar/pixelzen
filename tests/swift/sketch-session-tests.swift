import AppKit
import Testing

@testable import PixelZen

@Suite struct SketchSchedulerTests {
	private func entry(_ id: String, index: Int, say: Int?) -> SketchScheduler.Entry {
		SketchScheduler.Entry(id: id, index: index, say: say)
	}

	@Test func revealsShapesOnMatchingSentenceAndImmediatelyWhenMissingOrAlreadyPlayed() {
		var scheduler = SketchScheduler(
			entries: [
				entry("a", index: 0, say: nil),
				entry("b", index: 1, say: 0),
				entry("c", index: 2, say: 1),
				entry("d", index: 3, say: 1),
				entry("e", index: 4, say: 3),
			],
			isSilent: false,
			playedSentences: [0],
			startedAt: 100)

		let initial = scheduler.due(at: 100)
		#expect(initial.map(\.id) == ["a", "b"])
		#expect(initial[0].trigger == .immediate)
		#expect(initial[1].trigger == .sentence(0))
		#expect(scheduler.nextDueTime() == nil)

		let onOne = scheduler.sentenceStarted(1, at: 102)
		#expect(onOne.map(\.id) == ["c", "d"])
		#expect(onOne.allSatisfy { $0.trigger == .sentence(1) })
		#expect(!scheduler.isAllRevealed)

		// Sentence 3 never arrived; finishing the reply flushes leftover shapes.
		let leftover = scheduler.replyEnded(at: 105)
		#expect(leftover.map(\.id) == ["e"])
		#expect(leftover[0].trigger == .replyEnded)
		#expect(scheduler.isAllRevealed)
	}

	@Test func silentModePacesShapesAtSixTenthsOfASecond() {
		var scheduler = SketchScheduler(
			entries: [
				entry("a", index: 0, say: 0),
				entry("b", index: 1, say: 1),
				entry("c", index: 2, say: 2),
			],
			isSilent: true,
			startedAt: 10)

		#expect(scheduler.due(at: 10).map(\.id) == ["a"])
		#expect(abs((scheduler.nextDueTime() ?? 0) - 10.6) < 0.0001)
		#expect(scheduler.due(at: 10.59).isEmpty)
		#expect(scheduler.due(at: 10.6).map(\.id) == ["b"])
		#expect(abs((scheduler.nextDueTime() ?? 0) - 11.2) < 0.0001)
		// Replying in silent mode lets the remaining silent-paced shapes finish naturally.
		#expect(scheduler.replyEnded(at: 10.7).isEmpty)
		#expect(scheduler.due(at: 11.2).map(\.id) == ["c"])
		#expect(scheduler.isAllRevealed)
		#expect(scheduler.nextDueTime() == nil)
	}

	@Test func switchingToSilentMidReplyPacesRemainingShapes() {
		var scheduler = SketchScheduler(
			entries: [
				entry("a", index: 0, say: 0),
				entry("b", index: 1, say: 1),
				entry("c", index: 2, say: 2),
			],
			isSilent: false,
			startedAt: 0)

		#expect(scheduler.sentenceStarted(0, at: 1).map(\.id) == ["a"])
		#expect(scheduler.switchToSilent(at: 2).map(\.id) == ["b"])
		#expect(scheduler.due(at: 2.5).isEmpty)
		#expect(scheduler.due(at: 2.6).map(\.id) == ["c"])
		#expect(scheduler.isAllRevealed)
	}

	@Test func speechTextTracksSentenceIndicesAcrossStreamedClausesAndMultiSentenceBlocks() {
		let clause = SpeechText.splitWithSentences(
			text: "In the Inspector on the right,", startingAt: 0, continuesPrevious: false)
		#expect(clause.parts.map(\.sentences) == [[0]])
		#expect(clause.nextIndex == 1)
		#expect(SpeechText.endsMidSentence("In the Inspector on the right,"))

		let rest = SpeechText.splitWithSentences(
			text: "you can adjust colour wheels.", startingAt: clause.nextIndex, continuesPrevious: true)
		#expect(rest.parts.map(\.sentences) == [[0]])
		#expect(rest.nextIndex == 1)
		#expect(!SpeechText.endsMidSentence("you can adjust colour wheels."))

		let second = SpeechText.splitWithSentences(
			text: "Next, look at the Timeline. Then export.", startingAt: rest.nextIndex, continuesPrevious: false)
		#expect(second.parts.flatMap(\.sentences) == [1, 2])
		#expect(second.nextIndex == 3)
	}
}

@Suite struct SketchLifetimeTests {
	private let box = CGRect(x: 100, y: 100, width: 80, height: 40)

	@Test func lingersFourSecondsAfterReplyEndsAndExtendsWhileHovering() {
		var life = SketchLifetime(at: 10)
		#expect(life.receive(.replyFinished(allRevealed: true, at: 20)) == nil)
		#expect(life.receive(.hover(CGPoint(x: 10, y: 10), drawings: [box], at: 23.99)) == nil)
		// Pointer moves over drawing right at the 4 s deadline: keeps it alive.
		#expect(life.receive(.hover(CGPoint(x: 120, y: 110), drawings: [box], at: 24.0)) == nil)
		#expect(life.receive(.hover(CGPoint(x: 120, y: 110), drawings: [box], at: 28.0)) == nil)
		// Pointer leaves at 28.2: ends after brief grace.
		#expect(life.receive(.hover(CGPoint(x: 10, y: 10), drawings: [box], at: 28.2)) == nil)
		#expect(life.receive(.hover(CGPoint(x: 10, y: 10), drawings: [box], at: 28.6)) == .ended(.timeout))
	}

	@Test func clickOutsideOnAnchorWindowEndsSketchButInsideOrOtherWindowDoesNot() {
		var life = SketchLifetime(at: 0)
		// Inside drawing on anchor window: stays.
		#expect(life.receive(.click(CGPoint(x: 120, y: 120), onAnchorWindow: true, drawings: [box])) == nil)
		// Outside drawing on another window: stays.
		#expect(life.receive(.click(CGPoint(x: 500, y: 500), onAnchorWindow: false, drawings: [box])) == nil)
		// Outside drawing on anchor window: ends at once.
		#expect(
			life.receive(.click(CGPoint(x: 500, y: 500), onAnchorWindow: true, drawings: [box])) == .ended(.clicked))
	}

	@Test func leaveItUpPinsUntilEscape() {
		var life = SketchLifetime(at: 0)
		#expect(life.receive(.utterance("Leave it up!")) == .pinned)
		#expect(life.isPinned)
		#expect(life.receive(.replyFinished(allRevealed: true, at: 5)) == nil)
		#expect(life.receive(.hover(nil, drawings: [box], at: 100)) == nil)
		#expect(life.receive(.click(CGPoint(x: 500, y: 500), onAnchorWindow: true, drawings: [box])) == nil)
		#expect(life.receive(.utterance("thanks")) == nil)
		#expect(life.receive(.newRequest) == nil)
		#expect(life.receive(.escape) == .ended(.escape))
	}

	@Test func thanksAndNewRequestAndFadeOrder() {
		var thanksLife = SketchLifetime(at: 0)
		#expect(thanksLife.receive(.utterance("Thanks, now open Safari")) == nil)
		#expect(thanksLife.receive(.utterance("  Thanks! ")) == .ended(.thanks))

		var reqLife = SketchLifetime(at: 0)
		#expect(reqLife.receive(.newRequest) == .ended(.newRequest))

		let order = SketchLifetime.fadeOrder(revealOrder: ["s0", "s1", "s2"], stagger: 0.05)
		#expect(order.map(\.id) == ["s2", "s1", "s0"])
		#expect(order[0].delay == 0)
		#expect(abs(order[1].delay - 0.05) < 0.0001)
		#expect(abs(order[2].delay - 0.10) < 0.0001)
	}
}

@MainActor @Suite struct SketchSessionTests {
	private final class FakeCanvas: CanvasDrawingSurface {
		var putLog: [(id: String, drawing: CanvasDrawing, layer: CanvasLayer)] = []
		var moveLog: [(id: String, drawing: CanvasDrawing)] = []
		var hiddenIDs: [String] = []
		var removed: [(id: String, fade: Double)] = []
		var shown: [String: CGRect] = [:]

		func put(_ drawing: CanvasDrawing, id: String, layer: CanvasLayer) {
			putLog.append((id, drawing, layer))
			shown[id] = drawing.bounds
		}

		func move(id: String, to drawing: CanvasDrawing) {
			moveLog.append((id, drawing))
			shown[id] = drawing.bounds
		}

		func hide(id: String) {
			hiddenIDs.append(id)
			shown.removeValue(forKey: id)
		}

		func remove(id: String, fade seconds: Double) {
			removed.append((id, seconds))
			shown.removeValue(forKey: id)
		}

		func clear(_ layer: CanvasLayer, fade seconds: Double) {
			shown.removeAll()
		}
	}

	private final class FakeFlight: GuideFlying {
		var events: [String] = []

		func fly(to target: FlightTarget, captionSide: RingCaptionSide?) { events.append("fly") }
		func retarget(to target: FlightTarget, captionSide: RingCaptionSide?) { events.append("retarget") }
		func hide() { events.append("hide") }
		func flyHome(completion: (() -> Void)?) {
			events.append("home")
			completion?()
		}
	}

	private let primary = CGRect(x: 0, y: 0, width: 1440, height: 900)

	private func sampleSketch(reduceMotion: Bool = false) throws -> SketchTarget.ResolvedSketch {
		let mapping = ScreenMapping(frame: primary, scale: 1, displayName: "Built-in")
		let win = RingWindow(id: 55, pid: 123, frame: CGRect(x: 0, y: 0, width: 1200, height: 800), layer: 0)
		return try SketchTarget.resolve(
			shapes: [
				SketchInput.Shape(shape: "circle", target: .init(region: [100, 100, 120, 40]), say: 0),
				SketchInput.Shape(
					shape: "arrow", target: .init(region: [100, 100, 120, 40]),
					to: .init(region: [500, 300, 140, 40]), say: 1),
			],
			caption: "Flow",
			add: false,
			lists: ControlLists(),
			mapping: mapping,
			displays: [primary],
			hasAccessibility: false,
			reduceMotion: reduceMotion,
			seedBase: 99,
			windowAt: { _ in ("App", win) })
	}

	@Test func revealsOnVoiceSentencesFliesZenAsPenAndReturnsHomeOnReplyEnd() throws {
		let canvas = FakeCanvas()
		let flight = FakeFlight()
		let session = SketchSession(canvas: canvas, flight: flight, observesMac: false, isReducedMotion: { false })
		let sketch = try sampleSketch()

		session.show(sketch, at: 10)
		#expect(session.isShowing)
		#expect(canvas.putLog.isEmpty)
		#expect(flight.events.isEmpty)

		session.sentenceStarted(0, at: 11)
		#expect(canvas.putLog.count == 1)
		#expect(flight.events == ["fly"])

		session.sentenceStarted(1, at: 13)
		#expect(canvas.putLog.count == 2)
		#expect(flight.events == ["fly", "retarget"])

		session.replyEnded(at: 15)
		#expect(flight.events == ["fly", "retarget", "home"])
		#expect(session.isShowing)  // Still lingers 4 s after reply ends.

		// 4 s later with no hover: fades out.
		session.tick(at: 19.0)
		#expect(!session.isShowing)
		#expect(canvas.removed.first?.fade == SketchLifetime.fadeSeconds)
	}

	@Test func reduceMotionSkipsFlightAndDrawsStrokesWhole() throws {
		let canvas = FakeCanvas()
		let flight = FakeFlight()
		let session = SketchSession(canvas: canvas, flight: flight, observesMac: false, isReducedMotion: { true })
		let sketch = try sampleSketch(reduceMotion: true)

		session.show(sketch, at: 10)
		session.sentenceStarted(0, at: 10)
		#expect(flight.events.isEmpty)
		#expect(canvas.putLog.count == 1)
		#expect(canvas.putLog[0].drawing.strokes.allSatisfy { $0.drawSeconds == 0 })
	}

	@Test func arrowReroutesWhenEitherEndMovesHidesWhenCoveredAndRemovesWhenGone() throws {
		let canvas = FakeCanvas()
		let session = SketchSession(canvas: canvas, flight: nil, observesMac: false, isReducedMotion: { true })
		let sketch = try sampleSketch(reduceMotion: true)

		session.show(sketch, at: 10)
		session.sentenceStarted(1, at: 10)
		#expect(canvas.putLog.count == 2)
		let arrowID = canvas.putLog[1].id
		let initialArrow = canvas.putLog[1].drawing

		// Moving the `to` end re-lays out the arrow with the same seed and calls `canvas.move`.
		let movedTo = PointTarget.Geometry(frame: CGRect(x: 700, y: 450, width: 140, height: 40), displays: [primary])
		session.applyTrackReading(.frame(movedTo, covered: false), shapeID: arrowID, isTo: true, at: 11)
		#expect(canvas.moveLog.count == 1)
		#expect(canvas.moveLog[0].id == arrowID)
		#expect(canvas.moveLog[0].drawing != initialArrow)

		// Repeating the exact same move produces identical drawing (seeded wobble does not shimmer).
		let afterFirstMove = canvas.moveLog[0].drawing
		let nudged = PointTarget.Geometry(frame: CGRect(x: 710, y: 450, width: 140, height: 40), displays: [primary])
		session.applyTrackReading(.frame(nudged, covered: false), shapeID: arrowID, isTo: true, at: 12)
		session.applyTrackReading(.frame(movedTo, covered: false), shapeID: arrowID, isTo: true, at: 13)
		#expect(canvas.moveLog.last?.drawing == afterFirstMove)

		// Covered hides the arrow; destroyed removes it.
		session.applyTrackReading(.frame(movedTo, covered: true), shapeID: arrowID, isTo: true, at: 14)
		#expect(canvas.hiddenIDs.contains(arrowID))

		session.applyTrackReading(.destroyed, shapeID: arrowID, isTo: true, at: 15)
		#expect(canvas.removed.contains { $0.id == arrowID })
		#expect(session.isShowing)  // Circle is still alive.

		// Destroying the remaining circle ends the whole session.
		let circleID = canvas.putLog[0].id
		session.applyTrackReading(.destroyed, shapeID: circleID, isTo: false, at: 16)
		#expect(!session.isShowing)
	}

	@Test func canvasFramesEncodesShownBoundsAsJSON() throws {
		let json = SketchCanvasFrames.encode(["sketch.1.0": CGRect(x: 10, y: 20, width: 100, height: 50)])
		let decoded = try #require(
			JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: [String: Double]])
		#expect(decoded["sketch.1.0"]?["x"] == 10)
		#expect(decoded["sketch.1.0"]?["y"] == 20)
		#expect(decoded["sketch.1.0"]?["width"] == 100)
		#expect(decoded["sketch.1.0"]?["height"] == 50)
	}
}
