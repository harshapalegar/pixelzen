import Foundation
import Testing

@testable import PixelZen

/// Where a dictation's words go when they're ready (docs/zen/FOUNDATION-PLAN.md §1): only where it began.
@Suite struct DictationTargetTests {
	private typealias Facts = DictationTarget.Facts

	private func decide(_ change: (inout Facts) -> Void = { _ in }) -> DictationTarget.Decision {
		var facts = Facts()
		change(&facts)
		return DictationTarget.decide(facts)
	}

	@Test func stillWhereItBeganIsPasted() {
		#expect(decide() == .paste)
		#expect(
			decide {
				$0.isSameWindow = true
				$0.isWindowOpen = true
				$0.isSameField = true
			} == .paste)
	}

	@Test func whatCouldntBeReadLeavesItToTheAppAndWindow() {
		// An app without Accessibility support, or a field the app doesn't name: the same app and window still decide.
		#expect(decide { $0.isSameWindow = true } == .paste)
		#expect(decide { $0.isSameField = nil } == .paste)
		// A window number that couldn't be read at either end.
		#expect(decide { $0.isSameWindow = nil } == .paste)
		// The field it began in is gone (a page drew it again) while the window is the same.
		#expect(
			decide {
				$0.isSameWindow = true
				$0.isSameField = nil
			} == .paste)
	}

	@Test func anotherAppInFrontHoldsTheWords() {
		#expect(decide { $0.isSameApp = false } == .hold(.otherApp))
		// Whatever was read of that app's window and field.
		#expect(
			decide {
				$0.isSameApp = false
				$0.isSameWindow = nil
				$0.isSameField = nil
			} == .hold(.otherApp))
	}

	@Test func anotherWindowOrFieldHoldsTheWords() {
		#expect(
			decide {
				$0.isSameWindow = false
				$0.isWindowOpen = true
			} == .hold(.otherWindow))
		// Open isn't known (no window number or element): still another window.
		#expect(decide { $0.isSameWindow = false } == .hold(.otherWindow))
		#expect(
			decide {
				$0.isSameWindow = true
				$0.isSameField = false
			} == .hold(.otherField))
		#expect(decide { $0.isSameField = false } == .hold(.otherField))
	}

	@Test func aClosedWindowOrQuitAppOffersCopy() {
		#expect(
			decide {
				$0.isSameWindow = false
				$0.isWindowOpen = false
			} == .copyOnly(.windowClosed))
		// Nothing of the app is in front any more.
		#expect(
			decide {
				$0.isSameWindow = nil
				$0.isWindowOpen = false
			} == .copyOnly(.windowClosed))
		#expect(
			decide {
				$0.isAppRunning = false
				$0.isSameApp = false
			} == .copyOnly(.appQuit))
	}

	@Test func aPasswordFieldNeverGetsThem() {
		#expect(decide { $0.wasSecure = true } == .copyOnly(.password))
		#expect(decide { $0.isSecureNow = true } == .copyOnly(.password))
		// Began in one: whatever is in front now.
		#expect(
			decide {
				$0.wasSecure = true
				$0.isSameApp = false
			} == .copyOnly(.password))
		#expect(
			decide {
				$0.wasSecure = true
				$0.isAppRunning = false
			} == .copyOnly(.password))
		// The cursor moved into one in the same window.
		#expect(
			decide {
				$0.isSameWindow = true
				$0.isSameField = false
				$0.isSecureNow = true
			} == .copyOnly(.password))
		// Another app's password field doesn't matter: nothing is pasted there.
		#expect(
			decide {
				$0.isSameApp = false
				$0.isSecureNow = true
			} == .hold(.otherApp))
	}

	@Test func aLockedScreenGetsNothing() {
		#expect(decide { $0.isLocked = true } == .copyOnly(.locked))
		#expect(
			decide {
				$0.isLocked = true
				$0.hasTarget = false
			} == .copyOnly(.locked))
	}

	@Test func nothingInFrontWhenItBeganPastesAsBefore() {
		#expect(decide { $0.hasTarget = false } == .paste)
		#expect(
			decide {
				$0.hasTarget = false
				$0.isSecureNow = true
			} == .copyOnly(.password))
	}

	@Test func zensOwnWindowIsDecidedByItsWindow() {
		// Zen's windows aren't read through Accessibility: no field facts, only the window number.
		let target = DictationTarget(appName: "PixelZen", pid: 1, windowNumber: 7, isZen: true)
		#expect(target.field == nil && target.window == nil)
		#expect(decide { $0.isSameWindow = true } == .paste)
		#expect(
			decide {
				$0.isSameWindow = false
				$0.isWindowOpen = true
			} == .hold(.otherWindow))
	}

	@Test func eachCaptureIsItsOwnTarget() {
		let notes = DictationTarget(appName: "Notes", pid: 1)
		let again = DictationTarget(appName: "Notes", pid: 1)
		#expect(notes == notes)
		#expect(notes != again)
		#expect(Controller.ListenMode.dictation(notes) != .dictation(again))
		#expect(Controller.ListenMode.dictation(notes) == .dictation(notes))
		#expect(!Controller.ListenMode.dictation(notes).isForZen)
		// The log names the app.
		#expect("\(Controller.ListenMode.dictation(notes))" == "dictation(Notes)")
		#expect("\(DictationTarget(appName: nil, pid: nil))" == "an unknown app")
	}
}

@Suite struct DictationTextTests {
	@Test func lineBreaksBecomeOneSpace() {
		#expect(DictationText.forTerminal("git status\ngit diff") == "git status git diff")
		#expect(DictationText.forTerminal("one\r\ntwo") == "one two")
		#expect(DictationText.forTerminal("one\rtwo") == "one two")
		#expect(DictationText.forTerminal("one\n\n\ntwo") == "one two")
		#expect(DictationText.forTerminal("one \n two") == "one two")
		#expect(DictationText.forTerminal("one\ttwo") == "one two")
		#expect(DictationText.forTerminal("one\u{2028}two\u{2029}three\u{85}four") == "one two three four")
		#expect(DictationText.forTerminal("one\u{0B}two\u{0C}three") == "one two three")
	}

	@Test func controlCharactersGo() {
		// An escape could end a bracketed paste early, and what follows it would run.
		#expect(DictationText.forTerminal("ls\u{1B}[201~ -la") == "ls[201~ -la")
		#expect(DictationText.forTerminal("a\u{7F}b\u{00}c\u{9B}d") == "abcd")
		#expect(DictationText.forTerminal("\u{03}") == "")
	}

	@Test func spaceAtEitherEndGoes() {
		#expect(DictationText.forTerminal("  echo hi\n") == "echo hi")
		#expect(DictationText.forTerminal("\n\necho hi") == "echo hi")
		#expect(DictationText.forTerminal("\n") == "")
	}

	@Test func everythingElseIsKept() {
		let said = "Deploy it, then tell Priya: “done” 👍🏽 — 100% (twice  spaced)"
		#expect(DictationText.forTerminal(said) == said)
		#expect(DictationText.forTerminal("café naïve 日本語") == "café naïve 日本語")
		// A family emoji is held together by zero-width joiners, which aren't control characters.
		#expect(DictationText.forTerminal("👨‍👩‍👧") == "👨‍👩‍👧")
	}

	@Test func terminalsByBundleIDOrByTheirFieldsName() {
		for id in ["com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty"] {
			#expect(DictationText.isTerminal(bundleID: id))
		}
		for id in ["net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm", "co.zeit.hyper"] {
			#expect(DictationText.isTerminal(bundleID: id))
		}
		#expect(!DictationText.isTerminal(bundleID: "com.apple.Notes"))
		#expect(!DictationText.isTerminal(bundleID: "com.microsoft.VSCode"))  // its editor isn't
		#expect(!DictationText.isTerminal(bundleID: nil))
		// VS Code's terminal pane names itself.
		#expect(DictationText.isTerminalField(label: "Terminal 1, zsh"))
		#expect(DictationText.isTerminalField(label: "terminal"))
		#expect(!DictationText.isTerminalField(label: "Message #general"))
		#expect(!DictationText.isTerminalField(label: ""))
	}

	@Test func passwordFieldsByRoleOrSubrole() {
		#expect(DictationText.isSecure(role: "AXTextField", subrole: "AXSecureTextField"))
		#expect(DictationText.isSecure(role: "AXSecureTextField", subrole: nil))
		#expect(!DictationText.isSecure(role: "AXTextField", subrole: "AXSearchField"))
		#expect(!DictationText.isSecure(role: "AXTextArea", subrole: nil))
		#expect(!DictationText.isSecure(role: nil, subrole: nil))
	}
}
