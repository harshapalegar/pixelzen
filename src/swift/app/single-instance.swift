import AppKit

/// One PixelZen at a time. A second copy (opened from the DMG while the installed one runs, or launched twice) ran
/// its own brain and talk key: every request was answered twice and the two fought over the notch.
///
/// The newer build wins: installing a new version by hand, or an update's relaunch overlapping the old copy for a
/// moment, replaces the old one. A copy no newer than the running one quits and leaves it be.
enum SingleInstance {
	/// Returns false when this copy should quit at once.
	@MainActor static func claim() -> Bool {
		guard let bundleID = Bundle.main.bundleIdentifier else { return true }  // `swift run` during development
		let mine = build(of: Bundle.main.bundleURL)
		for other in others(bundleID: bundleID) {
			let theirs = other.bundleURL.map(build(of:)) ?? 0
			if mine > theirs {
				Log.info(message: "launch: replacing the older copy (build \(theirs)) still running")
				other.terminate()
				// A frozen copy can't answer a polite quit (1.0.8 deadlocked with Bluetooth headphones): left
				// running, it kept its stuck island and its talk key alongside this one.
				if !waitForExit(of: other) {
					Log.info(message: "launch: the older copy didn't quit; stopping it")
					other.forceTerminate()
					waitForExit(of: other)
				}
			} else if waitForExit(of: other) {
				continue  // it was on its way out (an update's relaunch)
			} else {
				Log.info(message: "launch: PixelZen (build \(theirs)) is already running; this copy quits")
				return false
			}
		}
		return true
	}

	private static func others(bundleID: String) -> [NSRunningApplication] {
		NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter {
			$0.processIdentifier != ProcessInfo.processInfo.processIdentifier && !$0.isTerminated
		}
	}

	private static func build(of url: URL) -> Int {
		Int(Bundle(url: url)?.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0
	}

	/// Waits up to a few seconds for `app` to quit; true if it did.
	@discardableResult private static func waitForExit(of app: NSRunningApplication) -> Bool {
		let deadline = Date().addingTimeInterval(5)
		while !app.isTerminated, Date() < deadline {
			RunLoop.current.run(until: Date().addingTimeInterval(0.1))
		}
		return app.isTerminated
	}
}
