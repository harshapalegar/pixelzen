import CryptoKit
import Foundation
import IOKit
import Security

/// PixelZen is free, with an account: signing in (Google or email, account.swift) activates this Mac on the account's
/// plan. pixelzen.app
/// (site/src/lib/licensing.js) answers with a token signed by Ed25519; the app trusts only that signature, checked
/// against the public key below, so it works offline. With the token comes the plan's internal key, which the Mac checks
/// in with about once a day (and after each update); it keeps working for 60 days without a network. Nobody types or
/// sees the key.
enum License {
	/// Public half of the key in launch.env (ZEN_LICENSE_PUBLIC_KEY); the private half signs tokens on pixelzen.app.
	static let publicKeyBase64 = "QXSzNU+cChv+lHqqn2mqLEHK99RYTnnuYih5DSGzWAs="
	static let apiBase = site.appendingPathComponent("api/license/")
	/// Accounts (Google and email sign-in): site/src/lib/accounts.js.
	static let accountBase = site.appendingPathComponent("api/")

	/// pixelzen.app. Local builds only (build.sh; release.sh leaves ZEN_DEV_HOOKS out): `ZEN_SITE` points the license
	/// and account calls at another deploy, such as a preview or a local `wrangler pages dev`.
	static let site: URL = {
		#if ZEN_DEV_HOOKS
			if let raw = ProcessInfo.processInfo.environment["ZEN_SITE"], let url = URL(string: raw),
				url.scheme == "https"
			{
				return url
			}
		#endif
		return URL(string: "https://pixelzen.app/")!
	}()
	/// Check in when the token is this old (the server's RECHECK_DAYS), or at once after an update. Monthly check-ins
	/// left Manage my Macs a month out of date: a Mac freed there kept working unseen, and the page showed its
	/// version and last use from weeks before.
	static let recheckAfter: TimeInterval = 86400
	/// The check-in answers that end the plan on this Mac: removed from it (moved to another Mac) or revoked.
	/// pixelzen.app never deletes a license, so anything else it refuses a check-in with (an unknown key, a
	/// request it can't read) is a problem on its side: the Mac keeps working on its token, as when offline, rather than
	/// every Mac that checks in losing its plan at once.
	/// "lapsed": a plan with an end date that has passed (builds before 1.5 sold yearly plans).
	static let checkInLosses: Set<String> = ["deactivated", "revoked", "lapsed"]

}

/// What a license token says. Field names match the server's payload.
struct LicenseToken: Codable, Equatable {
	let v: Int
	/// License id.
	let lic: String
	let plan: String
	let email: String?
	/// This Mac's device hash.
	let dev: String
	let iat: TimeInterval
	let exp: TimeInterval

	var planName: String {
		switch plan {
		case "free": return "Free"
		case "solo": return "Solo"
		case "household": return "Household"
		case "team": return "Team"
		default: return plan.capitalized
		}
	}
	var expiresAt: Date { Date(timeIntervalSince1970: exp) }

	/// Checks the signature and returns the payload. `nil` for anything forged, truncated or malformed.
	static func verify(_ token: String, publicKey: Curve25519.Signing.PublicKey) -> LicenseToken? {
		let parts = token.split(separator: ".", omittingEmptySubsequences: false)
		guard parts.count == 2, let body = Data(base64URL: String(parts[0])),
			let signature = Data(base64URL: String(parts[1])),
			publicKey.isValidSignature(signature, for: Data(parts[0].utf8))
		else { return nil }
		return try? JSONDecoder().decode(LicenseToken.self, from: body)
	}

	/// Whether this token lets this Mac run now.
	func isValid(device: String, now: Date = Date()) -> Bool {
		v == 1 && dev == device && now.timeIntervalSince1970 < exp
	}
}

extension Data {
	init?(base64URL string: String) {
		var s = string.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
		s += String(repeating: "=", count: (4 - s.count % 4) % 4)
		self.init(base64Encoded: s)
	}
}

/// A one-way id for this Mac: SHA-256 of the hardware UUID with a PixelZen salt. The raw UUID never leaves the Mac.
enum LicenseDevice {
	static func hash(uuid: String) -> String {
		SHA256.hash(data: Data("pixelzen-device-v1:\(uuid)".utf8)).map { String(format: "%02x", $0) }.joined()
	}

	static var current: String { hash(uuid: hardwareUUID ?? fallbackUUID) }

	static var name: String { Host.current().localizedName ?? "Mac" }

	private static var hardwareUUID: String? {
		let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
		guard service != 0 else { return nil }
		defer { IOObjectRelease(service) }
		let value = IORegistryEntryCreateCFProperty(service, kIOPlatformUUIDKey as CFString, kCFAllocatorDefault, 0)
		return value?.takeRetainedValue() as? String
	}

	/// A random id for the rare Mac without a readable hardware UUID, kept in ~/.pixelzen (not the Keychain: see
	/// `LicenseStore`). One saved in the Keychain by an older build is carried over, so the license stays valid.
	private static var fallbackUUID: String {
		let store = LicenseStore.file(at: Constants.zenDirectory.appendingPathComponent("device.json"))
		if let saved = store.load("device") { return saved }
		let id = Keychain.read(account: "device") ?? UUID().uuidString
		store.save("device", id)
		return id
	}
}

/// Where builds up to 1.0.3 kept the key and token: read once to move them into ~/.pixelzen (LicenseStore).
enum Keychain {
	static let service = "com.pixelzen.app.license"

	static func read(account: String) -> String? {
		let query: [String: Any] = [
			kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
			kSecAttrAccount as String: account, kSecReturnData as String: true,
			kSecMatchLimit as String: kSecMatchLimitOne,
		]
		var item: CFTypeRef?
		guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else {
			return nil
		}
		return String(data: data, encoding: .utf8)
	}

	@discardableResult static func write(_ value: String, account: String) -> Bool {
		let base: [String: Any] = [
			kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
			kSecAttrAccount as String: account,
		]
		let data = Data(value.utf8)
		if SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecSuccess {
			return true
		}
		var add = base
		add[kSecValueData as String] = data
		add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
		return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
	}

	static func delete(account: String) {
		let query: [String: Any] = [
			kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
			kSecAttrAccount as String: account,
		]
		SecItemDelete(query as CFDictionary)
	}
}

/// A Mac on the plan, as the server lists it when every slot is taken.
struct LicensedMac: Codable, Equatable, Identifiable {
	let id: String
	let name: String
	let lastSeenAt: TimeInterval
}

enum LicenseError: Error, Equatable {
	/// Every slot is taken; `move` frees the one seen longest ago.
	case limitReached(message: String, macs: [LicensedMac])
	/// The server refused for good (revoked, this Mac removed). Show `message`.
	case refused(code: String, message: String)
	/// Couldn't reach pixelzen.app.
	case offline

	var message: String {
		switch self {
		case .limitReached(let message, _), .refused(_, let message): return message
		case .offline: return "Couldn't reach pixelzen.app. Check your connection and try again."
		}
	}
}

/// Talks to pixelzen.app/api/license/*.
struct LicenseAPI {
	var base = License.apiBase
	var session = URLSession.shared

	struct Success: Decodable { let token: String }
	/// Rate limits with a message meant for the person who pressed the button.
	static let spokenLimits: Set<String> = ["too_many_moves", "slow_down", "too_many_tries"]

	private struct Failure: Decodable {
		let error: String
		let message: String
		let devices: [LicensedMac]?
	}

	func call(_ endpoint: String, body: [String: Any]) async throws -> String? {
		let data = try await send(endpoint, body: body)
		return (try? JSONDecoder().decode(Success.self, from: data))?.token
	}

	/// Posts `body` and returns a 2xx response's data; anything else becomes a `LicenseError`.
	func send(_ endpoint: String, body: [String: Any]) async throws -> Data {
		var request = URLRequest(url: base.appendingPathComponent(endpoint))
		request.httpMethod = "POST"
		request.setValue("application/json", forHTTPHeaderField: "Content-Type")
		request.timeoutInterval = 20
		request.httpBody = try? JSONSerialization.data(withJSONObject: body)
		let data: Data
		let response: URLResponse
		do { (data, response) = try await session.data(for: request) } catch { throw LicenseError.offline }
		let status = (response as? HTTPURLResponse)?.statusCode ?? 0
		if (200..<300).contains(status) { return data }
		guard let failure = try? JSONDecoder().decode(Failure.self, from: data) else { throw LicenseError.offline }
		if failure.error == "limit_reached" {
			throw LicenseError.limitReached(message: failure.message, macs: failure.devices ?? [])
		}
		// 5xx and rate limits are temporary: treat them like being offline so a working Mac keeps working. Limits on
		// something a person pressed (sign-in emails, codes, moving a Mac) say what to do instead.
		if status >= 500 || (status == 429 && !Self.spokenLimits.contains(failure.error)) { throw LicenseError.offline }
		throw LicenseError.refused(code: failure.error, message: failure.message)
	}
}

/// The app's license state. Activation and the daily check-in run here; the rest of the app asks `isLicensed`.
@MainActor final class LicenseManager: ObservableObject {
	static let shared = LicenseManager(migratesFromKeychain: LicenseStore.testFile == nil)

	@Published private(set) var token: LicenseToken?
	@Published private(set) var key: String?
	/// Signed in (account.swift): the account's email.
	@Published var accountEmail: String?
	/// Called when a licensed Mac stops being licensed (removed, revoked, or offline past 60 days).
	var onLost: (() -> Void)?

	private let publicKey: Curve25519.Signing.PublicKey
	let device: String
	let api: LicenseAPI
	let store: LicenseStore
	private var timer: Timer?

	init(
		publicKey: Curve25519.Signing.PublicKey = License.defaultPublicKey, device: String = LicenseDevice.current,
		api: LicenseAPI = LicenseAPI(), store: LicenseStore = .file, migratesFromKeychain: Bool = true
	) {
		self.publicKey = publicKey
		self.device = device
		self.api = api
		self.store = store
		key = store.load("key")
		token = store.load("token").flatMap { LicenseToken.verify($0, publicKey: publicKey) }
		accountEmail = store.load("accountEmail")
		// What builds before 1.5 kept about subscriptions and the free day; nothing reads it any more.
		for old in ["subscription", "trial", "trialUsed", "trialReminded"] where store.load(old) != nil {
			store.delete(old)
		}
		needsKeychainMove = migratesFromKeychain && key == nil && token == nil
	}

	/// Builds up to 1.0.3 kept the license in the Keychain.
	private var needsKeychainMove = false

	/// Moves a license from the Keychain (older builds) into the file, once. Reading the Keychain may make macOS
	/// ask for the login password, so it runs off the main thread: Zen stays responsive while the prompt is up.
	func moveFromKeychainIfNeeded() async {
		guard needsKeychainMove else { return }
		needsKeychainMove = false
		let (oldKey, oldToken) = await Task.detached(priority: .userInitiated) {
			(Keychain.read(account: "key"), Keychain.read(account: "token"))
		}.value
		guard let oldKey, let oldToken, key == nil, token == nil else { return }
		store.save("key", oldKey)
		store.save("token", oldToken)
		key = oldKey
		token = LicenseToken.verify(oldToken, publicKey: publicKey)
		Log.info(message: "license: moved from the Keychain")
		Task.detached {
			Keychain.delete(account: "key")
			Keychain.delete(account: "token")
		}
	}

	var isLicensed: Bool {
		if License.isBypassed { return true }
		return token?.isValid(device: device) ?? false
	}

	/// This Mac was turned off on purpose (Settings → License).
	var wasDeactivatedByUser: Bool { store.load("deactivated") != nil }

	/// Frees this Mac's slot and forgets the plan here.
	func deactivate() async throws {
		if let key { _ = try await api.call("deactivate", body: ["key": key, "device": device]) }
		forget()
		store.save("deactivated", String(Int(Date().timeIntervalSince1970)))
	}

	/// At launch: a token that ran out (60 days offline) but whose plan still works renews with one check-in, so
	/// coming back online never asks to sign in again. Returns whether this Mac is licensed now.
	func renewIfPossible() async -> Bool {
		await moveFromKeychainIfNeeded()
		guard !isLicensed, key != nil, token != nil else { return isLicensed }
		await refresh(force: true, reportsLoss: false)
		return isLicensed
	}

	/// The daily check-in, and the first launch of a new version. Network trouble is ignored until the token itself
	/// runs out. `reportsLoss` false keeps `onLost` quiet (launch shows the license window itself).
	func refresh(force: Bool = false, reportsLoss: Bool = true) async {
		guard !License.isBypassed, let key, let current = token else { return }
		let age = Date().timeIntervalSince1970 - current.iat
		let isNewVersion = store.load("version") != UpdateChecker.currentVersion
		if force || age > License.recheckAfter || isNewVersion {
			do {
				if let raw = try await api.call(
					"validate", body: ["key": key, "device": device, "appVersion": UpdateChecker.currentVersion])
				{
					if accept(raw) { Log.info(message: "license: checked in (\(UpdateChecker.currentVersion))") }
				}
			} catch LicenseError.refused(let code, let message) where License.checkInLosses.contains(code) {
				Log.info(message: "license: refused on check-in (\(code)): \(message)")
				noteEnded(code: code)
				forget()
				if reportsLoss { onLost?() }
				return
			} catch {
				Log.info(message: "license: check-in failed (\(error)); valid until \(current.expiresAt)")
			}
		}
		if !isLicensed, reportsLoss {
			onLost?()
		}
	}

	/// Checks in at launch and every few hours.
	func start() {
		timer?.invalidate()
		timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { _ in
			Task { @MainActor in await LicenseManager.shared.refresh() }
		}
		Task { await refresh() }
	}

	/// The key and token an account's entitlement came with: this Mac checks in with the key from now on.
	func adopt(key rawKey: String, token raw: String) -> Bool {
		guard accept(raw) else { return false }
		let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
		self.key = key
		store.save("key", key)
		store.delete("deactivated")
		forgetOldPurchase()
		return true
	}

	/// What builds before 1.4.1 kept about a key bought from inside the app; nothing reads it any more.
	private func forgetOldPurchase() {
		store.delete("claim")
		store.delete("claimAt")
	}

	private func accept(_ raw: String) -> Bool {
		guard let parsed = LicenseToken.verify(raw, publicKey: publicKey), parsed.dev == device else { return false }
		token = parsed
		store.save("token", raw)
		store.delete("ended")  // working again: the sign-in prompt has nothing to say
		store.save("version", UpdateChecker.currentVersion)  // the version pixelzen.app was last told about
		return true
	}

	private func forget() {
		token = nil
		key = nil
		store.delete("token")
		store.delete("key")
	}
}

/// Where the key and token live: a private file in ~/.pixelzen in the app, memory in tests.
///
/// Not the Keychain: an app signed with anything but a Developer ID counts as a new app after every update, so
/// macOS asked for the login password at each launch, and the app froze until someone answered. Nothing here needs
/// the Keychain's protection: the token is signed and bound to this Mac, and the key only checks in from this Mac.
struct LicenseStore {
	var load: (String) -> String?
	var save: (String, String) -> Void
	var delete: (String) -> Void

	static let file = LicenseStore.file(at: testFile ?? Constants.zenDirectory.appendingPathComponent("license.json"))

	/// Local builds only (build.sh; release.sh leaves ZEN_DEV_HOOKS out): `ZEN_LICENSE_FILE` tries the app signed out,
	/// or in any account state, without touching the real license (or the Keychain's old one).
	static var testFile: URL? {
		#if ZEN_DEV_HOOKS
			if let path = ProcessInfo.processInfo.environment["ZEN_LICENSE_FILE"], !path.isEmpty {
				return URL(fileURLWithPath: path)
			}
		#endif
		return nil
	}

	static func file(at url: URL) -> LicenseStore {
		/// Changes that couldn't be written (a full disk): they hold for as long as Zen runs and go out with the next
		/// one.
		final class Unwritten: @unchecked Sendable { var changes: [String: String?] = [:] }
		let unwritten = Unwritten()
		func read() -> [String: String] {
			guard let data = try? Data(contentsOf: url) else { return [:] }
			return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
		}
		func write(_ values: [String: String]) -> Bool {
			let manager = FileManager.default
			if values.isEmpty {
				try? manager.removeItem(at: url)
				return !manager.fileExists(atPath: url.path)
			}
			try? manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
			guard let data = try? JSONEncoder().encode(values) else { return false }
			// Readable by this user only.
			return manager.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600])
		}
		func change(_ key: String, to value: String?) {
			unwritten.changes[key] = .some(value)
			var values = read()
			for (key, value) in unwritten.changes { values[key] = value }
			if write(values) {
				unwritten.changes = [:]
			} else {
				Log.info(message: "license: couldn't write \(url.lastPathComponent)")
			}
		}
		return LicenseStore(
			load: { key in
				if let change = unwritten.changes[key] { return change }
				return read()[key]
			},
			save: { change($0, to: $1) },
			delete: { change($0, to: nil) })
	}

	static func memory() -> LicenseStore {
		final class Box: @unchecked Sendable { var values: [String: String] = [:] }
		let box = Box()
		return LicenseStore(
			load: { box.values[$0] }, save: { box.values[$0] = $1 }, delete: { box.values[$0] = nil })
	}
}

extension License {
	static var defaultPublicKey: Curve25519.Signing.PublicKey {
		#if ZEN_DEV_HOOKS
			// Local builds only: a preview or your own deploy of site/ signs with its own key, so its tokens never unlock
			// a release copy. `ZEN_LICENSE_PUBLIC_KEY` trusts that key instead.
			if let override = ProcessInfo.processInfo.environment["ZEN_LICENSE_PUBLIC_KEY"],
				let raw = Data(base64Encoded: override),
				let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw)
			{
				return key
			}
		#endif
		// The constant is a valid 32-byte key; a bad edit should fail loudly in development, not lock everyone out.
		guard let raw = Data(base64Encoded: publicKeyBase64),
			let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw)
		else { fatalError("License.publicKeyBase64 isn't a valid Ed25519 public key") }
		return key
	}

	/// Development builds can skip licensing: `ZEN_LICENSE_BYPASS=1`. Release builds never do.
	static var isBypassed: Bool {
		#if DEBUG
			return ProcessInfo.processInfo.environment["ZEN_LICENSE_BYPASS"] == "1"
		#else
			return false
		#endif
	}
}
