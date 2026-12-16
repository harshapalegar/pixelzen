import Foundation
import Testing

@testable import PixelZen

@Suite struct DictationCleanupTests {
	@Test func stripsStandaloneFillersWithoutHurtingRealWords() {
		#expect(DictationCleanup.clean("Um, send the report to Sarah.") == "Send the report to Sarah.")
		#expect(DictationCleanup.clean("I think uh we should ship tomorrow.") == "I think we should ship tomorrow.")
		#expect(
			DictationCleanup.clean("Bring an umbrella for the human summit.")
				== "Bring an umbrella for the human summit.")
		#expect(DictationCleanup.clean("Umm... erm, let's do it.") == "Let's do it.")
	}

	@Test func convertsSpokenLineBreaksExceptInTerminals() {
		#expect(DictationCleanup.clean("First line new line second line") == "First line\nsecond line")
		#expect(
			DictationCleanup.clean("Hello team new paragraph let's review the build.")
				== "Hello team\n\nLet's review the build.")
		// Terminals never receive line breaks from spoken commands.
		#expect(
			DictationCleanup.clean("echo new line test", isTerminal: true) == "echo new line test")
		// Terminal newlines already present are preserved for DictationText.forTerminal to normalize & log.
		#expect(
			DictationCleanup.clean("echo one\necho two", isTerminal: true) == "echo one\necho two")
	}

	@Test func tidiesPunctuationAndSpacing() {
		#expect(DictationCleanup.clean("Hello ,  world !") == "Hello, world!")
		#expect(DictationCleanup.clean("Wait , um , what ?") == "Wait, what?")
	}

	@Test func appliesCustomWordsCaseInsensitivelyWholeWordOnly() {
		let opts = DictationCleanup.Options(
			isSmartCleanupEnabled: true, customWords: ["PixelZen", "Wispr Flow", "API"])
		#expect(
			DictationCleanup.clean("pixelzen works like wispr flow via api.", options: opts)
				== "PixelZen works like Wispr Flow via API.")
		// Does not mangle substrings inside other words ("rapid" contains "api").
		#expect(DictationCleanup.clean("rapid api calls", options: opts) == "rapid API calls")
	}

	@Test func respectsCleanupToggle() {
		let opts = DictationCleanup.Options(isSmartCleanupEnabled: false, customWords: ["PixelZen"])
		#expect(DictationCleanup.clean("Um, pixelzen new line test", options: opts) == "Um, PixelZen new line test")
	}

	@Test func preservesCodePathsNumbersHyphensAndUrls() {
		// Negative numbers, CLI flags, bullets, and colon commands stay untouched.
		#expect(DictationCleanup.clean("-5") == "-5")
		#expect(DictationCleanup.clean("-3.14") == "-3.14")
		#expect(DictationCleanup.clean("--verbose") == "--verbose")
		#expect(DictationCleanup.clean("- buy milk") == "- buy milk")
		#expect(DictationCleanup.clean(":wq") == ":wq")
		#expect(DictationCleanup.clean("Um, -5") == "-5")
		#expect(DictationCleanup.clean("Um — let's go") == "Let's go")
		// Hyphenated tokens and URL slugs aren't mangled by filler removal.
		#expect(DictationCleanup.clean("uh-oh") == "uh-oh")
		#expect(DictationCleanup.clean("uh-huh") == "uh-huh")
		#expect(DictationCleanup.clean("foo-um-bar") == "foo-um-bar")
		// "um" is a Portuguese word: kept unless a comma, "..." or the end follows it.
		#expect(DictationCleanup.clean("Eu tenho um carro vermelho") == "Eu tenho um carro vermelho")
		#expect(DictationCleanup.clean("Um amigo me disse") == "Um amigo me disse")
		#expect(DictationCleanup.clean("So um, I think so") == "So I think so")
		#expect(DictationCleanup.clean("https://example.com/um-test") == "https://example.com/um-test")
		// Code, decimals, dotfiles, and terminal dot arguments keep their spaces.
		#expect(DictationCleanup.clean("if !isReady") == "if !isReady")
		#expect(DictationCleanup.clean("costs .50") == "costs .50")
		#expect(DictationCleanup.clean("cd ..") == "cd ..")
		#expect(DictationCleanup.clean("open .env") == "open .env")
		#expect(DictationCleanup.clean("run ./build.sh") == "run ./build.sh")
		#expect(DictationCleanup.clean("git add .", isTerminal: true) == "git add .")
		// Custom vocabulary does not rewrite case-sensitive URL paths.
		let opts = DictationCleanup.Options(isSmartCleanupEnabled: true, customWords: ["API"])
		#expect(
			DictationCleanup.clean("Check https://api.example.com/api for api docs", options: opts)
				== "Check https://api.example.com/api for API docs")
	}

	@Test func autoSpacePrependsSpaceOnlyWhenContinuingAfterText() {
		#expect(DictationCleanup.withAutoSpace("How are you?", precedingCharacter: ".") == " How are you?")
		#expect(DictationCleanup.withAutoSpace("world", precedingCharacter: "o") == " world")
		#expect(DictationCleanup.withAutoSpace("world", precedingCharacter: " ") == "world")
		#expect(DictationCleanup.withAutoSpace("world", precedingCharacter: "\n") == "world")
		#expect(DictationCleanup.withAutoSpace("world", precedingCharacter: "(") == "world")
		#expect(DictationCleanup.withAutoSpace("world", precedingCharacter: nil) == "world")
		#expect(DictationCleanup.withAutoSpace(", indeed.", precedingCharacter: "o") == ", indeed.")
		#expect(DictationCleanup.withAutoSpace("…", precedingCharacter: "o") == "…")
		#expect(DictationCleanup.withAutoSpace("世界", precedingCharacter: "好") == "世界")
	}
}
