import Foundation
import SwiftUI

/// Which assistant Zen thinks with. Both use a plan the user already pays for; neither needs an API key.
enum EngineID: String, Codable, CaseIterable, Identifiable {
	case claude, chatgpt

	init(from decoder: Decoder) throws {
		self = EngineID(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .claude
	}

	var id: String { rawValue }

	var title: String {
		switch self {
		case .claude: return "Claude"
		case .chatgpt: return "ChatGPT"
		}
	}

	/// The CLI that does the work.
	var cliName: String {
		switch self {
		case .claude: return "Claude Code"
		case .chatgpt: return "Codex"
		}
	}

	/// Amber for Claude, mint for ChatGPT: the dot beside Zen everywhere.
	var color: Color {
		switch self {
		case .claude: return ZenColor.amber
		case .chatgpt: return ZenColor.mint
		}
	}

	var other: EngineID { self == .claude ? .chatgpt : .claude }
}

/// Where an engine stands on this Mac: installed? signed in? which plan?
enum EngineCheck: Equatable {
	case checking
	case missing
	/// The installer is running in Terminal; Zen watches for the binary.
	case installing
	case signedOut(version: String)
	/// Sign-in is running (Terminal or the browser); Zen watches for the login.
	case signingIn
	case ready(version: String, plan: String?)

	var isReady: Bool {
		if case .ready = self { return true }
		return false
	}

	/// "Claude Code 2.4 · signed in · Max plan", as the Paper rows read.
	func detail(engine: EngineID) -> String {
		switch self {
		case .checking: return "Checking…"
		case .missing: return "\(engine.cliName) isn't installed yet"
		case .installing: return "Installing \(engine.cliName) in Terminal…"
		case .signedOut(let version): return "\(engine.cliName) \(Self.short(version)) · not signed in"
		case .signingIn: return "Finish signing in in your browser…"
		case .ready(let version, let plan):
			return ["\(engine.cliName) \(Self.short(version))", "signed in", plan.map { "\($0) plan" }]
				.compactMap { $0 }.joined(separator: " · ")
		}
	}

	/// "2.1.325" reads as "2.1".
	static func short(_ version: String) -> String {
		version.split(separator: ".").prefix(2).joined(separator: ".")
	}
}

/// OpenAI's Codex CLI: Zen's ChatGPT engine. It signs in with a ChatGPT plan (Plus, Pro, Business…).
enum CodexCLI {
	/// Homebrew when it's there, else npm (Codex ships on both).
	static var installCommand: String {
		if Shell.which(name: "brew") != nil { return "brew install codex" }
		return "npm install -g @openai/codex"
	}

	static var executable: URL? {
		Shell.which(name: "codex")
			?? [
				"/Applications/Codex.app/Contents/Resources/codex",
				NSHomeDirectory() + "/.npm-global/bin/codex",
			].map(URL.init(fileURLWithPath:)).first { FileManager.default.isExecutableFile(atPath: $0.path) }
	}

	static var shellPath: String {
		guard let path = executable?.path else { return "codex" }
		return path.contains(" ") ? "\"\(path)\"" : path
	}

	/// e.g. "0.9.0"; nil when not installed or not runnable.
	static func version() async -> String? {
		guard let executable else { return nil }
		let result = await Shell.run(executable: executable, arguments: ["--version"], timeoutSeconds: 10)
		guard result.isSuccess else { return nil }
		// "codex-cli 0.9.0"
		return result.output.split(whereSeparator: \.isWhitespace).last.map(String.init)
	}

	struct Model: Decodable, Identifiable {
		let slug: String
		let displayName: String
		let visibility: String
		let supportedReasoningLevels: [Level]
		let defaultReasoningLevel: String?
		struct Level: Decodable { let effort: String }
		var id: String { slug }
	}

	static func visibleModels(data: Data) throws -> [Model] {
		struct Catalog: Decodable { let models: [Model] }
		let decoder = JSONDecoder()
		decoder.keyDecodingStrategy = .convertFromSnakeCase
		return try decoder.decode(Catalog.self, from: data).models.filter { $0.visibility == "list" }
	}

	static func models() async -> [Model] {
		guard let executable else { return [] }
		let result = await Shell.run(executable: executable, arguments: ["debug", "models"], timeoutSeconds: 15)
		if result.isSuccess, let models = try? visibleModels(data: Data(result.output.utf8)), !models.isEmpty {
			return models
		}
		let cache = authFile.deletingLastPathComponent().appendingPathComponent("models_cache.json")
		guard let data = try? Data(contentsOf: cache) else { return [] }
		return (try? visibleModels(data: data)) ?? []
	}

	struct Account: Equatable {
		/// e.g. "Plus", "Pro"; nil when the token doesn't say.
		let plan: String?
	}

	static var authFile: URL {
		let home = ProcessInfo.processInfo.environment["CODEX_HOME"].map(URL.init(fileURLWithPath:))
		return (home ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".codex"))
			.appendingPathComponent("auth.json")
	}

	/// Signed in with a ChatGPT plan: Codex's auth.json says so. Zen only reads the plan name from it.
	static func account() -> Account? {
		guard let data = try? Data(contentsOf: authFile) else { return nil }
		return account(authJSON: data)
	}

	static func account(authJSON data: Data) -> Account? {
		guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
			json["auth_mode"] as? String == "chatgpt" || json["tokens"] != nil,
			let tokens = json["tokens"] as? [String: Any], tokens["refresh_token"] != nil || tokens["id_token"] != nil
		else { return nil }
		let plan = (tokens["id_token"] as? String).flatMap(planName(idToken:))
		return Account(plan: plan)
	}

	/// The `chatgpt_plan_type` claim inside the ID token ("plus" → "Plus").
	static func planName(idToken: String) -> String? {
		let parts = idToken.split(separator: ".")
		guard parts.count >= 2 else { return nil }
		var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
		payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
		guard let data = Data(base64Encoded: payload),
			let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
			let auth = claims["https://api.openai.com/auth"] as? [String: Any],
			let plan = auth["chatgpt_plan_type"] as? String, !plan.isEmpty
		else { return nil }
		return plan.prefix(1).uppercased() + plan.dropFirst()
	}

	static func check() async -> EngineCheck {
		guard let version = await version() else { return .missing }
		guard let account = account() else { return .signedOut(version: version) }
		return .ready(version: version, plan: account.plan)
	}
}

extension ClaudeCode {
	static func check() async -> EngineCheck {
		guard let version = await version() else { return .missing }
		guard let account = await ClaudeAuth.account() else { return .signedOut(version: version) }
		return .ready(version: version, plan: account.plan.map { $0.replacingOccurrences(of: "Claude ", with: "") })
	}
}

/// Checks and fixes for either engine.
enum Engines {
	static func check(engine: EngineID) async -> EngineCheck {
		switch engine {
		case .claude: return await ClaudeCode.check()
		case .chatgpt: return await CodexCLI.check()
		}
	}

	static func installCommand(engine: EngineID) -> String {
		switch engine {
		case .claude: return ClaudeCode.installCommand
		case .chatgpt: return CodexCLI.installCommand
		}
	}

	static func signInCommand(engine: EngineID) -> String {
		switch engine {
		case .claude: return "\(ClaudeCode.shellPath) auth login"
		case .chatgpt: return "\(CodexCLI.shellPath) login"
		}
	}
}
