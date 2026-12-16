import CoreGraphics
import Foundation
import Testing

@testable import PixelZen

@Suite struct PointerControlTests {
	private enum Call: Equatable, Sendable {
		case begin(owner: String)
		case moved(CGPoint)
		case pressed(CGPoint)
		case reach(CGRect, ZenPointerReach)
		case typing
		case rest
		case yield
		case end
	}

	private final class FakePointer: ZenPointerShowing, @unchecked Sendable {
		private let lock = NSLock()
		private var recorded: [Call] = []

		var calls: [Call] { lock.withLock { recorded } }

		func begin(owner: String) { lock.withLock { recorded.append(.begin(owner: owner)) } }
		func moved(to point: CGPoint) { lock.withLock { recorded.append(.moved(point)) } }
		func pressed(at point: CGPoint) { lock.withLock { recorded.append(.pressed(point)) } }
		func reach(frame: CGRect, kind: ZenPointerReach) { lock.withLock { recorded.append(.reach(frame, kind)) } }
		func typing() { lock.withLock { recorded.append(.typing) } }
		func rest() { lock.withLock { recorded.append(.rest) } }
		func yield() { lock.withLock { recorded.append(.yield) } }
		func end() { lock.withLock { recorded.append(.end) } }
	}

	private final class SentEvents: @unchecked Sendable {
		private let lock = NSLock()
		private var items: [(type: CGEventType, location: CGPoint)] = []

		func add(_ event: CGEvent) {
			lock.withLock { items.append((event.type, event.location)) }
		}

		var all: [(type: CGEventType, location: CGPoint)] { lock.withLock { items } }
	}

	private let mapping = ScreenMapping(frame: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 1, displayName: "A")

	private func perform(
		_ json: String, on control: ComputerControl, owner: String? = nil
	) async throws -> ControlResult {
		let action = try JSONDecoder().decode(ControlAction.self, from: Data(json.utf8))
		return await withCheckedContinuation { done in
			control.perform(action: action, owner: owner) { done.resume(returning: $0) }
		}
	}

	@Test func clickCallsPointerInOrderAndGlidesAtNormalPace() async throws {
		let pointer = FakePointer()
		let sent = SentEvents()
		let control = ComputerControl(
			post: sent.add, isTrusted: { true }, mappings: ["": mapping], front: { nil }, isLocked: { false },
			pointer: pointer, pointerPace: { .normal }, reduceMotion: { false },
			cursor: { CGPoint(x: 100, y: 100) }, sleep: { _ in })

		let result = try await perform(#"{"name":"left_click","coordinate":[700,400]}"#, on: control)
		#expect(!result.isError)

		let calls = pointer.calls
		#expect(calls.first == .begin(owner: ""))
		#expect(calls.last == .rest)
		let moves = calls.compactMap { call -> CGPoint? in
			if case .moved(let point) = call { return point }
			return nil
		}
		#expect(moves.count > 10)
		#expect(moves.last == CGPoint(x: 700, y: 400))

		let pressedIndex = try #require(calls.firstIndex(of: .pressed(CGPoint(x: 700, y: 400))))
		let lastMoveIndex = try #require(
			calls.lastIndex {
				if case .moved = $0 { return true }
				return false
			})
		#expect(lastMoveIndex < pressedIndex)
		#expect(pressedIndex == calls.count - 2)
		#expect(sent.all.filter { $0.type == .mouseMoved }.count == moves.count)
		#expect(sent.all.filter { $0.type == .leftMouseDown }.count == 1)
	}

	@Test func instantPaceAndReduceMotionJumpInOneStep() async throws {
		for (pace, reduceMotion) in [(PointerPace.instant, false), (.slow, true), (.normal, true)] {
			let pointer = FakePointer()
			let sent = SentEvents()
			let control = ComputerControl(
				post: sent.add, isTrusted: { true }, mappings: ["": mapping], front: { nil }, isLocked: { false },
				pointer: pointer, pointerPace: { pace }, reduceMotion: { reduceMotion },
				cursor: { CGPoint(x: 50, y: 50) }, sleep: { _ in })

			let result = try await perform(#"{"name":"left_click","coordinate":[850,550]}"#, on: control)
			#expect(!result.isError)
			#expect(
				pointer.calls == [
					.begin(owner: ""),
					.moved(CGPoint(x: 850, y: 550)),
					.pressed(CGPoint(x: 850, y: 550)),
					.rest,
				])
			#expect(sent.all.filter { $0.type == .mouseMoved }.count == 1)
		}
	}

	@Test func dragScrollTypingAndBatchCallExpectedPointerHooks() async throws {
		let pointer = FakePointer()
		let sent = SentEvents()
		let control = ComputerControl(
			post: sent.add, isTrusted: { true }, mappings: ["": mapping, "t1": mapping], front: { nil },
			isLocked: { false }, pointer: pointer, pointerPace: { .instant }, reduceMotion: { false },
			cursor: { CGPoint(x: 40, y: 40) }, sleep: { _ in })

		// Drag: begin -> move to start -> pressed at start -> 12 dragged moves -> rest
		_ = try await perform(
			#"{"name":"left_click_drag","startCoordinate":[100,100],"coordinate":[300,200]}"#, on: control, owner: "t1")
		#expect(pointer.calls.first == .begin(owner: "t1"))
		#expect(pointer.calls.contains(.pressed(CGPoint(x: 100, y: 100))))
		#expect(pointer.calls.last == .rest)
		#expect(sent.all.filter { $0.type == .leftMouseDragged }.count == 12)

		// Typing and key: begin -> typing -> rest
		let typePointer = FakePointer()
		control.pointer = typePointer
		_ = try await perform(#"{"name":"type","text":"hi"}"#, on: control)
		#expect(typePointer.calls == [.begin(owner: ""), .typing, .rest])

		let keyPointer = FakePointer()
		control.pointer = keyPointer
		_ = try await perform(#"{"name":"key","text":"return"}"#, on: control)
		#expect(keyPointer.calls == [.begin(owner: ""), .typing, .rest])

		// Batch calls begin once and rest once across multiple acting sub-steps.
		let batchPointer = FakePointer()
		control.pointer = batchPointer
		_ = try await perform(
			#"{"name":"computer_batch","actions":[{"name":"mouse_move","coordinate":[200,200]},{"name":"left_click","coordinate":[250,250]},{"name":"key","text":"return"}]}"#,
			on: control)
		#expect(batchPointer.calls.filter { $0 == .begin(owner: "") }.count == 1)
		#expect(batchPointer.calls.filter { $0 == .rest }.count == 1)
		#expect(batchPointer.calls.first == .begin(owner: ""))
		#expect(batchPointer.calls.last == .rest)
		#expect(batchPointer.calls.contains(.pressed(CGPoint(x: 250, y: 250))))
		#expect(batchPointer.calls.contains(.typing))

		// Non-acting steps never touch ZenPointer.
		let idlePointer = FakePointer()
		control.pointer = idlePointer
		_ = try await perform(#"{"name":"wait","duration":0}"#, on: control)
		_ = try await perform(#"{"name":"cursor_position"}"#, on: control)
		#expect(idlePointer.calls.isEmpty)
	}

	@Test func yieldRefusesFurtherStepsForThatOwnerUntilStartsOver() async throws {
		let pointer = FakePointer()
		let sent = SentEvents()
		let control = ComputerControl(
			post: sent.add, isTrusted: { true }, mappings: ["": mapping, "t1": mapping], front: { nil },
			isLocked: { false }, pointer: pointer, pointerPace: { .instant }, reduceMotion: { false },
			sleep: { _ in })

		control.yield(owner: "")
		#expect(!control.allows(owner: ""))
		#expect(control.allows(owner: "t1"))

		let refused = try await perform(#"{"name":"left_click","coordinate":[100,100]}"#, on: control)
		#expect(refused.isError)
		#expect(refused.text == ComputerControl.yieldRefusal)
		#expect(sent.all.isEmpty)
		#expect(pointer.calls.isEmpty)

		// Another owner is unaffected.
		let other = try await perform(#"{"name":"mouse_move","coordinate":[120,120]}"#, on: control, owner: "t1")
		#expect(!other.isError)

		// Once the user starts a new request, the yielded owner may act again.
		control.startsOver(owner: nil)
		#expect(control.allows(owner: ""))
		let resumed = try await perform(#"{"name":"mouse_move","coordinate":[140,140]}"#, on: control)
		#expect(!resumed.isError)
	}

	/// 16 Dec: told "take control and do it" through the conversation, a task was still refused, four times.
	@Test func aTaskToldToGoOnHasTheScreenAgainUnlessYouStoppedIt() async throws {
		let control = ComputerControl(
			post: { _ in }, isTrusted: { true }, mappings: ["t1": mapping, "t2": mapping], front: { nil },
			isLocked: { false }, pointer: FakePointer(), pointerPace: { .instant }, reduceMotion: { false },
			sleep: { _ in })
		let move = #"{"name":"mouse_move","coordinate":[120,120]}"#
		control.yield(owner: "t1")
		let refused = try await perform(move, on: control, owner: "t1")
		#expect(refused.isYielded)
		control.resumeAfterYield(owner: "t1")
		let moved = try await perform(move, on: control, owner: "t1")
		#expect(!moved.isError && !moved.isYielded)

		// Stop is a Stop: being told something doesn't undo it, and it isn't a takeover to the brain.
		control.cancel(owner: "t2")
		control.resumeAfterYield(owner: "t2")
		let stopped = try await perform(move, on: control, owner: "t2")
		#expect(stopped.isError && !stopped.isYielded)
	}

	@Test func theBrainHearsOfATakeoverAndTheAppOfATaskCarriedOn() throws {
		func sent(_ command: BrainBridge.Command) throws -> [String: Any] {
			try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(command)) as? [String: Any])
		}
		let refused = ControlResult(text: ComputerControl.yieldRefusal, isError: true)
		let yielded = try sent(
			.controlResult(id: "c", text: refused.text, isError: true, images: [], isYielded: refused.isYielded))
		#expect(yielded["isYielded"] as? Bool == true)
		#expect(try sent(.controlResult(id: "c", text: "No.", isError: true, images: []))["isYielded"] == nil)

		for (extra, expected) in [(#","isCarriedOn":true"#, true), ("", false)] {
			let json = #"{"type":"task","job":"t1","name":"Song","status":"running","step":3\#(extra)}"#
			let message = try JSONDecoder().decode(BrainBridge.Message.self, from: Data(json.utf8))
			guard case .task(_, _, .running, 3, _, _, let isCarriedOn) = message else {
				Issue.record("\(message)")
				continue
			}
			#expect(isCarriedOn == expected)
		}
	}

	@Test func glideStopsMidWayWhenYieldedOrCancelled() async throws {
		final class Counter: @unchecked Sendable {
			private let lock = NSLock()
			private var value = 0
			func increment() -> Int {
				lock.withLock {
					value += 1
					return value
				}
			}
		}

		// Yield mid-glide stops at the next keepGoing(), posts only a prefix, never clicks, and skips rest().
		let pointer = FakePointer()
		let sent = SentEvents()
		let stepsSeen = Counter()
		var controlRef: ComputerControl?
		let control = ComputerControl(
			post: { event in
				sent.add(event)
				if event.type == .mouseMoved, stepsSeen.increment() == 4 {
					controlRef?.yield(owner: "")
				}
			},
			isTrusted: { true }, mappings: ["": mapping], front: { nil }, isLocked: { false },
			pointer: pointer, pointerPace: { .slow }, reduceMotion: { false },
			cursor: { CGPoint(x: 100, y: 100) }, sleep: { _ in })
		controlRef = control

		let result = try await perform(#"{"name":"left_click","coordinate":[1000,600]}"#, on: control)
		#expect(result.isError)
		#expect(result.text == ComputerControl.yieldRefusal)
		#expect(sent.all.filter { $0.type == .mouseMoved }.count == 4)
		#expect(sent.all.filter { $0.type == .leftMouseDown }.isEmpty)
		#expect(!pointer.calls.contains(.rest))

		// Subsequent step is still refused until startsOver.
		let next = try await perform(#"{"name":"left_click","coordinate":[200,200]}"#, on: control)
		#expect(next.isError && next.text == ComputerControl.yieldRefusal)

		// Cancel mid-glide stops with "Stopped by the user.".
		control.startsOver(owner: nil)
		let cancelCounter = Counter()
		let cancelSent = SentEvents()
		let cancelPointer = FakePointer()
		var cancelRef: ComputerControl?
		let cancelControl = ComputerControl(
			post: { event in
				cancelSent.add(event)
				if event.type == .mouseMoved, cancelCounter.increment() == 3 {
					cancelRef?.cancel()
				}
			},
			isTrusted: { true }, mappings: ["": mapping], front: { nil }, isLocked: { false },
			pointer: cancelPointer, pointerPace: { .slow }, reduceMotion: { false },
			cursor: { CGPoint(x: 100, y: 100) }, sleep: { _ in })
		cancelRef = cancelControl

		let stopped = try await perform(#"{"name":"left_click","coordinate":[1000,600]}"#, on: cancelControl)
		#expect(stopped.isError && stopped.text == "Stopped by the user.")
		#expect(cancelSent.all.filter { $0.type == .mouseMoved }.count == 3)
		#expect(cancelSent.all.filter { $0.type == .leftMouseDown }.isEmpty)
		#expect(!cancelPointer.calls.contains(.rest))
	}

	@Test func shutDownEndsPointer() {
		let pointer = FakePointer()
		let control = ComputerControl(
			post: { _ in }, isTrusted: { true }, front: { nil }, isLocked: { false }, pointer: pointer)
		control.shutDown()
		#expect(pointer.calls == [.end])
	}

	@Test func onScreenFrameSkipsEmptyAndOffScreenRects() {
		let screens = [CGRect(x: 0, y: 0, width: 1440, height: 900)]
		let visible = CGRect(x: 100, y: 200, width: 80, height: 32)
		#expect(ComputerControl.onScreenFrame(visible, in: screens) == visible)
		#expect(ComputerControl.onScreenFrame(nil, in: screens) == nil)
		#expect(ComputerControl.onScreenFrame(.zero, in: screens) == nil)
		#expect(ComputerControl.onScreenFrame(.null, in: screens) == nil)
		#expect(ComputerControl.onScreenFrame(CGRect(x: 100, y: 100, width: 0, height: 20), in: screens) == nil)
		#expect(ComputerControl.onScreenFrame(CGRect(x: 2000, y: 2000, width: 80, height: 32), in: screens) == nil)
	}
}
