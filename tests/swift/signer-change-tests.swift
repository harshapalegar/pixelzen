import Foundation
import Testing

@testable import PixelZen

@Suite struct SignerChangeTests {
	private static let local = "identifier \"com.pixelzen.app\" and certificate leaf = H\"c94c\""
	private static let developerID = "anchor apple generic and identifier \"com.pixelzen.app\" and … = \"TEAM\""

	private func defaults() -> UserDefaults {
		let name = "zen-signer-\(UUID().uuidString)"
		let defaults = UserDefaults(suiteName: name)!
		defaults.removePersistentDomain(forName: name)
		return defaults
	}

	private func run(_ signer: String?, developerID: Bool, _ defaults: UserDefaults) -> (SignerChange.Outcome, Bool) {
		var didReset = false
		let outcome = SignerChange.clearStaleGrants(
			signer: signer, isDeveloperID: developerID, defaults: defaults, reset: { didReset = true })
		return (outcome, didReset)
	}

	@Test func unsignedRunsAreLeftAlone() {
		let store = defaults()
		#expect(run(nil, developerID: false, store) == (.untracked, false))
		#expect(store.string(forKey: SignerChange.defaultsKey) == nil)
	}

	@Test func theBridgeReleaseKeepsTheLocalCertificatesGrants() {
		// 1.0.8 (no signer recorded) → 1.0.9, still on the local certificate.
		let store = defaults()
		#expect(run(Self.local, developerID: false, store) == (.unchanged, false))
		#expect(store.string(forKey: SignerChange.defaultsKey) == Self.local)
	}

	@Test func movingToDeveloperIDClearsTheOldGrantsOnce() {
		let store = defaults()
		_ = run(Self.local, developerID: false, store)
		#expect(run(Self.developerID, developerID: true, store) == (.cleared, true))
		#expect(run(Self.developerID, developerID: true, store) == (.unchanged, false))
	}

	@Test func clearingForgetsThatFolderAccessWasAsked() {
		// Checking a folder whose prompt is back shows it and blocks until answered (1.0.10's first launch froze).
		let store = defaults()
		store.set(true, forKey: MacPermission.foldersRequestedKey)
		_ = run(Self.local, developerID: false, store)
		#expect(store.bool(forKey: MacPermission.foldersRequestedKey))
		_ = run(Self.developerID, developerID: true, store)
		#expect(!store.bool(forKey: MacPermission.foldersRequestedKey))
	}

	@Test func aDeveloperIDBuildWithNothingRecordedClears() {
		// Installed by hand over 1.0.8 (or a fresh install, where clearing changes nothing).
		#expect(run(Self.developerID, developerID: true, defaults()) == (.cleared, true))
	}

	@Test func aLocalBuildBesideTheInstalledAppNeverClears() {
		// A dev build (local certificate) opened, then the installed app, again and again: each switch used to wipe every
		// grant, so macOS asked for all of them each time either opened (29 Nov – 2 Dec 2026).
		let store = defaults()
		_ = run(Self.developerID, developerID: true, store)
		for _ in 0..<3 {
			#expect(run(Self.local, developerID: false, store) == (.unchanged, false))
			#expect(store.string(forKey: SignerChange.defaultsKey) == Self.developerID)
			#expect(run(Self.developerID, developerID: true, store) == (.unchanged, false))
		}
	}

	@Test func anotherDeveloperIDTeamClears() {
		let store = defaults()
		_ = run(Self.developerID, developerID: true, store)
		#expect(run(Self.developerID + " (another team)", developerID: true, store) == (.cleared, true))
	}
}
