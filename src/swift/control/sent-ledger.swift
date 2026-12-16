import Foundation

/// One visual capture, document or dropped file that Zen sent out of this Mac (docs/zen/SHOW-ME-PLAN.md §1.2.1 L).
/// Mirrors the brain's `SentItem` contract in `protocol.ts`.
struct SentItem: Codable, Equatable, Sendable {
	enum Kind: String, Codable, Equatable, Sendable {
		case screenshot
		case zoom
		case window
		case crop
		case document
		case file
	}

	var kind: Kind
	var app: String?
	var detail: String?
	var redactedFields: Int
	var redactedWindows: [String]

	init(
		kind: Kind,
		app: String? = nil,
		detail: String? = nil,
		redactedFields: Int = 0,
		redactedWindows: [String] = []
	) {
		self.kind = kind
		self.app = Self.cleaned(app)
		self.detail = Self.cleaned(detail)
		self.redactedFields = max(0, redactedFields)
		self.redactedWindows = redactedWindows.compactMap(Self.cleaned)
	}

	/// Builds an item from a screenshot redaction plan.
	static func from(
		kind: Kind,
		plan: Redaction.Plan,
		app: String? = nil,
		detail: String? = nil
	) -> SentItem {
		SentItem(
			kind: kind,
			app: app,
			detail: detail,
			redactedFields: plan.fields,
			redactedWindows: plan.apps)
	}

	private static func cleaned(_ text: String?) -> String? {
		guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
			return nil
		}
		return trimmed
	}
}

/// Reads and prunes `~/.pixelzen/sent.jsonl` (docs/zen/SHOW-ME-PLAN.md §1.2.1 L): one JSON line per item the brain
/// sent for a session or task.
enum SentLedger {
	/// Where the brain appends sent items for every thread and task.
	static let file = Constants.zenDirectory.appendingPathComponent("sent.jsonl")

	/// One recorded line in `sent.jsonl`.
	struct Entry: Equatable, Sendable {
		let at: Date
		let sessionId: String
		let job: String?
		let item: SentItem

		var kind: SentItem.Kind { item.kind }
		var app: String? { item.app }
		var detail: String? { item.detail }
		var redactedFields: Int { item.redactedFields }
		var redactedWindows: [String] { item.redactedWindows }

		var hasRedactions: Bool { redactedFields > 0 || !redactedWindows.isEmpty }

		/// Monochrome SF Symbol for the Threads window row.
		var symbol: String {
			switch kind {
			case .screenshot: return "camera.viewfinder"
			case .zoom: return "plus.magnifyingglass"
			case .window: return "macwindow"
			case .crop: return "crop"
			case .document: return "doc.text"
			case .file: return "paperclip"
			}
		}

		/// Human-readable description without the timestamp, e.g. "Screenshot of Safari · 2 password fields hidden".
		var summary: String {
			var parts: [String] = []
			switch kind {
			case .screenshot:
				parts.append(app.map { "Screenshot of \($0)" } ?? "Screenshot")
				if let detail { parts.append(detail) }
			case .zoom:
				parts.append(app.map { "Zoomed view of \($0)" } ?? "Zoomed view")
				if let detail { parts.append(detail) }
			case .window:
				parts.append(app.map { "Window of \($0)" } ?? "Window")
				if let detail { parts.append(detail) }
			case .crop:
				parts.append(app.map { "Picture from \($0)" } ?? "Picture from screen")
				if let detail { parts.append(detail) }
			case .document:
				if let detail {
					parts.append(detail)
				} else if let app {
					parts.append("Document from \(app)")
				} else {
					parts.append("Document")
				}
			case .file:
				parts.append(detail.map { "Dropped file \($0)" } ?? "Dropped file")
			}
			if redactedFields > 0 {
				parts.append("\(redactedFields) password field\(redactedFields == 1 ? "" : "s") hidden")
			}
			let windows = uniqueWindows(redactedWindows)
			if !windows.isEmpty {
				if windows.count == 1, let app, windows[0].caseInsensitiveCompare(app) == .orderedSame {
					parts.append("blacked out")
				} else {
					parts.append("\(windows.joined(separator: ", ")) blacked out")
				}
			}
			return parts.joined(separator: " · ")
		}

		/// Full row text with the formatted time, e.g. "Screenshot of Safari · 2 password fields hidden · 14:02".
		func rowText(time: String) -> String {
			let trimmed = time.trimmingCharacters(in: .whitespacesAndNewlines)
			return trimmed.isEmpty ? summary : "\(summary) · \(trimmed)"
		}

		private func uniqueWindows(_ names: [String]) -> [String] {
			var seen = Set<String>()
			var result: [String] = []
			for name in names {
				let key = name.lowercased()
				if seen.insert(key).inserted { result.append(name) }
			}
			return result
		}
	}

	private static let dateLock = NSLock()
	nonisolated(unsafe) private static let fractionalDateFormatter: ISO8601DateFormatter = {
		let formatter = ISO8601DateFormatter()
		formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
		return formatter
	}()
	nonisolated(unsafe) private static let plainDateFormatter: ISO8601DateFormatter = {
		let formatter = ISO8601DateFormatter()
		formatter.formatOptions = [.withInternetDateTime]
		return formatter
	}()

	/// Parses an ISO-8601 timestamp with or without fractional seconds.
	static func parseDate(_ text: String) -> Date? {
		dateLock.withLock {
			fractionalDateFormatter.date(from: text) ?? plainDateFormatter.date(from: text)
		}
	}

	/// Entries belonging to `sessionId` in chronological file order. Tolerant: malformed JSON, missing required fields
	/// and unknown kinds are skipped so future or truncated lines never hide the rest.
	static func entries(text: String, sessionId: String) -> [Entry] {
		LineFile.lines(in: text).compactMap { line in
			guard let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
				let lineSession = object["sessionId"] as? String, lineSession == sessionId,
				let atString = object["at"] as? String, let at = parseDate(atString),
				let kindRaw = object["kind"] as? String, let kind = SentItem.Kind(rawValue: kindRaw)
			else { return nil }
			let job = (object["job"] as? String).flatMap { $0.isEmpty ? nil : $0 }
			let redactedFields = (object["redactedFields"] as? Int) ?? 0
			let redactedWindows = (object["redactedWindows"] as? [Any])?.compactMap { $0 as? String } ?? []
			let item = SentItem(
				kind: kind,
				app: object["app"] as? String,
				detail: object["detail"] as? String,
				redactedFields: redactedFields,
				redactedWindows: redactedWindows)
			return Entry(at: at, sessionId: lineSession, job: job, item: item)
		}
	}

	/// Returns `text` without lines whose `"sessionId"` is in `sessionIds`. Other lines (including unknown formats)
	/// stay untouched.
	static func removing(sessionIds: Set<String>, from text: String) -> String {
		guard !sessionIds.isEmpty else { return text }
		let kept = LineFile.lines(in: text).filter { line in
			guard let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
				let lineSession = object["sessionId"] as? String
			else { return true }
			return !sessionIds.contains(lineSession)
		}
		return kept.isEmpty ? "" : kept.joined(separator: "\n") + "\n"
	}

	/// Atomically rewrites `url` without `sessionIds`'s lines, preserving `0o600` permissions. Does nothing if the file
	/// does not exist or has no matching lines.
	@discardableResult static func remove(sessionIds: Set<String>, from url: URL = Self.file) -> Bool {
		guard !sessionIds.isEmpty, FileManager.default.fileExists(atPath: url.path) else { return false }
		let original = LineFile.text(of: url)
		let updated = removing(sessionIds: sessionIds, from: original)
		guard updated != original else { return false }
		return atomicWrite(Data(updated.utf8), to: url)
	}

	/// Writes `data` to a private sibling temp file (`0o600`) and atomically renames it into place.
	private static func atomicWrite(_ data: Data, to url: URL) -> Bool {
		let dir = url.deletingLastPathComponent()
		let temp = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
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
}
