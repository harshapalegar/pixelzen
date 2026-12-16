import AppKit
import Carbon.HIToolbox
import Foundation
import Testing

@testable import PixelZen

/// What the clipboard held comes back after Zen copies something only to read it (`ClipboardKeep`). Found on
/// 6 December: asked how many words were selected, ChatGPT pressed ⌘C, read the copy, and "put back" what
/// read_clipboard had said, writing "The clipboard has no text." over what had been there.
@Suite struct ClipboardKeepTests {
	/// One of the test's own: the user's is never looked at.
	private let pasteboard = NSPasteboard.withUniqueName()
	private let image = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])

	private func putImage() {
		pasteboard.clearContents()
		pasteboard.setData(image, forType: .png)
	}

	/// What the app in front does with ⌘C.
	private func appCopies(_ text: String) {
		pasteboard.clearContents()
		pasteboard.setString(text, forType: .string)
	}

	@Test func anImageComesBackAfterACopyToRead() {
		defer { pasteboard.releaseGlobally() }
		putImage()
		var keep = ClipboardKeep()
		#expect(ClipboardText.read(pasteboard) == ClipboardText.noText)
		keep.willChange(pasteboard)
		appCopies("the tram 28 starts at Martim Moniz")
		keep.didChange(pasteboard)
		#expect(keep.write("The clipboard has no text.", to: pasteboard) == ClipboardKeep.putBack)
		#expect(pasteboard.data(forType: .png) == image)
		#expect(pasteboard.string(forType: .string) == nil)
	}

	@Test func nothingComesBackAsNothing() {
		defer { pasteboard.releaseGlobally() }
		pasteboard.clearContents()
		var keep = ClipboardKeep()
		keep.willChange(pasteboard)
		appCopies("seven words")
		keep.didChange(pasteboard)
		// In quotes, without the full stop: still read_clipboard's words.
		#expect(keep.write("\"the clipboard has no text\"", to: pasteboard) == ClipboardKeep.putBack)
		#expect(ClipboardText.read(pasteboard) == ClipboardText.noText)
		#expect(pasteboard.types?.isEmpty != false)
	}

	@Test func textWrittenBackIsWritten() {
		defer { pasteboard.releaseGlobally() }
		appCopies("Buy milk")
		var keep = ClipboardKeep()
		keep.willChange(pasteboard)
		appCopies("seven words")
		keep.didChange(pasteboard)
		#expect(keep.write("Buy milk", to: pasteboard) == "Copied 8 characters to the clipboard.")
		#expect(pasteboard.string(forType: .string) == "Buy milk")
	}

	/// Copied twice, or written in between: what goes back is what the user had, not Zen's first copy.
	@Test func theUsersClipboardIsKeptAcrossZensChanges() {
		defer { pasteboard.releaseGlobally() }
		putImage()
		var keep = ClipboardKeep()
		keep.willChange(pasteboard)
		appCopies("first")
		keep.didChange(pasteboard)
		#expect(keep.write("a note", to: pasteboard) == "Copied 6 characters to the clipboard.")
		keep.willChange(pasteboard)
		appCopies("second")
		keep.didChange(pasteboard)
		// Nothing, written right after Zen's copy, puts back too.
		#expect(keep.write("", to: pasteboard) == ClipboardKeep.putBack)
		#expect(pasteboard.data(forType: .png) == image)
	}

	@Test func aNewerCopyIsLeftAlone() {
		defer { pasteboard.releaseGlobally() }
		putImage()
		var keep = ClipboardKeep()
		keep.willChange(pasteboard)
		appCopies("Zen's copy")
		keep.didChange(pasteboard)
		appCopies("the user's own")  // copied meanwhile
		#expect(keep.write(ClipboardText.noText, to: pasteboard) == ClipboardKeep.leftAlone)
		#expect(pasteboard.string(forType: .string) == "the user's own")
		// Zen's next copy keeps that, not the image.
		keep.willChange(pasteboard)
		appCopies("Zen again")
		keep.didChange(pasteboard)
		#expect(keep.write(ClipboardText.noText, to: pasteboard) == ClipboardKeep.putBack)
		#expect(pasteboard.string(forType: .string) == "the user's own")
	}

	@Test func withNothingKeptTheWordsChangeNothingAndNothingClears() {
		defer { pasteboard.releaseGlobally() }
		putImage()
		var keep = ClipboardKeep()
		#expect(keep.write(ClipboardText.noText, to: pasteboard) == ClipboardKeep.asItWas)
		#expect(pasteboard.data(forType: .png) == image)
		#expect(keep.write("", to: pasteboard) == ClipboardKeep.cleared)  // "clear my clipboard"
		#expect(pasteboard.data(forType: .png) == nil)
	}

	/// A password manager clears what it copied in time; put back by Zen, it wouldn't.
	@Test func aSecretIsClearedNotPutBack() {
		defer { pasteboard.releaseGlobally() }
		pasteboard.clearContents()
		pasteboard.setString("hunter2", forType: .string)
		pasteboard.setData(Data(), forType: ClipboardText.concealed)
		var keep = ClipboardKeep()
		keep.willChange(pasteboard)
		#expect(keep.kept?.isEmpty == true)  // not even held
		appCopies("seven words")
		keep.didChange(pasteboard)
		#expect(keep.write(ClipboardText.secret, to: pasteboard) == ClipboardKeep.secretGone)
		#expect(pasteboard.string(forType: .string) == nil)
	}

	@Test func whatsKeptIsLetGoOfInTime() {
		defer { pasteboard.releaseGlobally() }
		putImage()
		var keep = ClipboardKeep()
		let then = Date()
		keep.willChange(pasteboard, now: then)
		appCopies("seven words")
		keep.didChange(pasteboard)
		let later = then.addingTimeInterval(ClipboardKeep.keepSeconds + 1)
		keep.expire(now: later)
		#expect(keep.kept == nil)
		#expect(keep.write(ClipboardText.noText, to: pasteboard, now: later) == ClipboardKeep.asItWas)
		#expect(pasteboard.string(forType: .string) == "seven words")
	}

	@Test func onlyCopyAndCutCount() {
		#expect(KeyCombo.parse(text: "cmd+c")?.copies == true)
		#expect(KeyCombo.parse(text: "cmd+x")?.copies == true)
		#expect(KeyCombo.parse(text: "cmd+v")?.copies == false)
		#expect(KeyCombo.parse(text: "cmd+shift+c")?.copies == false)
		#expect(KeyCombo.parse(text: "c")?.copies == false)
	}

	/// As the brain calls it: read, ⌘C in the app in front, read the copy, write back what the first read said.
	@Test func throughTheControls() async throws {
		defer { pasteboard.releaseGlobally() }
		putImage()
		let selection = "the tram 28 starts at Martim Moniz"
		let control = ComputerControl(
			post: { event in
				guard event.type == .keyDown, event.flags.contains(.maskCommand),
					event.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_ANSI_C)
				else { return }
				// The app copies a moment later.
				DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
					pasteboard.clearContents()
					pasteboard.setString(selection, forType: .string)
				}
			}, isTrusted: { true }, front: { nil }, isLocked: { false }, pasteboard: pasteboard)
		#expect(await perform(#"{"name":"read_clipboard"}"#, on: control).text == ClipboardText.noText)
		#expect(await perform(#"{"name":"key","text":"cmd+c"}"#, on: control).text == "Pressed cmd+c.")
		// Read straight after: the copy was waited for.
		#expect(await perform(#"{"name":"read_clipboard"}"#, on: control).text == selection)
		let back = await perform(#"{"name":"write_clipboard","text":"The clipboard has no text."}"#, on: control)
		#expect(back.text == ClipboardKeep.putBack)
		#expect(pasteboard.data(forType: .png) == image)
		#expect(pasteboard.string(forType: .string) == nil)
	}

	private func perform(_ json: String, on control: ComputerControl) async -> ControlResult {
		guard let action = try? JSONDecoder().decode(ControlAction.self, from: Data(json.utf8)) else {
			Issue.record("not an action: \(json.prefix(80))")
			return ControlResult(text: "", isError: true)
		}
		return await withCheckedContinuation { done in
			control.perform(action: action, owner: nil) { done.resume(returning: $0) }
		}
	}
}
