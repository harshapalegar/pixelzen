import AppKit
import CoreGraphics

/// Why Zen keeps to itself what it would say on its own (FOUNDATION-PLAN §11): you're on a call, or a display is
/// mirrored (presenting: the room sees and hears the Mac). A task that's done, one that was cut off or needs you, a
/// reply that waited: shown, not said, and with no chime. What you ask Zen is answered as always.
/// Only real calls count (`RecordingApps.isCall`): FaceTime only open, or recording in GarageBand or OBS, doesn't.
enum QuietTime: Equatable {
	/// Another app has the mic open for a call ("zoom.us", "Google Chrome", "FaceTime").
	case call(app: String)
	/// A display is mirrored.
	case presenting

	/// Now, or nil when Zen may speak up. Asked only when Zen is about to: a look at Core Audio's clients.
	static func current() -> QuietTime? {
		#if ZEN_DEV_HOOKS
			if let fake { return fake.value }
		#endif
		if let app = RecordingApps.call() { return .call(app: app) }
		if NSScreen.screens.contains(where: { CGDisplayIsInMirrorSet($0.displayID) != 0 }) { return .presenting }
		return nil
	}

	#if ZEN_DEV_HOOKS
		/// Dev-only (Scripts/calls-test.sh): a pretend call or mirrored display, or none; nil: the real check.
		static var fake: Fake?
		struct Fake { let value: QuietTime? }
	#endif

	/// For the log: "on a call in zoom.us".
	var reason: String {
		switch self {
		case .call(let app): return "on a call in \(app)"
		case .presenting: return "the screen is mirrored"
		}
	}

	/// Under a reply shown instead of said.
	var note: String {
		switch self {
		case .call: return "You're on a call"
		case .presenting: return "Your screen is mirrored"
		}
	}

	/// What the dev hook `fakeCall` takes: an app's name for a call, "mirrored", "none", or "real" (the real check).
	static func fake(app: String) -> QuietTime?? {
		switch app {
		case "real", "": return nil
		case "none": return .some(nil)
		case "mirrored": return .some(.presenting)
		default: return .some(.call(app: app))
		}
	}
}
