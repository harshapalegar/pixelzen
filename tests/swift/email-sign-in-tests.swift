import AppKit
import CryptoKit
import Foundation
import Testing

@testable import PixelZen

/// Signing in by email, for people without Google: the address, the email (a link that comes back like Google's, and
/// a 6-digit code to type in), then the plans, or Zen unlocked.

/// Answers each pixelzen.app call by its endpoint and keeps what was sent.
private final class EmailStub: URLProtocol, @unchecked Sendable {
	/// Written on URL loading threads and read by the tests: always under the lock.
	private static let lock = NSLock()
	nonisolated(unsafe) private static var _routes: [String: (Int, String)] = [:]
	nonisolated(unsafe) private static var _calls: [String] = []
	nonisolated(unsafe) private static var _bodies: [String: [String: String]] = [:]
	static var routes: [String: (Int, String)] {
		get { lock.withLock { _routes } }
		set { lock.withLock { _routes = newValue } }
	}
	static var calls: [String] { lock.withLock { _calls } }
	static var bodies: [String: [String: String]] { lock.withLock { _bodies } }
	override class func canInit(with request: URLRequest) -> Bool { true }
	override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
	override func startLoading() {
		let path = request.url!.path
		let sent = Self.body(of: request).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
		let (status, body): (Int, String) = Self.lock.withLock {
			let endpoint = Self._routes.keys.first { path.hasSuffix($0) } ?? path
			Self._calls.append(endpoint)
			if let sent { Self._bodies[endpoint] = sent.compactMapValues { $0 as? String } }
			return Self._routes[endpoint] ?? (500, "{}")
		}
		let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
		client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
		client?.urlProtocol(self, didLoad: Data(body.utf8))
		client?.urlProtocolDidFinishLoading(self)
	}
	override func stopLoading() {}

	private static func body(of request: URLRequest) -> Data? {
		if let body = request.httpBody { return body }
		guard let stream = request.httpBodyStream else { return nil }
		stream.open()
		defer { stream.close() }
		var data = Data()
		var buffer = [UInt8](repeating: 0, count: 4096)
		while stream.hasBytesAvailable {
			let read = stream.read(&buffer, maxLength: buffer.count)
			if read <= 0 { break }
			data.append(buffer, count: read)
		}
		return data
	}

	static var session: URLSession {
		let config = URLSessionConfiguration.ephemeral
		config.protocolClasses = [EmailStub.self]
		return URLSession(configuration: config)
	}

	static func reset() {
		lock.withLock {
			_routes = [:]
			_calls = []
			_bodies = [:]
		}
	}
}

private let sent = #"{"sent":true,"email":"ada@example.com","expiresIn":900,"app":true}"#
private let exchanged = #"{"session":"sess_mail","account":{"email":"ada@example.com","name":null}}"#

@Suite("Email sign-in", .serialized) @MainActor struct EmailSignInTests {
	let device = LicenseDevice.hash(uuid: "EMAIL-UUID")
	let key = Curve25519.Signing.PrivateKey()

	/// What pixelzen.app answers a signed-in account: PixelZen is free, so this Mac is set up at once.
	func active() throws -> String {
		let now = Date().timeIntervalSince1970
		let payload: [String: Any] = [
			"v": 1, "lic": "lic_1", "plan": "free", "email": "ada@example.com", "dev": device,
			"upd": 4_102_444_800, "iat": now, "exp": now + 86400,
		]
		func b64(_ data: Data) -> String {
			data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
				.replacingOccurrences(of: "=", with: "")
		}
		let body = b64(try JSONSerialization.data(withJSONObject: payload))
		let token = "\(body).\(b64(try key.signature(for: Data(body.utf8))))"
		return #"{"status":"active","key":"PZ-ABCDE-FGHJK-MNPQR-STVWX","token":"\#(token)"}"#
	}

	func makeModel() -> LicenseWindowModel {
		EmailStub.reset()
		let manager = LicenseManager(
			publicKey: key.publicKey, device: device, api: LicenseAPI(session: EmailStub.session),
			store: .memory(), migratesFromKeychain: false)
		let model = LicenseWindowModel(manager: manager)
		model.onBrowserStepDone = {}
		return model
	}

	func wait(_ what: String = "", until isDone: () -> Bool) async throws {
		for _ in 0..<500 where !isDone() { try await Task.sleep(nanoseconds: 10_000_000) }
		#expect(isDone(), "timed out waiting: \(what)")
	}

	@Test func theEmailThenItsCodeSignsIn() async throws {
		let model = makeModel()
		EmailStub.routes = [
			"auth/email/start": (200, sent), "auth/email/code": (200, exchanged),
			"account/entitlement": (200, try active()),
		]
		model.showEmailSignIn()
		#expect(model.emailStep == .address)
		model.emailAddress = "  Ada@Example.com "
		model.sendSignInEmail()
		try await wait("the email") { model.emailStep == .sent("ada@example.com") }
		#expect(model.error == nil && !model.isSendingEmail)
		// The address is sent trimmed, with this Mac, so the link and code only sign this Mac in.
		#expect(EmailStub.bodies["auth/email/start"]?["email"] == "Ada@Example.com")
		#expect(EmailStub.bodies["auth/email/start"]?["device"] == device)

		model.emailCode = "123 456"
		model.submitEmailCode()
		#expect(model.isFinishingSignIn)
		try await wait("signed in") { !model.isWorking }
		#expect(EmailStub.bodies["auth/email/code"]?["code"] == "123456")
		#expect(EmailStub.bodies["auth/email/code"]?["email"] == "ada@example.com")
		#expect(EmailStub.bodies["auth/email/code"]?["device"] == device)
		#expect(model.manager.isSignedIn && model.manager.accountEmail == "ada@example.com")
		#expect(model.emailStep == nil && model.error == nil && !model.isFinishingSignIn)
		#expect(model.manager.isLicensed && model.justActivated)
		#expect(EmailStub.calls == ["auth/email/start", "auth/email/code", "account/entitlement"])
	}

	@Test func theLinkOpenedOnThisMacSignsInAndLeavesTheEmailStep() async throws {
		let model = makeModel()
		EmailStub.routes = [
			"auth/email/start": (200, sent), "auth/exchange": (200, exchanged),
			"account/entitlement": (200, try active()),
		]
		model.showEmailSignIn()
		model.emailAddress = "ada@example.com"
		model.sendSignInEmail()
		try await wait("the email") { model.emailStep != .address }
		// The email's link comes back as pixelzen://signed-in?code=…, just like Google's.
		model.finishSignIn(code: "code_from_the_email_0123456789abcd")
		try await wait("signed in") { !model.isWorking }
		#expect(model.manager.isSignedIn && model.emailStep == nil && model.error == nil)
	}

	@Test func aWrongCodeSaysSoAndStaysOnTheCode() async throws {
		let model = makeModel()
		EmailStub.routes = [
			"auth/email/start": (200, sent),
			"auth/email/code": (
				400, #"{"error":"bad_code","message":"That code isn't right. Check the email and try again."}"#
			),
		]
		model.showEmailSignIn()
		model.emailAddress = "ada@example.com"
		model.sendSignInEmail()
		try await wait("the email") { model.emailStep != .address }
		model.emailCode = "000000"
		model.submitEmailCode()
		try await wait("refused") { !model.isWorking }
		#expect(model.error == "That code isn't right. Check the email and try again.")
		#expect(model.emailStep == .sent("ada@example.com") && !model.manager.isSignedIn && !model.isFinishingSignIn)
	}

	@Test func aBadAddressOrShortCodeNeverReachesTheServer() async throws {
		let model = makeModel()
		model.showEmailSignIn()
		for bad in ["", "ada", "ada@", "@example.com", "ada@example", "ada @example.com", "ada@example.com."] {
			model.emailAddress = bad
			model.sendSignInEmail()
			#expect(model.error == "That email doesn't look right.", "\(bad)")
		}
		#expect(EmailStub.calls.isEmpty && model.emailStep == .address)
		#expect(LicenseWindowModel.looksLikeEmail("ada.lovelace+zen@mail.example.co.uk"))
	}

	@Test func aCodeMustBeSixDigits() async throws {
		let model = makeModel()
		EmailStub.routes = ["auth/email/start": (200, sent)]
		model.showEmailSignIn()
		model.emailAddress = "ada@example.com"
		model.sendSignInEmail()
		try await wait("the email") { model.emailStep != .address }
		model.emailCode = "12345"
		model.submitEmailCode()
		#expect(model.error == "Type the 6 digits from the email." && !model.isWorking)
		#expect(EmailStub.calls == ["auth/email/start"])
	}

	@Test func tooManyEmailsIsExplained() async throws {
		let model = makeModel()
		EmailStub.routes = [
			"auth/email/start": (
				429, #"{"error":"slow_down","message":"We've sent this address a few sign-in emails already."}"#
			)
		]
		model.showEmailSignIn()
		model.emailAddress = "ada@example.com"
		model.sendSignInEmail()
		try await wait("refused") { !model.isSendingEmail && model.error != nil }
		#expect(model.error == "We've sent this address a few sign-in emails already.")
		#expect(model.emailStep == .address)
	}

	@Test func backAndSignOutLeaveTheEmailSteps() async throws {
		let model = makeModel()
		model.showEmailSignIn()
		model.cancelEmailSignIn()
		#expect(model.emailStep == nil && model.error == nil)
		model.showEmailSignIn()
		model.signOut()
		#expect(model.emailStep == nil)
	}
}
