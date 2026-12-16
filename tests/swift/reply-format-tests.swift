import Foundation
import Testing

@testable import PixelZen

@Suite struct ReplyFormatTests {
	/// The conversation card showed "**Done.** Run `make`" with its asterisks and backticks.
	@Test func rendersTheCardsMarkdown() {
		let card = ReplyFormat.card(text: "**Done.** Run `make`…\n- one\n- two")
		#expect(String(card.characters) == "Done. Run make...\n•  one\n•  two")
		#expect(card.runs.contains { $0.inlinePresentationIntent == .stronglyEmphasized })
		#expect(card.runs.contains { $0.inlinePresentationIntent == .code })
	}

	@Test func keepsParagraphsAndListItemsOnTheirOwnLines() {
		let reply = """
			Done, restart Zen to pick it up.


			- **What changed:** no more prompts.
			* What I deleted: the checker.
			  - nested
			1) Open Settings
			"""
		#expect(
			ReplyFormat.display(text: reply)
				== "Done, restart Zen to pick it up.\n\n•  **What changed:** no more prompts.\n•  What I deleted: the checker.\n    •  nested\n1.  Open Settings"
		)
	}

	@Test func turnsBlockSyntaxIntoPlainTypography() {
		let reply =
			"## Tests\n> quoted\n---\n| a | b |\n|---|---|\n| 1 | 2 |\nSee [the docs](https://x.y) and __this__."
		#expect(
			ReplyFormat.display(text: reply)
				== "**Tests**\nquoted\n\na  ·  b\n\n1  ·  2\nSee the docs and **this**.")
	}

	@Test func showsCodeVerbatimInMonospace() {
		#expect(ReplyFormat.display(text: "Run:\n```sh\nls -la\n```") == "Run:\n`ls -la`")
	}

	@Test func splitsListItemsFromRunningText() {
		let blocks = ReplyFormat.blocks(paragraph: "Intro\n•  one\n    •  two\n12.  three")
		#expect(
			blocks == [
				.text("Intro"), .item(marker: "•", text: "one", level: 0), .item(marker: "•", text: "two", level: 1),
				.item(marker: "12.", text: "three", level: 0),
			])
	}

	@Test func plainTextHasNoMarkdownSymbols() {
		#expect(ReplyFormat.plain(text: "- **Bold** and `code`\n\nNext") == "•  Bold and code\n\nNext")
	}

	@Test func dropsFilesIntoTheMessageAsPaths() {
		let file = URL(fileURLWithPath: "/tmp/Screen Shot.png")
		#expect(Controller.message(text: "what is this", files: []) == "what is this")
		#expect(
			Controller.message(text: "what is this", files: [file])
				== "[Attached file: /tmp/Screen Shot.png]\n\nwhat is this")
		#expect(Controller.message(text: "", files: [file]).hasPrefix("[Attached file: /tmp/Screen Shot.png]\n\n("))
	}

	/// A reply can carry words from a page or a mail: a link in it opens a web page or a mail, nothing else on the Mac.
	@Test(arguments: [
		("[the guide](https://x.com)", "https://x.com"), ("[the guide](http://x.com)", "http://x.com"),
		("[mail](mailto:me@x.com)", "mailto:me@x.com"), ("[the guide](HTTPS://x.com)", "HTTPS://x.com"),
		("[invoice](file:///Users/me/Downloads/invoice.command)", nil), ("[run](shortcuts://run-shortcut?name=x)", nil),
		("[settings](x-apple.systempreferences:com.apple.preference)", nil), ("[buy](pixelzen://activate?key=x)", nil),
		("[local](/etc/passwd)", nil), ("<ssh://host>", nil),
	])
	func onlyWebAndMailLinksCanBeClicked(markdown: String, link: String?) {
		for text in [Format.markdown("See \(markdown) now"), ReplyFormat.attributed(paragraph: "See \(markdown) now")] {
			#expect(text.runs.compactMap { $0.link?.absoluteString } == [link].compactMap { $0 })
			#expect(String(text.characters).hasPrefix("See ") && String(text.characters).hasSuffix(" now"))
		}
	}

	@Test func tokensRoundToAMillion() {
		#expect(Format.tokens(999) == "999")
		#expect(Format.tokens(1_499) == "1k")
		#expect(Format.tokens(999_499) == "999k")
		#expect(Format.tokens(999_500) == "1M")
		#expect(Format.tokens(1_000_000) == "1M")
		#expect(Format.tokens(1_240_000) == "1.2M")
	}
}
