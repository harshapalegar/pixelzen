import AppKit
import Foundation
import Testing

@testable import PixelZen

@Suite struct ScreenshotFileTests {
	private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("zen-shots-\(UUID().uuidString)")

	private func make(_ url: URL, age: TimeInterval = 0, now: Date = Date()) throws {
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		try Data("a screenshot".utf8).write(to: url)
		try FileManager.default.setAttributes([.modificationDate: now - age], ofItemAtPath: url.path)
	}

	private var names: Set<String> {
		Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
	}

	@Test func whatAnEarlierZenLeftIsRemovedAtLaunch() throws {
		defer { try? FileManager.default.removeItem(at: folder) }
		let launched = Date()
		let old = ScreenshotFile.new(in: folder)
		let mine = ScreenshotFile.new(in: folder)
		try make(old, age: 60, now: launched)
		try make(mine, age: -1, now: launched)  // taken since
		let others = ["zen-screen-notes.jpg", "zen-screen-.jpg", "\(old.lastPathComponent).part", "holiday.jpg"]
		for name in others { try make(folder.appendingPathComponent(name), age: 60, now: launched) }
		ScreenshotFile.removeLeftovers(in: folder, launched: launched)
		#expect(names == Set(others + [mine.lastPathComponent]))
		ScreenshotFile.remove([mine.path, folder.appendingPathComponent("gone.jpg").path])
		#expect(names == Set(others))
	}

	@Test func aResultNobodyIsWaitingForLeavesNoScreenshot() throws {
		defer { try? FileManager.default.removeItem(at: folder) }
		let shot = ScreenshotFile.new(in: folder)
		try make(shot)
		// No brain is running: it stopped while the screenshot was being taken.
		let bridge = BrainBridge(config: Config())
		var events = 0
		bridge.onEvent = { _ in events += 1 }
		bridge.controlResult(id: "c1", result: ControlResult(text: "Screenshot.", imagePaths: [shot.path]))
		bridge.confirm(id: "k1", allowed: false)
		#expect(names.isEmpty)
		#expect(events == 0)  // nor is one started, for an answer nobody wants
	}
}

@Suite struct ClipboardTextTests {
	/// One of the test's own: the user's is never looked at.
	private let pasteboard = NSPasteboard.withUniqueName()

	private func put(_ text: String, marked: [NSPasteboard.PasteboardType] = []) {
		pasteboard.clearContents()
		pasteboard.setString(text, forType: .string)
		for type in marked { pasteboard.setData(Data(), forType: type) }
	}

	@Test func textIsRead() {
		defer { pasteboard.releaseGlobally() }
		#expect(ClipboardText.read(pasteboard) == "The clipboard has no text.")
		put("Buy milk")
		#expect(ClipboardText.read(pasteboard) == "Buy milk")
		put("")
		#expect(ClipboardText.read(pasteboard) == "The clipboard has no text.")
	}

	@Test func aPasswordIsNotHandedToTheEngine() {
		defer { pasteboard.releaseGlobally() }
		put("hunter2", marked: [ClipboardText.concealed])
		let text = ClipboardText.read(pasteboard)
		#expect(!text.contains("hunter2"))
		#expect(text.contains("secret"))
		put("not one", marked: [.init("org.nspasteboard.TransientType")])
		#expect(ClipboardText.read(pasteboard) == "not one")
	}

	@Test func aHugeClipboardIsCut() {
		let whole = String(repeating: "x", count: ClipboardText.limit)
		#expect(ClipboardText.cut(whole) == whole)
		let cut = ClipboardText.cut(whole + "yz")
		#expect(cut.hasPrefix(whole + "…"))
		#expect(cut.contains("\(ClipboardText.limit + 2) characters"))
		#expect(!cut.contains("yz"))
	}
}
