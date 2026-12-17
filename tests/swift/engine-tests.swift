import Foundation
import Testing

@testable import PixelZen

@Suite struct EngineTests {
	/// A JWT whose payload carries the ChatGPT plan claim (signature irrelevant: Zen only reads the plan name).
	private func idToken(plan: String) -> String {
		let claims = #"{"https://api.openai.com/auth":{"chatgpt_plan_type":"\#(plan)"}}"#
		let payload = Data(claims.utf8).base64EncodedString()
			.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
			.replacingOccurrences(of: "=", with: "")
		return "eyJhbGciOiJub25lIn0.\(payload).sig"
	}

	@Test func readsTheChatGPTPlanFromCodexLogin() {
		let auth = #"{"auth_mode":"chatgpt","tokens":{"id_token":"\#(idToken(plan: "plus"))","refresh_token":"r"}}"#
		#expect(CodexCLI.account(authJSON: Data(auth.utf8)) == CodexCLI.Account(plan: "Plus"))
	}

	@Test func noTokensMeansSignedOut() {
		#expect(CodexCLI.account(authJSON: Data(#"{"auth_mode":"chatgpt"}"#.utf8)) == nil)
		#expect(CodexCLI.account(authJSON: Data("not json".utf8)) == nil)
	}

	@Test func engineRowsReadLikeTheDesign() {
		#expect(
			EngineCheck.ready(version: "2.4.1", plan: "Max").detail(engine: .claude)
				== "Claude Code 2.4 · signed in · Max plan")
		#expect(EngineCheck.missing.detail(engine: .chatgpt) == "Codex isn't installed yet")
	}

	@Test func anUnknownStoredEngineIsClaude() throws {
		let config = try Config.decoded(data: Data(#"{"engine": "gemini"}"#.utf8))
		#expect(config.engine == .claude)
	}
}

@Suite struct TrustTests {
	@Test func askForRiskyAsksBeforeTheListedActions() {
		let settings = TrustSettings()
		#expect(
			TrustPolicy.decide(tool: "Bash", input: "rm -rf ~/Desktop/old", settings: settings) == .ask(.moveToTrash))
		#expect(TrustPolicy.decide(tool: "Bash", input: "git push origin main", settings: settings) == .ask(.gitPush))
		#expect(TrustPolicy.decide(tool: "Bash", input: "ls ~/Desktop", settings: settings) == .allow)
	}

	@Test func asksBeforeEveryWayOfDeleting() {
		for command in [
			"find ~/Downloads -name '*.dmg' | xargs rm", "/bin/rm -rf ~/old", "(cd ~/old && rm *.log)", "rmdir ~/empty",
			"unlink ~/link", "echo `rm x`", "find ~/old -name '*.log' -delete",
			"python3 -c 'tempfile.NamedTemporaryFile(delete=False)'; git branch --delete old",
		] {
			#expect(TrustPolicy.classify(tool: "Bash", input: command) == .moveToTrash, "\(command)")
		}
		for command in [
			"ls ~/Desktop", "npm run format", "git log --format=%h", "open ~/rmbg.png", "echo farm",
			"python3 -c 'tempfile.NamedTemporaryFile(dir=d, delete=False)'; mv x y",
			"python3 -c 'tempfile.NamedTemporaryFile(delete_on_close = True)'",
		] {
			#expect(TrustPolicy.classify(tool: "Bash", input: command) == nil, "\(command)")
		}
	}

	// A tab after sudo or a second space before push slipped through.
	@Test func asksBeforeSudoAndGitPushHoweverSpaced() {
		for command in ["sudo\treboot", "sudo  reboot", "/usr/bin/sudo shutdown -h now", "echo pw | sudo\n-S reboot"] {
			#expect(TrustPolicy.classify(tool: "Bash", input: command) == .sudo, "\(command)")
		}
		for command in [
			"git  push origin main", "git\tpush", "git -C ~/repo push", "git --no-pager push --force",
			"git -c user.name=x push",
		] {
			#expect(TrustPolicy.classify(tool: "Bash", input: command) == .gitPush, "\(command)")
		}
		for command in ["git status", "git -C ~/repo status && echo push", "which sudo", "git pull"] {
			#expect(TrustPolicy.classify(tool: "Bash", input: command) == nil, "\(command)")
		}
	}

	@Test func readOnlyOnlyLooks() {
		var settings = TrustSettings()
		settings.level = .readOnly
		#expect(TrustPolicy.decide(tool: "Read", input: "/etc/hosts", settings: settings) == .allow)
		#expect(TrustPolicy.decide(tool: "Bash", input: "ls -la", settings: settings) == .allow)
		#expect(TrustPolicy.decide(tool: "Write", input: "notes.md", settings: settings) != .allow)
		#expect(TrustPolicy.decide(tool: "Bash", input: "ls > out.txt", settings: settings) != .allow)
	}

	@Test func fullNeverAsksAndCustomPhrasesDo() {
		var settings = TrustSettings()
		settings.level = .full
		#expect(TrustPolicy.decide(tool: "Bash", input: "sudo reboot", settings: settings) == .allow)
		settings.level = .askForRisky
		settings.alwaysAsk = []
		settings.custom = ["production"]
		#expect(TrustPolicy.decide(tool: "Bash", input: "deploy to Production", settings: settings) == .ask(nil))
	}

	@Test func olderConfigsGetTheDefaultTrust() throws {
		let config = try Config.decoded(data: Data(#"{"trust": {"level": "full"}}"#.utf8))
		#expect(config.trust.level == .full)
		#expect(config.trust.alwaysAsk == RiskyAction.allCases)
	}
}

@Suite struct EngineSwitchTests {
	@Test func askingAnEngineSwitchesAndKeepsTheRequest() {
		let ask = Intent.engineSwitch(text: "Ask ChatGPT to summarize my unread email")
		#expect(ask?.0 == .chatgpt)
		#expect(ask?.1 == "summarize my unread email")
		let use = Intent.engineSwitch(text: "use Claude for this: rename the PDFs")
		#expect(use?.0 == .claude)
		#expect(use?.1 == "this: rename the PDFs")
		#expect(Intent.engineSwitch(text: "switch to chat gpt")?.0 == .chatgpt)
		#expect(Intent.engineSwitch(text: "switch to chat gpt")?.1 == nil)
	}

	@Test func ordinaryRequestsDontSwitch() {
		#expect(Intent.engineSwitch(text: "what did Claude Monet paint") == nil)
		#expect(Intent.engineSwitch(text: "ask Priya about the deck") == nil)
		// The tool, not the engine: "Code to fix the test" was what got sent.
		#expect(Intent.engineSwitch(text: "Use Claude Code to fix the test") == nil)
	}
}

@Suite struct PetCommandTests {
	@Test func comeOutLetsZenOntoTheDesktop() {
		for phrase in ["Come out.", "Zen, come out please", "hey zen come out", "pop out", "come out and play"] {
			#expect(Intent.petEnabled(text: phrase) == true, "\(phrase)")
		}
		for phrase in ["Back to the notch", "Zen, go back to your notch.", "go home"] {
			#expect(Intent.petEnabled(text: phrase) == false, "\(phrase)")
		}
	}

	@Test func requestsThatMentionComingOutAreRequests() {
		#expect(Intent.petEnabled(text: "And go back to the notch.") == false)
		#expect(Intent.petEnabled(text: "Okay, now come out") == true)
		#expect(Intent.petEnabled(text: "When does the new iPhone come out?") == nil)
		#expect(Intent.petEnabled(text: "go home and check my email") == nil)
	}
}
