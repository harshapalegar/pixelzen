import Testing

@testable import PixelZen

/// Spoken progress narration and progress delay timing (V2 + S2).
@Suite struct SpokenStepTests {
	@Test func safeAppAndSettingsPaneNamesAreSpoken() {
		#expect(Intent.spokenStep(tool: "mcp__zen__open_application", summary: "Safari") == "Opening Safari.")
		#expect(
			Intent.spokenStep(tool: "mcp__zen__open_application", summary: "Visual Studio Code")
				== "Opening Visual Studio Code.")
		#expect(
			Intent.spokenStep(tool: "mcp__zen__open_settings_pane", summary: "FileVault")
				== "Opening FileVault settings.")
		#expect(
			Intent.spokenStep(tool: "mcp__zen__open_settings_pane", summary: "Privacy & Security")
				== "Opening Privacy & Security settings.")
		#expect(
			Intent.spokenStep(tool: "mcp__zen__open_settings_pane", summary: "Wi-Fi") == "Opening Wi-Fi settings.")
		#expect(
			Intent.spokenStep(tool: "mcp__zen__open_settings_pane", summary: "Privacy Settings")
				== "Opening Privacy Settings.")
	}

	@Test(arguments: [
		"", "   ", "https://example.com/secret?token=1", "example.com", "com.apple.Safari",
		"/Applications/Safari.app", "~/Documents/notes.txt", "rm -rf /tmp/foo", "echo hi && whoami",
		"123456", "a very long typed sentence that should never be spoken aloud", "Safari\nrm -rf",
	])
	func unsafeAppOrPaneSummariesFallBackToGenericLine(unsafe: String) {
		#expect(Intent.spokenStep(tool: "mcp__zen__open_application", summary: unsafe) == "Opening the app.")
		#expect(Intent.spokenStep(tool: "mcp__zen__open_settings_pane", summary: unsafe) == "Opening Settings.")
	}

	@Test func commandsUrlsPathsAndTypedTextAreNeverSpoken() {
		#expect(Intent.spokenStep(tool: "Bash", summary: "rm -rf ~/secret") == "Running a command.")
		#expect(
			Intent.spokenStep(tool: "WebFetch", summary: "https://bank.example/account?token=1")
				== "Reading a page.")
		#expect(Intent.spokenStep(tool: "WebSearch", summary: "private query") == "Searching the web.")
		#expect(Intent.spokenStep(tool: "Read", summary: "~/Documents/taxes.pdf") == "Looking through your files.")
		#expect(Intent.spokenStep(tool: "Edit", summary: "~/Documents/taxes.pdf") == "Making the changes.")
		#expect(Intent.spokenStep(tool: "mcp__zen__read_document", summary: "taxes.pdf") == "Reading the document.")
		#expect(Intent.spokenStep(tool: "mcp__zen__type_into", summary: "Search") == "Typing.")
		#expect(Intent.spokenStep(tool: "mcp__zen__type", summary: "hunter2") == "Typing.")
		#expect(Intent.spokenStep(tool: "mcp__zen__key", summary: "⌘C") == "Typing.")
	}

	@Test func everyFixedSpokenStepLineIsPrebakedInKokoroCommonLines() {
		let tools = [
			"mcp__zen__screenshot", "mcp__zen__read_document", "mcp__zen__press", "mcp__zen__type_into",
			"Bash", "WebSearch", "WebFetch", "Read", "Edit", "mcp__zen__open_application",
			"mcp__zen__open_settings_pane", "mcp__claude-in-chrome__navigate",
		]
		let cached = Set(KokoroEngine.commonLines)
		for tool in tools {
			let line = Intent.spokenStep(tool: tool, summary: "")
			#expect(line != nil)
			if let line { #expect(cached.contains(line)) }
		}
		// Stay well inside KokoroEngine's ready cache limits (64 entries, 40 chars each).
		#expect(KokoroEngine.commonLines.count <= 64)
		for line in KokoroEngine.commonLines { #expect(line.count <= 40) }
	}

	@Test func screenToolsSpeakProgressSoonerThanOtherTools() {
		#expect(Constants.screenProgressAfterSeconds == 2.8)
		#expect(Constants.progressAfterSeconds == 4.0)
		for tool in [
			"mcp__zen__press", "mcp__zen__ui_elements", "mcp__zen__screenshot", "mcp__zen__look_at_screen",
			"mcp__zen__open_application", "mcp__zen__open_settings_pane", "press",
		] {
			#expect(Intent.progressAfterSeconds(for: tool) == Constants.screenProgressAfterSeconds)
		}
		for tool in ["Bash", "Read", "Edit", "WebSearch", "WebFetch", "mcp__zen__start_task"] {
			#expect(Intent.progressAfterSeconds(for: tool) == Constants.progressAfterSeconds)
		}
	}
}
