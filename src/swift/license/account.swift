import AppKit
import AuthenticationServices
import Foundation

/// Accounts: Google or email sign-in. PixelZen is free: every account gets a plan on its first sign-in. pixelzen.app
/// does the Google part (site/src/lib/accounts.js) and hands this Mac a one-time code at pixelzen://signed-in; the code
/// becomes a session, and the session activates this Mac on the account's plan. The plan runs on an internal key, so
/// once this Mac is activated it checks in with the key (LicenseManager.refresh), and works offline the same way.

/// The prompt for a Mac that isn't signed in, shown whenever the talk key, dictation, a shortcut or a typed request is
/// refused. Its button opens the sign-in window.
enum SignInNudge: Equatable, CaseIterable {
	/// Never signed in, signed out, or the plan stopped on this Mac.
	case signIn
	/// Turned off on this Mac, from Settings here or another Mac.
	case deactivated

	/// The card's header (the notch shows it in capitals, like "CLAUDE LIMIT REACHED").
	var label: String {
		switch self {
		case .signIn: return "Free"
		case .deactivated: return "Off on this Mac"
		}
	}

	/// The card's main line.
	var headline: String {
		switch self {
		case .signIn: return "Sign in to use Zen"
		case .deactivated: return "PixelZen is off on this Mac"
		}
	}

	/// Under the main line, dimmer.
	var detail: String {
		switch self {
		case .signIn: return "PixelZen is free. Sign in with Google or your email and Zen is ready."
		case .deactivated: return "Sign in to use Zen here again."
		}
	}

	var button: String {
		switch self {
		case .signIn: return "Sign in"
		case .deactivated: return "Turn on"
		}
	}
}

enum AccountStatus: Equatable {
	/// Activated: the key and token are this Mac's now.
	case active
	/// Signed in, but pixelzen.app didn't activate this Mac (an older server, or something it couldn't do).
	case none
}

extension LicenseAPI {
	struct Exchanged: Decodable {
		struct Account: Decodable {
			let email: String
			let name: String?
		}
		let session: String
		let account: Account
	}

	struct Entitlement: Decodable {
		let status: String
		let key: String?
		let token: String?
	}

	struct EmailSent: Decodable {
		let email: String
		let expiresIn: Int?
	}

	func decode<T: Decodable>(_ type: T.Type, _ endpoint: String, body: [String: Any]) async throws -> T {
		let data = try await send(endpoint, body: body)
		guard let value = try? JSONDecoder().decode(T.self, from: data) else { throw LicenseError.offline }
		return value
	}
}

/// How long the browser sign-in lasts: pixelzen.app keeps a sign-in open for 10 minutes (site/src/lib/accounts.js
/// STATE_TTL) and its code another 10 (CODE_TTL).
extension License {
	static let signInLifetime: TimeInterval = 10 * 60
}

/// Signing in in the browser: Google's page, then back with pixelzen.app's one-time code. `cancel()` ends a run that's
/// still waiting, which then throws "cancelled". GoogleSignIn in the app; tests stand in their own.
@MainActor protocol BrowserSignIn: AnyObject {
	func run(device: String, over window: NSWindow?) async throws -> String
	func cancel()
}

/// The Google sign-in sheet: pixelzen.app's start page in ASWebAuthenticationSession, back at pixelzen://signed-in.
@MainActor final class GoogleSignIn: NSObject, ASWebAuthenticationPresentationContextProviding, BrowserSignIn {
	private var session: ASWebAuthenticationSession?
	private var continuation: CheckedContinuation<String, Error>?
	private weak var anchor: NSWindow?

	nonisolated static func startURL(device: String) -> URL {
		var parts = URLComponents(
			url: License.accountBase.appendingPathComponent("auth/google/start"), resolvingAgainstBaseURL: false)!
		parts.queryItems = [URLQueryItem(name: "device", value: device)]
		return parts.url!
	}

	/// The one-time code from pixelzen://signed-in?code=…, or the reason there isn't one.
	nonisolated static func code(from url: URL) -> Result<String, LicenseError>? {
		guard url.scheme?.lowercased() == "pixelzen", url.host?.lowercased() == "signed-in",
			let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
		else { return nil }
		if let code = items.first(where: { $0.name == "code" })?.value { return .success(code) }
		let reason = items.first(where: { $0.name == "error" })?.value ?? "google"
		return .failure(Self.failure(reason))
	}

	nonisolated static func failure(_ reason: String) -> LicenseError {
		switch reason {
		case "cancelled": return .refused(code: "cancelled", message: "Sign-in was cancelled.")
		case "unverified_email":
			return .refused(code: reason, message: "Your Google account's email isn't verified, so it can't sign in.")
		case "expired": return .refused(code: reason, message: "That sign-in took too long. Try again.")
		default: return .refused(code: reason, message: "Google didn't finish the sign-in. Try again.")
		}
	}

	/// Shows Google's sign-in over `window` and returns the code pixelzen.app hands back.
	func run(device: String, over window: NSWindow?) async throws -> String {
		anchor = window
		return try await withCheckedThrowingContinuation { continuation in
			self.continuation = continuation
			let session = ASWebAuthenticationSession(url: Self.startURL(device: device), callbackURLScheme: "pixelzen")
			{
				url, error in
				let result: Result<String, Error>
				if let url, let code = Self.code(from: url) {
					result = code.mapError { $0 as Error }
				} else if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
					result = .failure(Self.failure("cancelled"))
				} else {
					result = .failure(LicenseError.offline)
				}
				DispatchQueue.main.async { self.finish(result) }
			}
			session.presentationContextProvider = self
			session.prefersEphemeralWebBrowserSession = false  // already signed in to Google: one click
			self.session = session
			if !session.start() { finish(.failure(LicenseError.offline)) }
		}
	}

	/// Stops waiting: the sign-in link expired, the person pressed Cancel, or the code reached the app another way.
	func cancel() {
		session?.cancel()
		finish(.failure(Self.failure("cancelled")))
	}

	/// Resumes the run once, whichever comes first: the browser's answer or a cancel.
	private func finish(_ result: Result<String, Error>) {
		guard let continuation else { return }
		self.continuation = nil
		session = nil
		continuation.resume(with: result)
	}

	nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
		MainActor.assumeIsolated { anchor ?? NSApp.keyWindow ?? NSWindow() }
	}
}

extension LicenseManager {
	var session: String? { store.load("session") }
	/// pixelzen.app/api/, over the same URLSession as the key's calls (tests stub it).
	private var accountAPI: LicenseAPI { LicenseAPI(base: License.accountBase, session: api.session) }
	var isSignedIn: Bool { session != nil }

	/// Signs in with Google (the sheet), then asks what this Mac may do.
	@discardableResult func signIn(over window: NSWindow?, signer: BrowserSignIn? = nil) async throws -> AccountStatus {
		let code = try await (signer ?? GoogleSignIn()).run(device: device, over: window)
		return try await finishSignIn(code: code)
	}

	/// pixelzen://signed-in?code=… : from the sheet, or a browser that opened the link itself.
	@discardableResult func finishSignIn(code: String) async throws -> AccountStatus {
		let exchanged = try await accountAPI.decode(
			LicenseAPI.Exchanged.self, "auth/exchange", body: ["code": code, "device": device])
		return try await adoptSession(exchanged)
	}

	/// Sign in by email, for people without Google: pixelzen.app emails a link (opened on this Mac, it comes back as
	/// pixelzen://signed-in?code=… like Google's) and a 6-digit code to type in here instead (opened on a phone).
	/// Returns the address it went to, as pixelzen.app cleaned it up.
	func startEmailSignIn(email: String) async throws -> String {
		let sent = try await accountAPI.decode(
			LicenseAPI.EmailSent.self, "auth/email/start",
			body: ["email": email.trimmingCharacters(in: .whitespacesAndNewlines), "device": device])
		Log.info(message: "account: sign-in email sent")
		return sent.email
	}

	/// The 6-digit code from that email, typed in on this Mac.
	@discardableResult func finishEmailSignIn(email: String, code: String) async throws -> AccountStatus {
		let exchanged = try await accountAPI.decode(
			LicenseAPI.Exchanged.self, "auth/email/code", body: ["email": email, "code": code, "device": device])
		return try await adoptSession(exchanged)
	}

	/// A new session (Google or email): kept, then what this Mac may do.
	private func adoptSession(_ exchanged: LicenseAPI.Exchanged) async throws -> AccountStatus {
		store.save("session", exchanged.session)
		store.save("accountEmail", exchanged.account.email)
		accountEmail = exchanged.account.email
		Log.info(message: "account: signed in")
		return try await checkEntitlement()
	}

	/// Asks pixelzen.app to activate this Mac on the account's (free) plan. With `move`, takes the slot of the Mac seen
	/// longest ago.
	@discardableResult func checkEntitlement(move: Bool = false) async throws -> AccountStatus {
		guard let session else { return .none }
		let result: LicenseAPI.Entitlement
		do {
			result = try await accountAPI.decode(
				LicenseAPI.Entitlement.self, "account/entitlement",
				body: [
					"session": session, "device": device, "deviceName": LicenseDevice.name,
					"appVersion": UpdateChecker.currentVersion, "move": move,
				])
		} catch LicenseError.refused(let code, let message) where code == "signed_out" {
			signOut()
			throw LicenseError.refused(code: code, message: message)
		} catch LicenseError.refused(let code, let message) where License.checkInLosses.contains(code) {
			noteEnded(code: code)
			throw LicenseError.refused(code: code, message: message)
		}
		guard result.status == "active", let key = result.key, let token = result.token else { return .none }
		guard adopt(key: key, token: token) else {
			throw LicenseError.refused(
				code: "bad_token", message: "pixelzen.app sent a license this app can't read. Update PixelZen.")
		}
		Log.info(message: "account: this Mac runs on the account's license (\(self.token?.plan ?? "?"))")
		return .active
	}

	func signOut() {
		store.delete("session")
		store.delete("accountEmail")
		accountEmail = nil
	}

	/// Which sign-in prompt fits this Mac now.
	var nudge: SignInNudge {
		if wasDeactivatedByUser || store.load("ended") == "removed" { return .deactivated }
		return .signIn
	}

	/// pixelzen.app refused this Mac (`code`: revoked, deactivated): remembers what happened, for the prompt.
	func noteEnded(code: String) {
		store.save("ended", code == "deactivated" ? "removed" : "plan")
	}
}
