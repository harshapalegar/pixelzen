import AppKit
import CoreText
import SwiftUI

/// Zen's pixel voice: every word inside the island and Zen's windows is set in VT323 (SIL OFL 1.1, shipped in the
/// app bundle, the same face as the Paper designs). Falls back to the system monospaced font when the file is
/// missing (e.g. `swift run` without a bundle).
enum Pixel {
	static let familyName = "VT323"
	private static var isRegistered = false

	/// Registers the bundled font for this process. Safe to call more than once.
	static func registerFonts() {
		guard !isRegistered else { return }
		isRegistered = true
		let candidates = [
			Bundle.main.url(forResource: "VT323-Regular", withExtension: "ttf", subdirectory: "Fonts"),
			Bundle.main.url(forResource: "VT323-Regular", withExtension: "ttf"),
			URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(
				"Font/VT323-Regular.ttf"),
		]
		for case let url? in candidates where FileManager.default.fileExists(atPath: url.path) {
			CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
			return
		}
	}

	static var isAvailable: Bool { NSFont(name: familyName, size: 12) != nil }

	/// VT323 at a Paper size (the designs' px values map 1:1).
	static func font(_ size: CGFloat) -> Font {
		isAvailable ? .custom(familyName, fixedSize: size) : .system(size: size * 0.72, design: .monospaced)
	}

	/// AppKit flavour, for menus.
	static func nsFont(_ size: CGFloat) -> NSFont {
		NSFont(name: familyName, size: size) ?? .monospacedSystemFont(ofSize: size * 0.72, weight: .regular)
	}
}
