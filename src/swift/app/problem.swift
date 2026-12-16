import Foundation
import SwiftUI

/// A failure that explains itself (FOUNDATION-PLAN §8): what went wrong in one plain line, and the button that fixes
/// it (a second only where there's a real choice: the other engine, or later). Pure: the controller shows it
/// (`Controller.show(problem:)`) and runs the fix. Each has a name a dev hook can force (`forceProblem`), and showing
/// one logs `problem: <variant> · <label> [<buttons>]`.
enum Problem: Equatable {
	/// When a permission is found off.
	enum When: Equatable {
		/// Something you asked for needs it now (talking, a click, a screenshot).
		case needed
		/// It was on, and macOS turned it off while Zen ran (often after an update).
		case lost
		/// Off as Zen starts; `talkKey`: the key you hold to talk.
		case atLaunch(talkKey: String)
	}

	case permission(MacPermission, When)
	/// The mic sends nothing but silence; `isTurnedDown`: its input is muted or at zero.
	case silentMic(name: String, isTurnedDown: Bool)
	/// Parakeet on its way (`fraction`; nil: all here, getting ready), or it couldn't come (`failure`; "Needs 0.9 GB
	/// free…" when the disk is full).
	case speechModel(fraction: Double?, failure: String?)
	case diskFull(freeBytes: Int64)
	case engineMissing(EngineID)
	case signedOut(EngineID)
	/// `resets`: when, as the engine put it ("2:30pm", "in 3 hours"); `canSwitch`: the other engine may finish it.
	case limit(EngineID, resets: String?, canSwitch: Bool)
	/// The provider's servers are busy or down: not your plan, not your Mac.
	case outage(EngineID)
	/// The Mac is offline; `queued` requests wait to go out.
	case offline(queued: Int)
	/// Online, but the request didn't get through (a VPN, a firewall, a dropped connection).
	case unreachable(EngineID)
	/// The engine declined the request under its usage policy.
	case refused(EngineID)

	/// What a button does. The controller runs it.
	enum Fix: Equatable {
		case turnOn(MacPermission)
		case chooseMic
		case soundSettings
		/// Listen again.
		case talkAgain
		case retryDownload
		case freeSpace
		case install(EngineID)
		case signIn(EngineID)
		case use(EngineID)
		/// Send the request that failed again.
		case sendAgain
		case cancelQueued(Int)
		case explainInstead
		/// Only closes the card ("OK", "Later", "Wait").
		case dismiss(String)

		var title: String {
			switch self {
			case .turnOn: return "Turn on"
			case .chooseMic: return "Choose mic"
			case .soundSettings: return "Sound Settings"
			case .talkAgain, .retryDownload, .sendAgain: return "Try again"
			case .freeSpace: return "Free up space"
			case .install(let engine): return "Install \(engine.cliName)"
			case .signIn(let engine): return "Sign in to \(engine.title)"
			case .use(let engine): return "Use \(engine.title)"
			case .cancelQueued(let count): return count == 1 ? "Cancel request" : "Cancel \(count) requests"
			case .explainInstead: return "Explain instead"
			case .dismiss(let title): return title
			}
		}
	}

	/// Its kind, as the dev hook and the log name it.
	var name: String {
		switch self {
		case .permission(let permission, _):
			switch permission {
			case .microphone: return "mic-permission"
			case .accessibility: return "accessibility"
			case .screenRecording: return "screen-recording"
			default: return permission.rawValue
			}
		case .silentMic: return "silent-mic"
		case .speechModel: return "speech-model"
		case .diskFull: return "disk-full"
		case .engineMissing: return "engine-missing"
		case .signedOut: return "signed-out"
		case .limit: return "limit"
		case .outage: return "outage"
		case .offline: return "offline"
		case .unreachable: return "unreachable"
		case .refused: return "refused"
		}
	}

	/// Its name, with what sets this card apart from the others of its kind ("mic-permission/lost", "limit/wait").
	var variant: String {
		switch self {
		case .permission(_, .needed): return name
		case .permission(_, .lost): return "\(name)/lost"
		case .permission(_, .atLaunch): return "\(name)/launch"
		case .silentMic(_, let isTurnedDown): return isTurnedDown ? "\(name)/turned-down" : name
		case .speechModel(let fraction, let failure):
			guard let failure else { return fraction == nil ? "\(name)/preparing" : name }
			return Self.isDiskShortfall(failure) ? "\(name)/disk" : "\(name)/failed"
		case .limit(_, _, let canSwitch): return canSwitch ? name : "\(name)/wait"
		default: return name
		}
	}

	/// The engine it's about, if any (its colour is the card's dot).
	var engine: EngineID? {
		switch self {
		case .engineMissing(let engine), .signedOut(let engine), .limit(let engine, _, _), .outage(let engine),
			.unreachable(let engine), .refused(let engine):
			return engine
		default: return nil
		}
	}

	/// The card's headline.
	var label: String {
		switch self {
		case .permission(let permission, .needed):
			switch permission {
			case .microphone: return "Zen needs microphone access"
			case .accessibility: return "Zen can't click or type for you"
			case .screenRecording: return "Zen can't see your screen"
			default: return "Zen needs \(permission.title)"
			}
		case .permission(let permission, .lost): return "\(permission.title) was turned off"
		case .permission(let permission, .atLaunch): return "\(permission.title) is off"
		case .silentMic(let name, let isTurnedDown):
			return isTurnedDown ? "\(name) is turned down" : "I can't hear anything"
		case .speechModel(let fraction, let failure):
			guard failure == nil else { return "Couldn't get my better ears" }
			return fraction.map { "Getting my better ears · \(Int($0 * 100))%" } ?? "Getting my better ears ready"
		case .diskFull: return "Your Mac's disk is full"
		case .engineMissing(let engine): return "\(engine.cliName) isn't installed"
		case .signedOut(let engine): return "\(engine.title) is signed out"
		case .limit(let engine, _, _): return "\(engine.title) limit reached"
		case .outage(let engine): return "\(engine.title) is having trouble"
		case .offline: return "No internet"
		case .unreachable(let engine): return "Can't reach \(engine.title)"
		case .refused(let engine): return "\(engine.title) won't help with that"
		}
	}

	/// The one plain line: what happened, and what fixes it.
	var line: String {
		switch self {
		case .permission(let permission, let when):
			switch (permission, when) {
			case (.microphone, .needed):
				return "Turn on PixelZen under Privacy & Security → Microphone, then try again."
			case (.screenRecording, .needed):
				return "Turn on PixelZen under Privacy & Security → Screen & System Audio Recording, then ask again."
			case (_, .needed):
				return "Turn on PixelZen under Privacy & Security → \(permission.title), then ask again."
			case (.accessibility, .atLaunch(let key)):
				return "Holding \(key) does nothing until it's on, and I can't click or type for you."
			case (_, .lost): return Self.consequence(of: permission) + " until it's back on."
			case (_, .atLaunch): return Self.consequence(of: permission) + " until it's on."
			}
		case .silentMic(let name, let isTurnedDown):
			return isTurnedDown
				? "Its input is muted or its volume is at zero. Turn it up in System Settings → Sound → Input."
				: "\(name) is sending silence. It may be muted or switched off."
		case .speechModel(let fraction, let failure):
			guard let failure else {
				return fraction == nil ? "Parakeet is on this Mac and starting up: up to a minute after an update." : ""
			}
			return Self.isDiskShortfall(failure)
				? "Not enough disk space for Parakeet. \(failure). Free some up, then try again."
				: "Parakeet didn't download. Check your connection, then try again."
		case .diskFull(let free):
			return "Only \(Self.gigabytes(free)) is free, so hearing you and saving things can start to fail."
		case .engineMissing(let engine):
			return "I need it to answer with \(engine.title). Install it, or use \(engine.other.title) for now."
		case .signedOut: return "Sign in once and I'll pick up your request right where it stopped."
		case .limit(let engine, let resets, let canSwitch):
			if canSwitch { return "Want me to finish this one with \(engine.other.title)?" }
			return resets.map { "It resets \(Self.when($0)). Ask me again then." } ?? "Ask me again once it resets."
		case .outage(let engine):
			return
				"\(engine.provider)'s servers are busy or down, so it isn't your plan or your Mac. Try again in a minute."
		case .offline:
			return "I still heard you, because voice runs on this Mac. I'll send it as soon as you're back online."
		case .unreachable: return "The request didn't get through. Check your Wi-Fi, VPN or firewall, then try again."
		case .refused: return "It says that goes against its usage policy. I can explain the idea instead."
		}
	}

	/// Small print under the line, if any.
	var detail: String {
		switch self {
		case .speechModel(_, let failure):
			return failure == nil ? "Using Apple's voice until Parakeet finishes" : "Using Apple's voice meanwhile"
		default: return ""
		}
	}

	/// The header's right side: when a limit lifts, how many requests wait.
	var trailing: String {
		switch self {
		case .limit(_, let resets?, _): return "Resets \(resets)"
		case .offline(let queued): return "\(queued) queued"
		default: return ""
		}
	}

	/// The button that fixes it, and a second where there's a real choice.
	var fixes: (primary: Fix, secondary: Fix?) {
		switch self {
		case .permission(let permission, .needed): return (.turnOn(permission), nil)
		case .permission(let permission, _): return (.turnOn(permission), .dismiss("Later"))
		case .silentMic(_, let isTurnedDown):
			return isTurnedDown ? (.soundSettings, .talkAgain) : (.chooseMic, .talkAgain)
		case .speechModel(_, let failure):
			guard let failure else { return (.dismiss("OK"), nil) }
			return Self.isDiskShortfall(failure) ? (.freeSpace, .retryDownload) : (.retryDownload, nil)
		case .diskFull: return (.freeSpace, .dismiss("Later"))
		case .engineMissing(let engine): return (.install(engine), .use(engine.other))
		case .signedOut(let engine): return (.signIn(engine), .use(engine.other))
		case .limit(let engine, _, let canSwitch):
			return canSwitch ? (.use(engine.other), .dismiss("Wait")) : (.dismiss("OK"), nil)
		case .outage(let engine): return (.sendAgain, .use(engine.other))
		case .offline(let queued): return (.cancelQueued(queued), nil)
		case .unreachable: return (.sendAgain, nil)
		case .refused: return (.explainInstead, .dismiss("OK"))
		}
	}

	var labelColor: Color {
		switch self {
		case .permission, .silentMic, .diskFull, .engineMissing: return ZenColor.warn
		case .speechModel(_, let failure): return failure == nil ? ZenColor.dial : ZenColor.warn
		case .limit, .outage, .unreachable: return ZenColor.amber
		case .signedOut, .offline, .refused: return ZenColor.dial
		}
	}

	/// The card, with `run` called for the fix whose button was pressed.
	func card(run: @escaping (Fix) -> Void) -> HUDMoment {
		let (primary, secondary) = fixes
		var progress: Double?
		if case .speechModel(let fraction?, nil) = self { progress = fraction }
		return HUDMoment(
			label: label, labelColor: labelColor, dot: engine?.color, trailing: trailing, text: line, detail: detail,
			progress: progress, primary: HUDAction(title: primary.title) { run(primary) },
			secondary: secondary.map { fix in HUDAction(title: fix.title) { run(fix) } },
			key: name == "speech-model" ? "downloads" : nil)
	}

	/// The log line's part after "problem: ".
	var logLine: String {
		let (primary, secondary) = fixes
		let buttons = [primary.title, secondary?.title].compactMap { $0 }.joined(separator: ", ")
		return "\(variant) · \(label)\(trailing.isEmpty ? "" : " · \(trailing)") [\(buttons)]"
	}

	/// Every card there is, each kind and each way it can look: for the dev hook (`forceProblem`) and the click test.
	static func examples(engine: EngineID) -> [Problem] {
		[
			.permission(.microphone, .needed), .permission(.microphone, .lost),
			.permission(.microphone, .atLaunch(talkKey: "⌥")),
			.permission(.accessibility, .needed), .permission(.accessibility, .lost),
			.permission(.accessibility, .atLaunch(talkKey: "⌥")),
			.permission(.screenRecording, .needed), .permission(.screenRecording, .lost),
			.silentMic(name: "MacBook Pro Microphone", isTurnedDown: false),
			.silentMic(name: "MacBook Pro Microphone", isTurnedDown: true),
			.speechModel(fraction: 0.62, failure: nil), .speechModel(fraction: nil, failure: nil),
			.speechModel(fraction: 0, failure: "Needs 0.9 GB free; this Mac has 0.3 GB"),
			.speechModel(fraction: 0, failure: "The network connection was lost."),
			.diskFull(freeBytes: 300_000_000),
			.engineMissing(engine), .signedOut(engine),
			.limit(engine, resets: "2:30pm", canSwitch: true), .limit(engine, resets: "in 3 hours", canSwitch: false),
			.outage(engine), .offline(queued: 2), .unreachable(engine), .refused(engine),
		]
	}

	/// The card for Parakeet in `state`, if there's one to show: a download, or why it stopped (say why, instead of a
	/// bar stuck at 0%). None once it's ready, nor for a model already on this Mac that's only getting ready, unless a
	/// card about it is up (`isShown`: a download that finished), which then says so.
	static func speechModel(state: VoiceModels.State, isDownloaded: Bool, isShown: Bool) -> Problem? {
		switch state {
		case .ready: return nil
		case .failed(let reason): return .speechModel(fraction: 0, failure: reason)
		case .downloading(let fraction): return .speechModel(fraction: fraction, failure: nil)
		case .waiting where !isDownloaded: return .speechModel(fraction: 0, failure: nil)
		case .waiting, .preparing: return isShown ? .speechModel(fraction: nil, failure: nil) : nil
		}
	}

	static func example(named variant: String, engine: EngineID) -> Problem? {
		examples(engine: engine).first { $0.variant == variant }
	}

	/// `VoiceModels.diskShortfall` words a full disk as "Needs 0.9 GB free; this Mac has 0.3 GB".
	static func isDiskShortfall(_ failure: String) -> Bool { failure.hasPrefix("Needs ") }

	/// "0.3 GB", "120 MB".
	static func gigabytes(_ bytes: Int64) -> String {
		let bytes = max(0, bytes)
		return bytes < 1_000_000_000
			? "\(bytes / 1_000_000) MB" : String(format: "%.1f GB", Double(bytes) / 1_000_000_000)
	}

	/// "at 2:30pm", "in 3 hours", "on Mon 9am".
	static func when(_ resets: String) -> String {
		let lower = resets.lowercased()
		if lower.hasPrefix("in ") || lower.hasPrefix("on ") || lower.hasPrefix("at ") { return resets }
		let days = ["mon", "tue", "wed", "thu", "fri", "sat", "sun", "jan", "feb", "mar", "apr", "may", "jun", "jul"]
		let months = ["aug", "sep", "oct", "nov", "dec", "tomorrow"]
		if (days + months).contains(where: { lower.hasPrefix($0) }) {
			return lower.hasPrefix("tomorrow") ? resets : "on \(resets)"
		}
		return "at \(resets)"
	}

	private static func consequence(of permission: MacPermission) -> String {
		switch permission {
		case .microphone: return "I can't hear you"
		case .accessibility: return "I can't click or type for you"
		case .screenRecording: return "I can't see your screen"
		default: return "I can't use it"
		}
	}
}

/// When a full disk is worth a card. A Mac with under 1 GB free failed in ways that never said why (1–2 December:
/// Apple's speech crashed at every request, Parakeet recompiled for a minute at each launch, settings didn't save).
struct DiskWarning {
	/// Under this, it's full.
	var lowBytes: Int64 = 1_000_000_000
	/// Over this, it has room again: filling up after that is news. (Between the two it's neither, so a disk hovering
	/// around 1 GB doesn't bring the card back each time it crosses.)
	var roomBytes: Int64 = 1_500_000_000
	/// Said again after this long while it stays full, or sooner once half of what was left has gone too.
	static let againSeconds: TimeInterval = 4 * 3600

	private(set) var warnedAt: Date?
	private(set) var warnedFree: Int64?

	/// Whether to show the card now (and then it counts as shown). `free` nil: it couldn't be read.
	mutating func check(free: Int64?, now: Date = Date()) -> Bool {
		guard let free else { return false }
		if free >= roomBytes {
			warnedAt = nil
			warnedFree = nil
			return false
		}
		guard free < lowBytes else { return false }
		if let warnedAt, let warnedFree, now.timeIntervalSince(warnedAt) < Self.againSeconds, free >= warnedFree / 2 {
			return false
		}
		warnedAt = now
		warnedFree = free
		return true
	}

	/// What's free on the disk your home folder is on, as `df` counts it: space macOS could purge doesn't help Apple's
	/// speech service, which failed with that still there.
	static func freeBytes() -> Int64? {
		let home = URL(fileURLWithPath: NSHomeDirectory())
		guard let free = try? home.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity else {
			return nil
		}
		return Int64(free)
	}
}

extension EngineID {
	/// Who runs its servers.
	var provider: String { self == .claude ? "Anthropic" : "OpenAI" }
}
