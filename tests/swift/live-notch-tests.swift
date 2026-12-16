import AppKit
import Foundation
import Testing

@testable import PixelZen

/// Pure tests for the live screen-working notch strip state machine (LIVE-SCREEN-PLAN N1).
@Suite struct ScreenWorkStripTests {
	private let start = Date(timeIntervalSinceReferenceDate: 1_000_000)

	@Test func startsOnStepUpdatesLabelAndExpiresAfterIdleTimeout() {
		var strip = ScreenWorkStrip()
		#expect(!strip.isActive)
		strip.recordStep("", owner: "", at: start)
		#expect(strip.isActive)
		#expect(strip.step == "Working on your screen")

		strip.updateLabel("Pressing Send", owner: "", at: start.addingTimeInterval(1))
		#expect(strip.step == "Pressing Send")

		let expiredEarly = strip.expireIfNeeded(at: start.addingTimeInterval(3.9))
		#expect(!expiredEarly)
		#expect(strip.isActive)
		let expired = strip.expireIfNeeded(at: start.addingTimeInterval(4.0))
		#expect(expired)
		#expect(!strip.isActive)
		#expect(strip.step.isEmpty)
		#expect(strip.owner == nil)
	}

	@Test func touchExtendsActiveStripWithoutReopeningAnEndedOne() {
		var strip = ScreenWorkStrip()
		strip.recordStep("Scrolling", owner: "t1", at: start)
		strip.touch(owner: "t1", at: start.addingTimeInterval(2.5))
		let expiredBefore = strip.expireIfNeeded(at: start.addingTimeInterval(5.0))
		#expect(!expiredBefore)
		let expiredAfter = strip.expireIfNeeded(at: start.addingTimeInterval(5.5))
		#expect(expiredAfter)

		// Once ended, touch or updateLabel never reopens the strip.
		strip.touch(owner: "t1", at: start.addingTimeInterval(6.0))
		strip.updateLabel("Late step", owner: "t1", at: start.addingTimeInterval(6.0))
		#expect(!strip.isActive)
	}

	@Test func endHonorsOwnerAndClearsUnconditionallyWhenNil() {
		var strip = ScreenWorkStrip()
		strip.recordStep("Clicking", owner: "task-a", at: start)
		strip.end(owner: "task-b")
		#expect(strip.isActive)
		strip.end(owner: "task-a")
		#expect(!strip.isActive)

		strip.recordStep("Typing", owner: "task-a", at: start)
		strip.end()
		#expect(!strip.isActive)
	}
}

/// Three-level ScreenGlow intensities and auto-fade schedules (LIVE-SCREEN-PLAN N2).
@Suite struct ScreenGlowIntensityTests {
	private let start = Date(timeIntervalSinceReferenceDate: 2_000_000)

	@Test func intensitiesHaveDistinctOrderedAlphas() {
		#expect(ScreenGlow.Intensity.yielded.alpha > 0)
		#expect(ScreenGlow.Intensity.yielded.alpha < ScreenGlow.Intensity.looking.alpha)
		#expect(ScreenGlow.Intensity.looking.alpha < ScreenGlow.Intensity.acting.alpha)
		#expect(ScreenGlow.Intensity.acting.alpha == 1.0)
	}

	@Test func yieldedFadesIn1Point5SecondsEvenWhileWorking() {
		var schedule = GlowSchedule()
		schedule.acted(at: start, intensity: .acting)
		#expect(schedule.intensity == .acting)
		#expect(schedule.isShown(at: start.addingTimeInterval(4), isWorking: true))

		let yieldAt = start.addingTimeInterval(4)
		schedule.yielded(at: yieldAt)
		#expect(schedule.intensity == .yielded)
		#expect(schedule.isShown(at: yieldAt.addingTimeInterval(1.0), isWorking: true))
		#expect(!schedule.isShown(at: yieldAt.addingTimeInterval(GlowSchedule.yieldedSeconds), isWorking: true))
		#expect(!schedule.isShown(at: yieldAt.addingTimeInterval(GlowSchedule.yieldedSeconds), isWorking: false))
	}

	@Test func lookingAndActingKeepNormalAutoFadeAndNeverStayStuck() {
		var schedule = GlowSchedule()
		schedule.acted(at: start, intensity: .looking)
		#expect(schedule.intensity == .looking)
		#expect(schedule.isShown(at: start.addingTimeInterval(1.0), isWorking: false))
		#expect(!schedule.isShown(at: start.addingTimeInterval(GlowSchedule.graceSeconds), isWorking: false))
		#expect(schedule.isShown(at: start.addingTimeInterval(4.0), isWorking: true))
		#expect(!schedule.isShown(at: start.addingTimeInterval(GlowSchedule.thinkingSeconds), isWorking: true))

		schedule.stop()
		#expect(!schedule.isShown(at: start, isWorking: true))
	}

	@Test func controlActionsMapToLookingOrActingIntensity() {
		for name: ControlAction.Name in [.screenshot, .frontWindow, .zoom, .uiElements, .readText, .openSettingsPane] {
			#expect(ScreenGlow.intensity(for: ControlAction(name: name)) == .looking, "\(name)")
		}
		for name: ControlAction.Name in [.press, .typeInto, .leftClick, .doubleClick, .scroll, .type, .key, .mouseMove]
		{
			#expect(ScreenGlow.intensity(for: ControlAction(name: name)) == .acting, "\(name)")
		}
		let lookBatch = ControlAction(name: .batch, actions: [ControlAction(name: .screenshot)])
		#expect(ScreenGlow.intensity(for: lookBatch) == .looking)
		let actBatch = ControlAction(
			name: .batch, actions: [ControlAction(name: .screenshot), ControlAction(name: .leftClick)])
		#expect(ScreenGlow.intensity(for: actBatch) == .acting)
	}
}

/// NotchShadow glow stays on at a low level while Zen looks or acts, and off when idle (LIVE-SCREEN-PLAN N2).
@MainActor @Suite struct NotchGlowTests {
	@Test func listeningGlowsFullLookingAndActingGlowLowAndIdleIsOff() {
		let model = HUDModel()
		for phase in [HUDPhase.listening, .followUp, .dictating] {
			model.phase = phase
			let glow = HUDView.glow(for: model)
			#expect(glow.isGlowing && glow.intensity == 1.0 && glow.usesVoiceLevel, "\(phase)")
		}

		model.phase = .looking
		let looking = HUDView.glow(for: model)
		#expect(looking.isGlowing && looking.intensity > 0 && looking.intensity < 1.0 && !looking.usesVoiceLevel)

		// Plain thinking with no steps and no screen work doesn't glow yet.
		model.phase = .thinking
		model.steps = 0
		model.isActingOnScreen = false
		#expect(!HUDView.glow(for: model).isGlowing)

		// Active steps or acting on screen keeps a calm low glow.
		model.steps = 1
		let stepped = HUDView.glow(for: model)
		#expect(stepped.isGlowing && stepped.intensity > 0 && stepped.intensity < 1.0 && !stepped.usesVoiceLevel)

		model.steps = 0
		model.isActingOnScreen = true
		let acting = HUDView.glow(for: model)
		#expect(acting.isGlowing && acting.intensity == stepped.intensity && !acting.usesVoiceLevel)

		for phase in [HUDPhase.transcribing, .speaking, .replied, .notice, .error, .confirm, .moment, .dropZone] {
			model.phase = phase
			#expect(!HUDView.glow(for: model).isGlowing, "\(phase)")
		}
	}
}

/// Silent / muted sentence streaming into the notch reply card (LIVE-SCREEN-PLAN T1).
@MainActor @Suite struct VisualReplyStreamTests {
	@Test func sentencesStreamInOrderAndFinalizeWithoutDuplicating() {
		var replies = ReplyVoice()
		var stream = VisualReplyStream()

		let first = stream.receive(
			sentence: "First sentence.", seq: 5, prompt: "Summarize", isFree: true, replies: &replies)
		#expect(first == "First sentence.")
		#expect(stream.isActive && stream.seq == 5)

		let second = stream.receive(
			sentence: "Second sentence.", seq: 5, prompt: "Summarize", isFree: true, replies: &replies)
		#expect(second == "First sentence. Second sentence.")

		// A steered follow-up folded into the same turn advances seq cleanly.
		let third = stream.receive(
			sentence: "Third sentence.", seq: 6, prompt: "And keep it brief", isFree: true, replies: &replies)
		#expect(third == "First sentence. Second sentence. Third sentence.")
		#expect(stream.seq == 6)

		// Final .result replaces rather than appends so text is never duplicated.
		let full = "First sentence. Second sentence. Third sentence. Done."
		let finished = stream.finish(resultText: full, seq: 6)
		#expect(finished.wasStreaming)
		#expect(finished.text == full)
		#expect(finished.prompt == "And keep it brief")
		#expect(!stream.isActive)

		// Late stale sentence for seq 6 after finish is ignored.
		let stray = stream.receive(sentence: "Stray.", seq: 6, prompt: "", isFree: true, replies: &replies)
		#expect(stray == nil)
	}

	@Test func staleSeqAndEscClearAreIgnoredWhileNextRequestStreams() {
		var replies = ReplyVoice()
		var stream = VisualReplyStream()

		let hello = stream.receive(sentence: "Hello.", seq: 10, prompt: "Hi", isFree: true, replies: &replies)
		#expect(hello == "Hello.")
		// Older seq is ignored.
		let old = stream.receive(sentence: "Old.", seq: 9, prompt: "Old", isFree: true, replies: &replies)
		#expect(old == nil)
		#expect(stream.text == "Hello.")

		// Esc / new request clears stream and ignores further sentences up to seq 10.
		replies.dropped(seq: 10)
		stream.clear(upTo: 10)
		#expect(!stream.isActive)
		let late = stream.receive(sentence: "Late part.", seq: 10, prompt: "Hi", isFree: true, replies: &replies)
		#expect(late == nil)

		// Next request (seq 11) streams cleanly.
		let fresh = stream.receive(sentence: "Fresh reply.", seq: 11, prompt: "Next", isFree: true, replies: &replies)
		#expect(fresh == "Fresh reply.")
		// Empty final result falls back to accumulated streamed text.
		let done = stream.finish(resultText: "   ", seq: 11)
		#expect(done.wasStreaming && done.text == "Fresh reply.")
	}

	@Test func busyStartMarksMissedSoReplyDoesNotBeginHalfway() {
		var replies = ReplyVoice()
		var stream = VisualReplyStream()

		let partOne = stream.receive(sentence: "Part one.", seq: 2, prompt: "Q", isFree: false, replies: &replies)
		#expect(partOne == nil)
		// Even if free on sentence two, the reply began missed so it waits for .result.
		let partTwo = stream.receive(sentence: "Part two.", seq: 2, prompt: "Q", isFree: true, replies: &replies)
		#expect(partTwo == nil)
		replies.finished(seq: 2)
		let next = stream.receive(sentence: "Next turn.", seq: 3, prompt: "Q2", isFree: true, replies: &replies)
		#expect(next == "Next turn.")
	}

	@Test func hudStreamingReplyShowsWithoutDeadlineAndRepliedFinalizesCleanly() {
		let hud = HUD()
		hud.model.isInline = true  // never orders an NSPanel on screen during unit tests

		hud.streamingReply(text: "First sentence.", prompt: "What's up?")
		#expect(hud.model.phase == .replied)
		#expect(hud.model.text == "First sentence.")
		#expect(hud.model.context == "What's up?")
		#expect(hud.model.deadline == nil)

		hud.streamingReply(text: "First sentence. Second sentence.", prompt: "What's up?")
		#expect(hud.model.text == "First sentence. Second sentence.")
		#expect(hud.model.deadline == nil)

		hud.replied(reply: "First sentence. Second sentence. All done.", prompt: "What's up?", hideAfter: 5)
		#expect(hud.model.phase == .replied)
		#expect(hud.model.text == "First sentence. Second sentence. All done.")
		#expect(hud.model.deadline != nil)
	}
}

/// Instant mascot pop and live transcript continuity across listening -> transcribing -> thinking (LIVE-SCREEN-PLAN S1).
@MainActor @Suite struct HUDTransitionTests {
	@Test func popMascotIncrementsOncePerCall() {
		let hud = HUD()
		hud.model.isInline = true
		#expect(hud.model.mascotPop == 0)
		hud.popMascot()
		#expect(hud.model.mascotPop == 1)
		hud.popMascot()
		#expect(hud.model.mascotPop == 2)
	}

	@Test func liveWordsStayUpThroughTranscribingAndThinking() {
		let hud = HUD()
		hud.model.isInline = true

		hud.listening()
		hud.transcript(text: "Open Safari and check news")
		hud.transcribing()
		#expect(hud.model.phase == .transcribing)
		#expect(hud.model.text == "Open Safari and check news")
		#expect(hud.model.status == "Got it")

		hud.thinking(prompt: "")
		#expect(hud.model.phase == .thinking)
		#expect(hud.model.text == "Open Safari and check news")

		// Follow-up live words also survive transcribing.
		hud.followUp(previousReply: "Done.", seconds: 6)
		hud.transcript(text: "Now open Mail")
		hud.transcribing()
		#expect(hud.model.text == "Now open Mail")
	}

	@Test func previousTurnsWordsAndBatchPlaceholderAreNeverShown() {
		let hud = HUD()
		hud.model.isInline = true

		// Previous turn's reply must never leak into transcribing or thinking.
		hud.replied(reply: "Old turn reply", prompt: "Old prompt", hideAfter: 5)
		hud.transcribing()
		#expect(hud.model.text.isEmpty)
		#expect(hud.model.status == "Transcribing")

		hud.notice(title: "Done", detail: "Previous notice", hideAfter: 2)
		hud.thinking(prompt: "")
		#expect(hud.model.text.isEmpty)

		// Batch listening placeholder "…" is cleared rather than kept as live words.
		hud.listening()
		hud.transcript(text: "…")
		hud.transcribing()
		#expect(hud.model.text.isEmpty)
		#expect(hud.model.status == "Transcribing")

		// A fresh listen always clears previous words.
		hud.thinking(prompt: "First turn")
		hud.listening()
		#expect(hud.model.text.isEmpty)
	}
}

/// Fake `CanvasDrawingSurface` for deterministic `ConfirmRing` lifetime tests without creating windows.
@MainActor private final class FakeConfirmSurface: CanvasDrawingSurface {
	var drawings: [String: (drawing: CanvasDrawing, layer: CanvasLayer)] = [:]
	var putCount = 0
	var removeCount = 0

	func put(_ drawing: CanvasDrawing, id: String, layer: CanvasLayer) {
		putCount += 1
		drawings[id] = (drawing, layer)
	}

	func move(id: String, to drawing: CanvasDrawing) {
		if let existing = drawings[id] { drawings[id] = (drawing, existing.layer) }
	}

	func hide(id: String) {}

	func remove(id: String, fade seconds: Double) {
		removeCount += 1
		drawings.removeValue(forKey: id)
	}

	func clear(_ layer: CanvasLayer, fade seconds: Double) {
		drawings = drawings.filter { $0.value.layer != layer }
	}

	var shown: [String: CGRect] { drawings.mapValues(\.drawing.bounds) }
}

/// Confirm-card amber target outline, app-switch dismissal, target decoding, and keycap hints (LIVE-SCREEN-PLAN H2).
@MainActor @Suite struct ConfirmRingTests {
	private let display = CGRect(x: 0, y: 0, width: 1512, height: 982)

	@Test func showsSteadyAmberPixelOutlineOnRingLayerAndDismissesCleanly() throws {
		let surface = FakeConfirmSurface()
		let center = NotificationCenter()
		let ring = ConfirmRing(surface: surface, displays: { [display] }, notificationCenter: center, ownPID: 999)

		ring.begin(cardID: "c1")
		let targetFrame = CGRect(x: 400, y: 300, width: 84, height: 28)
		ring.present(cardID: "c1", frame: targetFrame)

		#expect(ring.isShowing)
		#expect(ring.shownFrame == targetFrame)
		let entry = try #require(surface.drawings[ConfirmRing.drawingID])
		#expect(entry.layer == .ring)
		// CanvasLayer.ring is never shared in captures (sharingType = .none).
		#expect(
			!CanvasGeometry.isShared(
				.ring, settings: CanvasSettings(sketchesShowInSharing: true, brushShowsInSharing: true)))
		let stroke = try #require(entry.drawing.strokes.first)
		#expect(stroke.colour == .sun)
		#expect(stroke.style == .pixel)
		#expect(stroke.closed)
		#expect(stroke.drawSeconds == 0)

		ring.dismiss()
		#expect(!ring.isShowing)
		#expect(surface.drawings.isEmpty)
	}

	@Test func dismissesWhenFrontAppChanges() {
		let surface = FakeConfirmSurface()
		let center = NotificationCenter()
		let ring = ConfirmRing(surface: surface, displays: { [display] }, notificationCenter: center, ownPID: 999)

		ring.begin(cardID: "c1")
		ring.present(cardID: "c1", frame: CGRect(x: 200, y: 200, width: 60, height: 24))
		#expect(ring.isShowing)

		center.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
		#expect(!ring.isShowing)
		#expect(surface.drawings.isEmpty)
	}

	@Test func ignoresStaleResolutionAndHandlesInvalidOrOffscreenFramesSafely() {
		let surface = FakeConfirmSurface()
		let ring = ConfirmRing(
			surface: surface, displays: { [display] }, notificationCenter: NotificationCenter(), ownPID: 999)

		// Card answered before async frame resolved -> late frame ignored.
		ring.begin(cardID: "c1")
		ring.dismiss()
		ring.present(cardID: "c1", frame: CGRect(x: 100, y: 100, width: 50, height: 30))
		#expect(!ring.isShowing)
		#expect(surface.putCount == 0)

		// Newer card replaced c1 -> c1's late frame ignored.
		ring.begin(cardID: "c1")
		ring.begin(cardID: "c2")
		ring.present(cardID: "c1", frame: CGRect(x: 100, y: 100, width: 50, height: 30))
		#expect(!ring.isShowing)

		// Zero, empty, non-finite, nil, and off-screen frames never crash or draw.
		for bad in [
			nil,
			CGRect.zero,
			CGRect.null,
			CGRect(x: 100, y: 100, width: 0, height: 20),
			CGRect(x: 5000, y: 5000, width: 40, height: 20),
			CGRect(x: CGFloat.nan, y: 10, width: 40, height: 20),
		] {
			ring.begin(cardID: "bad")
			ring.present(cardID: "bad", frame: bad)
			#expect(!ring.isShowing)
			#expect(surface.drawings.isEmpty)
		}
	}

	@Test func brainBridgeDecodesConfirmTargetsResiliently() throws {
		let decoder = JSONDecoder()
		let elemJSON =
			#"{"type":"confirm","id":"1","question":"OK?","detail":"Send","target":{"element":7},"job":"j1"}"#
		let elemMsg = try decoder.decode(BrainBridge.Message.self, from: Data(elemJSON.utf8))
		guard case .confirm(let id1, _, _, let target1, let job1) = elemMsg else {
			Issue.record("expected .confirm")
			return
		}
		#expect(id1 == "1" && target1 == .element(7) && job1 == "j1")

		let coordJSON =
			#"{"type":"confirm","id":"2","question":"OK?","detail":"Click","target":{"coordinate":[120,340]}}"#
		let coordMsg = try decoder.decode(BrainBridge.Message.self, from: Data(coordJSON.utf8))
		guard case .confirm(_, _, _, let target2, let job2) = coordMsg else {
			Issue.record("expected .confirm")
			return
		}
		#expect(target2 == .coordinate(x: 120, y: 340) && job2 == nil)

		// Absent or malformed target still decodes the card cleanly with target == nil.
		let badJSON = #"{"type":"confirm","id":"3","question":"OK?","detail":"rm","target":{"element":"oops"}}"#
		let badMsg = try decoder.decode(BrainBridge.Message.self, from: Data(badJSON.utf8))
		guard case .confirm(_, _, _, let target3, _) = badMsg else {
			Issue.record("expected .confirm")
			return
		}
		#expect(target3 == nil)
	}

	@Test func computerControlResolvesCoordinateTargetAndReturnsNilForMissing() async {
		let mapping = ScreenMapping(
			frame: CGRect(x: 0, y: 0, width: 1000, height: 500), scale: 0.5, displayName: "Main")
		let control = ComputerControl(mappings: ["": mapping])
		let rect: CGRect? = await withCheckedContinuation { continuation in
			control.confirmTargetFrame(.coordinate(x: 100, y: 50), owner: nil) { continuation.resume(returning: $0) }
		}
		// Image (100, 50) at scale 0.5 -> global screen point (200, 100), centred 28x28 box.
		#expect(rect == CGRect(x: 186, y: 86, width: 28, height: 28))

		let missingElement: CGRect? = await withCheckedContinuation { continuation in
			control.confirmTargetFrame(.element(99), owner: nil) { continuation.resume(returning: $0) }
		}
		#expect(missingElement == nil)

		let missingOwner: CGRect? = await withCheckedContinuation { continuation in
			control.confirmTargetFrame(.coordinate(x: 10, y: 10), owner: "unknown-job") {
				continuation.resume(returning: $0)
			}
		}
		#expect(missingOwner == nil)
	}

	@Test func confirmButtonTitlesIncludeKeycapHintsAndRespectReturnAllows() {
		let allows = HUD.confirmButtonTitles(returnAllows: true)
		#expect(allows.skip == "Skip · Esc")
		#expect(allows.allow == "Allow ↵")

		let blocks = HUD.confirmButtonTitles(returnAllows: false)
		#expect(blocks.skip == "Skip · Esc")
		#expect(blocks.allow == "Allow")
	}
}
