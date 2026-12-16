import CryptoKit
import Foundation
import Testing

@testable import PixelZen

/// Signs tokens the way pixelzen.app does (site/src/lib/crypto.js): base64url(JSON) "." base64url(Ed25519).
private struct Issuer {
	let key = Curve25519.Signing.PrivateKey()

	func token(device: String, exp: TimeInterval = Date().timeIntervalSince1970 + 86400, iat: TimeInterval? = nil)
		throws -> String
	{
		let now = Date().timeIntervalSince1970
		let payload: [String: Any] = [
			"v": 1, "lic": "lic_1", "plan": "household", "email": "ada@example.com", "dev": device,
			"upd": 4_102_444_800, "iat": iat ?? now, "exp": exp,
		]
		let body = try JSONSerialization.data(withJSONObject: payload).base64URL
		let signature = try key.signature(for: Data(body.utf8)).base64URL
		return "\(body).\(signature)"
	}
}

extension Data {
	fileprivate var base64URL: String {
		base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
			.replacingOccurrences(of: "=", with: "")
	}
}

/// Answers every request with a canned response, so LicenseManager can be tested without a network.
private final class StubProtocol: URLProtocol, @unchecked Sendable {
	nonisolated(unsafe) static var respond: (URLRequest) -> (Int, Data) = { _ in (500, Data()) }
	override class func canInit(with request: URLRequest) -> Bool { true }
	override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
	override func startLoading() {
		let (status, data) = Self.respond(request)
		let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
		client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
		client?.urlProtocol(self, didLoad: data)
		client?.urlProtocolDidFinishLoading(self)
	}
	override func stopLoading() {}

	static var session: URLSession {
		let config = URLSessionConfiguration.ephemeral
		config.protocolClasses = [StubProtocol.self]
		return URLSession(configuration: config)
	}
}

@Suite(.serialized) struct LicenseTests {
	let device = LicenseDevice.hash(uuid: "TEST-UUID")

	@Test func theBundledPublicKeyIsValid() {
		_ = License.defaultPublicKey
	}

	@Test func deviceHashIsStableHexAndSalted() {
		#expect(device.count == 64)
		#expect(device == LicenseDevice.hash(uuid: "TEST-UUID"))
		#expect(device != LicenseDevice.hash(uuid: "OTHER"))
		#expect(LicenseDevice.current.count == 64)
	}

	@Test func aSignedTokenVerifiesForThisMacUntilItExpires() throws {
		let issuer = Issuer()
		let token = try #require(LicenseToken.verify(try issuer.token(device: device), publicKey: issuer.key.publicKey))
		#expect(token.plan == "household")
		#expect(token.planName == "Household")
		#expect(token.isValid(device: device))
		#expect(!token.isValid(device: LicenseDevice.hash(uuid: "OTHER")))
		#expect(!token.isValid(device: device, now: Date(timeIntervalSince1970: token.exp + 1)))
	}

	@Test func forgedOrForeignTokensAreRejected() throws {
		let issuer = Issuer()
		let raw = try issuer.token(device: device)
		#expect(LicenseToken.verify(raw, publicKey: Curve25519.Signing.PrivateKey().publicKey) == nil)
		let parts = raw.split(separator: ".")
		let tampered = try Issuer().token(device: device).split(separator: ".")[0] + "." + parts[1]
		#expect(LicenseToken.verify(String(tampered), publicKey: issuer.key.publicKey) == nil)
		#expect(LicenseToken.verify("garbage", publicKey: issuer.key.publicKey) == nil)
		#expect(LicenseToken.verify("", publicKey: issuer.key.publicKey) == nil)
	}

	@Test @MainActor func adoptingStoresTheKeyAndToken() throws {
		let issuer = Issuer()
		let store = LicenseStore.memory()
		store.save("claim", "old-claim")  // what an in-app purchase left behind before 1.4.1
		store.save("deactivated", "1")
		let manager = LicenseManager(
			publicKey: issuer.key.publicKey, device: device, api: LicenseAPI(session: StubProtocol.session),
			store: store, migratesFromKeychain: false)
		#expect(!manager.isLicensed)
		#expect(manager.adopt(key: "  PZ-ABCDE-FGHJK-MNPQR-STVWX \n", token: try issuer.token(device: device)))
		#expect(manager.isLicensed)
		#expect(store.load("key") == "PZ-ABCDE-FGHJK-MNPQR-STVWX")
		#expect(store.load("claim") == nil)
		#expect(!manager.wasDeactivatedByUser)
		// A fresh manager (the next launch) is licensed from the store alone, offline.
		let next = LicenseManager(
			publicKey: issuer.key.publicKey, device: device, api: LicenseAPI(session: StubProtocol.session),
			store: store, migratesFromKeychain: false)
		#expect(next.isLicensed)
	}

	/// A plan from before Google sign-in keeps Zen working; the window asks for one sign-in to put it on the account.
	@Test @MainActor func aPlanWithNoAccountAsksToSignInOnce() throws {
		let issuer = Issuer()
		let store = LicenseStore.memory()
		let manager = LicenseManager(
			publicKey: issuer.key.publicKey, device: device, api: LicenseAPI(session: StubProtocol.session),
			store: store, migratesFromKeychain: false)
		#expect(manager.adopt(key: "PZ-ABCDE-FGHJK-MNPQR-STVWX", token: try issuer.token(device: device)))
		let model = LicenseWindowModel(manager: manager)
		#expect(manager.isLicensed)
		#expect(model.needsAccount && !model.hasPlan)
		store.save("session", "sess")
		store.save("accountEmail", "ada@example.com")
		#expect(model.hasPlan && !model.needsAccount)
	}

	@Test @MainActor func aTokenForAnotherMacIsNotAdopted() throws {
		let issuer = Issuer()
		let manager = LicenseManager(
			publicKey: issuer.key.publicKey, device: device, api: LicenseAPI(session: StubProtocol.session),
			store: .memory(), migratesFromKeychain: false)
		#expect(!manager.adopt(key: "PZ-A", token: try issuer.token(device: LicenseDevice.hash(uuid: "OTHER"))))
		#expect(!manager.adopt(key: "PZ-A", token: try Issuer().token(device: device)))  // signed by someone else
		#expect(!manager.isLicensed)
		#expect(manager.key == nil)
	}

	@Test @MainActor func aFullPlanListsTheOtherMacsAndMovesHereWhenAsked() async throws {
		let issuer = Issuer()
		let token = try issuer.token(device: device)
		let store = LicenseStore.memory()
		store.save("session", "sess")
		var bodies: [String] = []
		StubProtocol.respond = { request in
			let body =
				request.httpBodyStream.map { stream -> String in
					stream.open()
					defer { stream.close() }
					var data = Data()
					var buffer = [UInt8](repeating: 0, count: 4096)
					while stream.hasBytesAvailable {
						let n = stream.read(&buffer, maxLength: buffer.count)
						if n <= 0 { break }
						data.append(buffer, count: n)
					}
					return String(decoding: data, as: UTF8.self)
				} ?? String(decoding: request.httpBody ?? Data(), as: UTF8.self)
			bodies.append(body)
			if body.contains(#""move":true"#) {
				return (200, Data(#"{"status":"active","key":"PZ-ABCDE-FGHJK-MNPQR-STVWX","token":"\#(token)"}"#.utf8))
			}
			return (
				409,
				Data(
					#"{"error":"limit_reached","message":"Move it?","devices":[{"id":"a","name":"Studio","lastSeenAt":1}]}"#
						.utf8)
			)
		}
		let manager = LicenseManager(
			publicKey: issuer.key.publicKey, device: device, api: LicenseAPI(session: StubProtocol.session),
			store: store, migratesFromKeychain: false)
		await #expect(
			throws: LicenseError.limitReached(
				message: "Move it?", macs: [LicensedMac(id: "a", name: "Studio", lastSeenAt: 1)])
		) {
			try await manager.checkEntitlement()
		}
		#expect(!manager.isLicensed)
		#expect(try await manager.checkEntitlement(move: true) == .active)
		#expect(manager.isLicensed)
		#expect(bodies.count == 2)
	}

	@Test @MainActor func checkInKeepsWorkingOfflineButStopsWhenRemoved() async throws {
		let issuer = Issuer()
		let store = LicenseStore.memory()
		// A token issued 40 days ago (due for a check-in) that is still inside its 60 days.
		let old = Date().timeIntervalSince1970 - 40 * 86400
		store.save("key", "PZ-ABCDE-FGHJK-MNPQR-STVWX")
		store.save("token", try issuer.token(device: device, exp: old + 60 * 86400, iat: old))
		var lost = 0
		let manager = LicenseManager(
			publicKey: issuer.key.publicKey, device: device, api: LicenseAPI(session: StubProtocol.session),
			store: store)
		manager.onLost = { lost += 1 }

		StubProtocol.respond = { _ in (503, Data(#"{"error":"server_error","message":"down"}"#.utf8)) }
		await manager.refresh()
		#expect(manager.isLicensed)
		#expect(lost == 0)

		StubProtocol.respond = { _ in (410, Data(#"{"error":"deactivated","message":"Removed."}"#.utf8)) }
		await manager.refresh()
		#expect(!manager.isLicensed)
		#expect(lost == 1)
		#expect(store.load("key") == nil)
	}

	/// Only a removed Mac or a refund ends the license at a check-in. pixelzen.app never deletes a license, so an
	/// unknown key or a request it can't read is a problem on its side (a database restored from a backup, a bad
	/// deploy, a new app version it doesn't expect): every Mac checking in would have lost its key at once.
	@Test @MainActor func aCheckInRefusalThatIsntARemovalOrARefundKeepsTheLicense() async throws {
		let issuer = Issuer()
		let store = LicenseStore.memory()
		let old = Date().timeIntervalSince1970 - 40 * 86400
		store.save("key", "PZ-ABCDE-FGHJK-MNPQR-STVWX")
		store.save("token", try issuer.token(device: device, exp: old + 60 * 86400, iat: old))
		var lost = 0
		let manager = LicenseManager(
			publicKey: issuer.key.publicKey, device: device, api: LicenseAPI(session: StubProtocol.session),
			store: store, migratesFromKeychain: false)
		manager.onLost = { lost += 1 }

		for (status, code) in [
			(401, "signed_out"), (404, "not_found"), (400, "bad_key"), (400, "bad_request"), (415, "bad_request"),
		] {
			StubProtocol.respond = { _ in (status, Data(#"{"error":"\#(code)","message":"No."}"#.utf8)) }
			await manager.refresh(force: true)
			#expect(manager.isLicensed, "\(status) \(code)")
			#expect(store.load("key") == "PZ-ABCDE-FGHJK-MNPQR-STVWX", "\(status) \(code)")
		}
		#expect(lost == 0)

		StubProtocol.respond = { _ in (403, Data(#"{"error":"revoked","message":"Refunded."}"#.utf8)) }
		await manager.refresh(force: true)
		#expect(!manager.isLicensed)
		#expect(lost == 1)
		#expect(store.load("key") == nil)
	}

	@Test @MainActor func anExpiredTokenRenewsAtLaunchWithoutAskingForTheKey() async throws {
		let issuer = Issuer()
		let store = LicenseStore.memory()
		// 61 days offline: the stored token ran out, but the key still works on pixelzen.app.
		let old = Date().timeIntervalSince1970 - 61 * 86400
		store.save("key", "PZ-ABCDE-FGHJK-MNPQR-STVWX")
		store.save("token", try issuer.token(device: device, exp: old + 60 * 86400, iat: old))
		var lost = 0
		let manager = LicenseManager(
			publicKey: issuer.key.publicKey, device: device, api: LicenseAPI(session: StubProtocol.session),
			store: store)
		manager.onLost = { lost += 1 }
		#expect(!manager.isLicensed)

		// Still offline: not licensed, and launch (not onLost) shows the key window.
		StubProtocol.respond = { _ in (503, Data(#"{"error":"server_error","message":"down"}"#.utf8)) }
		#expect(await manager.renewIfPossible() == false)
		#expect(lost == 0)

		let fresh = try issuer.token(device: device)
		StubProtocol.respond = { _ in (200, Data(#"{"token":"\#(fresh)"}"#.utf8)) }
		#expect(await manager.renewIfPossible())
		#expect(manager.isLicensed)
		#expect(lost == 0)
	}

	/// With the disk full nothing is written: what was saved holds for this run, and is written once it can be.
	@Test func whatCouldNotBeWrittenIsKeptAndWrittenLater() throws {
		let folder = FileManager.default.temporaryDirectory.appendingPathComponent("zen-license-\(UUID().uuidString)")
		defer { try? FileManager.default.removeItem(at: folder) }
		// A file where the folder should be: nothing can be written there.
		try Data("x".utf8).write(to: folder)
		let url = folder.appendingPathComponent("license.json")
		let store = LicenseStore.file(at: url)
		store.save("claim", "abc")
		store.save("claimAt", "123")
		store.delete("key")
		#expect(store.load("claim") == "abc")
		#expect(store.load("claimAt") == "123")
		#expect(store.load("key") == nil)
		// There's room again.
		try FileManager.default.removeItem(at: folder)
		store.save("claimAt", "456")
		let later = LicenseStore.file(at: url)
		#expect(later.load("claim") == "abc")
		#expect(later.load("claimAt") == "456")
		// Written: another change elsewhere isn't undone by what was waiting.
		later.delete("claim")
		#expect(store.load("claim") == nil)
		store.save("version", "1")
		#expect(store.load("claim") == nil)
	}

	@Test func theLicenseFileKeepsTheKeyPrivateAndRoundTrips() throws {
		let url = FileManager.default.temporaryDirectory.appendingPathComponent("zen-license-\(UUID().uuidString).json")
		defer { try? FileManager.default.removeItem(at: url) }
		let store = LicenseStore.file(at: url)
		store.save("key", "PZ-ABCDE-FGHJK-MNPQR-STVWX")
		store.save("token", "body.signature")
		// A fresh store (the next launch) reads the same values.
		let next = LicenseStore.file(at: url)
		#expect(next.load("key") == "PZ-ABCDE-FGHJK-MNPQR-STVWX")
		#expect(next.load("token") == "body.signature")
		let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
		#expect(permissions == 0o600)
		next.delete("key")
		next.delete("token")
		#expect(!FileManager.default.fileExists(atPath: url.path))
	}

}

// Accounts, with the network stubbed: in LicenseTests, so they share its serialized stub.
extension LicenseTests {
	@MainActor private func manager(_ issuer: Issuer, store: LicenseStore = .memory()) -> LicenseManager {
		LicenseManager(
			publicKey: issuer.key.publicKey, device: device, api: LicenseAPI(session: StubProtocol.session),
			store: store,
			migratesFromKeychain: false)
	}

	@Test @MainActor func signingInActivatesThisMac() async throws {
		let issuer = Issuer()
		let token = try issuer.token(device: device)
		var paths: [String] = []
		StubProtocol.respond = { request in
			paths.append(request.url?.path ?? "")
			if request.url?.path == "/api/auth/exchange" {
				return (200, Data(#"{"session":"sess","account":{"email":"ada@example.com","name":"Ada"}}"#.utf8))
			}
			return (200, Data(#"{"status":"active","key":"PZ-ABCDE-FGHJK-MNPQR-STVWX","token":"\#(token)"}"#.utf8))
		}
		let store = LicenseStore.memory()
		let manager = manager(issuer, store: store)
		#expect(try await manager.finishSignIn(code: "code") == .active)
		#expect(paths == ["/api/auth/exchange", "/api/account/entitlement"])
		#expect(manager.isLicensed)
		#expect(manager.isSignedIn)
		#expect(manager.accountEmail == "ada@example.com")
		#expect(manager.key == "PZ-ABCDE-FGHJK-MNPQR-STVWX")
		// The next launch: licensed and signed in from the store alone, offline.
		let next = self.manager(issuer, store: store)
		#expect(next.isLicensed && next.isSignedIn)
	}

	/// Builds from the paid days sent a subscription alongside; it's ignored, and what they stored is cleared.
	@Test @MainActor func whatThePaidBuildsStoredIsClearedAndExtraFieldsIgnored() async throws {
		let issuer = Issuer()
		let token = try issuer.token(device: device)
		let store = LicenseStore.memory()
		for old in ["subscription", "trial", "trialUsed", "trialReminded"] { store.save(old, "x") }
		store.save("session", "sess")
		StubProtocol.respond = { _ in
			(
				200,
				Data(
					#"{"status":"active","key":"PZ-ABCDE-FGHJK-MNPQR-STVWX","token":"\#(token)","subscription":{"status":"active"},"trialAvailable":false}"#
						.utf8)
			)
		}
		let manager = manager(issuer, store: store)
		for old in ["subscription", "trial", "trialUsed", "trialReminded"] { #expect(store.load(old) == nil, "\(old)") }
		#expect(try await manager.checkEntitlement() == .active)
		#expect(manager.isLicensed)
	}

	/// pixelzen.app gives every account a plan; "none" is a hiccup the window offers to retry.
	@Test @MainActor func signedInWithNothingYetStaysSignedIn() async throws {
		StubProtocol.respond = { request in
			request.url?.path == "/api/auth/exchange"
				? (200, Data(#"{"session":"sess","account":{"email":"a@b.co"}}"#.utf8))
				: (200, Data(#"{"status":"none","account":{"email":"a@b.co"}}"#.utf8))
		}
		let manager = manager(Issuer())
		#expect(try await manager.finishSignIn(code: "code") == .none)
		#expect(!manager.isLicensed)
		#expect(manager.isSignedIn)
	}

	@Test @MainActor func aSessionTheSiteNoLongerKnowsSignsOut() async throws {
		let store = LicenseStore.memory()
		store.save("session", "old")
		store.save("accountEmail", "a@b.co")
		StubProtocol.respond = { _ in (401, Data(#"{"error":"signed_out","message":"Sign in again."}"#.utf8)) }
		let manager = manager(Issuer(), store: store)
		await #expect(throws: LicenseError.refused(code: "signed_out", message: "Sign in again.")) {
			try await manager.checkEntitlement()
		}
		#expect(!manager.isSignedIn)
		#expect(manager.accountEmail == nil)
	}

	@Test @MainActor func anEntitlementTokenForAnotherMacIsRefused() async throws {
		let issuer = Issuer()
		let foreign = try issuer.token(device: LicenseDevice.hash(uuid: "OTHER"))
		let store = LicenseStore.memory()
		store.save("session", "sess")
		StubProtocol.respond = { _ in
			(200, Data(#"{"status":"active","key":"PZ-ABCDE-FGHJK-MNPQR-STVWX","token":"\#(foreign)"}"#.utf8))
		}
		let manager = manager(issuer, store: store)
		await #expect(throws: LicenseError.self) { try await manager.checkEntitlement() }
		#expect(!manager.isLicensed)
		#expect(manager.key == nil)
	}

	@Test @MainActor func aLapsedLicenseLocksAtTheNextCheckIn() async throws {
		let issuer = Issuer()
		let store = LicenseStore.memory()
		store.save("key", "PZ-ABCDE-FGHJK-MNPQR-STVWX")
		store.save("token", try issuer.token(device: device))
		StubProtocol.respond = { _ in
			(402, Data(#"{"error":"lapsed","message":"Sign in again to keep using PixelZen."}"#.utf8))
		}
		let manager = manager(issuer, store: store)
		#expect(manager.isLicensed)
		var lost = false
		manager.onLost = { lost = true }
		await manager.refresh(force: true)
		#expect(lost)
		#expect(!manager.isLicensed)
		#expect(store.load("key") == nil)
	}

	@Test @MainActor func offlineKeepsWorking() async throws {
		let issuer = Issuer()
		let store = LicenseStore.memory()
		store.save("key", "PZ-ABCDE-FGHJK-MNPQR-STVWX")
		store.save("token", try issuer.token(device: device))
		store.save("session", "sess")
		StubProtocol.respond = { _ in (503, Data()) }
		let manager = manager(issuer, store: store)
		var lost = false
		manager.onLost = { lost = true }
		await manager.refresh(force: true)
		#expect(!lost)
		#expect(manager.isLicensed)
	}

	// MARK: Which sign-in prompt a locked Mac gets

	@Test @MainActor func aNewMacIsAskedToSignIn() {
		#expect(manager(Issuer()).nudge == .signIn)
	}

	@Test @MainActor func aLicenseThatStoppedAsksToSignInAgain() async throws {
		for (code, status, nudge) in [
			("revoked", 403, SignInNudge.signIn), ("lapsed", 402, .signIn), ("deactivated", 410, .deactivated),
		] {
			let issuer = Issuer()
			let store = LicenseStore.memory()
			store.save("key", "PZ-ABCDE-FGHJK-MNPQR-STVWX")
			store.save("token", try issuer.token(device: device))
			StubProtocol.respond = { _ in (status, Data(#"{"error":"\#(code)","message":"No."}"#.utf8)) }
			let manager = manager(issuer, store: store)
			await manager.refresh(force: true)
			#expect(!manager.isLicensed)
			#expect(manager.nudge == nudge, "\(code)")
			#expect(self.manager(issuer, store: store).nudge == nudge, "and after a relaunch: \(code)")
		}
	}

	@Test @MainActor func aTokenThatRanOutOfflineAsksToSignIn() throws {
		let issuer = Issuer()
		let store = LicenseStore.memory()
		store.save("key", "PZ-ABCDE-FGHJK-MNPQR-STVWX")
		store.save("token", try issuer.token(device: device, exp: Date().timeIntervalSince1970 - 1))
		#expect(manager(issuer, store: store).nudge == .signIn)
		store.save("ended", "key")  // what builds before 1.4.1 wrote for a key that stopped
		#expect(manager(issuer, store: store).nudge == .signIn)
	}

	@Test @MainActor func deactivatingHereSaysZenIsOffOnThisMac() async throws {
		let issuer = Issuer()
		let store = LicenseStore.memory()
		store.save("key", "PZ-ABCDE-FGHJK-MNPQR-STVWX")
		store.save("token", try issuer.token(device: device))
		StubProtocol.respond = { _ in (200, Data(#"{"ok":true}"#.utf8)) }
		let manager = manager(issuer, store: store)
		try await manager.deactivate()
		#expect(manager.nudge == .deactivated)
	}

	@Test @MainActor func signingInAgainClearsWhatEnded() async throws {
		let issuer = Issuer()
		let store = LicenseStore.memory()
		store.save("session", "sess")
		store.save("ended", "removed")
		let token = try issuer.token(device: device)
		StubProtocol.respond = { _ in
			(200, Data(#"{"status":"active","key":"PZ-ABCDE-FGHJK-MNPQR-STVWX","token":"\#(token)"}"#.utf8))
		}
		let manager = manager(issuer, store: store)
		#expect(try await manager.checkEntitlement() == .active)
		#expect(manager.isLicensed)
		#expect(store.load("ended") == nil)
	}

	@Test @MainActor func aTokenPastItsDateLocksOffline() async throws {
		let issuer = Issuer()
		let store = LicenseStore.memory()
		store.save("key", "PZ-ABCDE-FGHJK-MNPQR-STVWX")
		store.save("token", try issuer.token(device: device, exp: Date().timeIntervalSince1970 - 1))
		let manager = manager(issuer, store: store)
		#expect(!manager.isLicensed)
	}
}
