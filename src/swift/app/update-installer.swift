import AppKit
import CryptoKit
import Security

/// Downloads, checks and installs a release in place. Every step refuses rather than guesses: the DMG must
/// match the feed's SHA-256, and the app inside must have Zen's bundle id, the release's build, and a valid
/// signature that meets the running app's designated requirement (same developer: the Developer ID team, or the
/// same signing certificate), plus pass Gatekeeper when notarized. Same bundle id and signer means macOS keeps
/// every permission across the update.
enum UpdateInstaller {
	enum Failure: LocalizedError, Equatable {
		case notInstallable(String)
		case checksumMismatch
		case badPackage(String)
		case untrusted(String)

		var errorDescription: String? {
			switch self {
			case .notInstallable(let why): return why
			case .checksumMismatch: return "The download didn't match the published checksum."
			case .badPackage(let why): return "The update package isn't right: \(why)."
			case .untrusted(let why): return "The update isn't signed by Zen's developer: \(why)."
			}
		}
	}

	private static let hdiutil = URL(fileURLWithPath: "/usr/bin/hdiutil")
	private static let spctl = URL(fileURLWithPath: "/usr/sbin/spctl")

	/// Where the running app is, if Zen may replace it there (a signed release in a folder it can write to).
	static func installableLocation() -> Result<URL, Failure> {
		let app = Bundle.main.bundleURL
		guard app.pathExtension == "app" else { return .failure(.notInstallable("Zen isn't running as an app.")) }
		guard designatedRequirement(of: app) != nil else {
			return .failure(.notInstallable("This build isn't signed, so it doesn't update itself."))
		}
		if app.path.contains("/AppTranslocation/") {
			return .failure(.notInstallable("Move Zen to Applications to let it update itself."))
		}
		guard FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path) else {
			return .failure(.notInstallable("Zen can't write to \(app.deletingLastPathComponent().path)."))
		}
		return .success(app)
	}

	/// Downloads the DMG and checks it against the feed's SHA-256.
	static func download(release: Release, session: URLSession) async throws -> URL {
		guard let expected = release.sha256?.lowercased(), expected.count == 64 else {
			throw Failure.badPackage("the feed has no checksum")
		}
		let (temporary, response) = try await session.download(from: release.url)
		guard (response as? HTTPURLResponse)?.statusCode == 200 else {
			throw Failure.badPackage("the download failed (HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0))")
		}
		let dmg = FileManager.default.temporaryDirectory.appendingPathComponent("Zen-\(release.build).dmg")
		try? FileManager.default.removeItem(at: dmg)
		try FileManager.default.moveItem(at: temporary, to: dmg)
		guard try sha256(file: dmg) == expected else {
			try? FileManager.default.removeItem(at: dmg)
			throw Failure.checksumMismatch
		}
		return dmg
	}

	/// Downloads and checks `release`, and stages it next to `current`, ready to be swapped in.
	static func get(release: Release, replacing current: URL, session: URLSession) async throws -> URL {
		let dmg = try await download(release: release, session: session)
		return try await stage(dmg: dmg, release: release, replacing: current)
	}

	static func sha256(file: URL) throws -> String {
		let handle = try FileHandle(forReadingFrom: file)
		defer { try? handle.close() }
		var hasher = SHA256()
		while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
		return hasher.finalize().map { String(format: "%02x", $0) }.joined()
	}

	/// Mounts the DMG, checks the app inside, and copies it next to `replacing` (same volume, so the final
	/// swap is atomic). Returns the staged app. The DMG is gone afterwards, and so is a copy that didn't check out.
	static func stage(dmg: URL, release: Release, replacing current: URL) async throws -> URL {
		let manager = FileManager.default
		defer { try? manager.removeItem(at: dmg) }
		let mount = manager.temporaryDirectory.appendingPathComponent("zen-update-\(release.build)")
		// Left mounted by a Zen that quit halfway, it would keep this one from opening.
		if manager.fileExists(atPath: mount.path) { await detach(mount: mount) }
		try? manager.createDirectory(at: mount, withIntermediateDirectories: true)
		let attached = await Shell.run(
			executable: hdiutil,
			arguments: ["attach", dmg.path, "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path],
			timeoutSeconds: 120)
		guard attached.isSuccess else {
			rmdir(mount.path)
			throw Failure.badPackage("the disk image wouldn't open")
		}
		defer { Task { await detach(mount: mount) } }
		let app = mount.appendingPathComponent("PixelZen.app")
		try await verify(app: app, release: release, against: current)
		let staged = current.deletingLastPathComponent().appendingPathComponent(".Zen-update-\(release.build).app")
		try await copy(app: app, to: staged) { copy in
			try await verify(app: copy, release: release, against: current)  // the copy, too
		}
		return staged
	}

	/// Copies an app and checks the copy; one that can't be finished or isn't good doesn't stay.
	static func copy(app: URL, to staged: URL, check: (URL) async throws -> Void) async throws {
		let manager = FileManager.default
		try? manager.removeItem(at: staged)
		do {
			try manager.copyItem(at: app, to: staged)
			try await check(staged)
		} catch {
			try? manager.removeItem(at: staged)
			throw error
		}
	}

	private static func detach(mount: URL) async {
		_ = await Shell.run(executable: hdiutil, arguments: ["detach", mount.path, "-force"], timeoutSeconds: 30)
		rmdir(mount.path)  // only when it's empty: never what's on a disk image that's still there
	}

	/// Removes what earlier updates left behind: a copy staged beside the app and never swapped in (Zen quit first, or
	/// the Mac shut down), a download, a disk image still mounted. Each one stayed for good, one for every release, and
	/// a hidden second PixelZen can be the one macOS opens for a link.
	static func cleanUp(beside current: URL, temporary: URL = FileManager.default.temporaryDirectory) async {
		let manager = FileManager.default
		for app in items(in: current.deletingLastPathComponent(), named: #"\.Zen-update-[0-9]+\.app"#) {
			Log.info(message: "update: removing \(app.lastPathComponent), never installed")
			try? manager.removeItem(at: app)
		}
		for dmg in items(in: temporary, named: #"Zen-[0-9]+\.dmg"#) { try? manager.removeItem(at: dmg) }
		for mount in items(in: temporary, named: "zen-update-[0-9]+") { await detach(mount: mount) }
	}

	private static func items(in folder: URL, named pattern: String) -> [URL] {
		((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
			.filter { $0.range(of: "^\(pattern)$", options: .regularExpression) != nil }
			.map { folder.appendingPathComponent($0) }
	}

	static func verify(app: URL, release: Release, against current: URL) async throws {
		guard let info = Bundle(url: app)?.infoDictionary else { throw Failure.badPackage("no PixelZen.app inside") }
		guard info["CFBundleIdentifier"] as? String == Bundle(url: current)?.bundleIdentifier else {
			throw Failure.badPackage("a different app's bundle id")
		}
		guard (info["CFBundleVersion"] as? String).flatMap({ Int($0) }) == release.build else {
			throw Failure.badPackage("its build doesn't match the release")
		}
		guard isValidlySigned(app: app) else { throw Failure.untrusted("its signature doesn't check out") }
		// The update must satisfy the running app's designated requirement: its bundle id and the same signer.
		// With a Developer ID that's the same team; with a local signing identity, the same certificate. A copy
		// on the local certificate also takes Zen's own Developer ID (the one-time move to notarized builds).
		// Anything else (ad-hoc, another developer) is refused.
		guard let requirement = designatedRequirement(of: current),
			satisfies(app: app, requirement: requirement)
				|| developerIDRequirement.map({ satisfies(app: app, requirement: $0) }) == true
		else { throw Failure.untrusted("a different signer") }
		// Notarized releases (Developer ID) must also pass Gatekeeper.
		if teamID(of: current) != nil || teamID(of: app) != nil {
			let gatekeeper = await Shell.run(
				executable: spctl, arguments: ["--assess", "--type", "execute", app.path])
			guard gatekeeper.isSuccess else { throw Failure.untrusted("Gatekeeper rejected it") }
		}
	}

	/// Swaps the staged app in for the running one. The running process keeps working until it quits.
	static func install(staged: URL, replacing current: URL) throws {
		_ = try FileManager.default.replaceItemAt(current, withItemAt: staged)
	}

	/// Opens the app again once this process is gone. After a fixed second, a Zen still quitting (a slow audio device)
	/// was only brought forward by `open`, and then no Zen was running.
	static func relaunch(app: URL) {
		let process = Process()
		process.executableURL = URL(fileURLWithPath: "/bin/sh")
		process.arguments = relaunchArguments(app: app, pid: getpid())
		process.standardInput = FileHandle.nullDevice
		process.standardOutput = FileHandle.nullDevice
		process.standardError = FileHandle.nullDevice
		try? process.run()
	}

	/// What `sh` is given: wait until `pid` is gone (20 s at most), then open `app`. `-n`: Launch Services can still
	/// count the old copy for a moment after it's gone. Should it still be there, the new one sorts it out
	/// (`SingleInstance`).
	static func relaunchArguments(app: URL, pid: pid_t, open: String = "/usr/bin/open") -> [String] {
		let wait = "n=0; while kill -0 \"$1\" 2>/dev/null && [ $n -lt 100 ]; do sleep 0.2; n=$((n+1)); done"
		return ["-c", "\(wait); sleep 0.3; exec \"$2\" -n \"$0\"", app.path, String(pid), open]
	}

	static func teamID(of app: URL) -> String? {
		var code: SecStaticCode?
		guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return nil }
		var info: CFDictionary?
		guard
			SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
			let dictionary = info as? [String: Any]
		else { return nil }
		return dictionary[kSecCodeInfoTeamIdentifier as String] as? String
	}

	/// The app's designated requirement ("identifier … and certificate …"), nil when unsigned or ad-hoc.
	static func designatedRequirement(of app: URL) -> SecRequirement? {
		var code: SecStaticCode?
		guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return nil }
		var info: CFDictionary?
		guard
			SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
			let dictionary = info as? [String: Any],
			(dictionary[kSecCodeInfoCertificates as String] as? [Any])?.isEmpty == false
		else { return nil }  // ad-hoc: no certificate, nothing to pin to
		var requirement: SecRequirement?
		guard SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess else { return nil }
		return requirement
	}

	/// Zen signed with its Developer ID: Apple's Developer ID chain, the Developer ID Application certificate
	/// of Zen's team, and Zen's bundle id (what `codesign -d -r-` prints for a notarized release).
	static let developerIDRequirementText =
		"anchor apple generic and identifier \"com.pixelzen.app\""
		+ " and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13]"
		+ " and certificate leaf[subject.OU] = \"\(Constants.developerTeamID)\""

	static let developerIDRequirement: SecRequirement? = {
		var requirement: SecRequirement?
		guard SecRequirementCreateWithString(developerIDRequirementText as CFString, [], &requirement) == errSecSuccess
		else { return nil }
		return requirement
	}()

	/// Who signed the app, as its designated requirement's text: one string per local certificate or Developer
	/// ID team. Nil when unsigned or ad-hoc.
	static func signer(of app: URL) -> String? {
		guard let requirement = designatedRequirement(of: app) else { return nil }
		var text: CFString?
		guard SecRequirementCopyString(requirement, [], &text) == errSecSuccess else { return nil }
		return text as String?
	}

	static func satisfies(app: URL, requirement: SecRequirement) -> Bool {
		var code: SecStaticCode?
		guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return false }
		let flags = SecCSFlags(rawValue: kSecCSCheckNestedCode | kSecCSStrictValidate | kSecCSCheckAllArchitectures)
		return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
	}

	private static func isValidlySigned(app: URL) -> Bool {
		var code: SecStaticCode?
		guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return false }
		let flags = SecCSFlags(rawValue: kSecCSCheckNestedCode | kSecCSStrictValidate | kSecCSCheckAllArchitectures)
		return SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess
	}
}
