import CoreGraphics
import Testing

@testable import PixelZen

@Suite struct PatchMatcherTests {
	private let point = CGPoint(x: 170.25, y: 150.75)

	@Test func followsSuccessivePansWithinTwoPoints() throws {
		var matcher = try #require(PatchMatcher(frame: texture(), point: point))
		for (dx, dy) in [(79, -77), (15, -32), (-45, 19), (-21, 33)] {
			let match = matcher.update(texture(dx: dx, dy: dy))
			guard case .followed(let position) = match else {
				Issue.record("The patch was not followed: \(match)")
				return
			}
			#expect(hypot(position.x - point.x - CGFloat(dx), position.y - point.y - CGFloat(dy)) <= 2)
		}
	}

	@Test func smallZoomStaysNearTheTargetOrLosesIt() throws {
		let reference = texture()
		for scale in [1.03, 1.05, 1.06] {
			var matcher = try #require(PatchMatcher(frame: reference, point: point))
			let frame = texture(dx: 13, dy: -9, scale: scale)
			var followedOrLost = false
			for _ in 0..<3 {
				switch matcher.update(frame) {
				case .followed(let position):
					#expect(hypot(position.x - point.x - 13, position.y - point.y + 9) <= 2)
					followedOrLost = true
				case .lost: followedOrLost = true
				case .waiting: break
				}
				if followedOrLost { break }
			}
			#expect(followedOrLost)
		}
	}

	@Test(arguments: [true, false])
	func losingTheContentTakesExactlyThreeConsecutiveSamples(flat: Bool) throws {
		let reference = texture()
		let covered =
			flat
			? PatchFrame(width: reference.width, height: reference.height, pixels: reference.pixels.map { _ in 80 })
			: texture(seed: 278)
		var matcher = try #require(PatchMatcher(frame: reference, point: point))
		#expect(matcher.update(covered) == .waiting)
		#expect(matcher.update(covered) == .waiting)
		#expect(matcher.update(reference) == .followed(point))
		#expect(matcher.update(covered) == .waiting)
		#expect(matcher.update(covered) == .waiting)
		let result = matcher.update(covered)
		guard case .lost(let score) = result else {
			Issue.record("Expected loss on the third miss: \(result)")
			return
		}
		#expect(score < 0.7)
	}

	@Test func followsWithAddedNoise() throws {
		var matcher = try #require(PatchMatcher(frame: texture(), point: point))
		let match = matcher.update(texture(dx: -39, dy: 21, noise: 36))
		guard case .followed(let position) = match else {
			Issue.record("The noisy patch was not followed: \(match)")
			return
		}
		#expect(hypot(position.x - point.x + 39, position.y - point.y - 21) <= 2)
	}

	@Test func nearFlatReferenceIsImmediatelyUntrackable() {
		let pixels = (0..<(100 * 100)).map { $0.isMultiple(of: 2) ? UInt8(117) : 118 }
		let frame = PatchFrame(width: 100, height: 100, pixels: pixels)
		#expect(PatchMatcher(frame: frame, point: CGPoint(x: 50, y: 50)) == nil)
	}

	@Test func edgePatchKeepsTheTargetsOffset() throws {
		let point = CGPoint(x: 335, y: 295)
		var matcher = try #require(PatchMatcher(frame: texture(), point: point))
		#expect(matcher.update(texture(dx: -11, dy: -23)) == .followed(CGPoint(x: 324, y: 272)))
	}

	@Test func stillPatchAndOnePixelShiftBothMatchAccurately() throws {
		let base = texture()
		var matcher = try #require(PatchMatcher(frame: base, point: point))
		#expect(matcher.update(base) == .followed(point))
		// Minor capture jitter without movement stays locked in place.
		#expect(matcher.update(texture(noise: 1)) == .followed(point))
		// A 1-pixel pan must still be detected rather than short-circuited by the still fast path.
		let shifted = matcher.update(texture(dx: 1, dy: 0))
		guard case .followed(let position) = shifted else {
			Issue.record("Expected 1-pixel shift to follow: \(shifted)")
			return
		}
		#expect(hypot(position.x - (point.x + 1), position.y - point.y) <= 1)
	}

	@Test func onlyTheAreaAroundThePatchIsCapturedAndMatchedInWindowPoints() throws {
		// The capture is the search area, clamped to the window, and its frames carry where they sit in the window.
		let size = CGSize(width: 340, height: 310)
		#expect(
			PatchTracker.area(around: CGPoint(x: 170, y: 155), windowSize: size)
				== CGRect(x: 38, y: 23, width: 264, height: 264))
		#expect(
			PatchTracker.area(around: CGPoint(x: 300, y: 290), windowSize: size)
				== CGRect(x: 168, y: 158, width: 172, height: 152))
		#expect(
			PatchTracker.area(around: CGPoint(x: 10, y: 10), windowSize: CGSize(width: 2000, height: 2000))
				== CGRect(x: 0, y: 0, width: 142, height: 142))
		let full = texture()
		let moved = texture(dx: -11, dy: -23)
		func crop(_ frame: PatchFrame, _ rect: CGRect) -> PatchFrame {
			let (x, y, w, h) = (Int(rect.minX), Int(rect.minY), Int(rect.width), Int(rect.height))
			var pixels: [UInt8] = []
			for row in y..<(y + h) { pixels += frame.pixels[(row * frame.width + x)..<(row * frame.width + x + w)] }
			return PatchFrame(width: w, height: h, pixels: pixels, x: x, y: y)
		}
		let first = PatchTracker.area(around: point, windowSize: size)
		var matcher = try #require(PatchMatcher(frame: crop(full, first), point: point))
		let next = PatchTracker.area(around: matcher.centre, windowSize: size)
		#expect(first.width < size.width && first.height < size.height)  // a square around the patch, not the window
		#expect(matcher.update(crop(moved, next)) == .followed(CGPoint(x: point.x - 11, y: point.y - 23)))
	}

	@Test func aFullWindowMatchUsesLessThanFifteenMilliseconds() throws {
		let width = 1470
		let height = 956
		let point = CGPoint(x: 720, y: 481)
		let pixels = (0..<(width * height)).map { UInt8(truncatingIfNeeded: Self.hash($0, seed: 10)) }
		let frame = PatchFrame(width: width, height: height, pixels: pixels)
		let shifted = PatchFrame(width: width, height: height, pixels: Array(pixels.suffix(19)) + pixels.dropLast(19))
		let matcher = try #require(PatchMatcher(frame: frame, point: point))
		let clock = ContinuousClock()
		let times = (0..<7).map { _ in
			var trial = matcher
			let start = clock.now
			let result = trial.update(shifted)
			let elapsed = start.duration(to: clock.now)
			#expect(result == .followed(CGPoint(x: 739, y: 481)))
			return elapsed
		}.sorted()
		#expect(times[times.count / 2] < .milliseconds(15))
	}

	private func texture(dx: Int = 0, dy: Int = 0, scale: Double = 1, noise: Int = 0, seed: Int = 1) -> PatchFrame {
		let width = 340
		let height = 310
		var pixels: [UInt8] = []
		pixels.reserveCapacity(width * height)
		for y in 0..<height {
			for x in 0..<width {
				let u = (Double(x - dx) - point.x) / scale + point.x
				let v = (Double(y - dy) - point.y) / scale + point.y
				let cellX = Int(floor(u / 9))
				let cellY = Int(floor(v / 9))
				let fx = u / 9 - Double(cellX)
				let fy = v / 9 - Double(cellY)
				let index = cellX + 151 * cellY
				let top = Self.sample(index, seed: seed) * (1 - fx) + Self.sample(index + 1, seed: seed) * fx
				let bottom = Self.sample(index + 151, seed: seed) * (1 - fx) + Self.sample(index + 152, seed: seed) * fx
				let signal = top * (1 - fy) + bottom * fy
				let jitter = Int(Self.hash(x + y * width, seed: seed + 7) % UInt32(2 * noise + 1)) - noise
				pixels.append(UInt8(clamping: Int(signal.rounded()) + jitter))
			}
		}
		return PatchFrame(width: width, height: height, pixels: pixels)
	}

	private static func sample(_ index: Int, seed: Int) -> Double {
		Double(hash(index, seed: seed) & 255)
	}

	private static func hash(_ index: Int, seed: Int) -> UInt32 {
		var bits = UInt32(truncatingIfNeeded: index &+ seed &* 7417)
		bits = (bits ^ (bits >> 16)) &* 0x7feb_352d
		bits = (bits ^ (bits >> 15)) &* 0x846c_a68b
		return bits ^ (bits >> 16)
	}
}

@Suite struct PatchTrackerTests {
	private enum CaptureError: Error { case unavailable }

	private final class CaptureProbe: Sendable {
		let events: AsyncStream<Event>.Continuation

		enum Event { case started, cancelled, released }

		init(_ events: AsyncStream<Event>.Continuation) {
			self.events = events
		}

		func capture() async throws -> PatchFrame {
			events.yield(.started)
			do { try await Task.sleep(for: .seconds(10)) } catch {
				events.yield(.cancelled)
				throw error
			}
			throw CaptureError.unavailable
		}

		deinit {
			events.yield(.released)
			events.finish()
		}
	}

	private let window = RingWindow(id: 10, pid: 42, frame: CGRect(x: 50, y: 150, width: 340, height: 310), layer: 0)
	private let original = PointTarget.Geometry(frame: CGRect(x: 130, y: 240, width: 1, height: 1))

	@Test func movingTheWindowMovesTheRingByItsDelta() {
		let patch = PatchTracker(window: window, geometry: original) { _ in throw CaptureError.unavailable }
		let movedWindow = RingWindow(
			id: window.id, pid: window.pid, frame: window.frame.offsetBy(dx: 16, dy: -51), layer: 0)
		let moved = patch.geometry(in: movedWindow.frame, displays: [])
		#expect(moved.frame == original.frame.offsetBy(dx: 16, dy: -51))
		let reading = RingWindow.reading(moved, windowID: movedWindow.id, pid: movedWindow.pid, windows: [movedWindow])
		#expect(TrackDecision.next(TrackDecision(geometry: original), reading).action == .move(moved))
	}

	@Test func withoutACaptureTheRingStillMovesWithItsWindow() async throws {
		let patch = PatchTracker(window: window, geometry: original) { _ in throw CaptureError.unavailable }
		let moved = window.frame.offsetBy(dx: 16, dy: -51)
		#expect(!patch.update(windowSize: window.frame.size, at: 0))
		try await Task.sleep(for: .milliseconds(50))
		#expect(!patch.update(windowSize: window.frame.size, at: 1))
		#expect(patch.geometry(in: moved, displays: []).frame == original.frame.offsetBy(dx: 16, dy: -51))
	}

	@Test func aStillPictureIsSampledTwiceASecondAndAMovingOneFourTimes() {
		#expect(PatchTracker.interval(movedAt: 10, now: 10.5) == 0.25)
		#expect(PatchTracker.interval(movedAt: 10, now: 11.4) == 0.25)
		#expect(PatchTracker.interval(movedAt: 10, now: 11.6) == 0.5)
	}

	@Test func aFlatFirstCaptureKeepsTheRingInPlaceRatherThanEndingIt() async throws {
		let flat = PatchFrame(width: 340, height: 310, pixels: [UInt8](repeating: 80, count: 340 * 310))
		let patch = PatchTracker(window: window, geometry: original) { _ in flat }
		#expect(!patch.update(windowSize: window.frame.size, at: 0))
		for _ in 0..<40 {
			#expect(!patch.update(windowSize: window.frame.size, at: 0))
			try await Task.sleep(for: .milliseconds(5))
		}
		#expect(!patch.hasReference)
		#expect(patch.geometry(in: window.frame, displays: []).frame == original.frame)
	}

	@MainActor @Test func stoppingTheRingCancelsAndReleasesTheCapture() async {
		let (events, continuation) = AsyncStream.makeStream(of: CaptureProbe.Event.self)
		let patch = makeTracker(events: continuation)
		let ring = RingTracker(anchor: nil, patch: patch, read: { _ in .unavailable }, update: { _, _, _ in })
		var iterator = events.makeAsyncIterator()
		#expect(!patch.update(windowSize: window.frame.size))
		#expect(await iterator.next() == .started)
		ring.stop()
		#expect(await iterator.next() == .cancelled)
		#expect(await iterator.next() == .released)
		#expect(!patch.update(windowSize: window.frame.size, at: .greatestFiniteMagnitude))
		#expect(await iterator.next() == nil)
	}

	@Test func aLostPatchEndsThePointWithTheMovedCaption() {
		let decision = TrackDecision(geometry: original)
		#expect(TrackDecision.next(decision, .patchLost).action == .end(.moved))
		var lifetime = PointLifetime(geometry: original, at: 0)
		#expect(lifetime.receive(.tracking(.patchLost, at: 1)) == .ended(.moved))
		#expect(lifetime.ending?.rawValue == "moved")
		#expect(lifetime.ending?.caption == "It moved. Ask me again.")
	}

	private func makeTracker(events: AsyncStream<CaptureProbe.Event>.Continuation) -> PatchTracker {
		let probe = CaptureProbe(events)
		return PatchTracker(window: window, geometry: original) { _ in try await probe.capture() }
	}
}
