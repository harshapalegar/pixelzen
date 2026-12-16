import AppKit
import Foundation

// MARK: - Codable conformances for canvas-contract types (kept outside canvas-contract.swift)

extension CanvasStroke.Fill: Codable {
	public init(from decoder: Decoder) throws {
		let raw = try decoder.singleValueContainer().decode(String.self)
		switch raw {
		case "line": self = .line
		case "marker": self = .marker
		case "solid": self = .solid
		default:
			throw DecodingError.dataCorrupted(
				DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Unknown fill: \(raw)"))
		}
	}

	public func encode(to encoder: Encoder) throws {
		var container = encoder.singleValueContainer()
		switch self {
		case .line: try container.encode("line")
		case .marker: try container.encode("marker")
		case .solid: try container.encode("solid")
		}
	}
}

extension CanvasStroke: Codable {
	private enum CodingKeys: String, CodingKey {
		case points, closed, width, fill, colour, opacity, style, drawSeconds
	}

	public init(from decoder: Decoder) throws {
		let c = try decoder.container(keyedBy: CodingKeys.self)
		points = try c.decode([CGPoint].self, forKey: .points)
		closed = try c.decodeIfPresent(Bool.self, forKey: .closed) ?? false
		width = try c.decodeIfPresent(CGFloat.self, forKey: .width) ?? 3
		fill = try c.decodeIfPresent(Fill.self, forKey: .fill) ?? .line
		colour = try c.decodeIfPresent(CanvasColour.self, forKey: .colour) ?? .sky
		opacity = try c.decodeIfPresent(CGFloat.self, forKey: .opacity) ?? 1
		style = try c.decodeIfPresent(CanvasStyle.self, forKey: .style) ?? .ink
		drawSeconds = try c.decodeIfPresent(Double.self, forKey: .drawSeconds) ?? 0.35
	}

	public func encode(to encoder: Encoder) throws {
		var c = encoder.container(keyedBy: CodingKeys.self)
		try c.encode(points, forKey: .points)
		try c.encode(closed, forKey: .closed)
		try c.encode(width, forKey: .width)
		try c.encode(fill, forKey: .fill)
		try c.encode(colour, forKey: .colour)
		try c.encode(opacity, forKey: .opacity)
		try c.encode(style, forKey: .style)
		try c.encode(drawSeconds, forKey: .drawSeconds)
	}
}

extension CanvasText: Codable {
	private enum CodingKeys: String, CodingKey {
		case text, frame, fontSize, isBold, bare, colour, isCentred
	}

	public init(from decoder: Decoder) throws {
		let c = try decoder.container(keyedBy: CodingKeys.self)
		text = try c.decode(String.self, forKey: .text)
		frame = try c.decode(CGRect.self, forKey: .frame)
		fontSize = try c.decodeIfPresent(CGFloat.self, forKey: .fontSize) ?? 15
		isBold = try c.decodeIfPresent(Bool.self, forKey: .isBold) ?? false
		bare = try c.decodeIfPresent(Bool.self, forKey: .bare) ?? false
		colour = try c.decodeIfPresent(CanvasColour.self, forKey: .colour) ?? .paper
		isCentred = try c.decodeIfPresent(Bool.self, forKey: .isCentred) ?? false
	}

	public func encode(to encoder: Encoder) throws {
		var c = encoder.container(keyedBy: CodingKeys.self)
		try c.encode(text, forKey: .text)
		try c.encode(frame, forKey: .frame)
		try c.encode(fontSize, forKey: .fontSize)
		try c.encode(isBold, forKey: .isBold)
		try c.encode(bare, forKey: .bare)
		try c.encode(colour, forKey: .colour)
		try c.encode(isCentred, forKey: .isCentred)
	}
}

extension CanvasDrawing: Codable {
	private enum CodingKeys: String, CodingKey {
		case strokes, texts, accessibilityLabel
	}

	public init(from decoder: Decoder) throws {
		let c = try decoder.container(keyedBy: CodingKeys.self)
		strokes = try c.decodeIfPresent([CanvasStroke].self, forKey: .strokes) ?? []
		texts = try c.decodeIfPresent([CanvasText].self, forKey: .texts) ?? []
		accessibilityLabel = try c.decodeIfPresent(String.self, forKey: .accessibilityLabel) ?? ""
	}

	public func encode(to encoder: Encoder) throws {
		var c = encoder.container(keyedBy: CodingKeys.self)
		try c.encode(strokes, forKey: .strokes)
		try c.encode(texts, forKey: .texts)
		try c.encode(accessibilityLabel, forKey: .accessibilityLabel)
	}
}

// MARK: - Saved sketch model

/// A sketch saved locally in its thread's folder (`~/.pixelzen/threads/<sessionId>/sketches/`), with its laid-out
/// drawings, reveal timing and redacted background screenshot (docs/zen/SKETCH-PLAN.md §1, package S4).
/// Sketches never leave the Mac and are never listed in "Sent from this thread" unless a screenshot was sent to the AI.
struct SavedSketch: Codable, Equatable, Identifiable, Sendable {
	struct Step: Codable, Equatable, Sendable {
		var drawing: CanvasDrawing
		var say: Int?
		/// Seconds after the first shape revealed when this step started drawing.
		var revealOffset: Double
	}

	var id: String
	var sessionId: String
	var createdAt: Date
	var caption: String?
	var summary: String
	/// Global screen frame (top-left origin) covered by the saved screenshot, used to map drawings onto the image.
	var displayFrame: CGRect
	/// JPEG filename inside `<threads>/<sessionId>/sketches/`.
	var screenshotFilename: String
	var steps: [Step]
}

// MARK: - Replay timing (pure)

/// Computes pleasant, ordered start offsets when replaying a `SavedSketch` in the Threads window.
enum SketchReplayTiming {
	static let minimumStepGap: Double = 0.25
	static let maximumStepGap: Double = 1.2

	static func schedule(for steps: [SavedSketch.Step], reduceMotion: Bool = false) -> [Double] {
		guard !steps.isEmpty else { return [] }
		if reduceMotion { return Array(repeating: 0, count: steps.count) }
		var starts: [Double] = [0]
		starts.reserveCapacity(steps.count)
		for index in 1..<steps.count {
			let recordedGap = max(0, steps[index].revealOffset - steps[index - 1].revealOffset)
			let previousDuration = CanvasGeometry.revealSeconds(steps[index - 1].drawing)
			let naturalGap = max(minimumStepGap, previousDuration * 0.75)
			let gap = min(maximumStepGap, max(naturalGap, recordedGap))
			starts.append(starts[index - 1] + gap)
		}
		return starts
	}
}

// MARK: - Persistence under ~/.pixelzen/threads/<sessionId>/sketches/

enum SketchStore {
	private static let folderName = "sketches"
	private static let ioQueue = DispatchQueue(label: "zen.sketches.store", qos: .utility)

	static func directory(for sessionId: String, root: URL = Constants.threadsDirectory) -> URL? {
		guard isSafeIdentifier(sessionId) else { return nil }
		return root.appendingPathComponent(sessionId, isDirectory: true)
			.appendingPathComponent(folderName, isDirectory: true)
	}

	static func screenshotURL(for sketch: SavedSketch, root: URL = Constants.threadsDirectory) -> URL? {
		guard isSafeFilename(sketch.screenshotFilename), let dir = directory(for: sketch.sessionId, root: root) else {
			return nil
		}
		return dir.appendingPathComponent(sketch.screenshotFilename)
	}

	/// Saves `sketch` JSON (and `screenshotJPEG` when provided) under `<root>/<sessionId>/sketches/` with `0o600` mode.
	@discardableResult static func save(
		_ sketch: SavedSketch, screenshotJPEG: Data?, root: URL = Constants.threadsDirectory
	) -> Bool {
		guard isSafeIdentifier(sketch.id), isSafeFilename(sketch.screenshotFilename),
			let dir = directory(for: sketch.sessionId, root: root)
		else { return false }
		guard PrivateFolder.prepare(dir.deletingLastPathComponent()), PrivateFolder.prepare(dir) else { return false }
		if let screenshotJPEG {
			let imageURL = dir.appendingPathComponent(sketch.screenshotFilename)
			guard writePrivate(screenshotJPEG, to: imageURL) else { return false }
		}
		guard let data = try? makeEncoder().encode(sketch) else { return false }
		let jsonURL = dir.appendingPathComponent("\(sketch.id).json")
		return writePrivate(data, to: jsonURL)
	}

	/// Asynchronous save on the store's serial utility queue so the main thread never waits on disk I/O.
	static func saveAsync(
		_ sketch: SavedSketch, screenshotJPEG: Data?, root: URL = Constants.threadsDirectory
	) {
		ioQueue.async {
			if !save(sketch, screenshotJPEG: screenshotJPEG, root: root) {
				Log.info(message: "sketch: couldn't save replay \(sketch.id) for thread \(sketch.sessionId)")
			}
		}
	}

	/// Loads every valid saved sketch for `sessionId`, oldest first.
	static func load(sessionId: String, root: URL = Constants.threadsDirectory) -> [SavedSketch] {
		guard let dir = directory(for: sessionId, root: root) else { return [] }
		let manager = FileManager.default
		guard let files = try? manager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
		let decoder = makeDecoder()
		let sketches: [SavedSketch] = files.compactMap { file in
			guard file.pathExtension == "json", let data = try? Data(contentsOf: file) else { return nil }
			return try? decoder.decode(SavedSketch.self, from: data)
		}
		return sketches.sorted { lhs, rhs in
			if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
			return lhs.id < rhs.id
		}
	}

	/// Lightweight change signature so `ThreadStore` only reloads sketches when files are added or updated.
	static func directorySignature(sessionId: String, root: URL = Constants.threadsDirectory) -> (
		modified: Date?, count: Int
	) {
		guard let dir = directory(for: sessionId, root: root) else { return (nil, 0) }
		let manager = FileManager.default
		guard
			let files = try? manager.contentsOfDirectory(
				at: dir, includingPropertiesForKeys: [.contentModificationDateKey])
		else { return (nil, 0) }
		let jsons = files.filter { $0.pathExtension == "json" }
		let latest = jsons.compactMap {
			try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
		}
		.max()
		return (latest, jsons.count)
	}

	/// Deletes saved sketches and screenshots for every deleted thread or task session.
	static func delete(sessionIds: [String], root: URL = Constants.threadsDirectory) {
		let manager = FileManager.default
		for id in sessionIds {
			guard let dir = directory(for: id, root: root) else { continue }
			try? manager.removeItem(at: dir)
			let threadFolder = dir.deletingLastPathComponent()
			if let remaining = try? manager.contentsOfDirectory(atPath: threadFolder.path), remaining.isEmpty {
				try? manager.removeItem(at: threadFolder)
			}
		}
	}

	/// Resolves the active session id for the foreground conversation (`job == nil`) or a background task (`job != nil`).
	static func currentSessionId(
		job: String?,
		sessionFile: URL = Constants.sessionFile,
		tasksFile: URL = Constants.tasksFile
	) -> String? {
		if let job, !job.isEmpty {
			let text = LineFile.text(of: tasksFile)
			if let sessionId = TaskIndex.records(text: text).last(where: { $0.taskId == job })?.sessionId,
				isSafeIdentifier(sessionId)
			{
				return sessionId
			}
		}
		guard
			let raw = try? String(contentsOf: sessionFile, encoding: .utf8)
				.trimmingCharacters(in: .whitespacesAndNewlines),
			isSafeIdentifier(raw)
		else { return nil }
		return raw
	}

	// MARK: - Helpers

	private static func isSafeIdentifier(_ value: String) -> Bool {
		!value.isEmpty && !value.contains("/") && !value.contains("\\") && value != "." && value != ".."
			&& !value.contains("..")
	}

	private static func isSafeFilename(_ value: String) -> Bool {
		isSafeIdentifier(value) && (value as NSString).lastPathComponent == value
	}

	private static func writePrivate(_ data: Data, to url: URL) -> Bool {
		let temp = url.deletingLastPathComponent().appendingPathComponent(
			".\(url.lastPathComponent).\(UUID().uuidString).tmp")
		let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
		guard fd >= 0 else { return false }
		let wrote = data.withUnsafeBytes { buffer -> Bool in
			guard let base = buffer.baseAddress else { return true }
			var written = 0
			while written < buffer.count {
				let chunk = write(fd, base.advanced(by: written), buffer.count - written)
				if chunk <= 0 { return false }
				written += chunk
			}
			return true
		}
		let closed = close(fd) == 0
		guard wrote, closed else {
			unlink(temp.path)
			return false
		}
		guard rename(temp.path, url.path) == 0 else {
			unlink(temp.path)
			return false
		}
		return true
	}

	private static func makeEncoder() -> JSONEncoder {
		let encoder = JSONEncoder()
		encoder.outputFormatting = [.sortedKeys]
		encoder.dateEncodingStrategy = .iso8601
		return encoder
	}

	private static func makeDecoder() -> JSONDecoder {
		let decoder = JSONDecoder()
		decoder.dateDecodingStrategy = .iso8601
		return decoder
	}
}
