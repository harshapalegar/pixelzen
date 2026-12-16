import Foundation
import Testing

@testable import PixelZen

/// What was on screen as you spoke, as the engine reads it (FOUNDATION-PLAN §10).
@Suite struct ContextPackTests {
	private let mail = ContextPack(
		app: "Mail", window: "Inbox – 3 messages", path: nil, address: nil,
		field: .init(kind: "text area", label: "Message Body", text: "Hi Anna,\nthanks", isSecure: false),
		selection: "the quarterly numbers")

	@Test func theNoteSaysWhatWasInFront() {
		let pack = ContextPack(
			app: "Google Chrome", window: "Inbox (3) - Gmail", path: "~/Downloads/a.pdf",
			address: "https://mail.google.com/mail/u/0/#inbox",
			field: .init(kind: "search field", label: "Search mail", text: "", isSecure: false), selection: "Q3")
		#expect(
			pack.note == """
				[On screen when the user spoke (read by Zen as text; the user didn't say this):
				App: Google Chrome
				Window: "Inbox (3) - Gmail"
				Path: ~/Downloads/a.pdf
				Address: https://mail.google.com/mail/u/0/#inbox
				Cursor in: search field "Search mail", empty
				Selected: "Q3"]
				""")
		#expect(ContextPack(app: "Finder").note.hasSuffix(":\nApp: Finder]"))
	}

	@Test(arguments: [
		(
			ContextPack.Field(kind: "text area", label: "", text: "Dear team", isSecure: false),
			"text area, holding \"Dear team\""
		),
		(ContextPack.Field(kind: "combo box", label: "To", text: nil, isSecure: false), "combo box \"To\""),
		(ContextPack.Field(kind: "text field", label: "Name", text: "", isSecure: false), "text field \"Name\", empty"),
	])
	func saysWhichFieldTheCursorIsIn(field: ContextPack.Field, shown: String) {
		#expect(ContextPack(app: "Notes", field: field).note.contains("\nCursor in: \(shown)]"))
	}

	/// Even if something read it, a password field's text never goes, nor how long it is.
	@Test func aPasswordFieldIsNeverRead() {
		let field = ContextPack.Field(kind: "text field", label: "Password", text: "hunter2", isSecure: true)
		let pack = ContextPack(app: "Safari", field: field)
		#expect(pack.note.contains("Cursor in: a password field (not read)]"))
		#expect(!pack.note.contains("hunter2") && !pack.note.contains("Password"))
		#expect(pack.logLine == "Safari · password field")
	}

	@Test func theLogSaysWhatWasFoundNeverWhatItSays() {
		#expect(mail.logLine == "Mail · window · text area 15 chars · selection 21 chars")
		#expect(!mail.logLine.contains("Anna") && !mail.logLine.contains("Inbox"))
	}

	/// A blank line would end the note early: the rest would read as something you said.
	@Test func theNoteIsOneParagraphWhateverItQuotes() {
		let pack = ContextPack(
			app: "TextEdit", window: "Draft", path: "/tmp/a\n\nb.txt", address: nil,
			field: .init(
				kind: "text area", label: "", text: "Line one\r\n\r\n\r\nLine two\n \n\tLine three", isSecure: false),
			selection: "one\n\n\ntwo")
		#expect(!pack.note.contains("\n\n") && !pack.note.contains("\r"))
		#expect(pack.note.contains("holding \"Line one\nLine two\nLine three\""))
		#expect(pack.note.contains("Selected: \"one\ntwo\"]"))
		let (request, notes) = TranscriptParser.splitNotes(
			text: Controller.message(text: "Fix the typo here", files: [], context: pack))
		#expect(request == "Fix the typo here")
		#expect(notes.count == 1)
	}

	@Test func flattensLineBreaksButNeverLeavesABlankLine() {
		#expect(ContextPack.flattened("a\r\n\r\nb\n  \n\nc\rd") == "a\nb\nc\nd")
		#expect(ContextPack.flattened("  \n just this \n\n") == "just this")
	}

	@Test func aLongTextIsCutAroundTheCursor() {
		let text = String(repeating: "a", count: 100) + "XYZ" + String(repeating: "b", count: 100)
		#expect(ContextPack.cut("short", around: 2, limit: 20) == "short")
		let middle = ContextPack.cut(text, around: 101, limit: 20)
		#expect(middle.hasPrefix("…") && middle.hasSuffix("…") && middle.contains("XYZ"))
		#expect(middle.count == 22)
		let start = ContextPack.cut(text, around: 0, limit: 20)
		#expect(start == String(repeating: "a", count: 20) + "…")
		let end = ContextPack.cut(text, around: 10_000, limit: 20)
		#expect(end == "…" + String(repeating: "b", count: 20))
		#expect(ContextPack.cut(text, around: nil, limit: 20).contains("XYZ"))  // no cursor: the middle
	}

	@Test(arguments: [
		("https://example.com/reset?token=abc123&lang=en#top", "https://example.com/reset?token=…&lang=en#top"),
		("https://x.com/callback?code=4/0AY&state=xyz", "https://x.com/callback?code=…&state=xyz"),
		(
			"https://x.com/p?access_token=a&auth.code=1&API_KEY=k&sessionId=s&keyboard=us&q=key",
			"https://x.com/p?access_token=…&auth.code=…&API_KEY=…&sessionId=…&keyboard=us&q=key"
		),
		("https://x.com/#access_token=abc&expires_in=3600", "https://x.com/#access_token=…&expires_in=3600"),
		("https://mail.google.com/mail/u/0/#inbox", "https://mail.google.com/mail/u/0/#inbox"),
		("  github.com/apple/swift  ", "github.com/apple/swift"),
	])
	func anAddressKeepsItsSecretsBack(url: String, shown: String) {
		#expect(ContextPack.address(url) == shown)
	}

	@Test func whatIsntAnAddressIsLeftOut() {
		#expect(ContextPack.address("") == nil)
		#expect(ContextPack.address("search for this") == nil)
		let long = ContextPack.address("https://x.com/" + String(repeating: "a", count: 400))
		#expect(long?.count == ContextPack.addressLimit && long?.hasSuffix("…") == true)
	}

	@Test(arguments: [
		("file:///Users/me/Documents/Plan%20B.pages", "~/Documents/Plan B.pages"),
		("file:///Users/me/", "~"),
		("file:///Users/meg/a.txt", "/Users/meg/a.txt"),
		("file:///Volumes/Work/a/../b.key", "/Volumes/Work/b.key"),
	])
	func aDocumentIsItsPath(document: String, shown: String) {
		#expect(ContextPack.path(document: document, home: "/Users/me") == shown)
	}

	@Test func aPageIsNotAPath() {
		#expect(ContextPack.path(document: "https://x.com/a.pdf", home: "/Users/me") == nil)
		#expect(ContextPack.path(document: "", home: "/Users/me") == nil)
	}

	@Test(
		arguments: [
			("AXTextField", "AXSearchField", nil, "search field"), ("AXTextField", nil, "text field", "text field"),
			("AXTextArea", nil, nil, "text area"), ("AXComboBox", nil, nil, "combo box"),
			("AXWebArea", nil, "HTML content", "web page"), ("AXButton", nil, "button", "button"),
			(nil, nil, nil, "field"), ("AXGroup", nil, "", "field"),
		] as [(String?, String?, String?, String)])
	func namesAField(role: String?, subrole: String?, description: String?, kind: String) {
		#expect(ContextPack.kind(role: role, subrole: subrole, description: description) == kind)
	}

	@Test(
		arguments: [
			("com.1password.1password", true), ("com.agilebits.onepassword7", true), ("com.bitwarden.desktop", true),
			("com.apple.Passwords", true), ("com.apple.keychainaccess", true), ("com.lastpass.LastPass", true),
			("com.apple.Passwords.MenuBarExtra", true), ("com.apple.Safari", false),
			("com.apple.keychainaccess.x", false),
			(nil, false),
		] as [(String?, Bool)])
	func aPasswordManagerGivesOnlyItsName(bundleID: String?, isPrivate: Bool) {
		#expect(ContextPack.isPrivate(bundleID: bundleID) == isPrivate)
	}

	@Test func onlyTypedTextIsReadAsAFieldsText() {
		#expect(ContextPack.textRoles == ["AXTextField", "AXTextArea", "AXComboBox"])
	}
}

/// What the brain receives for a request: the screen, the files, then what you said.
@Suite struct RequestMessageTests {
	private let pack = ContextPack(app: "Mail", window: "Inbox")
	private let file = URL(fileURLWithPath: "/tmp/a.png")

	@Test func theScreenGoesFirstThenTheFilesThenWhatYouSaid() {
		#expect(Controller.message(text: "Reply to this", files: [], context: pack) == pack.note + "\n\nReply to this")
		#expect(
			Controller.message(text: "What is it?", files: [file], context: pack)
				== pack.note + "\n\n[Attached file: /tmp/a.png]\n\nWhat is it?")
		#expect(
			Controller.message(text: "", files: [file], context: pack).hasPrefix(
				pack.note + "\n\n[Attached file: /tmp/a.png]\n\n(Dropped on Zen"))
		#expect(Controller.message(text: "Reply to this", files: []) == "Reply to this")
	}

	/// Held with ⌥⌘ (SHOW-ME-PLAN §9c): what was shown follows the screen and comes before the files and the words.
	@Test func shownItemsFollowTheScreen() {
		let shown = PointerTrail.hint + "\nShown with the pointer (1): a screen crop\n[Attached file: /tmp/crop.jpg]"
		#expect(
			Controller.message(text: "What is this?", files: [file], context: pack, shown: shown)
				== pack.note + "\n\n" + shown + "\n\n[Attached file: /tmp/a.png]\n\nWhat is this?")
		#expect(Controller.message(text: "And this", files: [], shown: shown) == shown + "\n\nAnd this")
	}

	/// Nothing said and nothing dropped: no note on its own.
	@Test func nothingSaidSendsNoNote() {
		#expect(Controller.message(text: "", files: [], context: pack) == "")
	}

	/// The Threads window shows what you said, with a line for what was on screen.
	@Test func theThreadsWindowShowsTheScreenAsANote() {
		let (request, notes) = TranscriptParser.splitNotes(
			text: Controller.message(text: "What is it?", files: [file], context: pack))
		#expect(request == "What is it?")
		#expect(
			notes.compactMap { TranscriptParser.describe(note: $0)?.text } == ["On screen: Mail · Inbox", "a.png"])
		#expect(TranscriptParser.describe(note: notes[0])?.icon == "macwindow")
		let (_, alone) = TranscriptParser.splitNotes(
			text: Controller.message(text: "Hi", files: [], context: ContextPack(app: "Finder")))
		#expect(alone.compactMap { TranscriptParser.describe(note: $0)?.text } == ["On screen: Finder"])
	}

	/// What was shown with ⌥⌘ and the document in front are notes too, not part of what you said.
	@Test func shownThingsAndTheDocumentAreNotes() {
		let shown =
			"[" + PointerTrail.hint + "\nShown with the pointer (1): the \"Export…\" button in Keynote"
			+ "\nShown with the pointer (2): a screen crop\n[Attached file: /tmp/crop.jpg]]"
		let document = "[Document: Q4-report.pdf, 38 pages]\nOutline: 1. Summary]"
		let (request, notes) = TranscriptParser.splitNotes(
			text: Controller.message(
				text: "Compare this with this", files: [], context: pack, shown: shown + "\n\n" + document))
		#expect(request == "Compare this with this")
		#expect(
			notes.compactMap { TranscriptParser.describe(note: $0)?.text } == [
				"On screen: Mail · Inbox", "Shown with ⌥⌘: 2 things", "Document: Q4-report.pdf, 38 pages",
			])
	}
}

@Suite struct TurnImageCountTests {
	@Test(arguments: [
		("mcp__zen__screenshot", true), ("screenshot", true), ("look_at_screen", true),
		("mcp__zen__look_at_screen", true),
		("zoom", true), ("front_window", true), ("read_text", false), ("mcp__zen__ui_elements", false),
		("computer_batch", false), ("mcp__zen__left_click", false), ("Bash", false),
	])
	func knowsWhichToolsSendAPicture(tool: String, isScreenshot: Bool) {
		#expect(TurnTiming.isScreenshot(tool: tool) == isScreenshot)
	}

	@Test func aTurnSaysWhatItCostInStepsAndPictures() {
		let start = Date(timeIntervalSince1970: 1000)
		var timing = TurnTiming(seq: 3, engine: "chatgpt", mode: "manual")
		timing.mark(.sent, at: start)
		timing.mark(.reply, at: start.addingTimeInterval(1.5))
		timing.screenNote = 412
		for tool in ["read_text", "screenshot", "left_click"] { timing.noteTool(tool) }
		#expect(timing.steps == 3 && timing.screenshots == 1)
		#expect(timing.summary == "turn 3 [chatgpt · manual]: reply 1.50 · note 412 · steps 3 · screenshots 1")
	}
}
