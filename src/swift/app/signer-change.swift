import Foundation

/// macOS keys privacy grants (Microphone, Accessibility, Screen Recording…) to the app's signer. When the signer
/// changes, as it does once when a copy moves from the local certificate to the notarized Developer ID build,
/// the old grants still look on in System Settings but no longer apply, and macOS doesn't ask again. On the first
/// launch under a new Developer ID signer, Zen clears its own grants, so setup asks for each one afresh.
///
/// Only a Developer ID signer is tracked. A build on a local certificate is a developer's own copy next to the installed
/// one: clearing there wiped every grant of the installed app at each switch between the two, so macOS asked for all
/// of them again every time either opened (7 times between 29 Nov and 2 Dec 2026). It never clears now.
enum SignerChange {
	static let defaultsKey = "ZenSigner"

	enum Outcome: Equatable {
		/// Unsigned or ad-hoc (a dev run, the test runner): there's no signer to track.
		case untracked
		/// The same signer as last launch, the first signer this copy has recorded, or a local build (never cleared).
		case unchanged
		/// A new Developer ID signer: Zen's grants were cleared.
		case cleared
	}

	/// Call first thing at launch, before anything checks a permission.
	/// - Parameters:
	///   - signer: the running app's signer (`UpdateInstaller.signer(of:)`), nil when unsigned or ad-hoc.
	///   - isDeveloperID: whether that signer is a Developer ID team.
	@discardableResult static func clearStaleGrants(
		signer: String?, isDeveloperID: Bool, defaults: UserDefaults = .standard,
		reset: () -> Void = resetGrants
	) -> Outcome {
		guard let signer else { return .untracked }
		let previous = defaults.string(forKey: defaultsKey)
		if previous == signer { return .unchanged }
		guard isDeveloperID else {
			// Copies up to 1.0.9 were all on the local certificate: recording it (when nothing is recorded yet) lets the
			// move to Developer ID clear once. Over a recorded signer, it's a local build beside the installed app: the
			// installed app's signer stays recorded, so going back to it clears nothing.
			if previous == nil {
				defaults.set(signer, forKey: defaultsKey)
			} else {
				Log.info(
					message:
						"signer: a local build; macOS keeps Zen's grants for the installed copy (build with the Developer ID to share them)"
				)
			}
			return .unchanged
		}
		defaults.set(signer, forKey: defaultsKey)
		// Copies up to 1.0.8 never recorded a signer, and all of them were on the local certificate: a Developer ID
		// build with nothing recorded has just replaced one (or is a fresh install, where clearing changes nothing).
		reset()
		// The folders' prompt is back too, so Zen hasn't asked under this signer (what counts where TCC's preflight
		// is missing; reading a folder to check would show the prompt and wait for an answer).
		defaults.removeObject(forKey: MacPermission.foldersRequestedKey)
		Log.info(message: "signer changed: cleared Zen's privacy grants so macOS asks again")
		return .cleared
	}

	/// `tccutil reset All com.pixelzen.app`: removes every privacy grant for Zen's bundle id. No admin needed.
	static func resetGrants() {
		let process = Process()
		process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
		process.arguments = ["reset", "All", Bundle.main.bundleIdentifier ?? "com.pixelzen.app"]
		process.standardOutput = FileHandle.nullDevice
		process.standardError = FileHandle.nullDevice
		do {
			try process.run()
			process.waitUntilExit()
		} catch {
			Log.info(message: "signer changed: tccutil failed (\(error.localizedDescription))")
		}
	}
}
