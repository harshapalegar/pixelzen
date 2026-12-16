import AppKit
import SwiftUI

/// The way into PixelZen: sign in (Google, or a link and code by email, account.swift). PixelZen is free, so Zen unlocks
/// as soon as the sign-in is done, on this Mac and every other Mac the same account signs in to. A Mac that ran PixelZen
/// before accounts (a key from before 9 Dec 2026) keeps working and is asked to sign in once, which moves it onto the
/// account. Once it's set up, the account lives in Settings → License.
@MainActor final class LicenseWindowController: NSObject, NSWindowDelegate {
	private var window: NSWindow?
	private let model: LicenseWindowModel
	private var manager: LicenseManager { model.manager }
	/// Runs once after a successful activation.
	var onActivated: (() -> Void)?
	/// Closing the window while unlicensed quits: there's nothing PixelZen can do without one.
	var quitsWhenClosedUnlicensed = true

	init(manager: LicenseManager = .shared) {
		model = LicenseWindowModel(manager: manager)
		super.init()
		model.onActivated = { [weak self] in
			self?.onActivated?()
			DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { self?.window?.close() }
		}
		model.onBrowserStepDone = { [weak self] in
			guard let window = self?.window, window.isVisible else { return }
			AppPresence.show(window: window)
		}
	}

	func show() {
		let isFirst = self.window == nil
		let window = self.window ?? makeWindow()
		self.window = window
		model.reset()
		// On a new Mac this is the very first window: Zen flies in from the Dock and it grows out of the notch.
		if isFirst, !manager.isLicensed, !Config.stored().hasCompletedOnboarding {
			WindowArrival.show(window: window)
		} else {
			AppPresence.show(window: window)
		}
	}

	/// `pixelzen://signed-in?code=…` reaching the app itself (a browser finished the sign-in, not the sheet).
	func finishSignIn(code: String) {
		show()
		model.finishSignIn(code: code)
	}

	private func makeWindow() -> NSWindow {
		let window = NSWindow(
			contentRect: NSRect(x: 0, y: 0, width: 460, height: 520),
			styleMask: [.titled, .closable, .fullSizeContentView],
			backing: .buffered, defer: false)
		window.titlebarAppearsTransparent = true
		window.titleVisibility = .hidden
		window.isMovableByWindowBackground = true
		window.backgroundColor = NSColor(ZenColor.window)
		window.isReleasedWhenClosed = false
		window.delegate = self
		window.contentView = NSHostingView(rootView: LicenseView(model: model))
		window.center()
		model.window = window
		return window
	}

	func windowWillClose(_ notification: Notification) {
		AppPresence.windowClosed()
		if quitsWhenClosedUnlicensed, !model.manager.isLicensed { NSApp.terminate(nil) }
	}
}

@MainActor final class LicenseWindowModel: ObservableObject {
	let manager: LicenseManager
	@Published var isWorking = false
	@Published var error: String?
	/// Every Mac on the plan is in use: they're listed, with "Move it to this Mac".
	@Published var otherMacs: [LicensedMac] = []
	@Published var justActivated = false
	/// Google's page is open in the browser, since then. The window counts down to when pixelzen.app's sign-in link
	/// expires, and gives up at that point.
	@Published private(set) var signInStartedAt: Date?
	/// The browser handed back its code: trading it for a session and seeing what the account can do.
	@Published private(set) var isFinishingSignIn = false
	/// Signing in by email (no Google): typing the address, then waiting for the link to be opened on this Mac, or
	/// its 6-digit code to be typed here.
	enum EmailStep: Equatable {
		case address
		case sent(String)
	}
	@Published private(set) var emailStep: EmailStep?
	@Published var emailAddress = ""
	@Published var emailCode = ""
	@Published private(set) var isSendingEmail = false
	/// How long the browser sign-in may take (License.signInLifetime; tests shorten it).
	var signInLifetime = License.signInLifetime
	var makeSigner: () -> BrowserSignIn = { GoogleSignIn() }
	var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
	/// The browser step is over (signed in, or Zen unlocked): the window comes back to the front.
	var onBrowserStepDone: (() -> Void)?
	private var signer: BrowserSignIn?
	private var signInClock: Task<Void, Never>?
	private var didSignInExpire = false
	/// A code that reached the app another way (a browser opened pixelzen://signed-in itself) while the sheet waited.
	private var arrivedCode: String?
	static let signInExpiredMessage =
		"The sign-in link expired after 10 minutes. Press Continue with Google to try again, or sign in with your email."
	/// The sheet Google's sign-in shows over.
	weak var window: NSWindow?
	var onActivated: (() -> Void)?

	init(manager: LicenseManager) {
		self.manager = manager
	}

	/// This Mac runs on a plan of the account it's signed in to: what the window is for.
	var hasPlan: Bool { manager.isLicensed && manager.isSignedIn }

	/// A Mac that ran PixelZen before Google sign-in: it works, and signing in once moves it onto the account.
	var needsAccount: Bool { manager.isLicensed && !manager.isSignedIn }

	func reset() {
		error = nil
		otherMacs = []
		justActivated = false
		// Signed in already, but this Mac isn't on the plan (turned off here, or setting up failed): try again now.
		if manager.isSignedIn, !manager.isLicensed { refreshAccount() }
	}

	// MARK: Signing in

	/// "Continue with Google": Google's page opens in the browser while the window waits, counting down to when the
	/// sign-in link expires. Then the code is traded for a session, and the window comes back with what's next.
	func signIn() {
		guard !isWorking else { return }
		isWorking = true
		error = nil
		let signer = makeSigner()
		self.signer = signer
		didSignInExpire = false
		arrivedCode = nil
		signInStartedAt = Date()
		signInClock?.cancel()
		let lifetime = signInLifetime
		signInClock = Task { [weak self] in
			try? await Task.sleep(nanoseconds: UInt64(lifetime * 1_000_000_000))
			guard !Task.isCancelled, let self, self.signer === signer else { return }
			self.didSignInExpire = true
			signer.cancel()
		}
		Task {
			var code: String?
			do {
				code = try await signer.run(device: manager.device, over: window)
			} catch LicenseError.refused(let reason, _) where reason == "cancelled" {
				// Cancel pressed: nothing to say. The link ran out, or the code came in another way: say so, or use it.
				code = arrivedCode
				if code == nil, didSignInExpire { error = Self.signInExpiredMessage }
			} catch {
				show(error)
			}
			signInClock?.cancel()
			signInClock = nil
			self.signer = nil
			arrivedCode = nil
			signInStartedAt = nil
			if let code {
				await exchange(code)
			} else {
				isWorking = false
			}
		}
	}

	/// Stops waiting for Google (the Cancel link).
	func cancelSignIn() { signer?.cancel() }

	// MARK: Signing in by email

	/// "Sign in with your email": the address field.
	func showEmailSignIn() {
		error = nil
		emailCode = ""
		emailStep = .address
	}

	/// Back to Google from the email steps.
	func cancelEmailSignIn() {
		error = nil
		emailCode = ""
		emailStep = nil
	}

	/// Sends the link (and code) to the address typed. Sending again gives a new link and code; the old ones stop
	/// mattering once either works.
	func sendSignInEmail() {
		guard !isSendingEmail, !isWorking else { return }
		let address = emailAddress.trimmingCharacters(in: .whitespacesAndNewlines)
		guard Self.looksLikeEmail(address) else {
			error = "That email doesn't look right."
			return
		}
		isSendingEmail = true
		error = nil
		Task {
			defer { isSendingEmail = false }
			do {
				let sentTo = try await manager.startEmailSignIn(email: address)
				emailCode = ""
				emailStep = .sent(sentTo)
			} catch {
				show(error)
			}
		}
	}

	/// The 6-digit code from the email, typed here (the email was opened on a phone, say).
	func submitEmailCode() {
		guard case .sent(let address) = emailStep, !isWorking else { return }
		let digits = emailCode.filter(\.isASCII).filter(\.isNumber)
		guard digits.count == 6 else {
			error = "Type the 6 digits from the email."
			return
		}
		isWorking = true
		error = nil
		isFinishingSignIn = true
		Task {
			do {
				let status = try await manager.finishEmailSignIn(email: address, code: digits)
				emailStep = nil
				apply(status)
			} catch {
				if manager.isSignedIn { emailStep = nil }
				show(error)
			}
			isFinishingSignIn = false
			isWorking = false
		}
	}

	nonisolated static func looksLikeEmail(_ text: String) -> Bool {
		let parts = text.split(separator: "@", omittingEmptySubsequences: false)
		return parts.count == 2 && !parts[0].isEmpty && parts[1].contains(".") && !parts[1].hasPrefix(".")
			&& !parts[1].hasSuffix(".") && !text.contains(where: \.isWhitespace) && text.count <= 254
	}

	/// `pixelzen://signed-in?code=…` reached the app itself. With the sheet still waiting, it takes over from it.
	func finishSignIn(code: String) {
		if let signer {
			arrivedCode = code
			signer.cancel()
			return
		}
		guard !isWorking else { return }
		isWorking = true
		error = nil
		isFinishingSignIn = true  // "Signing you in" from the first frame
		Task { await exchange(code) }
	}

	/// The code from the browser (Google, or the email's link), for a session; then Zen unlocks on the account's plan.
	private func exchange(_ code: String) async {
		isFinishingSignIn = true
		onBrowserStepDone?()
		do {
			let status = try await manager.finishSignIn(code: code)
			emailStep = nil  // the email's link, opened on this Mac, lands here too
			apply(status)
		} catch {
			// Signed in, but this Mac isn't set up yet: the window offers to try again.
			if manager.isSignedIn { emailStep = nil }
			show(error)
		}
		isFinishingSignIn = false
		isWorking = false
	}

	func signOut() {
		manager.signOut()
		emailStep = nil
		emailCode = ""
		error = nil
	}

	/// Signed in, this Mac not set up: asks pixelzen.app again (the "Set up" button, and when the window opens).
	func refreshAccount() {
		guard !isWorking else { return }
		isWorking = true
		error = nil
		Task {
			defer { isWorking = false }
			do { apply(try await manager.checkEntitlement()) } catch { show(error) }
		}
	}

	private func apply(_ status: AccountStatus) {
		switch status {
		case .active:
			didActivate()
		case .none:
			// pixelzen.app gives every account a plan, so this is a hiccup on its side: the window offers to try again.
			error = Self.notSetUpMessage
		}
	}

	private func show(_ failure: Error) {
		if case LicenseError.limitReached(let message, let macs) = failure {
			error = message
			otherMacs = macs
		} else {
			error = (failure as? LicenseError)?.message ?? LicenseError.offline.message
		}
	}

	// MARK: Every Mac in use

	/// "Move it to this Mac": the account's plan leaves the Mac seen longest ago and starts here.
	func moveHere() {
		guard !isWorking else { return }
		isWorking = true
		error = nil
		Task {
			defer { isWorking = false }
			do {
				if case .active = try await manager.checkEntitlement(move: true) {
					otherMacs = []
					didActivate()
				}
			} catch {
				show(error)
			}
		}
	}

	/// Previews only (LicensePreview): the sign-in as it looks partway through.
	func previewBrowserStep(signInStarted: Date? = nil, finishing: Bool = false) {
		signInStartedAt = signInStarted
		isFinishingSignIn = finishing
	}

	static let notSetUpMessage = "PixelZen couldn't set up this Mac just now. Try again in a moment."

	private func didActivate() {
		justActivated = true
		onBrowserStepDone?()  // unlocked while the browser had the screen: "Zen is yours" shows in front
		onActivated?()
	}
}

struct LicenseView: View {
	@ObservedObject var model: LicenseWindowModel
	@ObservedObject private var manager: LicenseManager

	init(model: LicenseWindowModel) {
		self.model = model
		manager = model.manager
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 0) {
			if isDone {
				HStack {
					Spacer()
					ZenMascotView(mood: .happy).frame(width: 110, height: 110)
					Spacer()
				}
				.padding(.top, 34)
			} else {
				// The first thing a new Mac sees: Zen acting out what it does, while the plan sorts itself out.
				ZenStage(talkKey: "⌥", height: 210)
			}
			Group {
				if isDone {
					done
				} else if model.signInStartedAt != nil || model.isFinishingSignIn {
					signInWaiting
				} else if !model.otherMacs.isEmpty {
					macsInUse
				} else if model.emailStep != nil, !manager.isSignedIn {
					emailSignIn
				} else if manager.isSignedIn {
					notSetUp
				} else {
					welcome
				}
			}
			.padding(.horizontal, 32)
		}
		.padding(.bottom, 28)
		.frame(width: 460)
		.background(ZenColor.window)
		.animation(.spring(response: 0.4, dampingFraction: 0.8), value: model.otherMacs)
		.animation(.spring(response: 0.4, dampingFraction: 0.8), value: model.justActivated)
		.animation(.spring(response: 0.4, dampingFraction: 0.8), value: model.signInStartedAt)
		.animation(.spring(response: 0.4, dampingFraction: 0.8), value: model.isFinishingSignIn)
		.animation(.spring(response: 0.4, dampingFraction: 0.8), value: model.emailStep)
	}

	/// Unlocked just now, or set up already with nothing under way.
	private var isDone: Bool {
		model.justActivated || (model.hasPlan && !model.isWorking && model.error == nil && model.otherMacs.isEmpty)
	}

	/// Every Mac on the plan is in use: which they are, and moving here.
	private var macsInUse: some View {
		VStack(alignment: .leading, spacing: 14) {
			TypedPixelText(text: "Every Mac in use", size: 34)
			if let error = model.error { FinePrint(error, size: 12, color: ZenColor.amber) }
			VStack(alignment: .leading, spacing: 6) {
				ForEach(model.otherMacs) { mac in
					HStack {
						PixelText(mac.name, size: 18, isUppercased: false)
						Spacer()
						FinePrint(lastSeen(mac.lastSeenAt), size: 11)
					}
					.padding(.horizontal, 12)
					.frame(height: 34)
					.background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(ZenColor.recess))
				}
			}
			Button(model.isWorking ? "Moving..." : "Move it to this Mac") { model.moveHere() }
				.buttonStyle(.zen(.primary, wide: true))
				.disabled(model.isWorking)
			FinePrint("The Mac seen longest ago is signed out of PixelZen.", size: 11)
			HStack(spacing: 18) {
				textLink("Not you? Sign out") { model.signOut() }
				Spacer()
			}
			.padding(.top, 2)
		}
		.padding(.top, 4)
	}

	// MARK: Accounts

	/// Not signed in: a new Mac signs in and Zen is ready; a Mac from before accounts moves onto its account.
	private var welcome: some View {
		VStack(alignment: .leading, spacing: 14) {
			TypedPixelText(text: model.needsAccount ? "Sign in to keep Zen" : "Meet Zen", size: 34)
			FinePrint(
				model.needsAccount
					? "PixelZen now runs on your account. Sign in with the email your plan is under: nothing changes, and your other Macs sign in the same way."
					: "PixelZen is free. Sign in with Google or your email and Zen is ready to talk.",
				size: 13, color: ZenColor.dialDim)
			Button {
				model.signIn()
			} label: {
				if model.isWorking {
					ProgressView().controlSize(.small)
				} else {
					Label("Continue with Google", systemImage: "person.crop.circle")
				}
			}
			.buttonStyle(.zen(.primary, wide: true))
			.disabled(model.isWorking)
			HStack(spacing: 18) {
				textLink("No Google? Sign in with your email") { model.showEmailSignIn() }
				Spacer()
			}
			FinePrint(
				"PixelZen only learns your name and email. What you say to Zen stays on this Mac.", size: 11)
			if let error = model.error { FinePrint(error, size: 12, color: ZenColor.warn) }
		}
		.padding(.top, 4)
	}

	/// Signing in by email: the address, then "check your email" (open the link on this Mac, or type its code here).
	private var emailSignIn: some View {
		VStack(alignment: .leading, spacing: 14) {
			if case .sent(let address) = model.emailStep {
				TypedPixelText(text: "Check your email", size: 34)
				FinePrint(
					"We sent a sign-in link to \(address). Open it on this Mac and Zen carries on by itself, or type the 6-digit code from the email here.",
					size: 13, color: ZenColor.dialDim)
				HStack(spacing: 10) {
					TextField("123 456", text: $model.emailCode)
						.textFieldStyle(.plain)
						.font(ZenFont.pixel(22))
						.foregroundStyle(ZenColor.dial)
						.padding(.horizontal, 12)
						.frame(height: 42)
						.background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ZenColor.recess))
						.overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(ZenColor.recessLine))
						.onSubmit { model.submitEmailCode() }
					Button {
						model.submitEmailCode()
					} label: {
						if model.isWorking {
							ProgressView().controlSize(.small)
						} else {
							Text("Sign in")
						}
					}
					.buttonStyle(.zen(.primary))
					.disabled(model.isWorking)
				}
				FinePrint("The link and code work for 15 minutes. Nothing there? Check spam.", size: 11)
				if let error = model.error { FinePrint(error, size: 12, color: ZenColor.warn) }
				HStack(spacing: 18) {
					textLink(model.isSendingEmail ? "Sending…" : "Send it again") { model.sendSignInEmail() }
					textLink("Use another email") { model.showEmailSignIn() }
					Spacer()
					textLink("Back") { model.cancelEmailSignIn() }
				}
				.padding(.top, 2)
			} else {
				TypedPixelText(text: "Sign in by email", size: 34)
				FinePrint(
					"No Google account needed. We'll email you a sign-in link and a code. "
						+ (model.needsAccount
							? "Use the email your plan is under." : "Zen is ready once you're in."),
					size: 13, color: ZenColor.dialDim)
				TextField("you@example.com", text: $model.emailAddress)
					.textFieldStyle(.plain)
					.font(ZenFont.ui(15))
					.foregroundStyle(ZenColor.dial)
					.textContentType(.emailAddress)
					.padding(.horizontal, 12)
					.frame(height: 42)
					.background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ZenColor.recess))
					.overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(ZenColor.recessLine))
					.onSubmit { model.sendSignInEmail() }
				Button {
					model.sendSignInEmail()
				} label: {
					if model.isSendingEmail {
						ProgressView().controlSize(.small)
					} else {
						Text("Email me a sign-in link")
					}
				}
				.buttonStyle(.zen(.primary, wide: true))
				.disabled(model.isSendingEmail)
				FinePrint("PixelZen only learns your email. What you say to Zen stays on this Mac.", size: 11)
				if let error = model.error { FinePrint(error, size: 12, color: ZenColor.warn) }
				HStack(spacing: 18) {
					textLink("Back to Google sign-in") { model.cancelEmailSignIn() }
					Spacer()
				}
				.padding(.top, 2)
			}
		}
		.padding(.top, 4)
	}

	/// Signed in, but this Mac isn't set up (pixelzen.app had a hiccup, or it was turned off here): try again.
	private var notSetUp: some View {
		VStack(alignment: .leading, spacing: 12) {
			TypedPixelText(text: "Almost there", size: 34)
			if let email = manager.accountEmail {
				FinePrint("Signed in as \(email)", size: 12, color: ZenColor.dialDim)
			}
			Button {
				model.refreshAccount()
			} label: {
				if model.isWorking {
					ProgressView().controlSize(.small)
				} else {
					Text("Set up Zen on this Mac")
				}
			}
			.buttonStyle(.zen(.primary, wide: true))
			.disabled(model.isWorking)
			if let error = model.error { FinePrint(error, size: 12, color: ZenColor.warn) }
			HStack(spacing: 18) {
				textLink("Not you? Sign out") { model.signOut() }
				Spacer()
			}
			.padding(.top, 2)
		}
		.padding(.top, 4)
	}

	/// "Continue with Google" pressed: Google's page is open in the browser, then the code is being traded (an email
	/// code lands on "Signing you in" too).
	private var signInWaiting: some View {
		VStack(alignment: .leading, spacing: 14) {
			TypedPixelText(text: model.isFinishingSignIn ? "Signing you in" : "Over to Google", size: 34)
			HStack(alignment: .top, spacing: 10) {
				ProgressView().controlSize(.small)
				FinePrint(
					model.isFinishingSignIn
						? "Setting up your account…"
						: "Finish signing in in your browser. Zen carries on the moment you're done.",
					size: 13, color: ZenColor.dialDim)
			}
			if let started = model.signInStartedAt, !model.isFinishingSignIn {
				LinkClock(started: started, lifetime: model.signInLifetime, label: "Sign-in link expires in")
				HStack(spacing: 18) {
					textLink("Cancel") { model.cancelSignIn() }
					Spacer()
				}
				.padding(.top, 2)
			}
		}
		.padding(.top, 4)
	}

	private var done: some View {
		VStack(alignment: .leading, spacing: 10) {
			PixelText("Zen is yours", size: 34)
			FinePrint(doneMessage, size: 13, color: ZenColor.dialDim)
		}
		.padding(.top, 18)
	}

	private var doneMessage: String {
		"You're signed in and PixelZen is ready on this Mac. Let's set Zen up."
	}

	private func textLink(_ title: String, action: @escaping () -> Void) -> some View {
		Button(title, action: action)
			.buttonStyle(.plain)
			.font(ZenFont.ui(12))
			.foregroundStyle(ZenColor.dialDim)
			.underline()
	}

	private func lastSeen(_ unix: TimeInterval) -> String {
		let days = Int((Date().timeIntervalSince1970 - unix) / 86400)
		return days <= 0 ? "Seen today" : days == 1 ? "Seen yesterday" : "Seen \(days) days ago"
	}
}

/// A browser step's countdown: a bar that drains and "<label> 9:41", ticking every second until the link runs out.
struct LinkClock: View {
	let started: Date
	let lifetime: TimeInterval
	let label: String

	var body: some View {
		TimelineView(.periodic(from: started, by: 1)) { context in
			let left = Self.remaining(started: started, lifetime: lifetime, now: context.date)
			VStack(alignment: .leading, spacing: 6) {
				GeometryReader { geometry in
					ZStack(alignment: .leading) {
						Capsule().fill(ZenColor.recess)
						Capsule()
							.fill(left < 60 ? ZenColor.amber : ZenColor.sky.opacity(0.8))
							.frame(width: geometry.size.width * CGFloat(lifetime > 0 ? left / lifetime : 0))
							.animation(.linear(duration: 1), value: left)
					}
				}
				.frame(height: 4)
				FinePrint("\(label) \(Self.format(left))", size: 11, color: left < 60 ? ZenColor.amber : ZenColor.faint)
			}
		}
	}

	/// Seconds left, never below zero.
	static func remaining(started: Date, lifetime: TimeInterval, now: Date) -> TimeInterval {
		max(0, lifetime - now.timeIntervalSince(started))
	}

	/// "10:00", "0:59", "0:00": whole seconds rounded up, so it never shows 0:00 while time is left.
	static func format(_ seconds: TimeInterval) -> String {
		let whole = Int(max(0, seconds).rounded(.up))
		return "\(whole / 60):" + String(format: "%02d", whole % 60)
	}
}
