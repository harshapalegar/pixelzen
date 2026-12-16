import AppKit
import UserNotifications

/// A published release, as served by pixelzen.app/latest.json (website/public/latest.json).
struct Release: Decodable, Equatable {
	let version: String
	/// Monotonic build number (CFBundleVersion); the only thing compared.
	let build: Int
	/// The DMG.
	let url: URL
	/// Hex SHA-256 of the DMG: an update is only installed when the download matches it.
	var sha256: String? = nil
	let minimumSystemVersion: String?
	let notes: String?
	/// A fix that shouldn't wait: installs after a minute of quiet even with automatic updates off.
	var critical: Bool? = nil
	/// When it was published (ISO 8601). Every plan includes every release.
	var releasedAt: String? = nil

	/// Whether this release should be offered to an app at `currentBuild` on macOS `systemVersion`.
	func isUpdate(currentBuild: Int, systemVersion: OperatingSystemVersion) -> Bool {
		guard build > currentBuild else { return false }
		guard let minimumSystemVersion else { return true }
		let minimum = minimumSystemVersion.split(separator: ".").map { Int($0) ?? 0 } + [0, 0, 0]
		let system = [systemVersion.majorVersion, systemVersion.minorVersion, systemVersion.patchVersion]
		return !system.lexicographicallyPrecedes(minimum.prefix(3))
	}
}

/// Keeps Zen up to date. Checks the feed at launch, every few hours and on request. A newer release is
/// downloaded and checked in the background (see `UpdateInstaller`), then installed in place and relaunched
/// once Zen is idle (or right away from "Restart to Update"). When Zen can't update itself (a dev build, or a
/// folder it can't write to), it falls back to a notification and the menu item that open the DMG.
final class UpdateChecker: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
	enum Status: Equatable {
		case idle
		case checking
		case upToDate
		case downloading
		/// Downloaded and checked; installs when Zen is idle, or from "Restart to Update".
		case ready
		case installing
		/// Can't update itself; the release is offered as a download instead.
		case manual(String)
	}

	/// The app's own updater (the tests make their own, which only check and notify).
	static let shared = UpdateChecker(installsUpdates: true)

	/// The newer release, once one is found.
	@Published private(set) var available: Release?
	@Published private(set) var status = Status.idle
	var onChange: (() -> Void)?
	/// Whether Zen is quiet enough to restart: nothing listening, working or open (set by the app).
	var isIdle: () -> Bool = { false }
	/// Settings → General → Install updates automatically.
	var isAutomatic: () -> Bool = { true }
	/// Shows a short message in the voice bar (set by the app), with a button when there's something to do.
	var announce: (_ title: String, _ detail: String, _ action: HUDAction?) -> Void = { _, _, _ in }

	/// What the last "Check for Updates" found, in a sentence: shown under the button in Settings → Account, so a
	/// check from there always answers there (the voice bar's notice is easy to miss behind the window).
	@Published private(set) var manualResult: String?
	/// A check you asked for is running (Settings shows a spinner and the button waits).
	@Published private(set) var isCheckingManually = false

	private func say(_ title: String, _ detail: String, action: HUDAction? = nil, isManual: Bool) {
		guard isManual else { return }
		manualResult = detail.isEmpty ? title : "\(title). \(detail)"
		announce(title, detail, action)
	}

	private func sayReady(isManual: Bool) {
		say(
			"PixelZen \(available?.version ?? "") is ready", "Restart Zen to finish updating.",
			action: HUDAction(title: "Restart") { [weak self] in self?.install() }, isManual: isManual)
	}

	private let feedURL: URL
	/// Read when `feedURL` isn't there (404): the default feed falls back to the one older copies read.
	private let fallbackFeedURL: URL?
	private let session: URLSession
	private let currentBuild: Int?
	private let defaults: UserDefaults
	private let installsUpdates: Bool
	/// Where Zen may replace itself, and how it gets a release ready there (tests pass their own).
	private let location: () -> Result<URL, UpdateInstaller.Failure>
	private let get: (Release, URL, URLSession) async throws -> URL
	/// Shows the notification; the default posts a macOS notification (tests pass their own).
	private let present: (Release) async -> Bool
	private var timer: Timer?
	private var installTimer: Timer?
	private var staged: URL?
	/// Consecutive minutes Zen has been idle with an update ready.
	private var idleMinutes = 0
	/// The "update ready" card has been shown for the staged update.
	private var hasAnnouncedReady = false
	/// With an update ready, the feed is being read for a newer one.
	private var isLookingForNewer = false
	private static let notifiedBuildKey = "ZenNotifiedUpdateBuild"
	private static let updatedFromKey = "ZenUpdatedFromVersion"
	/// Dev-only override, to try updates against a local feed: `defaults write com.pixelzen.app ZenUpdateFeedURL <url>`.
	static let feedOverrideKey = "ZenUpdateFeedURL"
	fileprivate static let notificationCategory = "update"

	static var currentVersion: String {
		Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
	}

	init(
		feedURL: URL? = nil, fallbackFeedURL: URL? = nil, session: URLSession = .shared,
		currentBuild: Int? = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String).flatMap { Int($0) },
		defaults: UserDefaults = .standard, installsUpdates: Bool = false,
		location: @escaping () -> Result<URL, UpdateInstaller.Failure> = UpdateInstaller.installableLocation,
		get: @escaping (Release, URL, URLSession) async throws -> URL = UpdateInstaller.get(
			release:replacing:session:),
		present: ((Release) async -> Bool)? = nil
	) {
		let override = defaults.string(forKey: Self.feedOverrideKey).flatMap { URL(string: $0) }
		self.feedURL = feedURL ?? override ?? Constants.updateFeedURL
		// A feed chosen on purpose (a test, a local feed) has no fallback unless one is given.
		self.fallbackFeedURL =
			fallbackFeedURL ?? (feedURL == nil && override == nil ? Constants.legacyUpdateFeedURL : nil)
		self.session = session
		self.currentBuild = currentBuild
		self.defaults = defaults
		self.installsUpdates = installsUpdates
		self.location = location
		self.get = get
		self.present = present ?? UpdateChecker.postNotification
		super.init()
	}

	func start() {
		// Unbundled runs (swift run, tests) have no build number to compare.
		guard currentBuild != nil, Bundle.main.bundleIdentifier != nil else { return }
		UNUserNotificationCenter.current().delegate = self
		announceFinishedUpdate()
		let timer = Timer(timeInterval: Constants.updateCheckSeconds, repeats: true) { [weak self] _ in
			Task { await self?.check() }
		}
		RunLoop.main.add(timer, forMode: .common)
		self.timer = timer
		Task.detached(priority: .utility) { [self] in
			try? await Task.sleep(nanoseconds: 10 * 1_000_000_000)  // stay out of the way of launch
			if installsUpdates, case .success(let current) = location() {
				await UpdateInstaller.cleanUp(beside: current)
			}
			await check()
		}
	}

	/// The menu's and Settings' "Check for Updates": says so when Zen is already current.
	@MainActor func checkNow() {
		guard !isCheckingManually else { return }
		Log.info(message: "update: checking (asked)")
		isCheckingManually = true
		manualResult = nil
		announce("Checking for updates…", "", nil)
		Task { @MainActor in
			await check(isManual: true)
			isCheckingManually = false
		}
	}

	/// Debug aid for `--render-settings`: shows an update as ready, without downloading anything.
	func showPreview(release: Release) {
		available = release
		status = .ready
	}

	func openDownload() {
		guard let available else { return }
		NSWorkspace.shared.open(available.url)
	}

	/// Reads the feed once: updates `available` (calling `onChange` when it changes), then gets a newer
	/// release ready to install, or notifies about it once when Zen can't update itself.
	@MainActor func check(isManual: Bool = false) async {
		guard let currentBuild else {
			say("Can't check for updates", "This build has no version number (a development run).", isManual: isManual)
			return
		}
		switch status {
		case .checking:
			say("Already checking", "Zen will say what it finds.", isManual: isManual)
			return
		case .downloading:
			say(
				"Downloading PixelZen \(available?.version ?? "")", "It installs by itself once it's ready.",
				isManual: isManual)
			return
		case .installing:
			say("Installing the update", "Zen restarts in a moment.", isManual: isManual)
			return
		case .ready:
			sayReady(isManual: isManual)
			await lookForNewer(isManual: isManual)
			return
		case .idle, .upToDate, .manual: break
		}
		let previous = status
		status = .checking
		do {
			let (data, code) = try await fetchFeed()
			guard code == 200 else {
				status = previous
				Log.info(message: "update check: \(feedURL.absoluteString) answered \(code)")
				say(
					"Couldn't check for updates",
					code == 404
						? "pixelzen.app has no update information yet. Try again later."
						: "pixelzen.app answered with an error (\(code)). Try again later.",
					isManual: isManual)
				return
			}
			let release = try JSONDecoder().decode(Release.self, from: data)
			let update =
				release.isUpdate(
					currentBuild: currentBuild, systemVersion: ProcessInfo.processInfo.operatingSystemVersion)
				? release : nil
			guard let update else {
				status = .upToDate
				if available != nil {
					available = nil
					onChange?()
				}
				say("Zen is up to date", "You have the latest version, \(Self.currentVersion).", isManual: isManual)
				return
			}
			if update != available {
				available = update
				onChange?()
			}
			await prepare(release: update, isManual: isManual)
		} catch {
			status = previous
			Log.info(message: "update check failed: \(error.localizedDescription)")
			say("Couldn't check for updates", error.localizedDescription, isManual: isManual)
		}
	}

	/// An update is ready and waits for a quiet moment, or for you. A newer one takes its place: with automatic updates
	/// off, a critical fix published meanwhile was never noticed. Nothing changes until the newer one is ready too.
	@MainActor private func lookForNewer(isManual: Bool) async {
		guard installsUpdates, !isLookingForNewer, let currentBuild, let waiting = available else { return }
		isLookingForNewer = true
		defer { isLookingForNewer = false }
		do {
			let (data, code) = try await fetchFeed()
			guard code == 200 else { return }
			let release = try JSONDecoder().decode(Release.self, from: data)
			guard release.build > waiting.build,
				release.isUpdate(
					currentBuild: currentBuild, systemVersion: ProcessInfo.processInfo.operatingSystemVersion),
				case .success(let current) = location()
			else { return }
			Log.info(message: "update: \(release.version) (\(release.build)) is out while \(waiting.version) waits")
			let newer = try await get(release, current, session)
			guard status == .ready, available == waiting else {
				try? FileManager.default.removeItem(at: newer)  // the waiting one is being installed
				return
			}
			if let staged, staged != newer { try? FileManager.default.removeItem(at: staged) }
			staged = newer
			available = release
			Log.info(message: "update: \(release.version) (\(release.build)) ready to install instead")
			scheduleInstall()
			sayReady(isManual: isManual)
			onChange?()
		} catch {
			Log.info(message: "update: kept \(waiting.version), no newer one: \(error.localizedDescription)")
		}
	}

	/// The feed's body and HTTP status; the older feed's where the new one isn't there.
	private func fetchFeed() async throws -> (Data, Int) {
		let (data, code) = try await fetch(feedURL)
		guard code == 404, let fallbackFeedURL else { return (data, code) }
		// Not published yet (it is from the first release made with the new release.sh): the older feed has
		// the same releases in the same shape.
		Log.info(
			message:
				"update check: \(feedURL.lastPathComponent) isn't published yet, reading \(fallbackFeedURL.lastPathComponent)"
		)
		return try await fetch(fallbackFeedURL)
	}

	/// The feed's body and HTTP status, never from a cache.
	private func fetch(_ url: URL) async throws -> (Data, Int) {
		var request = URLRequest(url: url)
		request.cachePolicy = .reloadIgnoringLocalCacheData
		request.timeoutInterval = 20
		let (data, response) = try await session.data(for: request)
		return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
	}

	/// Downloads and checks the release so it can be installed; otherwise offers it as a download.
	@MainActor private func prepare(release: Release, isManual: Bool = false) async {
		let download = HUDAction(title: "Download") { [weak self] in self?.openDownload() }
		guard installsUpdates else {
			status = .manual("Download it from pixelzen.app.")
			say("PixelZen \(release.version) is out", "Download it to update.", action: download, isManual: isManual)
			await notify(release: release)
			return
		}
		let current: URL
		switch location() {
		case .success(let url): current = url
		case .failure(let failure):
			status = .manual(failure.localizedDescription)
			say(
				"PixelZen \(release.version) is out", failure.localizedDescription, action: download,
				isManual: isManual)
			await notify(release: release)
			onChange?()
			return
		}
		status = .downloading
		onChange?()
		say(
			"Downloading PixelZen \(release.version)", "Zen asks before it restarts to install it.",
			isManual: isManual)
		do {
			staged = try await get(release, current, session)
			status = .ready
			Log.info(message: "update: \(release.version) (\(release.build)) ready to install")
			scheduleInstall()
		} catch {
			Log.info(message: "update: \(release.version) not installable: \(error.localizedDescription)")
			status = .manual(error.localizedDescription)
			say(
				"PixelZen \(release.version) is out", "Zen couldn't install it itself: \(error.localizedDescription)",
				action: download, isManual: isManual)
			await notify(release: release)
		}
		if isManual, status == .ready {
			manualResult = "PixelZen \(release.version) is ready. Restart Zen to finish updating."
			announce("Update ready", release.notes ?? "", nil)
		}
		onChange?()
	}

	/// Installs once Zen has been idle for two minutes in a row (checked every minute), when automatic.
	private func scheduleInstall() {
		installTimer?.invalidate()
		idleMinutes = 0
		hasAnnouncedReady = false
		let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
			guard let self, self.status == .ready else { return }
			let isCritical = self.available?.critical == true
			// Say once that it's ready (Restart / Later), the first time Zen is quiet.
			if !self.hasAnnouncedReady, self.isIdle() {
				self.hasAnnouncedReady = true
				self.announce("Update ready", self.available?.notes ?? "", nil)
			}
			guard self.isAutomatic() || isCritical else { return }
			self.idleMinutes = self.isIdle() ? self.idleMinutes + 1 : 0
			if self.idleMinutes >= (isCritical ? 1 : 2) { self.install() }
		}
		RunLoop.main.add(timer, forMode: .common)
		installTimer = timer
	}

	/// Swaps the new version in and relaunches. From the menu's "Restart to Update", or when idle.
	func install() {
		guard status == .ready, let staged, let available else { return }
		status = .installing
		onChange?()
		let current = Bundle.main.bundleURL
		do {
			try UpdateInstaller.install(staged: staged, replacing: current)
			defaults.set(Self.currentVersion, forKey: Self.updatedFromKey)
			Log.info(message: "update: installed \(available.version), relaunching")
			UpdateInstaller.relaunch(app: current)
			NSApp.terminate(nil)
		} catch {
			Log.info(message: "update: install failed: \(error.localizedDescription)")
			try? FileManager.default.removeItem(at: staged)
			self.staged = nil
			status = .manual("Couldn't replace the app: \(error.localizedDescription)")
			onChange?()
			announce("Couldn't install the update", "Download it from pixelzen.app instead.", nil)
		}
	}

	/// After a relaunch into a new version: say so once.
	private func announceFinishedUpdate() {
		guard let from = defaults.string(forKey: Self.updatedFromKey) else { return }
		defaults.removeObject(forKey: Self.updatedFromKey)
		guard from != Self.currentVersion else { return }
		Log.info(message: "update: now on \(Self.currentVersion) (from \(from))")
		guard WhatsNew.bundled(version: Self.currentVersion) == nil else { return }  // its What's new card says so
		DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
			self?.announce("Zen updated", "Now on version \(Self.currentVersion).", nil)
		}
	}

	@MainActor private func notify(release: Release) async {
		guard defaults.integer(forKey: Self.notifiedBuildKey) < release.build else { return }
		guard await present(release) else { return }
		defaults.set(release.build, forKey: Self.notifiedBuildKey)
		Log.info(message: "update available: \(release.version) (\(release.build))")
	}

	/// Asks for notification permission only now that there's something to say.
	private static func postNotification(release: Release) async -> Bool {
		let center = UNUserNotificationCenter.current()
		guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return false }
		let content = UNMutableNotificationContent()
		content.title = "Zen \(release.version) is available"
		content.body = release.notes.map { "\($0) Click to download." } ?? "Click to download the update."
		content.categoryIdentifier = notificationCategory
		let request = UNNotificationRequest(identifier: "update-\(release.build)", content: content, trigger: nil)
		do {
			try await center.add(request)
			return true
		} catch {
			Log.info(message: "update notification failed: \(error.localizedDescription)")
			return false
		}
	}

	func userNotificationCenter(
		_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
		withCompletionHandler completionHandler: @escaping () -> Void
	) {
		if response.notification.request.content.categoryIdentifier == Self.notificationCategory {
			DispatchQueue.main.async { self.openDownload() }
		}
		completionHandler()
	}

	/// Show the banner even though Zen (a menu bar app) counts as frontmost while its menu or windows are open.
	func userNotificationCenter(
		_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
		withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
	) {
		completionHandler([.banner, .sound])
	}
}
