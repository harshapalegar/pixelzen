import Foundation

/// How much Zen does without asking first (Settings → Privacy, Paper board 05).
enum TrustLevel: String, Codable, CaseIterable, Identifiable {
	/// Never asks. Still never deletes anything for good (deleted files go to the Trash).
	case full
	/// Shows a confirm card in the notch for the actions in `TrustSettings.alwaysAsk`.
	case askForRisky
	/// Looks, reads and answers. Changes nothing.
	case readOnly

	init(from decoder: Decoder) throws {
		self = TrustLevel(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .askForRisky
	}

	var id: String { rawValue }

	var title: String {
		switch self {
		case .full: return "Full"
		case .askForRisky: return "Ask for risky"
		case .readOnly: return "Just show me"
		}
	}

	var subtitle: String {
		switch self {
		case .full: return "Never asks. Still never deletes anything for good."
		case .askForRisky: return "Shows a confirm card in the notch for the actions below."
		case .readOnly: return "Zen points and explains, and never clicks or types."
		}
	}
}

/// The kinds of action that can need your OK.
enum RiskyAction: String, Codable, CaseIterable, Identifiable {
	case moveToTrash, sendMessages, email, payments, sudo, gitPush

	var id: String { rawValue }

	var title: String {
		switch self {
		case .moveToTrash: return "Move to Trash"
		case .sendMessages: return "Send messages"
		case .email: return "Email"
		case .payments: return "Payments"
		case .sudo: return "Sudo"
		case .gitPush: return "Git push"
		}
	}
}

struct TrustSettings: Codable, Equatable {
	var level = TrustLevel.askForRisky
	var alwaysAsk: [RiskyAction] = RiskyAction.allCases
	/// Extra phrases you added ("+ ADD"): a command or tool input containing one asks first.
	var custom: [String] = []
	/// Say "yes" or "no" to a confirm card.
	var isAnswerByVoiceEnabled = true
	/// Apps Zen never looks at, by bundle id, besides the password managers it never looks at anyway (`NeverLookAt`).
	var neverLookAt: [String] = []

	/// Older configs and partial JSON keep their defaults.
	init() {}

	init(from decoder: Decoder) throws {
		let c = try decoder.container(keyedBy: CodingKeys.self)
		level = (try? c.decode(TrustLevel.self, forKey: .level)) ?? .askForRisky
		alwaysAsk = ((try? c.decode([String].self, forKey: .alwaysAsk)) ?? RiskyAction.allCases.map(\.rawValue))
			.compactMap(RiskyAction.init(rawValue:))
		custom = (try? c.decode([String].self, forKey: .custom)) ?? []
		isAnswerByVoiceEnabled = (try? c.decode(Bool.self, forKey: .isAnswerByVoiceEnabled)) ?? true
		neverLookAt = (try? c.decode([String].self, forKey: .neverLookAt)) ?? []
	}
}

/// Decides what a tool call needs: go ahead, ask first, or refuse (read-only).
enum TrustPolicy {
	enum Decision: Equatable {
		case allow
		case ask(RiskyAction?)
		case deny(reason: String)
	}

	/// Tools that only look.
	static let readTools: Set<String> = [
		"Read", "Glob", "Grep", "LS", "WebSearch", "WebFetch", "TodoWrite", "NotebookRead",
		"mcp__zen__screenshot", "mcp__zen__zoom", "mcp__zen__look_at_screen", "mcp__zen__read_clipboard",
		"mcp__zen__wait", "mcp__zen__ui_elements", "mcp__zen__read_text", "mcp__zen__read_document",
		"mcp__zen__open_settings_pane",
	]

	static func decide(tool: String, input: String, settings: TrustSettings) -> Decision {
		if tool == "mcp__zen__point_at" || tool == "mcp__zen__sketch" || tool == "mcp__zen__open_settings_pane"
			|| tool == "mcp__zen__guide_steps"
		{
			return .allow
		}
		let action = classify(tool: tool, input: input)
		switch settings.level {
		case .readOnly:
			if readTools.contains(tool) || (tool == "Bash" && isReadOnlyCommand(input)) { return .allow }
			return .deny(
				reason: "Zen is set to just show you (Settings → Privacy): point with point_at instead.")
		case .full:
			return .allow
		case .askForRisky:
			if let action, settings.alwaysAsk.contains(action) { return .ask(action) }
			let lowered = input.lowercased()
			if settings.custom.contains(where: { !$0.isEmpty && lowered.contains($0.lowercased()) }) {
				return .ask(nil)
			}
			return .allow
		}
	}

	/// Which risky action a tool call is, if any.
	static func classify(tool: String, input: String) -> RiskyAction? {
		let s = input.lowercased()
		if tool == "Bash" || tool.hasSuffix("run_shell") || tool.hasSuffix("applescript") {
			// Whatever the spacing (a tab after sudo, two spaces before push), and git's own options before push
			// (`git -C ~/repo push`). Mirrors trust.ts.
			if s.range(of: #"sudo\s"#, options: .regularExpression) != nil { return .sudo }
			if s.range(of: #"git\s+(-\S+\s+([^\s-]\S*\s+)?)*push"#, options: .regularExpression) != nil {
				return .gitPush
			}
			// rm, rmdir, unlink or trash, also by path (/bin/rm), in a subshell, or last (`… | xargs rm`); "delete", but not
			// Python's temporary-file flags (`delete=False`). Mirrors trust.ts.
			let withoutTempFileFlags = s.replacingOccurrences(
				of: #"\bdelete(_on_close)?\s*=\s*(false|true)\b"#, with: "", options: .regularExpression)
			if s.range(of: #"(^|[\s;&|(`/])(rm|rmdir|unlink|trash)(\s|$)"#, options: .regularExpression) != nil
				|| s.contains("move to trash") || withoutTempFileFlags.contains("delete")
			{
				return .moveToTrash
			}
			if s.contains("tell application \"messages\"") || s.contains("imessage") { return .sendMessages }
			if s.contains("tell application \"mail\"") || s.contains("sendmail") { return .email }
		}
		if s.contains("send message") || s.contains("slack") && s.contains("send") { return .sendMessages }
		if s.contains("send email") || s.contains("gmail") && s.contains("send") { return .email }
		if ["checkout", "purchase", "pay now", "place order", "buy now"].contains(where: s.contains) {
			return .payments
		}
		return nil
	}

	/// Commands that only read (ls, cat, grep…), allowed even in read-only mode.
	static func isReadOnlyCommand(_ command: String) -> Bool {
		command.trimmingCharacters(in: .whitespacesAndNewlines).range(
			of: #"^(ls|pwd|whoami|sw_vers|uptime)( +[-a-zA-Z0-9_./~]+)*$"#, options: .regularExpression) != nil
	}
}
