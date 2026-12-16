import AppKit
import CryptoKit
import Foundation
import Testing

@testable import PixelZen

/// The license window's browser steps: "Continue with Google" waits for the sign-in (with its countdown, Cancel, and
/// the link running out), then the window comes back to the front and Zen unlocks: PixelZen is free, so every
/// account gets this Mac set up straight away.

/// Answers each pixelzen.app call by its endpoint, so the window model runs without a network.
private final class StepStub: URLProtocol, @unchecked Sendable {
	/// Written on URL loading threads and read by the tests: always under the lock.
	private static let lock = NSLock()
	nonisolated(unsafe) private static var _routes: [String: (Int, String)] = [:]
	nonisolated(unsafe) private static var _delay: TimeInterval = 0
	nonisolated(unsafe) private static var _calls: [String] = []
	static var routes: [String: (Int, String)] {
		get { lock.withLock { _routes } }
		set { lock.withLock { _routes = newValue } }
	}
	static var delay: TimeInterval {
		get { lock.withLock { _delay } }
		set { lock.withLock { _delay = newValue } }
	}
	static var calls: [String] { lock.withLock { _calls } }
	override class func canInit(with request: URLRequest) -> Bool { true }
	override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
	override func startLoading() {
		let path = request.url!.path
		let (endpoint, delay) = Self.lock.withLock {
			let endpoint = Self._routes.keys.first { path.hasSuffix($0) } ?? path
			Self._calls.append(endpoint)
			return (endpoint, Self._delay)
		}
		if delay > 0 { Thread.sleep(forTimeInterval: delay) }
		let (status, body) = Self.routes[endpoint] ?? (500, "{}")
		let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
		client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
		client?.urlProtocol(self, didLoad: Data(body.utf8))
		client?.urlProtocolDidFinishLoading(self)
	}
	override func stopLoading() {}

	static var session: URLSession {
		let config = URLSessionConfiguration.ephemeral
		config.protocolClasses = [StepStub.self]
		return URLSession(configuration: config)
	}

	static func reset() {
		lock.withLock {
			_routes = [:]
			_delay = 0
			_calls = []
		}
	}
}

/// Stands in for Google's sheet: waits until the test answers, or until cancelled.
@MainActor private final class FakeSignIn: BrowserSignIn {
	private var continuation: CheckedContinuation<String, Error>?
	private(set) var runs = 0
	private(set) var cancels = 0
	var isWaiting: Bool { continuation != nil }

	func run(device: String, over window: NSWindow?) async throws -> String {
		runs += 1
		return try await withCheckedThrowingContinuation { continuation = $0 }
	}

	func cancel() {
		cancels += 1
		continuation?.resume(throwing: GoogleSignIn.failure("cancelled"))
		continuation = nil
	}

	func answer(_ code: String) {
		continuation?.resume(returning: code)
		continuation = nil
	}
}

private let exchanged = #"{"session":"sess_1","account":{"email":"ada@example.com","name":"Ada"}}"#
private let notSetUp = #"{"status":"none"}"#

@Suite("Browser steps", .serialized) @MainActor struct BrowserStepTests {
	let device = LicenseDevice.hash(uuid: "STEPS-UUID")
	let key = Curve25519.Signing.PrivateKey()

	/// A token for this Mac, signed the way pixelzen.app signs them.
	func token() throws -> String {
		let now = Date().timeIntervalSince1970
		let payload: [String: Any] = [
			"v": 1, "lic": "lic_1", "plan": "solo", "email": "ada@example.com", "dev": device,
			"upd": now + 365 * 86400, "iat": now, "exp": now + 86400,
		]
		func b64(_ data: Data) -> String {
			data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
				.replacingOccurrences(of: "=", with: "")
		}
		let body = b64(try JSONSerialization.data(withJSONObject: payload))
		return "\(body).\(b64(try key.signature(for: Data(body.utf8))))"
	}

	func active() throws -> String {
		#"{"status":"active","key":"PZ-ABCDE-FGHJK-MNPQR-STVWX","token":"\#(try token())"}"#
	}

	/// A window model on a fresh manager, with Google's sheet and the browser stood in for.
	fileprivate func makeModel(signedIn: Bool = false) -> (LicenseWindowModel, FakeSignIn, Recorder) {
		StepStub.reset()
		let store = LicenseStore.memory()
		if signedIn {
			store.save("session", "sess_1")
			store.save("accountEmail", "ada@example.com")
		}
		let manager = LicenseManager(
			publicKey: key.publicKey, device: device, api: LicenseAPI(session: StepStub.session), store: store,
			migratesFromKeychain: false)
		let model = LicenseWindowModel(manager: manager)
		let signer = FakeSignIn()
		let recorder = Recorder()
		model.makeSigner = { signer }
		model.openURL = { recorder.opened.append($0) }
		model.onBrowserStepDone = { recorder.front += 1 }
		return (model, signer, recorder)
	}

	@MainActor final class Recorder {
		var opened: [URL] = []
		var front = 0
	}

	func wait(_ what: String = "", until isDone: () -> Bool) async throws {
		for _ in 0..<500 where !isDone() { try await Task.sleep(nanoseconds: 10_000_000) }
		#expect(isDone(), "timed out waiting: \(what)")
	}

	// MARK: Continue with Google

	@Test func signingInWaitsForGoogleThenUnlocks() async throws {
		let (model, signer, recorder) = makeModel()
		StepStub.routes = ["auth/exchange": (200, exchanged), "account/entitlement": (200, try active())]
		model.signIn()
		try await wait("the sheet") { signer.isWaiting }
		// Waiting on Google: the countdown runs from now, nothing is being traded yet, a second press does nothing.
		let started = try #require(model.signInStartedAt)
		#expect(abs(started.timeIntervalSinceNow) < 2)
		#expect(model.isWorking && !model.isFinishingSignIn)
		model.signIn()
		#expect(signer.runs == 1)

		signer.answer("code_from_google_0123456789abcdef")
		try await wait("signed in") { !model.isWorking }
		#expect(model.signInStartedAt == nil && !model.isFinishingSignIn)
		#expect(model.manager.isSignedIn && model.manager.accountEmail == "ada@example.com")
		#expect(model.error == nil)
		#expect(StepStub.calls == ["auth/exchange", "account/entitlement"])
		#expect(recorder.front >= 1)  // back from the browser
		#expect(model.manager.isLicensed && model.justActivated)
	}

	/// pixelzen.app gives every account a plan, so "none" is a hiccup on its side: the window says so and Set up
	/// tries again.
	@Test func anAccountTheServerHasntSetUpYetCanTryAgain() async throws {
		let (model, signer, _) = makeModel()
		StepStub.routes = ["auth/exchange": (200, exchanged), "account/entitlement": (200, notSetUp)]
		model.signIn()
		try await wait("the sheet") { signer.isWaiting }
		signer.answer("code_from_google_0123456789abcdef")
		try await wait("signed in") { !model.isWorking }
		#expect(model.manager.isSignedIn && !model.manager.isLicensed)
		#expect(model.error == LicenseWindowModel.notSetUpMessage)

		StepStub.routes = ["account/entitlement": (200, try active())]
		model.refreshAccount()
		try await wait("unlocked") { model.justActivated }
		#expect(model.manager.isLicensed && model.error == nil)
	}

	@Test func theSignInLinkRunsOutAndSaysSo() async throws {
		let (model, signer, _) = makeModel()
		model.signInLifetime = 0.2
		model.signIn()
		try await wait("the link to run out") { !model.isWorking }
		#expect(signer.cancels == 1)
		#expect(model.error == LicenseWindowModel.signInExpiredMessage)
		#expect(model.signInStartedAt == nil && !model.isFinishingSignIn)
		#expect(!model.manager.isSignedIn && StepStub.calls.isEmpty)
		// Trying again starts a fresh countdown and clears the message.
		model.signInLifetime = 60
		model.signIn()
		try await wait("the second sheet") { signer.isWaiting }
		#expect(model.error == nil && model.signInStartedAt != nil && signer.runs == 2)
		model.cancelSignIn()
		try await wait { !model.isWorking }
	}

	@Test func cancelEndsTheWaitQuietly() async throws {
		let (model, signer, recorder) = makeModel()
		model.signIn()
		try await wait("the sheet") { signer.isWaiting }
		model.cancelSignIn()
		try await wait("cancelled") { !model.isWorking }
		#expect(model.error == nil && model.signInStartedAt == nil)
		#expect(!model.manager.isSignedIn && StepStub.calls.isEmpty && recorder.front == 0)
		// The countdown that was running doesn't fire later on a sheet that's gone.
		try await Task.sleep(nanoseconds: 50_000_000)
		#expect(signer.cancels == 1)
	}

	@Test func aCodeThatReachesTheAppAnotherWayTakesOverFromTheSheet() async throws {
		let (model, signer, _) = makeModel()
		StepStub.routes = ["auth/exchange": (200, exchanged), "account/entitlement": (200, try active())]
		model.signIn()
		try await wait("the sheet") { signer.isWaiting }
		model.finishSignIn(code: "code_from_the_browser_0123456789ab")
		try await wait("signed in") { !model.isWorking }
		#expect(signer.cancels == 1)
		#expect(model.manager.isSignedIn && model.error == nil)
		#expect(StepStub.calls == ["auth/exchange", "account/entitlement"])
	}

	@Test func aCodeWithNoSheetOpenSignsInToo() async throws {
		let (model, signer, recorder) = makeModel()
		StepStub.routes = ["auth/exchange": (200, exchanged), "account/entitlement": (200, try active())]
		model.finishSignIn(code: "code_from_the_browser_0123456789ab")
		#expect(model.isFinishingSignIn)  // "Signing you in" right away
		try await wait("signed in") { !model.isWorking }
		#expect(model.manager.isSignedIn && !model.isFinishingSignIn && signer.runs == 0 && recorder.front >= 1)
	}

	@Test func anExpiredCodeIsExplained() async throws {
		let (model, signer, _) = makeModel()
		StepStub.routes = [
			"auth/exchange": (410, #"{"error":"expired","message":"This sign-in has expired. Sign in again."}"#)
		]
		model.signIn()
		try await wait("the sheet") { signer.isWaiting }
		signer.answer("code_that_is_too_old_0123456789abcd")
		try await wait("refused") { !model.isWorking }
		#expect(model.error == "This sign-in has expired. Sign in again.")
		#expect(!model.manager.isSignedIn && model.signInStartedAt == nil && !model.isFinishingSignIn)
	}

	@Test func signingInToAnAccountWithALicenseUnlocksStraightAway() async throws {
		let (model, signer, recorder) = makeModel()
		StepStub.routes = ["auth/exchange": (200, exchanged), "account/entitlement": (200, try active())]
		model.signIn()
		try await wait("the sheet") { signer.isWaiting }
		signer.answer("code_from_google_0123456789abcdef")
		try await wait("unlocked") { model.justActivated }
		#expect(model.manager.isLicensed && recorder.front >= 1)
	}

	/// Signed in, but the license pixelzen.app sent can't be read: Zen stays locked and the window says why.
	@Test func aLicenseThatCantBeReadIsExplained() async throws {
		let (model, signer, _) = makeModel()
		let foreign = Curve25519.Signing.PrivateKey()
		let body =
			#"{"v":1,"lic":"l","plan":"solo","email":"a@b.c","dev":"\#(device)","upd":9999999999,"iat":1,"exp":9999999999}"#
		let b64 = Data(body.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
			.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
		let signature = try foreign.signature(for: Data(b64.utf8)).base64EncodedString()
			.replacingOccurrences(of: "=", with: "").replacingOccurrences(of: "+", with: "-")
			.replacingOccurrences(of: "/", with: "_")
		StepStub.routes = [
			"auth/exchange": (200, exchanged),
			"account/entitlement": (
				200, #"{"status":"active","key":"PZ-ABCDE-FGHJK-MNPQR-STVWX","token":"\#(b64).\#(signature)"}"#
			),
		]
		model.signIn()
		try await wait("the sheet") { signer.isWaiting }
		signer.answer("code_from_google_0123456789abcdef")
		try await wait("refused") { !model.isWorking }
		#expect(model.manager.isSignedIn && !model.manager.isLicensed)
		#expect(model.error?.contains("can't read") == true)
	}

	/// Reopening the window on a signed-in Mac that isn't set up (turned off here, say) tries again by itself.
	@Test func reopeningTheWindowSetsUpASignedInMac() async throws {
		let (model, _, _) = makeModel(signedIn: true)
		StepStub.routes = ["account/entitlement": (200, try active())]
		model.reset()
		try await wait("unlocked") { model.justActivated }
		#expect(model.manager.isLicensed && StepStub.calls == ["account/entitlement"])
	}

	@Test func signingOutForgetsTheAccount() async throws {
		let (model, _, _) = makeModel(signedIn: true)
		model.signOut()
		#expect(!model.manager.isSignedIn && model.error == nil)
	}

	// MARK: The countdown

	@Test func theCountdownReadsMinutesAndSeconds() {
		#expect(LinkClock.format(600) == "10:00")
		#expect(LinkClock.format(599.2) == "10:00")
		#expect(LinkClock.format(61) == "1:01")
		#expect(LinkClock.format(59.5) == "1:00")
		#expect(LinkClock.format(0.3) == "0:01")
		#expect(LinkClock.format(0) == "0:00")
		#expect(LinkClock.format(-12) == "0:00")
		let start = Date(timeIntervalSince1970: 1000)
		#expect(LinkClock.remaining(started: start, lifetime: 600, now: start) == 600)
		#expect(LinkClock.remaining(started: start, lifetime: 600, now: start.addingTimeInterval(590)) == 10)
		#expect(LinkClock.remaining(started: start, lifetime: 600, now: start.addingTimeInterval(9999)) == 0)
	}

	/// The window's sign-in countdown is pixelzen.app's: a link the server still honors never shows as expired, and
	/// one it has dropped never shows as live.
	@Test func theSignInLifetimeMatchesTheServer() throws {
		let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
			.deletingLastPathComponent()
		let source = try String(contentsOf: root.appendingPathComponent("site/src/lib/accounts.js"), encoding: .utf8)
		func seconds(_ name: String) -> Double? {
			guard let line = source.split(separator: "\n").first(where: { $0.hasPrefix("const \(name) = ") }),
				let value = line.split(separator: "=")[1].split(separator: ";").first
			else { return nil }
			return Double(value.trimmingCharacters(in: .whitespaces))
		}
		#expect(seconds("STATE_TTL") == License.signInLifetime)
		#expect(seconds("CODE_TTL") == License.signInLifetime)
	}

	@Test func cancellingARealSheetThatNeverStartedIsHarmless() {
		let signer = GoogleSignIn()
		signer.cancel()
		signer.cancel()
	}
}
