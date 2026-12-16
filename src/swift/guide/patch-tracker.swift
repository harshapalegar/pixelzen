import Accelerate
import CoreGraphics
import Foundation
import ScreenCaptureKit
import os

/// A grayscale picture of part of a window. `x`, `y`: where its top-left pixel is in the window (points), so a
/// capture of just the area around the patch is matched in window coordinates.
struct PatchFrame: Sendable {
	let width: Int
	let height: Int
	let pixels: [UInt8]
	let x: Int
	let y: Int

	init(width: Int, height: Int, pixels: [UInt8], x: Int = 0, y: Int = 0) {
		precondition(width >= 0 && height >= 0 && pixels.count == width * height)
		self.width = width
		self.height = height
		self.pixels = pixels
		self.x = x
		self.y = y
	}

	var maxX: Int { x + width }
	var maxY: Int { y + height }
}

/// Translates a fixed reference patch within a plain, top-left-origin grayscale frame.
struct PatchMatcher {
	static let side = 96
	static let radius = 80
	private static let threshold: Float = 0.7
	private static let minimumVariance: Float = 4
	/// A still patch at its previous spot can score slightly under 1.0 due to Float rounding or capture jitter;
	/// skip the full search-area conversion and NCC sweep when the previous spot already matches this closely.
	static let stillScoreThreshold: Float = 0.998

	enum Update: Equatable {
		case followed(CGPoint)
		case waiting
		case lost(Float)
	}

	private struct Pixel {
		let x: Int
		let y: Int
		var value: Float
	}

	private let reference: [Float]
	private let referenceBytes: [UInt8]
	private let mean: Float
	private let varianceSum: Float
	private let samples: [Pixel]
	private let sampleVarianceSum: Float
	private let targetOffset: CGPoint
	private var x: Int
	private var y: Int
	private var misses = 0

	init?(frame: PatchFrame, point: CGPoint) {
		let side = Self.side
		guard frame.width >= side, frame.height >= side,
			point.x >= CGFloat(frame.x), point.y >= CGFloat(frame.y), point.x < CGFloat(frame.maxX),
			point.y < CGFloat(frame.maxY)
		else { return nil }
		let x = min(max(Int(point.x.rounded()) - side / 2, frame.x), frame.maxX - side)
		let y = min(max(Int(point.y.rounded()) - side / 2, frame.y), frame.maxY - side)
		let referenceBytes = Self.regionBytes(frame, x: x, y: y, width: side, height: side)
		let reference = Self.region(frame, x: x, y: y, width: side, height: side)
		var sum: Float = 0
		var squares: Float = 0
		vDSP_sve_svesq(reference, 1, &sum, &squares, vDSP_Length(reference.count))
		let mean = sum / Float(reference.count)
		let varianceSum = squares - sum * mean
		guard varianceSum >= Float(reference.count) * Self.minimumVariance else { return nil }

		// Sample the strongest features in each tile. Test all integer shifts so fine detail can move by odd pixels.
		let tile = 16
		var samples: [Pixel] = []
		for top in stride(from: 0, to: side, by: tile) {
			for left in stride(from: 0, to: side, by: tile) {
				var darkest = Pixel(x: left, y: top, value: reference[top * side + left])
				var lightest = darkest
				for row in top..<(top + tile) {
					for column in left..<(left + tile) {
						let value = reference[row * side + column]
						if value < darkest.value { darkest = Pixel(x: column, y: row, value: value) }
						if value > lightest.value { lightest = Pixel(x: column, y: row, value: value) }
					}
				}
				samples.append(darkest)
				if lightest.value != darkest.value { samples.append(lightest) }
			}
		}
		let sampleMean = samples.reduce(0) { $0 + $1.value } / Float(samples.count)
		for index in samples.indices { samples[index].value -= sampleMean }
		self.reference = reference
		self.referenceBytes = referenceBytes
		self.mean = mean
		self.varianceSum = varianceSum
		self.samples = samples
		sampleVarianceSum = samples.reduce(0) { $0 + $1.value * $1.value }
		targetOffset = CGPoint(x: point.x - CGFloat(x), y: point.y - CGFloat(y))
		self.x = x
		self.y = y
	}

	/// The patch's centre in the window now.
	var centre: CGPoint { CGPoint(x: x + Self.side / 2, y: y + Self.side / 2) }

	mutating func update(_ frame: PatchFrame) -> Update {
		let best = bestMatch(in: frame)
		guard best.score >= Self.threshold else {
			misses += 1
			return misses >= 3 ? .lost(best.score) : .waiting
		}
		misses = 0
		x = best.x
		y = best.y
		return .followed(CGPoint(x: CGFloat(x) + targetOffset.x, y: CGFloat(y) + targetOffset.y))
	}

	private func bestMatch(in frame: PatchFrame) -> (x: Int, y: Int, score: Float) {
		let side = Self.side
		let left = max(frame.x, x - Self.radius)
		let top = max(frame.y, y - Self.radius)
		let columns = min(frame.maxX - side, x + Self.radius) - left + 1
		let rows = min(frame.maxY - side, y + Self.radius) - top + 1
		guard columns > 0, rows > 0 else { return (x, y, 0) }

		var best = (x: x, y: y, score: -1 as Float)
		var bestDistance = Int.max
		let lastColumn = x - left
		let lastRow = y - top
		let canCheckLast = lastColumn >= 0 && lastColumn < columns && lastRow >= 0 && lastRow < rows

		// Fast path for a still patch: compare only the 96×96 reference spot before converting the full search area.
		if canCheckLast {
			if matchesLastPositionExactly(in: frame) { return (x, y, 1) }
			let lastScore = scoreAtLastPosition(in: frame)
			best = (x, y, lastScore)
			bestDistance = 0
			if lastScore >= Self.stillScoreThreshold { return best }
		}

		let width = columns + side - 1
		let height = rows + side - 1
		withUnsafeTemporaryAllocation(of: Float.self, capacity: width * height) { pixels in
			Self.fillRegion(frame, x: left, y: top, width: width, height: height, into: pixels.baseAddress!)
			reference.withUnsafeBufferPointer { reference in
				func refine(x column: Int, y row: Int) {
					let score = scorePatch(
						pixels.baseAddress! + row * width + column, width: width, reference: reference.baseAddress!)
					let dx = column + left - x
					let dy = row + top - y
					let distance = dx * dx + dy * dy
					if score > best.score || (score == best.score && distance < bestDistance) {
						best = (column + left, row + top, score)
						bestDistance = distance
					}
				}

				let scoreCount = columns * rows
				withUnsafeTemporaryAllocation(of: Float.self, capacity: scoreCount) { scores in
					var sentinel: Float = -2
					vDSP_vfill(&sentinel, scores.baseAddress!, 1, vDSP_Length(scoreCount))
					scoreSamples(
						pixels.baseAddress!, width: width, columns: columns, rows: rows, scores: scores.baseAddress!)
					for _ in 0..<6 {
						var score: Float = 0
						var peak: vDSP_Length = 0
						vDSP_maxvi(scores.baseAddress!, 1, &score, &peak, vDSP_Length(scoreCount))
						guard score > -2 else { break }
						let row = Int(peak) / columns
						let column = Int(peak) % columns
						for nearbyRow in max(0, row - 1)...min(rows - 1, row + 1) {
							for nearbyColumn in max(0, column - 1)...min(columns - 1, column + 1) {
								let index = nearbyRow * columns + nearbyColumn
								if scores[index] == -2 { continue }
								scores[index] = -2
								if canCheckLast && nearbyColumn == lastColumn && nearbyRow == lastRow { continue }
								refine(x: nearbyColumn, y: nearbyRow)
							}
						}
					}
				}
			}
		}
		return best
	}

	private func matchesLastPositionExactly(in frame: PatchFrame) -> Bool {
		let side = Self.side
		let startX = x - frame.x
		let startY = y - frame.y
		return frame.pixels.withUnsafeBufferPointer { input in
			referenceBytes.withUnsafeBufferPointer { ref in
				for row in 0..<side {
					let src = input.baseAddress! + (startY + row) * frame.width + startX
					let dst = ref.baseAddress! + row * side
					if memcmp(src, dst, side) != 0 { return false }
				}
				return true
			}
		}
	}

	private func scoreAtLastPosition(in frame: PatchFrame) -> Float {
		let side = Self.side
		return withUnsafeTemporaryAllocation(of: Float.self, capacity: side * side) { patch in
			Self.fillRegion(frame, x: x, y: y, width: side, height: side, into: patch.baseAddress!)
			return reference.withUnsafeBufferPointer { ref in
				scorePatch(patch.baseAddress!, width: side, reference: ref.baseAddress!)
			}
		}
	}

	private func scoreSamples(
		_ pixels: UnsafePointer<Float>, width: Int, columns: Int, rows: Int, scores: UnsafeMutablePointer<Float>
	) {
		let length = vDSP_Length(columns)
		let count = Float(samples.count)
		withUnsafeTemporaryAllocation(of: Float.self, capacity: 3 * columns) { scratch in
			let sums = scratch.baseAddress!
			let squares = sums + columns
			let dots = squares + columns
			for row in 0..<rows {
				vDSP_vclr(sums, 1, length)
				vDSP_vclr(squares, 1, length)
				vDSP_vclr(dots, 1, length)
				for sample in samples {
					let values = pixels + (row + sample.y) * width + sample.x
					var weight = sample.value
					vDSP_vadd(values, 1, sums, 1, sums, 1, length)
					vDSP_vma(values, 1, values, 1, squares, 1, squares, 1, length)
					vDSP_vsma(values, 1, &weight, dots, 1, dots, 1, length)
				}
				for column in 0..<columns {
					let variance = squares[column] - sums[column] * sums[column] / count
					if variance >= count, sampleVarianceSum > 0 {
						scores[row * columns + column] = dots[column] / sqrt(variance * sampleVarianceSum)
					}
				}
			}
		}
	}

	private func scorePatch(_ pixels: UnsafePointer<Float>, width: Int, reference: UnsafePointer<Float>) -> Float {
		let side = Self.side
		var sum: Float = 0
		var squares: Float = 0
		var dot: Float = 0
		for row in 0..<side {
			let pixels = pixels + row * width
			var rowSum: Float = 0
			var rowSquares: Float = 0
			var rowDot: Float = 0
			vDSP_sve_svesq(pixels, 1, &rowSum, &rowSquares, vDSP_Length(side))
			vDSP_dotpr(pixels, 1, reference + row * side, 1, &rowDot, vDSP_Length(side))
			sum += rowSum
			squares += rowSquares
			dot += rowDot
		}
		let count = Float(side * side)
		let variance = squares - sum * sum / count
		guard variance >= count * Self.minimumVariance else { return 0 }
		return min(1, (dot - mean * sum) / sqrt(variance * varianceSum))
	}

	private static func region(_ frame: PatchFrame, x: Int, y: Int, width: Int, height: Int) -> [Float] {
		[Float](unsafeUninitializedCapacity: width * height) { output, count in
			fillRegion(frame, x: x, y: y, width: width, height: height, into: output.baseAddress!)
			count = width * height
		}
	}

	private static func fillRegion(
		_ frame: PatchFrame, x: Int, y: Int, width: Int, height: Int, into output: UnsafeMutablePointer<Float>
	) {
		frame.pixels.withUnsafeBufferPointer { input in
			for row in 0..<height {
				vDSP_vfltu8(
					input.baseAddress! + (y - frame.y + row) * frame.width + (x - frame.x), 1,
					output + row * width, 1, vDSP_Length(width))
			}
		}
	}

	private static func regionBytes(_ frame: PatchFrame, x: Int, y: Int, width: Int, height: Int) -> [UInt8] {
		[UInt8](unsafeUninitializedCapacity: width * height) { output, count in
			frame.pixels.withUnsafeBufferPointer { input in
				for row in 0..<height {
					let src = input.baseAddress! + (y - frame.y + row) * frame.width + (x - frame.x)
					memcpy(output.baseAddress! + row * width, src, width)
				}
			}
			count = width * height
		}
	}
}

/// The ring read queue owns the matcher. The capture task only publishes one frame at a time.
final class PatchTracker {
	/// What to capture: the window at its size now, and only the area around the patch (window points, top-left
	/// origin), so each sample costs a small square rather than the whole window.
	struct Area: Sendable, Equatable {
		let windowSize: CGSize
		let rect: CGRect
	}
	typealias Capture = @Sendable (Area) async throws -> PatchFrame

	private struct CaptureState {
		var capture: Capture?
		var task: Task<Void, Never>?
		var frame: (size: CGSize, pixels: PatchFrame)?
		var nextAt: TimeInterval = 0
		var discardFrame = false
		var loggedStart = false
	}

	private let id: CGWindowID
	private let original: PointTarget.Geometry
	private let capture: OSAllocatedUnfairLock<CaptureState>
	private var point: CGPoint
	private var matcher: PatchMatcher?
	private var lost = false
	/// Nothing distinct under the ring (a plain area): it stays where it is in its window, with nothing to lose.
	private var isUntrackable = false
	/// When the picture last moved under the ring (or the ring went up): sampling slows down once it has been still.
	private var movedAt: TimeInterval?
	static let movingInterval: TimeInterval = 0.25
	static let stillInterval: TimeInterval = 0.5
	static let settleSeconds: TimeInterval = 1.5

	/// 4 samples a second while the picture moves, 2 once it has been still for 1.5 s (a still ring is most of the time).
	static func interval(movedAt: TimeInterval, now: TimeInterval) -> TimeInterval {
		now - movedAt > settleSeconds ? stillInterval : movingInterval
	}

	var hasReference: Bool { matcher != nil }

	convenience init(window: RingWindow, geometry: PointTarget.Geometry) {
		let source = WindowPatchCapture(windowID: window.id, pid: window.pid)
		self.init(window: window, geometry: geometry) { try await source.frame(area: $0) }
	}

	init(window: RingWindow, geometry: PointTarget.Geometry, capture: @escaping Capture) {
		id = window.id
		original = geometry
		self.capture = OSAllocatedUnfairLock(initialState: CaptureState(capture: capture))
		point = CGPoint(x: geometry.frame.midX - window.frame.minX, y: geometry.frame.midY - window.frame.minY)
	}

	deinit { stop() }

	func stop() {
		let task = capture.withLock { state in
			let task = state.task
			state = CaptureState()
			return task
		}
		task?.cancel()
	}

	func suspend() {
		capture.withLock { state in
			state.frame = nil
			state.discardFrame = true
		}
	}

	/// Where the ring is now: its spot in the window (moved by the matcher), wherever the window is. Without a capture
	/// (no Screen Recording, or a plain area) it still moves with its window.
	func geometry(in window: CGRect, displays: [CGRect]) -> PointTarget.Geometry {
		let frame = original.frame.offsetBy(
			dx: window.minX + point.x - original.frame.midX, dy: window.minY + point.y - original.frame.midY)
		return PointTarget.geometry(frame: frame, windowFrame: window, clips: [], displays: displays)
	}

	/// Reads a fresh sample once and requests the next one, at most four times per second.
	func update(windowSize: CGSize, at time: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
		if lost { return true }
		if isUntrackable { return false }
		let frame = capture.withLock { state in
			let frame = state.frame.flatMap { $0.size == windowSize ? $0.pixels : nil }
			state.frame = nil
			return frame
		}
		if let frame {
			if var matcher {
				switch matcher.update(frame) {
				case .followed(let position):
					if hypot(position.x - point.x, position.y - point.y) >= 0.5 { movedAt = time }
					point = position
				case .waiting: break
				case .lost(let score): markLost(score)
				}
				self.matcher = matcher
			} else {
				matcher = PatchMatcher(frame: frame, point: point)
				if matcher == nil {
					isUntrackable = true
					Log.info(message: "patch: nothing distinct at the ring in window \(id); it stays put in the window")
					stop()
					return false
				}
			}
		}
		if !lost { requestFrame(size: windowSize, at: time) }
		return lost
	}

	/// The square around the patch that the next match can reach (its search area), inside the window.
	static func area(around centre: CGPoint, windowSize: CGSize) -> CGRect {
		let half = CGFloat(PatchMatcher.side / 2 + PatchMatcher.radius + 4)
		let square = CGRect(x: centre.x - half, y: centre.y - half, width: half * 2, height: half * 2).integral
		return square.intersection(CGRect(origin: .zero, size: windowSize))
	}

	private func requestFrame(size: CGSize, at time: TimeInterval) {
		let area = Area(windowSize: size, rect: Self.area(around: matcher?.centre ?? point, windowSize: size))
		if movedAt == nil { movedAt = time }
		let interval = Self.interval(movedAt: movedAt ?? time, now: time)
		capture.withLock { state in
			guard let capture = state.capture, state.task == nil, state.frame == nil, time >= state.nextAt else {
				return
			}
			state.nextAt = time + interval
			state.discardFrame = false
			state.task = Task(priority: .userInitiated) { [weak self] in
				do {
					try Task.checkCancellation()
					let frame = try await capture(area)
					try Task.checkCancellation()
					self?.complete(size: size, frame: frame)
				} catch {
					if !Task.isCancelled { self?.complete(size: size, frame: nil) }
				}
			}
		}
	}

	private func complete(size: CGSize, frame: PatchFrame?) {
		capture.withLock { state in
			guard state.capture != nil else { return }
			state.task = nil
			guard !state.discardFrame else { return }
			guard let frame else {
				state.capture = nil
				Log.info(message: "patch: window \(id) capture unavailable")
				return
			}
			if !state.loggedStart {
				state.loggedStart = true
				Log.info(message: "patch: following window \(id) at 4 fps")
			}
			state.frame = (size, frame)
		}
	}

	private func markLost(_ score: Float) {
		lost = true
		Log.info(message: "patch: lost (best \(String(format: "%.2f", score)))")
		stop()
	}
}

/// One-shot captures leave no stream running between samples.
private actor WindowPatchCapture {
	private struct Unavailable: Error {}
	private static let graySpace = CGColorSpaceCreateDeviceGray()
	private let windowID: CGWindowID
	private let pid: pid_t
	private let configuration: SCStreamConfiguration
	private var filter: SCContentFilter?

	init(windowID: CGWindowID, pid: pid_t) {
		self.windowID = windowID
		self.pid = pid
		let config = SCStreamConfiguration()
		config.captureResolution = .nominal
		config.preservesAspectRatio = false
		config.ignoreShadowsSingleWindow = true
		config.showsCursor = false
		self.configuration = config
	}

	func frame(area: PatchTracker.Area) async throws -> PatchFrame {
		if filter == nil {
			guard CGPreflightScreenCaptureAccess() else { throw Unavailable() }
			let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
			guard
				let window = content.windows.first(where: {
					$0.windowID == windowID && $0.owningApplication?.processID == pid
				})
			else { throw Unavailable() }
			filter = SCContentFilter(desktopIndependentWindow: window)
		}
		guard let filter else { throw Unavailable() }
		try Task.checkCancellation()
		let rect = area.rect
		guard rect.width >= CGFloat(PatchMatcher.side), rect.height >= CGFloat(PatchMatcher.side) else {
			throw Unavailable()
		}
		let width = Int(rect.width)
		let height = Int(rect.height)
		configuration.sourceRect = rect
		configuration.width = width
		configuration.height = height
		let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
		try Task.checkCancellation()
		var rendered = false
		let pixels = [UInt8](unsafeUninitializedCapacity: width * height) { buffer, count in
			guard
				let context = CGContext(
					data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
					space: Self.graySpace, bitmapInfo: CGImageAlphaInfo.none.rawValue)
			else {
				count = 0
				return
			}
			context.interpolationQuality = .none
			context.setShouldAntialias(false)
			context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
			count = width * height
			rendered = true
		}
		guard rendered else { throw Unavailable() }
		return PatchFrame(width: width, height: height, pixels: pixels, x: Int(rect.minX), y: Int(rect.minY))
	}
}
