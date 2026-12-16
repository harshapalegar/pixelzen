import Foundation

/// The pictures of the screen made for the brain, which deletes each one once it has read it. One that never got that
/// far (the brain had stopped, or given up on the call; Zen quit) stayed in the temporary folder, for days.
enum ScreenshotFile {
	static func new(in folder: URL = FileManager.default.temporaryDirectory) -> URL {
		folder.appendingPathComponent("zen-screen-\(UUID().uuidString).jpg")
	}

	static func remove(_ paths: [String]) {
		for path in paths { try? FileManager.default.removeItem(atPath: path) }
	}

	/// At launch: what an earlier Zen left. `launched` keeps this one's own out of it.
	static func removeLeftovers(
		in folder: URL = FileManager.default.temporaryDirectory, launched: Date = Date()
	) {
		let manager = FileManager.default
		for name in (try? manager.contentsOfDirectory(atPath: folder.path)) ?? []
		where name.range(of: "^zen-screen-[0-9A-F-]{36}\\.jpg$", options: .regularExpression) != nil {
			let path = folder.appendingPathComponent(name).path
			let made = (try? manager.attributesOfItem(atPath: path))?[.modificationDate] as? Date
			if let made, made >= launched { continue }
			remove([path])
		}
	}
}
