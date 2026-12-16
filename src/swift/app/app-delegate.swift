import AVFoundation
import AppKit
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
	/// Everything that exists once the app has launched.
	private struct Session {
		let statusItem: NSStatusItem
		let controller: Controller
		/// The one Zen window: threads, Settings and the license.
		let window: ZenWindowController
		let onboarding: OnboardingWindowController
		/// The first run's try-it steps, replayed from Settings → General (SHOW-ME-PLAN §11).
		let firstRun: FirstRunWindowController
		let icon: MenuBarIcon
		/// The notch at rest (peek, live activity) and the expanded island.
		let island: NotchIsland
		let pet: DesktopPet
	}

	private var session: Session?
	/// Registered once the assistant starts (after setup), re-registered when Settings changes them.
	private lazy var shortcuts = GlobalShortcuts { [weak self] action in self?.shortcutPressed(action: action) }
	/// Why the assistant hasn't started yet (or that it has).
	private var readiness = Readiness.checking

	private enum Readiness {
		/// Checking Claude Code at launch.
		case checking
		/// First-run setup isn't finished.
		case setupUnfinished
		/// Setup was done once, but Claude Code is now missing or signed out.
		case claudeCodeNotReady
		case started
	}
	private var isMenuOpen = false
	private let updates = UpdateChecker.shared
	private let license = LicenseManager.shared
	private lazy var licenseWindow = LicenseWindowController(manager: license)
	/// Report a problem (FOUNDATION-PLAN §8).
	@MainActor private lazy var reportWindow: ReportWindowController = {
		let controller = ReportWindowController()
		controller.config = { [weak self] in self?.session?.window.model.config ?? Config.stored() }
		return controller
	}()
	/// What launch does once this Mac is licensed (Terms, setup, then the assistant), held until a key is activated.
	private var pendingLaunch: (() -> Void)?
	/// Whether launch has decided between "licensed, carry on" and "show activation".
	private var hasResolvedLicense = false

	func applicationDidFinishLaunching(_ notification: Notification) {
		// Before anything checks a permission: grants made under another signer no longer apply.
		let app = Bundle.main.bundleURL
		SignerChange.clearStaleGrants(
			signer: app.pathExtension == "app" ? UpdateInstaller.signer(of: app) : nil,
			isDeveloperID: UpdateInstaller.teamID(of: app) != nil)
		Shell.loadLoginShellPath()  // before anything looks for `claude` or `codex`
		let launched = Date()
		DispatchQueue.global(qos: .utility).async { ScreenshotFile.removeLeftovers(launched: launched) }
		let config = Config.load()
		let controller = Controller(config: config)
		HandsOnWatch.shared.start()  // before Zen sends a key, so none of its own counts as yours
		NSApp.mainMenu = MainMenu.make(settingsAction: #selector(openSettings), target: self)

		let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
		let icon = MenuBarIcon(button: statusItem.button) { [weak controller] in controller?.audio.level ?? 0 }
		let menu = NSMenu()
		menu.delegate = self
		menu.autoenablesItems = false
		statusItem.menu = menu

		let model = SettingsModel(config: config, isPersisting: true)
		model.dictations = controller.dictations
		model.onChange = { [weak self, weak controller] config in
			let changedEngine = controller?.config.engine != config.engine
			let changedPet = controller?.config.pet != config.pet
			controller?.reloadConfig(config: config)
			if changedEngine, self?.readiness == .started { ServiceHealth.shared.run(config: config) }
			self?.applyShortcuts(config: config)
			self?.session?.island.apply(config: config)
			if changedPet, self?.readiness == .started { self?.session?.pet.apply(config.pet) }
		}
		model.onPlaySample = { [weak controller] text, onEvent, completion in
			controller?.testVoice(text: text, onEvent: onEvent, completion: completion) ?? false
		}
		model.onStopSample = { [weak controller] in controller?.stopTestVoice() }
		// Not without a license: nothing would hear the brain until the assistant starts.
		model.onRestartBrain = { [weak controller] in
			if LicenseManager.shared.isLicensed { controller?.brain.restart() }
		}
		// When Claude Code becomes usable from the Assistant tab, (re)start the brain right away.
		model.onEngineReady = { [weak controller] in
			if LicenseManager.shared.isLicensed { controller?.brain.restart() }
		}
		model.onNewConversation = { [weak controller] in controller?.newConversation() }
		model.onRunSetup = { [weak self] in self?.showOnboarding(step: .welcome) }
		controller.onBrainState = { [weak model] state in model?.brainState = state }
		controller.onMCPStatus = { [weak model] report in model?.mcpReport = report }
		controller.onWakeStatus = { [weak model] status in model?.wakeStatus = status }
		model.onRequestMCPStatus = { [weak controller] in controller?.brain.requestMCPStatus() }
		model.onSignIn = { [weak controller] name in controller?.brain.signIn(server: name) }
		controller.onSkills = { [weak model] skills in model?.skills = skills }
		controller.onSwitchEngine = { [weak model] engine in model?.config.engine = engine }
		controller.onSignIn = { [weak self] in self?.openSignIn() }
		controller.onChangeConfig = { [weak model] config in model?.config = config }
		controller.onChooseMicrophone = { [weak self, weak model] in
			guard let self, let model else { return }
			self.chooseMicrophone(model: model)
		}
		controller.onShowTask = { [weak self] job in self?.session?.island.show(task: job) }
		controller.onReportProblem = { [weak self] in MainActor.assumeIsolated { self?.reportProblem() } }
		controller.onSetPet = { [weak self, weak model] enabled in
			if enabled {
				model?.config.pet.enabled = true
			} else {
				self?.session?.pet.goBackToNotch()  // flies home, then turns off
			}
		}
		controller.onMCPSignIn = { [weak model] name, isWaiting in
			if isWaiting { model?.signingIn.insert(name) } else { model?.signingIn.remove(name) }
		}

		let onboarding = OnboardingWindowController(model: OnboardingModel(settings: model))
		onboarding.model.onFinish = { [weak self] in self?.onboardingFinished() }
		onboarding.model.onReadyForFirstTask = { [weak self] in self?.startAssistant() }
		FirstRunSession.shared.load(from: config.firstRun)
		FirstRunSession.shared.hooks.onPersist = { [weak model] state in model?.config.firstRun = state }
		let firstRun = FirstRunWindowController(session: .shared, settings: model)
		model.onReplayFirstRun = { [weak self, weak firstRun] in
			self?.startAssistant()
			firstRun?.replay()
		}

		let window = ZenWindowController(
			model: model,
			actions: ThreadsActions(
				talk: { [weak controller] in controller?.talkNow() },
				continueThread: { [weak controller] id in controller?.continueConversation(sessionId: id) },
				messageTask: { [weak controller] id, text in controller?.message(task: id, text: text) },
				continueTask: { [weak controller] id in controller?.continueTask(job: id) },
				discardTask: { [weak controller] id in controller?.discardTask(job: id) },
				forgetThread: { [weak controller] id, isCurrent in
					controller?.forgetThread(sessionId: id, isCurrent: isCurrent)
				},
				newConversation: { [weak controller] in controller?.newConversation() }))
		model.onOpenLicense = { [weak self] in self?.openLicense() }
		model.onLicenseRemoved = { [weak self] in self?.licenseLost() }
		let pet = DesktopPet(
			settings: model, hud: controller.hud, threads: { [weak window] in window?.showThreads() },
			openSettings: { [weak window] in window?.showSettings(pane: .general) })
		pet.onNap = { [weak controller] in controller?.pause(minutes: 60) }
		// Show me: point_at's ring, with Zen flying out to it (the desktop Zen itself when it's out; SHOW-ME-PLAN §3).
		let flight = GuideFlight()
		flight.pet = { [weak pet] in pet }
		PointSession.shared.display = GuideStage(ring: RingPanel(), flight: flight)
		SketchSession.shared.flight = flight
		pet.onTalk = { [weak controller] in controller?.talkNow() }
		// Screenshots leave Zen's windows out (computer-control.swift), so the desktop Zen stays put while Zen looks.
		let island = NotchIsland()
		island.actions = IslandActions(
			send: { [weak controller] text in controller?.send(typed: text) },
			setEngine: { [weak model] engine in model?.config.engine = engine },
			popOut: { [weak model] in model?.config.pet.enabled = true },
			goHome: { [weak pet] in pet?.goBackToNotch() },
			messageTask: { [weak controller] id, text in controller?.message(task: id, text: text) },
			stopTask: { [weak controller] id in controller?.stop(task: id) },
			continueTask: { [weak controller] id in controller?.continueTask(job: id) },
			discardTask: { [weak controller] id in controller?.discardTask(job: id) },
			openYourTurn: { [weak controller] id in controller?.openYourTurn(job: id) },
			finishYourTurn: { [weak controller] id in controller?.finishYourTurn(job: id) },
			talkKey: { [weak model] in model?.config.dictation.talkLabel ?? "⌥" })
		island.isHUDVisible = { [weak controller] in controller?.hud.model.isVisible ?? false }
		pet.onOpen = { [weak island] in island?.expand() }
		pet.onClose = { [weak island] in island?.collapse() }
		pet.onDockHover = { [weak island] screen in island?.setDockTarget(screen) }
		// One window at a time: while the conversation is open, the voice bar draws inside it.
		island.hudModel = controller.hud.model
		island.onOpenChange = { [weak controller] isOpen in controller?.hud.setInline(isOpen) }
		island.isOpeningBlocked = { [weak controller] in controller?.isLicenseLocked ?? false }
		island.onBlockedOpen = { [weak controller] in controller?.showSignInPrompt() }
		island.petFrame = { [weak pet] in pet?.visibleFrame }
		pet.isCardOpen = { [weak island] in island?.isExpanded ?? false }
		island.onDragOut = { [weak model, weak controller] point in
			guard let model else { return }
			// No plan: Zen stays put in the notch (the desktop Zen is part of the assistant).
			if controller?.isLicenseLocked == true {
				controller?.showSignInPrompt()
				return
			}
			var pet = model.config.pet
			let size = pet.size.points
			pet.position = CGPoint(x: point.x - size / 2, y: point.y - size / 2)
			pet.perch = .anywhere
			pet.enabled = true
			model.config.pet = pet
		}
		controller.hud.model.onOpenIsland = { [weak island, weak controller] in
			MainActor.assumeIsolated {
				controller?.hud.hide()
				island?.expand()
			}
		}
		island.menu = { [weak self] in
			guard let self, let menu = self.session?.statusItem.menu else { return nil }
			self.rebuild(menu: menu)
			return menu
		}
		let session = Session(
			statusItem: statusItem, controller: controller, window: window,
			onboarding: onboarding, firstRun: firstRun, icon: icon, island: island, pet: pet)
		ThreadStore.keepThreads()
		self.session = session
		applyShortcuts(config: config)

		controller.onStateChange = { [weak self] in self?.controllerChanged() }
		updates.onChange = { [weak self] in self?.controllerChanged() }
		updates.isAutomatic = { [weak model] in model?.config.isAutoUpdateEnabled ?? true }
		updates.isIdle = { [weak self, weak controller] in
			guard let self, let controller, !self.isMenuOpen else { return false }
			// Nothing listening, thinking, speaking or running in the background, and no Zen window open.
			let hasOpenWindow = NSApp.windows.contains { $0.isVisible && $0.styleMask.contains(.titled) }
			return controller.state == .idle && controller.tasks.isEmpty && !controller.isWorkingInBackground
				&& !hasOpenWindow
		}
		updates.announce = { [weak controller, weak updates] title, detail, action in
			// Board 07 · Update ready: only when idle; Restart now or Later (it installs on its own overnight).
			guard let controller else { return }
			if updates?.status == .ready, let version = updates?.available?.version {
				controller.hud.notice(
					title: "PixelZen \(version) is ready", detail: detail, icon: "arrow.down.circle",
					action: HUDAction(title: "Restart") { updates?.install() },
					secondary: HUDAction(title: "Later") { [weak controller] in controller?.hud.hide() }, hideAfter: 12)
			} else if let action {
				// Something to do (Download, Renew): the button closes the notice as it acts.
				controller.hud.notice(
					title: title, detail: detail, icon: "arrow.down.circle",
					action: HUDAction(title: action.title) { [weak controller] in
						controller?.hud.hide()
						action.perform()
					}, hideAfter: 12)
			} else {
				// "Checking…" stays up until the answer replaces it; answers stay long enough to read.
				let isProgress = title.hasSuffix("…")
				controller.hud.notice(
					title: title, detail: detail,
					icon: isProgress ? "arrow.triangle.2.circlepath" : "arrow.down.circle",
					hideAfter: isProgress ? 25 : 6)
			}
		}
		updates.start()
		watchSleep(controller: controller)
		// Local builds only (build.sh; release.sh leaves them out). Any program can post these notifications, and
		// the defaults key is one `defaults write` away: in a shipped build they handed out Zen's Accessibility,
		// Screen Recording and mic grants, and its AI, to whatever posted them.
		#if ZEN_DEV_HOOKS
			if UserDefaults.standard.bool(forKey: Constants.devHooksDefaultsKey) {
				Log.info(message: "dev hooks: on (a local build)")
				installDevHooks(controller: controller)
			}
		#endif
		let launch = { [weak self] in
			guard let self else { return }
			if config.hasCompletedOnboarding, config.hasAcceptedCurrentTerms {
				self.startAssistantIfReady()
			} else {
				// Set up before, but these Terms (new, or changed since) aren't agreed to yet: the welcome step asks.
				self.readiness = .setupUnfinished
				self.showOnboarding(step: .welcome)
			}
		}
		// PixelZen is paid: a Mac without a license activates before anything else starts.
		license.onLost = { [weak self] in self?.licenseLost() }
		Task { @MainActor [weak self] in
			guard let self else { return }
			// A license that ran out while offline (60 days) renews with one check-in: try that before asking for
			// the key again.
			let isLicensed = await self.license.renewIfPossible()
			self.hasResolvedLicense = true
			if isLicensed {
				launch()
				// Running on a plan from before Google sign-in: Zen keeps working, and one sign-in moves it onto the
				// account (the window can be closed; it asks again at the next launch).
				if !self.license.isSignedIn, !License.isBypassed {
					self.licenseWindow.quitsWhenClosedUnlicensed = false
					self.licenseWindow.onActivated = { [weak self] in self?.licenseActivated() }
					self.licenseWindow.show()
				}
			} else {
				self.pendingLaunch = launch
				// Locked until a plan is active: the menu offers Activate, and the talk key, shortcuts and tasks show the
				// sign-in prompt.
				self.session?.controller.lockForLicense(isQuiet: true)
				self.watchKeysWithoutPlan()
				self.licenseWindow.quitsWhenClosedUnlicensed = !self.canRunWithoutPlan
				self.licenseWindow.onActivated = { [weak self] in self?.licenseActivated() }
				self.licenseWindow.show()
			}
			self.license.start()
		}
		if CommandLine.arguments.contains("--settings") { session.window.showSettings() }
		if CommandLine.arguments.contains("--threads") { session.window.showThreads() }
	}

	/// pixelzen:// links from the browser: Google's sign-in, and the email's sign-in link.
	func application(_ application: NSApplication, open urls: [URL]) {
		// pixelzen://signed-in?code=…: a browser finished a sign-in: Google's (the sheet usually catches it first), or the email's link.
		if let signIn = urls.lazy.compactMap({ GoogleSignIn.code(from: $0) }).first {
			guard case .success(let code) = signIn, !license.isLicensed || !license.isSignedIn else { return }
			licenseWindow.quitsWhenClosedUnlicensed = !license.isLicensed && !canRunWithoutPlan
			licenseWindow.onActivated = { [weak self] in self?.licenseActivated() }
			licenseWindow.finishSignIn(code: code)
			return
		}
	}

	/// Mic, brain and the global shortcuts. Runs once setup has verified what they need.
	private func startAssistant() {
		guard let session, readiness != .started, license.isLicensed else { return }
		readiness = .started
		isWatchingWithoutPlan = false
		session.controller.start()
		applyShortcuts(config: session.window.model.config)
		session.island.start(config: session.window.model.config)
		session.controller.watchPermissions()
		DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak controller = session.controller] in
			controller?.showModelDownloads()
		}
		// After the downloads card has had its moment, and only if Zen is still at rest.
		DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak controller = session.controller] in
			guard let controller, controller.state == .idle else { return }
			controller.remindMissingPermissions()
		}
		DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in self?.showWhatsNewOnce() }
		DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in self?.offerWakeOnce() }
		session.pet.apply(session.window.model.config.pet)
		MainActor.assumeIsolated { startHealthChecks(session: session) }
	}

	/// After an update, once: what's new in it, from the changelog that came with it (`WhatsNew`). At rest, when no
	/// permission card is waiting, like the "Hey Zen" offer. A new install, or a version with no entry, only notes it.
	private func showWhatsNewOnce(tries: Int = 0) {
		guard let session else { return }
		let model = session.window.model
		let controller = session.controller
		let version = UpdateChecker.currentVersion
		let lastSeen = model.config.lastSeenVersion
		guard lastSeen.map({ WhatsNew.isNewer(version, than: $0) }) ?? true else { return }  // seen, or went back
		let isDue = WhatsNew.isDue(
			current: version, lastSeen: lastSeen, hasCompletedOnboarding: model.config.hasCompletedOnboarding)
		guard isDue, let news = WhatsNew.bundled(version: version) else {
			Log.info(message: "whats new: noted \(version) (\(isDue ? "no entry for it" : "a new install"))")
			model.config.lastSeenVersion = version
			return
		}
		// Only into a free island, so nothing replaces the card before it's read. Busy: a little later.
		guard model.config.hasCompletedOnboarding, !controller.isPaused,
			PermissionStatus.current().missingAtLaunch == nil, controller.state == .idle,
			!controller.hud.model.isVisible
		else {
			if tries < 10 {
				DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
					self?.showWhatsNewOnce(tries: tries + 1)
				}
			}
			return
		}
		model.config.lastSeenVersion = version  // shown once, read or not
		controller.showWhatsNew(news)
	}

	/// "Hey Zen" is new in 1.0.12 and off by default (the mic stays on while it's on): offered once, at rest, when no
	/// permission card is waiting.
	private func offerWakeOnce(tries: Int = 0) {
		guard let session else { return }
		let model = session.window.model
		let controller = session.controller
		guard model.config.hasCompletedOnboarding, !model.config.wake.isEnabled, !model.config.wake.hasOffered,
			!controller.isPaused, PermissionStatus.current().missingAtLaunch == nil
		else { return }
		// Only into a free island, so nothing replaces the card before it's read. Busy: a little later.
		guard controller.state == .idle, !controller.hud.model.isVisible else {
			if tries < 10 {
				DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
					self?.offerWakeOnce(tries: tries + 1)
				}
			}
			return
		}
		Log.info(message: "wake: offered")
		// Offered once it's answered; a card pushed away unanswered comes back at the next launch.
		controller.offerWake { [weak model] isAccepted in
			Log.info(message: "wake: offer \(isAccepted ? "taken" : "declined")")
			model?.config.wake.hasOffered = true
			if isAccepted { model?.config.wake.isEnabled = true }
		}
	}

	/// Checks Claude Code, the sign-in, listening and plan usage now and while anything is down. A newly failing
	/// essential check is said once in the voice bar; the menu keeps showing it until it's fixed.
	@MainActor private func startHealthChecks(session: Session) {
		let health = ServiceHealth.shared
		health.currentConfig = { [weak session = session.window.model] in session?.config ?? Config.stored() }
		health.onNewProblem = { [weak self] item, problem in
			guard let self, let session = self.session else { return }
			Log.info(message: "health: \(item.rawValue): \(problem.title)")
			if session.controller.state == .idle {
				session.controller.hud.error(title: problem.title, detail: problem.detail)
			}
			self.controllerChanged()
		}
		health.run(config: session.window.model.config)
	}

	/// Shown everywhere right away; registered only once the assistant has started.
	private func applyShortcuts(config: Config) {
		shortcuts.apply(config: config, isActive: readiness == .started || isWatchingWithoutPlan)
		// The notch is the main way in; the icon is optional (Settings → General). Setup keeps it, so the menu
		// is always reachable before the notch is.
		session?.statusItem.isVisible = config.isMenuBarIconShown || readiness != .started
		let talk = config.shortcuts.talk.map { " · \($0.plainText) to talk" } ?? ""
		session?.statusItem.button?.toolTip = "Zen" + talk
	}

	private func shortcutPressed(action: ShortcutAction) {
		guard let session else { return }
		// Not signed in: every shortcut answers with the sign-in prompt.
		if session.controller.isLicenseLocked {
			session.controller.showSignInPrompt()
			return
		}
		switch action {
		case .talk: session.controller.talkNow()
		case .pasteLastDictation: session.controller.pasteLastDictation()
		case .openZen: session.island.toggleExpanded()
		case .newConversation: session.controller.newConversation()
		}
	}

	/// Claude Code missing or signed out blocks the assistant: setup reopens at the failing step.
	private func startAssistantIfReady() {
		Task { @MainActor [weak self] in
			let engine = self?.session?.window.model.config.engine ?? .claude
			let check = await Engines.check(engine: engine)
			if check.isReady {
				self?.startAssistant()
			} else {
				Log.info(message: "launch: \(engine.cliName) not ready (\(check)), reopening setup")
				self?.readiness = .claudeCodeNotReady
				self?.showOnboarding(step: .engine)
				await self?.startWhenClaudeCodeReady()
			}
		}
	}

	/// Fixed from Settings or Terminal instead of setup: start as soon as Claude Code is ready. Each check
	/// launches `claude` and `security`, so it checks every 3 s for two minutes (while the user is likely
	/// fixing it), then every 30 s.
	@MainActor private func startWhenClaudeCodeReady() async {
		let startedAt = Date()
		while readiness == .claudeCodeNotReady {
			let seconds: UInt64 = -startedAt.timeIntervalSinceNow < 120 ? 3 : 30
			try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
			guard readiness == .claudeCodeNotReady else { return }  // setup finished meanwhile
			let engine = session?.window.model.config.engine ?? .claude
			if await Engines.check(engine: engine).isReady {
				Log.info(message: "launch: Claude Code ready, starting")
				session?.onboarding.close()
				startAssistant()
			}
		}
	}

	/// Sleep and wake: nothing reacted to them. Listening and speaking stop before sleep; after waking, the
	/// health checks run again (a sign-in can expire overnight, the network comes back) and a dead brain restarts.
	private func watchSleep(controller: Controller) {
		let center = NSWorkspace.shared.notificationCenter
		center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) {
			[weak controller] _ in
			Log.info(message: "system: going to sleep")
			controller?.prepareForSleep()
		}
		center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
			Log.info(message: "system: woke")
			MainActor.assumeIsolated {
				guard let self, let session = self.session, self.readiness == .started else { return }
				// Give Wi-Fi and Bluetooth a few seconds to come back before checking.
				DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
					ServiceHealth.shared.run(config: session.window.model.config)
				}
			}
		}
	}

	/// The license stopped working (this Mac was removed, or 60 days offline): Zen goes quiet until it signs in again.
	private func licenseLost() {
		session?.controller.lockForLicense()
		session?.island.collapse()  // an open conversation closes; Zen stays in the notch
		// Zen stays in the notch: closing the window doesn't quit, and the keys show the sign-in prompt.
		licenseWindow.quitsWhenClosedUnlicensed = !canRunWithoutPlan
		licenseWindow.onActivated = { [weak self] in self?.licenseActivated() }
		licenseWindow.show()
	}

	/// Set up (setup done, Terms agreed): signed out, Zen keeps running, locked, so the talk key and shortcuts can
	/// show the sign-in prompt. Before that there's nothing to run, and closing the license window quits.
	private var canRunWithoutPlan: Bool {
		guard let config = session?.window.model.config else { return false }
		return config.hasCompletedOnboarding && config.hasAcceptedCurrentTerms
	}

	/// Launched signed out: the talk and dictation keys and the shortcuts are watched (nothing else starts), so a
	/// press shows the sign-in prompt. `startAssistant` takes over once a plan is active.
	private var isWatchingWithoutPlan = false

	private func watchKeysWithoutPlan() {
		guard let session, readiness != .started, canRunWithoutPlan else { return }
		isWatchingWithoutPlan = true
		session.controller.watchKeysWhileLocked()
		applyShortcuts(config: session.window.model.config)
		// Zen rests in the notch as usual, so PixelZen doesn't look like it isn't running; a click on it shows the
		// sign-in card (`isOpeningBlocked`).
		session.island.start(config: session.window.model.config)
	}

	/// The sign-in prompt's button: the sign-in window.
	@MainActor private func openSignIn() {
		guard !license.isLicensed else { return }
		openLicense()
	}

	/// A key was activated: carry on where launch stopped (Terms and setup first when they aren't done), or unlock
	/// a running Zen. Setup that's open stays the way in: it starts the assistant when it finishes.
	private func licenseActivated() {
		licenseWindow.onActivated = nil
		session?.controller.unlockForLicense()
		if isWatchingWithoutPlan, let session {
			// The shortcuts wait for the assistant to start (setup may still have a step to finish first).
			isWatchingWithoutPlan = false
			applyShortcuts(config: session.window.model.config)
		}
		if let pending = pendingLaunch {
			pendingLaunch = nil
			pending()
		} else if readiness == .checking || isSetUpButWaiting {
			startAssistantIfReady()
		}
	}

	/// Setup finished while there was no license: nothing was left to start Zen once it was activated.
	private var isSetUpButWaiting: Bool {
		guard readiness == .setupUnfinished, let config = session?.window.model.config else { return false }
		return config.hasCompletedOnboarding && config.hasAcceptedCurrentTerms
	}

	@MainActor private func showOnboarding(step: OnboardingStep) {
		guard let session else { return }
		// No license: activation comes first (Settings → Run setup, the menu); launch opens setup once it's done.
		guard license.isLicensed else {
			openLicense()
			return
		}
		session.onboarding.model.step = step
		session.onboarding.show()
	}

	private func onboardingFinished() {
		guard let session else { return }
		startAssistant()
		let key = session.window.model.config.dictation.talkLabel
		session.onboarding.foldAway { [weak controller = session.controller] in
			controller?.hud.notice(
				title: "Hi, I'm Zen.", detail: "Hold \(key) and say hi", icon: "waveform", hideAfter: 3)
		}
	}

	/// Clicking the Dock icon (shown while a window is open) brings back the right window.
	func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
		guard let session, !hasVisibleWindows else { return true }
		if !license.isLicensed {
			openLicense()
		} else if session.window.model.config.hasCompletedOnboarding {
			session.window.showThreads()
		} else {
			session.onboarding.show()
		}
		return true
	}

	func applicationWillTerminate(_ notification: Notification) {
		ZenPointer.shared.endNow()  // the system pointer is back before anything else
		Config.flushSaves()  // a change made just before quitting is kept
		session?.controller.computer.shutDown()
		session?.controller.ducker.quit()
		session?.controller.brain.stop()
	}

	/// The inputs to listen with, as a menu at the pointer (from a microphone warning in the island).
	private func chooseMicrophone(model: SettingsModel) {
		let menu = NSMenu()
		menu.appearance = NSAppearance(named: .darkAqua)
		let devices = AudioCapture.inputDevices()
		let choices: [(String, String?)] =
			[("System default", nil)] + devices.map { ($0.isBuiltIn ? "\($0.name) (built-in)" : $0.name, $0.uid) }
		for (title, uid) in choices {
			let item = NSMenuItem(title: title, action: #selector(pickMicrophone(_:)), keyEquivalent: "")
			item.target = self
			item.representedObject = uid ?? ""
			item.state = model.config.microphone == uid ? .on : .off
			menu.addItem(item)
		}
		if devices.isEmpty {
			let none = NSMenuItem(title: "No microphones connected", action: nil, keyEquivalent: "")
			none.isEnabled = false
			menu.addItem(none)
		}
		menu.addItem(.separator())
		let settingsItem = NSMenuItem(title: "Sound Settings…", action: #selector(openSoundSettings), keyEquivalent: "")
		settingsItem.target = self
		menu.addItem(settingsItem)
		menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
	}

	@objc private func pickMicrophone(_ sender: NSMenuItem) {
		let uid = sender.representedObject as? String ?? ""
		session?.window.model.config.microphone = uid.isEmpty ? nil : uid
		session?.controller.hud.notice(title: "Listening with \(sender.title)", icon: "mic", hideAfter: 1.6)
	}

	@objc private func openSoundSettings() {
		NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension")!)
	}

	private func controllerChanged() {
		guard let session else { return }
		session.icon.update(state: session.controller.state)
		// Working out of sight: the notch stays open with Zen working and the current step (not gone).
		let controller = session.controller
		let work =
			controller.isWorkingInBackground ? (controller.activity.isEmpty ? "Thinking" : controller.activity) : nil
		session.island.state.setBackgroundWork(work)
		if let menu = session.statusItem.menu, menu.highlightedItem != nil || isMenuOpen { rebuild(menu: menu) }
	}

	/// Dev-only (defaults ZenDevHooks, in builds compiled with ZEN_DEV_HOOKS): demo recordings and visual checks of the
	/// voice bar, and the test scripts.
	private func installDevHooks(controller: Controller) {
		let center = DistributedNotificationCenter.default()
		center.addObserver(forName: Constants.sayNotification, object: nil, queue: .main) { [weak controller] note in
			guard let text = note.userInfo?["text"] as? String else { return }
			controller?.inject(
				text: text, isInstant: note.userInfo?["instant"] as? Bool ?? false,
				isFollowUp: note.userInfo?["followUp"] as? Bool ?? false)
		}
		// Scripted tests drive the menu actions and read the state from the log, no clicking needed.
		center.addObserver(forName: Constants.actionNotification, object: nil, queue: .main) {
			[weak self, weak controller] note in
			guard let controller else { return }
			switch note.userInfo?["action"] as? String {
			case "talk": controller.talkNow()
			case "heard":
				// Ends the listen begun with "talk" as if {text} had been said (Scripts/route-test.sh).
				controller.finishListening(as: note.userInfo?["text"] as? String ?? "")
			case "micTest":
				// "mic": a device UID or "builtin"; "default" for the system default; absent: the mic in Settings.
				// "session": true runs it through the listening session (see `MicTest.runSession`); "file": a path
				// to play into that session instead of the mic.
				let mic = note.userInfo?["mic"] as? String
				let choice = mic == "default" ? nil : mic ?? controller.config.microphone
				let seconds = note.userInfo?["seconds"] as? Double ?? 6
				if note.userInfo?["session"] as? Bool == true {
					let file = (note.userInfo?["file"] as? String).map { URL(fileURLWithPath: $0) }
					MicTest.runSession(choice: choice, seconds: seconds, config: controller.config, file: file)
				} else {
					MicTest.run(choice: choice, seconds: seconds)
				}
			case "hearTest":
				// A listen that hears "file" (your voice) and "mix" (the Mac's own sound) in place of the mic; "mode":
				// "followUp" (default) or "manual". Scripts/hear-test.sh.
				let file = (note.userInfo?["file"] as? String).map { URL(fileURLWithPath: $0) }
				let mix = (note.userInfo?["mix"] as? String).map { URL(fileURLWithPath: $0) }
				let mode: Controller.ListenMode = note.userInfo?["mode"] as? String == "manual" ? .manual : .followUp
				controller.testListen(file: file, mix: mix, mode: mode)
			#if ZEN_DEV_HOOKS
				case "echoRecord":
					// Records the mic and what went to the speakers ({dir, seconds, level: other apps' level, mic}), lined up,
					// with the echo cancelled when its model is ready (EchoLab). "near": a file Zen itself plays from "nearAt"
					// seconds at "nearVolume", standing in for you (Zen's own sound isn't in what the tap records).
					guard let dir = note.userInfo?["dir"] as? String else { return }
					let near = (note.userInfo?["near"] as? String).map {
						EchoLab.Near(
							file: URL(fileURLWithPath: $0), at: Double(note.userInfo?["nearAt"] as? String ?? "") ?? 2,
							volume: Float(note.userInfo?["nearVolume"] as? String ?? "") ?? 1)
					}
					EchoLab.record(
						directory: URL(fileURLWithPath: dir),
						seconds: Double(note.userInfo?["seconds"] as? String ?? "") ?? 8,
						level: Float(note.userInfo?["level"] as? String ?? "") ?? 1, ducker: controller.ducker,
						mic: note.userInfo?["mic"] as? String ?? controller.config.microphone, near: near)
				case "echo":
					// Echo cancelling on or off ({on: "1" or "0"}), to hear the difference.
					controller.setEchoCancelling(note.userInfo?["on"] as? String != "0")
				case "screenNote":
					// Requests with the note on what's on screen, or without ({on: "1" or "0"}), to measure what it
					// changes (Scripts/context-test.sh --live).
					controller.isScreenNoteOff = note.userInfo?["on"] as? String == "0"
					Log.info(message: "dev: screen note \(controller.isScreenNoteOff ? "off" : "on")")
				case "dictate":
					// A dictation begun where you are now and finished with {text} after {seconds}, without the mic
					// (Scripts/dictation-test.sh).
					controller.devDictate(
						text: note.userInfo?["text"] as? String ?? "",
						seconds: Double(note.userInfo?["seconds"] as? String ?? "") ?? 2)
				case "pressCard":
					// Presses the card's {button: "primary" (the default) or "secondary"}.
					controller.devPressCard(isPrimary: note.userInfo?["button"] as? String != "secondary")
				case "confirm":
					// A confirm card as the brain shows one ({question}), as if you had just asked Zen something
					// (Scripts/typing-test.sh). Its answer goes to the brain, which has no such card.
					// With {element}: the card is about that listed control, which gets the amber outline.
					controller.devConfirm(
						question: note.userInfo?["question"] as? String ?? "Allow the test step?",
						element: (note.userInfo?["element"] as? String).flatMap { Int($0) })
				case "task":
					// The brain says task {job} {name} is in {status}, as if it were running on {engine} (default claude;
					// Scripts/task-test.sh); a cut-off one with {step} done and {steps}, what each did, joined by "|".
					let steps = (note.userInfo?["steps"] as? String).map { $0.split(separator: "|").map(String.init) }
					controller.devTask(
						job: note.userInfo?["job"] as? String ?? "tdev",
						name: note.userInfo?["name"] as? String ?? "Dev task",
						status: note.userInfo?["status"] as? String ?? "running",
						step: (note.userInfo?["step"] as? String).flatMap { Int($0) }, steps: steps ?? [],
						engine: note.userInfo?["engine"] as? String ?? EngineID.claude.rawValue)
				case "tellCutOff":
					// What the brain being ready does with the tasks it found cut off: their card, said once.
					controller.devTellCutOff()
				case "pressTask":
					// Continue, Discard or Stop ({button}) on task {job}'s card.
					controller.devPressTask(
						job: note.userInfo?["job"] as? String ?? "tdev",
						button: note.userInfo?["button"] as? String ?? "")
				case "escape":
					// Esc, as the key would press it (Scripts/task-test.sh: Esc stops a task using the screen).
					controller.devEscape()
				case "ring":
					// A guide ring at {x, y, w, h} (global points, top-left) with {caption} and {shape: a control kind};
					// w or h 0 ends it. With {out}: the ring drawn into a PNG there instead, on {bg: white|black|photo} in
					// {appearance: light|dark} (Scripts/ring-test.sh).
					let number = { (key: String) in Double(note.userInfo?[key] as? String ?? "") ?? 0 }
					let frame = CGRect(x: number("x"), y: number("y"), width: number("w"), height: number("h"))
					let caption = note.userInfo?["caption"] as? String ?? "Here"
					let shape = RingShape.forKind(note.userInfo?["shape"] as? String ?? "button")
					MainActor.assumeIsolated {
						if let out = note.userInfo?["out"] as? String {
							let isLight = note.userInfo?["appearance"] as? String == "light"
							let background: RingPreviewBackground =
								switch note.userInfo?["bg"] as? String {
								case "black": .black
								case "photo": .photo
								default: .white
								}
							let spec = RingSpec(frame: frame, caption: caption, shape: shape)
							if let image = RingPreview.render(
								spec: spec, appearance: isLight ? .aqua : .darkAqua, background: background)
							{
								_ = RingPreview.writePNG(image, to: URL(fileURLWithPath: out))
							}
						} else if frame.width <= 0 || frame.height <= 0 {
							RingPreview.hideForDevHook()
						} else {
							RingPreview.showForDevHook(
								frame: frame, caption: caption, shape: shape,
								isInMenu: note.userInfo?["menu"] as? String == "1")
						}
					}
				case "flames":
					// Show Zen's flames with no keys (SHOW-ME-PLAN §9b, Scripts/show-test.sh): lit at {x, y}, snapped to
					// {sx, sy, sw, sh} when given ({kind}, {label}), and {end: release|cancel}.
					let number = { (key: String) in Double(note.userInfo?[key] as? String ?? "") }
					let pointer = CGPoint(x: number("x") ?? 400, y: number("y") ?? 400)
					let snap = number("sw").map {
						CGRect(x: number("sx") ?? 0, y: number("sy") ?? 0, width: $0, height: number("sh") ?? 24)
					}
					let ending: ShowEnding? =
						switch note.userInfo?["end"] as? String {
						case "release": .sent
						case "cancel": .cancelled
						default: nil
						}
					MainActor.assumeIsolated {
						FlamePreview.driveForDevHook(
							pointer: pointer, snap: snap, kind: note.userInfo?["kind"] as? String ?? "button",
							label: note.userInfo?["label"] as? String ?? "Target", ending: ending)
					}
				case "flamesFrame":
					// Where the flames' panel is ({out}: "x y w h", or "none").
					let out = note.userInfo?["out"] as? String ?? "/tmp/zen-flames-frame.txt"
					let frame = MainActor.assumeIsolated { FlamePreview.devShownFrame }
					let text =
						frame.map { "\(Int($0.minX)) \(Int($0.minY)) \(Int($0.width)) \(Int($0.height))" } ?? "none"
					try? text.write(toFile: out, atomically: true, encoding: .utf8)
				case "ringFrame":
					// Where the ring Zen points with is ({out}: "x y w h" of its panel, or "none"), for the harnesses.
					let out = note.userInfo?["out"] as? String ?? "/tmp/zen-ring-frame.txt"
					let frame = MainActor.assumeIsolated {
						PointSession.shared.display.shownFrame ?? RingPreview.devShownFrame
					}
					let text =
						frame.map { "\(Int($0.minX)) \(Int($0.minY)) \(Int($0.width)) \(Int($0.height))" } ?? "none"
					try? text.write(toFile: out, atomically: true, encoding: .utf8)
					Log.info(message: "dev ringFrame: \(text)")
				case "canvasFrames":
					// What ScreenCanvas has on screen right now ({out}: JSON map of id -> {x, y, width, height}).
					let out = note.userInfo?["out"] as? String ?? "/tmp/zen-canvas-frames.json"
					let shown = controller.canvasShown
					let json = SketchCanvasFrames.encode(shown)
					try? json.write(toFile: out, atomically: true, encoding: .utf8)
					Log.info(message: "dev canvasFrames: \(shown.count) item(s)")
				case "forceProblem":
					// A failure's card ({name}: a variant from "problems"), its buttons only saying what they'd do, unless
					// {real: "1"} (Scripts/problems-test.sh).
					controller.devForceProblem(
						name: note.userInfo?["name"] as? String ?? "", isReal: note.userInfo?["real"] as? String == "1")
				case "problems":
					controller.devListProblems()
				case "diskCheck":
					// The 15-second disk check, with "full" under {gb} instead of 1 GB: the real card, with what's free.
					let gigabytes = Double(note.userInfo?["gb"] as? String ?? "") ?? 1
					controller.devCheckDisk(lowBytes: Int64(gigabytes * 1_000_000_000))
				case "engineMissing":
					// The engine's tool counts as not installed ({on: "1"}) until {on: "0"}; requests meanwhile get its card.
					controller.devEngineMissing(isOn: note.userInfo?["on"] as? String == "1")
				case "whatsNew":
					// The What's new card for {version} from the changelog that came with this copy, as after an update.
					let version = note.userInfo?["version"] as? String ?? UpdateChecker.currentVersion
					guard let news = WhatsNew.bundled(version: version) else {
						return Log.info(message: "dev whatsNew: no entry for \(version)")
					}
					controller.showWhatsNew(news)
				case "fakeCall":
					// A pretend call ({app: "zoom.us"}), mirrored display ({app: "mirrored"}) or neither ({app: "none"}),
					// without one; {app: "real"} goes back to the real check (QuietTime, Scripts/calls-test.sh).
					let app = note.userInfo?["app"] as? String ?? "real"
					QuietTime.fake = QuietTime.fake(app: app).map { QuietTime.Fake(value: $0) }
					Log.info(message: "dev fakeCall: \(app) → \(QuietTime.current()?.reason ?? "free to speak")")
				case "fakeMuted":
					// The Mac's sound counts as muted ({on: "1"}) or not ({on: "0"}) without touching yours; {on: "real"}
					// goes back to the real one (Scripts/muted-test.sh).
					let on = note.userInfo?["on"] as? String
					SoundOutput.fakeMuted = on == "1" ? true : on == "0" ? false : nil
					Log.info(message: "dev fakeMuted: \(on ?? "real") → muted \(SoundOutput.isMuted)")
				case "engineResult":
					// What the engine answers ({text}, {error: "0"} for a reply), down the real path, for nobody's request,
					// or as task {job}'s result (a task the dev hook `task` started).
					controller.devEngineResult(
						text: note.userInfo?["text"] as? String ?? "",
						isError: note.userInfo?["error"] as? String != "0", job: note.userInfo?["job"] as? String)
				case "report":
					// Report a problem, written ({words: "1"}, {screenshot: "1"}) and logged as "report: written <file>";
					// {window: "1"} shows it, {mail: "1"} opens the Mail draft once it's written.
					MainActor.assumeIsolated {
						guard let self else { return }
						let model = self.reportWindow.model
						if note.userInfo?["window"] as? String == "1" {
							self.reportWindow.show()
						} else {
							model.start(config: controller.config, window: nil)
						}
						model.includesWords = note.userInfo?["words"] as? String == "1"
						model.includesScreenshot = note.userInfo?["screenshot"] as? String == "1"
						if note.userInfo?["mail"] as? String == "1" { model.write { model.email() } }
					}
				case "islandTasks":
					// The island's task cards, written to {out}.
					guard let out = note.userInfo?["out"] as? String else { return }
					controller.devIslandTasks(out: out)
				case "contextPack":
					// What a request would carry about the screen ({app}, default: the app in front), as the engine
					// reads it, written to {out} (Scripts/context-test.sh), with the read's time on a last line.
					guard let out = note.userInfo?["out"] as? String else { return }
					let name = note.userInfo?["app"] as? String
					let app = UIElements.app(named: name)
					DispatchQueue.global(qos: .userInitiated).async {
						let pack = app.map(ContextReader.read)
						let text = (pack?.note ?? "(no app)") + "\n(read in \(pack?.milliseconds ?? 0) ms)\n"
						try? Data(text.utf8).write(to: URL(fileURLWithPath: out))
					}
				case "focusedText":
					// The text of the field with the cursor in {app} (default: the app in front), written to {out}.
					guard let out = note.userInfo?["out"] as? String else { return }
					let name = note.userInfo?["app"] as? String
					DispatchQueue.global(qos: .userInitiated).async {
						let app = DispatchQueue.main.sync { UIElements.app(named: name) }
						let field = app.flatMap { UIElements.focused(in: $0) }
						let text: String? = field.flatMap { UIElements.attribute($0, kAXValueAttribute) }
						try? Data((text ?? "(no field)").utf8).write(to: URL(fileURLWithPath: out))
					}
				case "liveTest":
					// A listen on the real mic, nothing sent to the AI ({push: "1": as the talk key, for "seconds"; else
					// hands-free}), with "near" played by Zen itself from "nearAt" s at "nearVolume" (EchoLab.Near).
					// {listen: "0"} only plays "near": a spoken "Hey Zen, …" then runs the real pipeline, as a voice in
					// the room would (demo recordings), since Zen's own playback isn't in what the tap records.
					if let path = note.userInfo?["near"] as? String {
						EchoLab.play(
							EchoLab.Near(
								file: URL(fileURLWithPath: path),
								at: Double(note.userInfo?["nearAt"] as? String ?? "") ?? 1,
								volume: Float(note.userInfo?["nearVolume"] as? String ?? "") ?? 1))
					}
					if note.userInfo?["listen"] as? String == "0" { break }
					controller.testListenLive(
						isPush: note.userInfo?["push"] as? String == "1",
						seconds: Double(note.userInfo?["seconds"] as? String ?? "") ?? 6)
				case "transcribe":
					// Reads 16 kHz wavs with the loaded Parakeet ({files: paths, one a line; out: a file for "name<tab>text"
					// lines}): offline checks of what "Hey Zen" heard (`PixelZen --transcribe` loads a second model).
					guard let files = note.userInfo?["files"] as? String, let out = note.userInfo?["out"] as? String
					else {
						return
					}
					Task.detached(priority: .utility) {
						var lines: [String] = []
						for path in files.split(separator: "\n").map(String.init) {
							let url = URL(fileURLWithPath: path)
							var text = "(unreadable)"
							if let file = try? AVAudioFile(forReading: url),
								let buffer = AVAudioPCMBuffer(
									pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
								(try? file.read(into: buffer)) != nil, let channel = buffer.floatChannelData?[0]
							{
								let samples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
								text = (try? await ParakeetEngine.shared.transcribe(samples: samples)) ?? "(failed)"
							}
							lines.append("\(url.lastPathComponent)\t\(text)")
						}
						try? (lines.joined(separator: "\n") + "\n").write(
							toFile: out, atomically: true, encoding: .utf8)
					}
				case "echoLab":
					// Replays an echoRecord recording with a voice mixed in ({dir, near, gain, offset, shifts: "0,-20,20"}).
					guard let dir = note.userInfo?["dir"] as? String else { return }
					let shifts = (note.userInfo?["shifts"] as? String ?? "0").split(separator: ",").compactMap {
						Double($0.trimmingCharacters(in: .whitespaces))
					}
					EchoLab.lab(
						directory: URL(fileURLWithPath: dir),
						near: (note.userInfo?["near"] as? String).map { URL(fileURLWithPath: $0) },
						gain: Float(note.userInfo?["gain"] as? String ?? "") ?? 1,
						offset: Double(note.userInfo?["offset"] as? String ?? "") ?? 1, shiftsMs: shifts)
			#endif
			case "connectHeadset":
				// What the Connect / Reconnect button does, for paired headphones by Bluetooth address.
				guard let address = note.userInfo?["address"] as? String else { return }
				let name = note.userInfo?["name"] as? String ?? address
				controller.reconnect(MicrophoneCheck.SoundOnlyHeadset(name: name, address: address))
			case "stop": controller.stopEverything()
			case "resume": controller.resume()  // the menu's Resume, after a pause
			case "newConversation": controller.newConversation()
			case "sendToBackground": controller.sendToBackground()
			case "stopBackground": controller.stopTasks()
			case "state": Log.info(message: "dev state: \(controller.debugDescription)")
			case "mics":
				// The inputs as capture sees them, "uid|name|kind" (Scripts/dead-mic-test.sh picks a virtual one).
				let mics = MicrophoneCheck.devices().filter(\.isInput).map { device in
					let kind =
						device.isVirtual
						? "virtual" : device.isBuiltIn ? "builtin" : device.isBluetooth ? "bluetooth" : "other"
					return "\(device.uid)|\(device.name)|\(kind)"
				}
				Log.info(message: "dev mics: \(mics.joined(separator: " ; "))")
			case "clickTest":
				guard let session = self?.session else { return }
				let model = session.window.model
				ClickSelfTest.run(
					ClickSelfTest.Hooks(
						hud: controller.hud, island: session.island, pet: session.pet,
						isPetEnabled: { model.config.pet.enabled },
						setPetEnabled: { model.config.pet.enabled = $0 }), only: note.userInfo?["only"] as? String)
			case "checkForUpdates": self?.updates.checkNow()
			case "installUpdate": self?.updates.install()
			case "updateState":
				if let updates = self?.updates {
					Log.info(message: "dev update: \(updates.status) available \(updates.available?.build ?? 0)")
				}
			case "control":
				// Runs one computer-control action as the brain would ({json: ControlAction JSON, out: a file}) and
				// writes its result there, with any screenshots beside it: Scripts/control-test.sh drives the AX
				// tools this way, since only the app holds the Accessibility grant. With {job}, it's that task's (and
				// refused once it was stopped); without, it's yours, as if you had just asked Zen.
				guard let json = note.userInfo?["json"] as? String, let out = note.userInfo?["out"] as? String,
					let action = try? JSONDecoder().decode(ControlAction.self, from: Data(json.utf8))
				else { return Log.info(message: "dev control: needs json (a ControlAction) and out (a file path)") }
				let job = note.userInfo?["job"] as? String
				if job == nil { controller.computer.carryOn(owner: nil) }
				let started = Date()
				controller.computer.perform(action: action, owner: job) { result in
					if let permission = result.needs { controller.permissionNeeded(permission) }
					let seconds = String(format: "%.2f", Date().timeIntervalSince(started))
					var images: [String] = []
					for (index, path) in result.imagePaths.enumerated() {
						let copy = "\(out).\(index + 1).jpg"
						try? FileManager.default.removeItem(atPath: copy)
						try? FileManager.default.moveItem(atPath: path, toPath: copy)
						images.append(copy)
					}
					let files = images.isEmpty ? "" : " · " + images.joined(separator: " ")
					let header = "\(result.isError ? "ERROR" : "OK") in \(seconds) s\(files)"
					try? Data("\(header)\n\(result.text)\n".utf8).write(to: URL(fileURLWithPath: out))
				}
			case "pointer":
				// Drives Zen's pointer by itself ({do: begin|move|press|reach|type|rest|yield|end, x, y, w, h, kind:
				// press|type}): Scripts/pointer-test.sh checks the overlay without the brain or a real click.
				let info = note.userInfo ?? [:]
				func number(_ key: String) -> CGFloat { CGFloat(Double(info[key] as? String ?? "") ?? 0) }
				let point = CGPoint(x: number("x"), y: number("y"))
				let pointer = ZenPointer.shared
				switch info["do"] as? String ?? "" {
				case "begin": pointer.begin(owner: info["job"] as? String ?? "")
				case "move": pointer.moved(to: point)
				case "press": pointer.pressed(at: point)
				case "reach":
					let frame = CGRect(origin: point, size: CGSize(width: number("w"), height: number("h")))
					pointer.reach(frame: frame, kind: info["kind"] as? String == "type" ? .type : .press)
				case "type": pointer.typing()
				case "rest": pointer.rest()
				case "yield": pointer.yield()
				case "end": pointer.end()
				case "capture": ZenPointerOverlay.showsInCaptures = info["on"] as? String == "1"
				default: break
				}
				DispatchQueue.main.async {
					Log.info(
						message:
							"dev pointer: \(info["do"] as? String ?? "?") → \(pointer.isActive ? "up" : "down"), system pointer \(SystemCursor.isHidden ? "hidden" : "shown")"
					)
				}
			case "handsOn":
				// When you last pressed a key or a mouse button, Zen's own presses apart ({out}: a file for the line as
				// well): Scripts/hands-on-test.sh.
				let line = HandsOnWatch.shared.describe()
				Log.info(message: "dev handsOn: \(line)")
				if let out = note.userInfo?["out"] as? String {
					try? Data("\(line)\n".utf8).write(to: URL(fileURLWithPath: out))
				}
			case "axTree":
				// The raw Accessibility tree of an app's front window ({app, out, limit}), for tuning ui_elements.
				guard let out = note.userInfo?["out"] as? String else { return }
				let name = note.userInfo?["app"] as? String
				let limit = Int(note.userInfo?["limit"] as? String ?? "") ?? 400
				DispatchQueue.global(qos: .userInitiated).async {
					let app = DispatchQueue.main.sync { UIElements.app(named: name) }
					let text = app.flatMap { UIElements.frontWindow(of: $0) }.map { UIElements.dump($0, limit: limit) }
					try? Data((text ?? "no window").utf8).write(to: URL(fileURLWithPath: out))
				}
			case "setConfig":
				// Changes settings the way Settings does ({json: part of a config}), so a script can flip every switch.
				guard let model = self?.session?.window.model, let json = note.userInfo?["json"] as? String,
					let config = DevConfigPatch.apply(json: json, to: model.config)
				else { return Log.info(message: "dev setConfig: needs json, part of a config") }
				model.config = config
			case "openSettings":
				let pane = (note.userInfo?["pane"] as? String).flatMap(Pane.init(rawValue:))
				self?.session?.window.showSettings(pane: pane)
			case "closeWindow":
				self?.session?.window.close()
			case "windows":
				// Every window, for tracking down drawing behind the scenes: number, visible, alpha, what it hosts.
				for window in NSApp.windows {
					let content = window.contentView.map { String(describing: type(of: $0)).prefix(90) } ?? "-"
					Log.info(
						message:
							"dev window \(window.windowNumber): visible \(window.isVisible) alpha \(window.alphaValue) occluded \(!window.occlusionState.contains(.visible)) \(Int(window.frame.width))x\(Int(window.frame.height)) \(content)"
					)
				}
			case "openMenu":
				// The menu bar menu, open, for screenshots.
				self?.session?.statusItem.button?.performClick(nil)
			case "countLayouts":
				LayoutCounter.run(seconds: Double(note.userInfo?["seconds"] as? String ?? "") ?? 10)
			case "requestAccessibility": MacPermission.accessibility.request()
			case "requestScreenRecording": MacPermission.screenRecording.request()
			case "requestSystemAudio": MacPermission.systemAudio.request()
			case "permissions":
				let granted = MacPermission.allCases.filter(\.isGranted).map(\.rawValue).joined(separator: ", ")
				Log.info(message: "dev permissions granted: \(granted)")
			case "cameraIsland":
				// Every screen plays the 16-inch PROLED MacBook Pro's camera island ({on: "1"}) until {on: "0"}, with a
				// stand-in for Apple's capsule over the camera; {touch: "1"} as if the screen took touch, {busy: "1"|"0"}
				// as if an app had the microphone open or not (default: the real check). Scripts/island-test.sh.
				let info = note.userInfo ?? [:]
				if info["on"] as? String == "0" {
					CameraIsland.simulation = nil
				} else {
					let busy = info["busy"] as? String
					CameraIsland.simulation = CameraIsland.Simulation(
						takesTouch: info["touch"] as? String == "1", isAppleBusy: busy.map { $0 == "1" })
				}
				self?.session?.island.replace()
				let screens = NSScreen.screens.map { CameraIsland.describe(screen: $0) }.joined(separator: " | ")
				Log.info(message: "dev cameraIsland: \(CameraIsland.simulation == nil ? "off" : "on") · \(screens)")
			case "screens":
				// How Zen sees each screen (notch, camera island or neither, and what macOS reports), to {out} as well.
				let lines = NSScreen.screens.map { CameraIsland.describe(screen: $0) }
				for line in lines { Log.info(message: "dev screen: \(line)") }
				if let out = note.userInfo?["out"] as? String {
					try? Data((lines.joined(separator: "\n") + "\n").utf8).write(to: URL(fileURLWithPath: out))
				}
			case "island":
				// Opens the island ({open: "1"}, as the menu's Open Zen does) or folds it ({open: "0"}).
				guard let island = self?.session?.island else { return }
				if note.userInfo?["open"] as? String == "0" { island.collapse() } else { island.expand() }
			case "islandFrames":
				// Where the island's windows are, to {out}: Scripts/island-test.sh.
				guard let island = self?.session?.island else { return }
				let line = island.describeFrames()
				Log.info(message: "dev islandFrames: \(line)")
				if let out = note.userInfo?["out"] as? String {
					try? Data("\(line)\n".utf8).write(to: URL(fileURLWithPath: out))
				}
			default: Log.info(message: "dev: unknown action \(note.userInfo ?? [:])")
			}
		}
		// Show the voice bar in a phase for a few seconds: {phase, text, seconds[, context, activity, status]}.
		center.addObserver(forName: Constants.previewHUDNotification, object: nil, queue: .main) {
			[weak controller] note in
			guard let controller else { return }
			switch controller.state {
			case .idle, .starting: break
			case .listening, .thinking, .speaking: return  // never clobber a real session
			}
			let info = note.userInfo ?? [:]
			let seconds = (info["seconds"] as? NSNumber)?.doubleValue ?? Double(info["seconds"] as? String ?? "") ?? 4
			controller.hud.preview(
				phase: (info["phase"] as? String).flatMap(HUDPhase.init(rawValue:)) ?? .listening,
				text: info["text"] as? String ?? "",
				context: info["context"] as? String ?? "",
				step: info["activity"] as? String ?? "",
				status: (info["status"] as? String).flatMap { $0.isEmpty ? nil : $0 },
				seconds: max(0.5, min(seconds, 60)))
		}
	}

	// MARK: Menu

	// Accessibility clients (VoiceOver, window managers, launchers) inspect the menu bar from a background thread,
	// and AppKit then "opens" the menu there: rebuilding it off the main thread crashed the app. Off the main thread
	// the menu keeps its last contents.
	nonisolated func menuWillOpen(_ menu: NSMenu) {
		guard Thread.isMainThread else { return }
		MainActor.assumeIsolated {
			isMenuOpen = true
			rebuild(menu: menu)
		}
	}

	nonisolated func menuDidClose(_ menu: NSMenu) {
		guard Thread.isMainThread else { return }
		MainActor.assumeIsolated { isMenuOpen = false }
	}

	private func rebuild(menu: NSMenu) {
		guard let session else { return }
		menu.removeAllItems()
		menu.appearance = NSAppearance(named: .darkAqua)
		let controller = session.controller
		let config = session.window.model.config

		// Status header
		let (title, detail, color): (String, String, Color)
		switch controller.state {
		case .starting:
			switch readiness {
			case .checking, .started:
				(title, detail, color) = ("Starting…", "Connecting to \(config.engine.cliName)", .secondary)
			case .setupUnfinished:
				(title, detail, color) = ("Setup not finished", "Finish setup to start talking to Zen", .orange)
			case .claudeCodeNotReady:
				(title, detail, color) = (
					"\(config.engine.cliName) isn't ready", "Sign in again to start talking to Zen", .orange
				)
			}
		case .idle where controller.isWorkingInBackground || !controller.tasks.isEmpty:
			let count = controller.tasks.count
			(title, detail, color) = (
				"Ready · working in the background",
				count == 0 ? "Zen will come back when it's done" : "\(count) task\(count == 1 ? "" : "s") running",
				.green
			)
		case .idle:
			let talk =
				controller.wakeStatus.isListening
				? "Say “Hey Zen” or \(ShortcutState.shared.talkText)"
				: "\(ShortcutState.shared.talkText.prefix(1).uppercased() + ShortcutState.shared.talkText.dropFirst()) anywhere to talk"
			(title, detail, color) =
				config.isSilentMode
				? ("Ready · Silent", "Replies appear on screen, not spoken", .green) : ("Ready", talk, .green)
		case .listening(.dictation):
			(title, detail, color) = ("Dictating…", "Pasted where you're typing when it ends", .blue)
		case .listening:
			let hint =
				controller.hud.model.isHoldingTalkKey
				? "Let go of \(config.dictation.talkLabel) to send" : "Pause to send, Esc to cancel"
			(title, detail, color) = ("Listening…", hint, .blue)
		case .thinking:
			(title, detail, color) = (
				"Working…", controller.activity.isEmpty ? "Thinking" : controller.activity, .purple
			)
		case .speaking: (title, detail, color) = ("Speaking…", "Press Esc to stop", .teal)
		}
		switch readiness {
		case .setupUnfinished, .claudeCodeNotReady:
			menu.addItem(item(title: "Finish Setting Up Zen…", action: #selector(openOnboarding), symbol: "checklist"))
			menu.addItem(.separator())
		case .checking, .started:
			break
		}
		if let (_, problem) = MainActor.assumeIsolated({ ServiceHealth.shared.essentialProblem }) {
			let attention = item(
				title: problem.title + "…", action: #selector(openHealth), symbol: "exclamationmark.triangle")
			attention.toolTip = problem.detail
			menu.addItem(attention)
			menu.addItem(.separator())
		}
		if let release = updates.available {
			let update: NSMenuItem
			switch updates.status {
			case .ready:
				update = item(
					title: "Restart to Update to \(release.version)", action: #selector(installUpdate),
					symbol: "arrow.down.circle")
			case .downloading, .checking:
				update = item(title: "Downloading Zen \(release.version)…", action: nil, symbol: "arrow.down.circle")
				update.isEnabled = false
			case .installing:
				update = item(title: "Updating Zen…", action: nil, symbol: "arrow.down.circle")
				update.isEnabled = false
			case .manual, .idle, .upToDate:
				update = item(
					title: "Download Zen \(release.version)…", action: #selector(downloadUpdate),
					symbol: "arrow.down.circle")
			}
			update.toolTip = release.notes
			menu.addItem(update)
			menu.addItem(.separator())
		}
		let header = NSMenuItem()
		let isPetOut = config.pet.enabled
		let rest = MenuRest.line(
			isLicenseLocked: controller.isLicenseLocked, pausedUntil: controller.isPaused ? controller.pausedUntil : nil
		)
		let host = FirstClickHostingView(
			rootView: MenuHeader(
				title: rest?.title ?? (title == "Ready" ? "Zen is ready" : title),
				// What to do next ("Hold ⌥ anywhere to talk"): the engine has its own switch below.
				detail: rest?.detail ?? detail, color: color,
				isPetOut: readiness == .started && !controller.isLicenseLocked ? isPetOut : nil,
				togglePet: { [weak self, weak menu] in
					menu?.cancelTracking()
					guard let session = self?.session else { return }
					if isPetOut {
						session.pet.goBackToNotch()  // flies home, then turns off
					} else {
						session.window.model.config.pet.enabled = true
					}
				}))
		host.frame = NSRect(x: 0, y: 0, width: 280, height: 52)
		header.view = host
		menu.addItem(header)

		// Quick tiles: the four things done most, one click each. The first one follows the state.
		let (primaryTitle, primarySymbol): (String, String)
		switch controller.state {
		case .listening(.dictation): (primaryTitle, primarySymbol) = ("Talk", "mic.fill")
		case .listening: (primaryTitle, primarySymbol) = ("Send", "arrow.up.circle.fill")
		case .speaking: (primaryTitle, primarySymbol) = ("Interrupt", "mic.fill")
		case .thinking: (primaryTitle, primarySymbol) = ("Add", "plus.bubble.fill")
		case .starting, .idle: (primaryTitle, primarySymbol) = ("Talk", "mic.fill")
		}
		let talkHelp =
			config.shortcuts.talk.map { "Talk to Zen (\($0.plainText) anywhere)" }
			?? "Talk to Zen (or hold \(config.dictation.talkLabel) anywhere)"
		let wakeHelp: String = {
			guard config.wake.isEnabled else { return "Listen for “Hey Zen”: talk without a key" }
			if case .paused(let pause) = controller.wakeStatus { return "“Hey Zen” is paused: \(pause.reason)" }
			return "Zen is listening for “Hey Zen”. Click to stop"
		}()
		let isLocked = controller.isLicenseLocked
		let tiles = MenuTiles(tiles: [
			.init(
				id: "talk", title: primaryTitle, symbol: primarySymbol,
				isEnabled: controller.state != .starting && !isLocked, help: talkHelp,
				action: { [weak self, weak menu] in
					menu?.cancelTracking()
					self?.talkNow()
				}),
			.init(
				id: "wake", title: "Hey Zen", symbol: "waveform", isOn: config.wake.isEnabled, help: wakeHelp,
				action: { [weak self, weak menu] in
					self?.toggleWake()
					if let menu { self?.rebuild(menu: menu) }
				}),
			.init(
				id: "silent", title: "Silent",
				symbol: config.isSilentMode ? "speaker.slash.fill" : "speaker.wave.2.fill",
				isOn: config.isSilentMode,
				help: config.isSilentMode
					? "Replies show without being spoken. Click to hear them" : "Show replies without speaking them",
				action: { [weak self, weak menu] in
					self?.toggleSilent()
					if let menu { self?.rebuild(menu: menu) }
				}),
			.init(
				id: "pause", title: controller.isPaused ? "Resume" : "Pause",
				symbol: controller.isPaused ? "play.fill" : "moon.zzz.fill", isOn: controller.isPaused,
				isEnabled: !isLocked,
				help: controller.isPaused ? "Zen is paused. Click to wake it" : "Pause Zen for an hour",
				action: { [weak self, weak menu] in
					if self?.session?.controller.isPaused == true { self?.resumeZen() } else { self?.pauseZen() }
					if let menu { self?.rebuild(menu: menu) }
				}),
		])
		menu.addItem(viewItem(view: tiles, height: 66))
		menu.addItem(
			viewItem(
				view: MenuEngineSwitch(
					current: config.engine,
					pick: { [weak self, weak menu] engine in
						self?.session?.window.model.config.engine = engine
						if let menu { self?.rebuild(menu: menu) }
					}), height: 32))
		if isLocked {
			menu.addItem(.separator())
			menu.addItem(item(title: "Activate PixelZen…", action: #selector(openLicense), symbol: "key.fill"))
		}

		// While Zen is busy: stop it, or let it carry on out of sight.
		switch controller.state {
		case .listening, .thinking, .speaking:
			menu.addItem(.separator())
			menu.addItem(item(title: "Stop", action: #selector(stop), symbol: "stop.circle"))
			if controller.canSendToBackground {
				let background = item(
					title: "Send to Background", action: #selector(sendToBackground), symbol: "tray.and.arrow.down")
				background.toolTip =
					"Keep working on this while you do something else. Or say “send it to the background”."
				menu.addItem(background)
			}
		case .starting, .idle:
			break
		}

		// Work going on out of sight: the thread, and the tasks it started
		if controller.isWorkingInBackground || !controller.tasks.isEmpty {
			menu.addItem(.separator())
			menu.addItem(NSMenuItem.sectionHeader(title: "Working on"))
			if controller.isWorkingInBackground {
				let thread = item(
					title: truncated(
						text: controller.activity.isEmpty ? controller.workingPrompt : controller.activity),
					action: #selector(openThreads), symbol: "bubble.left")
				thread.toolTip = controller.workingPrompt
				menu.addItem(thread)
			}
			for (_, name) in controller.tasks {
				let task = item(title: truncated(text: name), action: #selector(openThreads), symbol: "hourglass")
				task.toolTip = "Task: \(name). Open Zen to see it or message it."
				menu.addItem(task)
			}
			if !controller.tasks.isEmpty {
				let count = controller.tasks.count
				menu.addItem(
					item(
						title: count == 1 ? "Stop Task" : "Stop \(count) Tasks", action: #selector(stopTasks),
						symbol: "xmark.circle"))
			}
		}

		menu.addItem(.separator())
		let newConversation = item(
			title: "New Conversation", action: #selector(newConversation), shortcut: config.shortcuts.newConversation,
			symbol: "square.and.pencil")
		newConversation.isEnabled = controller.state != .starting  // the brain only runs once Zen has started
		newConversation.toolTip = "Zen starts fresh. Earlier conversations stay in Zen's window"
		menu.addItem(newConversation)
		if config.dictation.isEnabled {
			let pasteLast = item(
				title: "Paste Last Dictation", action: #selector(pasteLastDictation),
				shortcut: config.shortcuts.pasteLastDictation, symbol: "doc.on.clipboard")
			pasteLast.isEnabled = controller.dictations.last != nil
			pasteLast.toolTip = controller.dictations.last?.text
			menu.addItem(pasteLast)
		}

		menu.addItem(.separator())
		// ⌘T while the menu is open, unless a shortcut that works anywhere was set for it.
		let openZen = item(
			title: "Open Zen", action: #selector(openThreads), key: "t", symbol: "bubble.left.and.text.bubble.right")
		if let shortcut = config.shortcuts.openZen { apply(shortcut: shortcut, item: openZen) }
		openZen.toolTip = "Your conversations, tasks and what Zen did"
		menu.addItem(openZen)
		menu.addItem(item(title: "Settings", action: #selector(openSettings), key: ",", symbol: "gearshape"))
		menu.addItem(
			item(title: "Check for Updates", action: #selector(checkForUpdates), symbol: "arrow.triangle.2.circlepath"))
		let report = item(
			title: "Report a Problem…", action: #selector(reportProblem), symbol: "exclamationmark.bubble")
		report.toolTip = "A file with versions, timings and recent errors, shown to you first, for an email to us"
		menu.addItem(report)
		menu.addItem(item(title: "Quit PixelZen", action: #selector(quit), key: "q", symbol: "power"))
	}

	/// A row drawn in SwiftUI (the status card, the tiles, the engine switch).
	private func viewItem<V: View>(view: V, height: CGFloat) -> NSMenuItem {
		let item = NSMenuItem()
		let host = FirstClickHostingView(rootView: view)
		host.frame = NSRect(x: 0, y: 0, width: 280, height: height)
		item.view = host
		return item
	}

	private func truncated(text: String, limit: Int = 46) -> String {
		let line = text.replacingOccurrences(of: "\n", with: " ")
		return line.count > limit ? String(line.prefix(limit)) + "…" : line
	}

	private func symbolImage(name: String) -> NSImage? {
		let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
			.withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
		image?.isTemplate = true
		return image
	}

	private func item(
		title: String, action: Selector?, key: String = "", shortcut: Shortcut? = nil, symbol: String? = nil
	) -> NSMenuItem {
		let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
		item.target = self
		if let shortcut { apply(shortcut: shortcut, item: item) }
		// Pixel type (with three dots: the font has no "…"), and an icon on every row.
		item.attributedTitle = NSAttributedString(
			string: PixelText.drawable(title.uppercased()), attributes: [.font: Pixel.nsFont(19)])
		if let symbol { item.image = symbolImage(name: symbol) }
		return item
	}

	/// Shows a configured shortcut next to its menu item (keys a menu can't show are left off).
	private func apply(shortcut: Shortcut, item: NSMenuItem) {
		guard let key = shortcut.menuKeyEquivalent else { return }
		item.keyEquivalent = key
		item.keyEquivalentModifierMask = shortcut.menuModifierMask
	}

	@objc private func talkNow() { session?.controller.talkNow() }
	@objc private func pauseZen() { session?.controller.pause(minutes: 60) }
	@objc private func resumeZen() { session?.controller.resume() }
	@objc private func stop() { session?.controller.stopEverything() }
	@objc private func newConversation() { session?.controller.newConversation() }
	@objc private func sendToBackground() { session?.controller.sendToBackground() }
	@objc private func stopTasks() { session?.controller.stopTasks() }
	@objc private func pasteLastDictation() { session?.controller.pasteLastDictation() }

	// Switches go through the settings model, so the window, config and controller stay in sync.
	@objc private func toggleSilent() {
		session?.window.model.config.isSilentMode.toggle()
	}

	@objc private func toggleWake() {
		guard let model = session?.window.model else { return }
		model.config.wake.isEnabled.toggle()
		model.config.wake.hasOffered = true
	}

	@objc private func pickVoice(_ sender: NSMenuItem) {
		guard let raw = sender.representedObject as? String, let id = TextToSpeechProviderID(rawValue: raw) else {
			return
		}
		session?.window.model.config.textToSpeech.provider = id
	}

	@objc private func pickModel(_ sender: NSMenuItem) {
		guard let id = sender.representedObject as? String, let model = ClaudeModel(rawValue: id) else { return }
		session?.window.model.config.claudeModel = model
	}

	@MainActor @objc private func openSettings() { session?.window.showSettings() }
	/// Signed in with a plan: the License pane in Settings. Otherwise the sign-in window.
	@MainActor @objc private func openLicense() {
		if license.isLicensed, license.isSignedIn || License.isBypassed, let session {
			session.window.showSettings(pane: .account)
			return
		}
		licenseWindow.quitsWhenClosedUnlicensed = !license.isLicensed && !canRunWithoutPlan
		licenseWindow.onActivated = { [weak self] in self?.licenseActivated() }
		licenseWindow.show()
	}

	@MainActor @objc private func openThreads() { session?.window.showThreads() }

	@objc private func openOnboarding() {
		showOnboarding(step: .welcome)
	}

	@objc private func downloadUpdate() { updates.openDownload() }

	@objc private func installUpdate() { updates.install() }

	@MainActor @objc private func checkForUpdates() { updates.checkNow() }

	@MainActor @objc private func reportProblem() {
		Log.info(message: "report: opened")
		reportWindow.show()
	}

	@MainActor @objc private func openHealth() {
		session?.window.showSettings(pane: .ai)
		ServiceHealth.shared.run(config: session?.window.model.config ?? Config.stored())
	}

	@objc private func quit() { NSApp.terminate(nil) }
}
