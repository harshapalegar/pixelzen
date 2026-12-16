import Foundation

/// One append-only JSON-lines journal per thread, alongside the thread store.
@MainActor enum WalkthroughJournal {
	static func append(_ plan: Walkthrough, to file: URL) throws {
		var line = Data([0x0A])
		line.append(try JSONEncoder().encode(plan))
		line.append(0x0A)
		if !FileManager.default.fileExists(atPath: file.path) {
			try FileManager.default.createDirectory(
				at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
			try line.write(to: file, options: [.withoutOverwriting])
			return
		}
		let handle = try FileHandle(forWritingTo: file)
		defer { try? handle.close() }
		try handle.seekToEnd()
		try handle.write(contentsOf: line)
	}

	/// Whether the walkthrough in `file` moved within the hour, so it's still worth coming back to.
	static func isRecent(_ file: URL, now: Date = Date()) -> Bool {
		guard let saved = try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
		else { return false }
		return now.timeIntervalSince(saved) < Walkthrough.endsAfter
	}

	static func latest(in file: URL) throws -> Walkthrough? {
		guard FileManager.default.fileExists(atPath: file.path) else { return nil }
		let data = try Data(contentsOf: file)
		let decoder = JSONDecoder()
		for line in data.split(separator: 0x0A).reversed() {
			if let plan = try? decoder.decode(Walkthrough.self, from: Data(line)) { return plan }
		}
		return nil
	}
}
