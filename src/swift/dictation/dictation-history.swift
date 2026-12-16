import Foundation

/// One dictation pasted into an app.
struct DictationRecord: Codable, Identifiable, Equatable {
	var id = UUID()
	let at: Date
	let text: String
	/// The app it was dictated into.
	let app: String?
}

/// Recent dictations, newest first, kept a week in ~/.pixelzen/dictations.jsonl (on this Mac only), for
/// "Paste Last Dictation" and Settings. Main thread; file work runs on a background queue.
final class DictationHistory: ObservableObject {
	static let keepDays = 7
	/// How often what's past its week goes while Zen stays open: it only did at launch, and Zen stays open for weeks.
	private static let pruneSeconds: TimeInterval = 6 * 3600

	@Published private(set) var records: [DictationRecord] = []
	private let file: URL
	private let queue = DispatchQueue(label: "zen.dictations")
	private var pruning: Timer?

	init(file: URL = Constants.dictationsFile) {
		self.file = file
	}

	deinit { pruning?.invalidate() }

	var last: DictationRecord? { records.first }

	func load() {
		let file = file
		queue.async {
			let records = Self.trim(file: file, now: Date())
			// One dictated meanwhile is newer than all of these, and in the file after them.
			DispatchQueue.main.async { self.records += records.reversed() }
		}
		let timer = Timer(timeInterval: Self.pruneSeconds, repeats: true) { [weak self] _ in self?.prune() }
		timer.tolerance = Self.pruneSeconds / 10
		RunLoop.main.add(timer, forMode: .common)
		pruning?.invalidate()
		pruning = timer
	}

	func add(text: String, app: String?, at: Date = Date()) {
		let record = DictationRecord(at: at, text: text, app: app)
		records.insert(record, at: 0)
		let file = file
		queue.async {
			guard let line = try? Self.encoder.encode(record) else { return }
			LineFile.append(line, to: file)
		}
	}

	/// Drops what's past its week, here and in the file.
	func prune(now: Date = Date()) {
		let kept = records.filter { Self.isKept($0, now: now) }
		if kept.count != records.count { records = kept }
		let file = file
		queue.async { _ = Self.trim(file: file, now: now) }
	}

	func clear() {
		records = []
		let file = file
		queue.async { Self.write(records: [], to: file) }
	}

	/// Waits until everything so far is in the file (tests).
	func settle() { queue.sync {} }

	private static func isKept(_ record: DictationRecord, now: Date) -> Bool {
		record.at > now.addingTimeInterval(-Double(keepDays) * 86_400)
	}

	// MARK: File (background queue)

	/// The file's dictations of the last week, oldest first; the rest of it goes.
	private static func trim(file: URL, now: Date) -> [DictationRecord] {
		let lines = LineFile.lines(in: LineFile.text(of: file))
		let records = lines.compactMap { decoder.decodeRecord(line: $0) }.filter { isKept($0, now: now) }
		if records.count != lines.count { write(records: records, to: file) }
		return records
	}

	private static let encoder: JSONEncoder = {
		let encoder = JSONEncoder()
		encoder.dateEncodingStrategy = .iso8601
		return encoder
	}()

	private static let decoder: JSONDecoder = {
		let decoder = JSONDecoder()
		decoder.dateDecodingStrategy = .iso8601
		return decoder
	}()

	private static func write(records: [DictationRecord], to file: URL) {
		// None left: the file goes, which works on a full disk too (an empty one couldn't be written over it).
		guard !records.isEmpty else {
			try? FileManager.default.removeItem(at: file)
			return
		}
		var data = Data()
		for record in records {
			guard let line = try? encoder.encode(record) else { continue }
			data.append(line)
			data.append(UInt8(ascii: "\n"))
		}
		try? data.write(to: file, options: .atomic)
		chmod(file.path, 0o600)
	}
}

extension JSONDecoder {
	fileprivate func decodeRecord(line: Substring) -> DictationRecord? {
		try? decode(DictationRecord.self, from: Data(line.utf8))
	}
}
