import Carbon.HIToolbox
import Foundation
import Testing

@testable import PixelZen

@Suite struct SettingsTests {
	@Test func panesFromOlderBuildsOpenWhereTheyMoved() {
		#expect(Pane(rawValue: "engines") == .ai)
		#expect(Pane(rawValue: "assistant") == .ai)
		#expect(Pane(rawValue: "listening") == .voice)
		#expect(Pane(rawValue: "shortcuts") == .keyboard)
		#expect(Pane(rawValue: "dictation") == .dictation)
		#expect(Pane(rawValue: "trust") == .privacy)
		#expect(Pane(rawValue: "tools") == .privacy)
		#expect(Pane(rawValue: "license") == .account)
		#expect(Pane(rawValue: "about") == .account)
		#expect(Pane(rawValue: "nonsense") == nil)
		for pane in Pane.allCases { #expect(Pane(rawValue: pane.rawValue) == pane) }
	}

	@Test func eightPanesEachWithIconTitleAndSubtitle() {
		#expect(Pane.allCases.count == 8)
		for pane in Pane.allCases {
			#expect(!pane.title.isEmpty)
			#expect(!pane.subtitle.isEmpty)
			#expect(!pane.icon.isEmpty)
		}
	}

	@Test func theTalkKeyReadsAsASentence() {
		// It used to say "Hear you when you press holding ⌥".
		#expect(ShortcutState.talkText(shortcut: nil, holdKey: "⌥") == "hold ⌥")
		#expect(ShortcutState.talkText(shortcut: nil, holdKey: "fn") == "hold fn")
		let shortcut = Shortcut(keyCode: kVK_ANSI_J, modifiers: [.command])
		#expect(ShortcutState.talkText(shortcut: shortcut, holdKey: "⌥") == "press ⌘J")
		#expect(!MacPermission.microphone.purpose.contains("press hold"))
	}

	@Test func dictationKeysReflectModeAndDedicatedKey() {
		var settings = DictationSettings()
		#expect(DictationSection.dictateKeys(settings: settings) == "⇧ ⌥")
		settings.dictationKey = .rightOption
		#expect(DictationSection.dictateKeys(settings: settings) == "right ⌥")
		settings.dictationKey = nil
		settings.key = .rightCommand
		#expect(DictationSection.dictateKeys(settings: settings) == "⇧ right ⌘")
		settings.holdTalksToZen = false
		#expect(DictationSection.dictateKeys(settings: settings) == "right ⌘")
	}

	@Test func thePixelFontGetsThreeDotsForAnEllipsis() {
		#expect(PixelText.drawable("Loading usage…") == "Loading usage...")
		#expect(PixelText.drawable("Ready") == "Ready")
	}

	@Test func backgroundChecksLookOnlyAtTheWatchedPermissions() {
		#expect(PermissionStatus.watched == [.accessibility, .screenRecording, .microphone])
		let none = PermissionStatus.current(of: [])
		#expect(none.granted.isEmpty)
		#expect(PermissionStatus.current(of: [.microphone]).granted.isSubset(of: [.microphone]))
	}

	@Test func neededAndOptionalPermissionsCoverEveryOneOnce() {
		let all = PermissionsSection.needed + PermissionsSection.optional
		#expect(Set(all) == Set(MacPermission.allCases))
		#expect(all.count == MacPermission.allCases.count)
		// What the sidebar dot and the launch card watch is what Privacy calls needed.
		#expect(Set(PermissionsSection.needed) == [.microphone, .accessibility])
	}

	@Test func everyPermissionSaysWhyInAWayThatReadsAfterUsesItTo() {
		for permission in MacPermission.allCases {
			let purpose = permission.purpose
			#expect(!purpose.isEmpty)
			#expect(purpose.first?.isUppercase == true)
			#expect(!purpose.hasSuffix("."))
		}
	}
}

/// An OpenAI key from an old config, or copied from the shell's OPENAI_API_KEY, was sent to api.openai.com each time
/// Settings' model was made, to check it, though no voice Zen offers uses it.
@Suite struct LeftoverKeyTests {
	@Test func noOfferedVoiceUsesAKey() {
		for id in APIKeyID.allCases { #expect(!id.isUsed) }
	}

	@MainActor @Test func aLeftoverKeyIsNeverSentToBeChecked() {
		var config = Config()
		config.apiKeys[.openai] = "sk-left-over"
		let model = SettingsModel(config: config)
		#expect(model.keyValidation(id: .openai) == .missing)  // no check started
		model.config.apiKeys[.openai] = "sk-typed-in"
		#expect(model.keyValidation(id: .openai) == .missing)
	}
}

@Suite struct DevConfigPatchTests {
	@Test func laysPartOfAConfigOverTheRest() throws {
		var config = Config()
		config.wake.isRelaxed = true
		config.otherAudioLevel = 0.3
		let patched = try #require(
			DevConfigPatch.apply(json: #"{"wake": {"isEnabled": true}, "islandSize": "compact"}"#, to: config))
		#expect(patched.wake.isEnabled)
		#expect(patched.wake.isRelaxed)  // kept
		#expect(patched.islandSize == .compact)
		#expect(patched.otherAudioLevel == 0.3)  // kept
	}

	@Test func refusesWhatIsNotAnObject() {
		#expect(DevConfigPatch.apply(json: "[1]", to: Config()) == nil)
		#expect(DevConfigPatch.apply(json: "not json", to: Config()) == nil)
	}
}
