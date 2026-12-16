import AppKit

/// What `read_clipboard` tells the model.
enum ClipboardText {
	/// More than the engines take from a tool (and it held up the app on its way to the brain).
	static let limit = 40_000
	/// How password managers mark what they copy (nspasteboard.org).
	static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
	/// For a clipboard with no text on it: nothing, or an image, files.
	static let noText = "The clipboard has no text."
	static let secret =
		"The clipboard holds something its app marked as secret (a password, say), so Zen doesn't read it. "
		+ "The user can paste it where it belongs."

	static func read(_ pasteboard: NSPasteboard) -> String {
		// What a password manager copied isn't sent to the engine; its text isn't even asked for.
		if pasteboard.types?.contains(concealed) == true { return secret }
		guard let text = pasteboard.string(forType: .string), !text.isEmpty else { return noText }
		return cut(text)
	}

	static func cut(_ text: String) -> String {
		guard text.utf16.count > limit else { return text }
		return "\(text.prefix(limit))…\n[Only the start: the clipboard holds \(text.utf16.count) characters.]"
	}
}

/// What the clipboard held before Zen changed it (with a ⌘C or ⌘X it pressed, or `write_clipboard`), every format of it.
/// A model that copies something only to read it then puts back what `read_clipboard` gave it: over an image, files or
/// nothing, that was "The clipboard has no text." written as text, and the image was gone. Those words, written back
/// (or nothing at all, right after Zen's copy), put back what was there instead. Main thread only.
struct ClipboardKeep {
	/// Kept no longer than this: it can be anything the user copied.
	static let keepSeconds: TimeInterval = 300
	static let putBack = "Put back what the clipboard held before."
	static let leftAlone = "Something new was copied since, so the clipboard is left as it is."
	static let asItWas = "The clipboard is as it was: nothing was written."
	static let cleared = "Cleared the clipboard."
	static let secretGone = "Cleared the clipboard: what its app marked as secret isn't put back."

	/// What was there before Zen changed it, or nil. Not a secret: the password manager that copied it clears it in
	/// time, and wouldn't once Zen had put it back, so it's cleared instead.
	private(set) var kept: Paster.Items?
	private var wasSecret = false
	private var keptAt = Date.distantPast
	/// The clipboard's change counts from Zen's own changes since: any other is someone else's copy.
	private var zens: Set<Int> = []

	/// Zen is about to change the clipboard: what's on it is kept, unless it's Zen's own doing.
	mutating func willChange(_ pasteboard: NSPasteboard, now: Date = Date()) {
		if hasKept(now: now), zens.contains(pasteboard.changeCount) { return }
		wasSecret = pasteboard.types?.contains(ClipboardText.concealed) == true
		kept = wasSecret ? [] : Paster.snapshot(pasteboard: pasteboard)
		keptAt = now
		zens = []
	}

	/// Zen changed it (a write, or the app it pressed ⌘C in copied): what's there now is Zen's.
	mutating func didChange(_ pasteboard: NSPasteboard) {
		guard kept != nil else { return }
		zens.insert(pasteboard.changeCount)
	}

	/// What `write_clipboard` does with `text`; what it tells the model.
	mutating func write(_ text: String, to pasteboard: NSPasteboard, now: Date = Date()) -> String {
		let words = Self.plain(text)
		let isNothing = words.isEmpty
		if isNothing || words == Self.plain(ClipboardText.noText) || words == Self.plain(ClipboardText.secret) {
			return putBack(pasteboard, orClear: isNothing, now: now)
		}
		willChange(pasteboard, now: now)
		pasteboard.clearContents()
		pasteboard.setString(text, forType: .string)
		didChange(pasteboard)
		return "Copied \(text.count) characters to the clipboard."
	}

	/// Drops what's kept once it's old.
	mutating func expire(now: Date = Date()) {
		if !hasKept(now: now) { forget() }
	}

	/// What was there goes back, if the clipboard still holds Zen's change. With nothing kept, `orClear`: an empty
	/// write clears the clipboard ("clear my clipboard"); read_clipboard's words leave it as it is.
	private mutating func putBack(_ pasteboard: NSPasteboard, orClear: Bool, now: Date) -> String {
		defer { forget() }
		guard hasKept(now: now), let kept else {
			guard orClear else { return Self.asItWas }
			pasteboard.clearContents()
			return Self.cleared
		}
		guard zens.contains(pasteboard.changeCount) else { return Self.leftAlone }
		Paster.restore(items: kept, pasteboard: pasteboard)
		return wasSecret ? Self.secretGone : Self.putBack
	}

	private func hasKept(now: Date) -> Bool { kept != nil && now.timeIntervalSince(keptAt) < Self.keepSeconds }

	private mutating func forget() {
		kept = nil
		wasSecret = false
		zens = []
	}

	/// The words without what a model adds or leaves off: quotes, a full stop, capitals, spaces around.
	private static func plain(_ text: String) -> String {
		text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'“”‘’.")))
			.lowercased()
	}
}
