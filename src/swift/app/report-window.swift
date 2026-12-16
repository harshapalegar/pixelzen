import AppKit
import ScreenCaptureKit
import SwiftUI

/// Report a problem's window (FOUNDATION-PLAN §8): the report in full, a tick for your words and one for a screenshot,
/// then Email Report (a draft in your own Mail, with the file attached) or Show in Finder. Nothing is uploaded.
@MainActor final class ReportWindowController: NSObject, NSWindowDelegate {
	private var window: NSWindow?
	let model = ReportModel()
	/// The settings as they are now, read as the window opens.
	var config: () -> Config = { Config.stored() }

	func show() {
		let window = self.window ?? makeWindow()
		self.window = window
		model.start(config: config(), window: window)
		AppPresence.show(window: window)
	}

	private func makeWindow() -> NSWindow {
		let window = NSWindow(
			contentRect: AppPresence.fittedRect(size: NSSize(width: 680, height: 640)),
			styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
		window.title = "Report a Problem"
		window.titlebarAppearsTransparent = true
		window.titleVisibility = .hidden
		window.backgroundColor = NSColor(ZenColor.window)
		window.isReleasedWhenClosed = false
		window.delegate = self
		window.contentView = NSHostingView(rootView: ReportView(model: model))
		window.center()
		return window
	}

	func windowWillClose(_ notification: Notification) {
		AppPresence.windowClosed()
	}
}

@MainActor final class ReportModel: ObservableObject {
	@Published private(set) var text = "Writing the report…"
	@Published var includesWords = false {
		didSet { if includesWords != oldValue { write() } }
	}
	@Published var includesScreenshot = false {
		didSet { if includesScreenshot != oldValue { write() } }
	}
	@Published private(set) var status = ""
	@Published private(set) var file: URL?
	private(set) var screenshot: URL?
	private var facts: ProblemReport.Facts?
	private var config = Config.stored()
	private weak var window: NSWindow?
	/// The report's name for this window: written again as the ticks change, never a new file each time.
	private var name = ""
	private var writing: Task<Void, Never>?

	func start(config: Config, window: NSWindow?) {
		self.config = config
		self.window = window
		name = "PixelZen report \(ProblemReport.stamp(Date()).replacingOccurrences(of: ":", with: "."))"
		facts = nil
		file = nil
		status = ""
		write()
	}

	/// Writes the report (and the screenshot, when ticked) and shows what was written.
	func write(then done: (() -> Void)? = nil) {
		writing?.cancel()
		let includesWords = includesWords
		let includesScreenshot = includesScreenshot
		writing = Task { [weak self] in
			guard let self else { return }
			if self.facts == nil { self.facts = await Self.gather(config: self.config) }
			guard let facts = self.facts, !Task.isCancelled else { return }
			self.status = ""  // what was said of the last one ("No screenshot…") may no longer be true
			let folder = ProblemReport.folder
			PrivateFolder.prepare(Constants.zenDirectory)
			PrivateFolder.prepare(folder)
			let picture = folder.appendingPathComponent("\(self.name).png")
			var hasScreenshot = false
			if includesScreenshot {
				hasScreenshot = await Self.captureScreen(to: picture, leavingOut: self.window)
				if !hasScreenshot { self.status = "No screenshot: Zen needs Screen Recording for it." }
			} else {
				try? FileManager.default.removeItem(at: picture)
			}
			self.screenshot = hasScreenshot ? picture : nil
			let log = await Task.detached(priority: .userInitiated) { Self.readLog() }.value
			guard !Task.isCancelled else { return }
			let text = ProblemReport.text(
				facts: facts, log: log, includesWords: includesWords, hasScreenshot: hasScreenshot)
			let file = folder.appendingPathComponent("\(self.name).txt")
			do {
				try Data(text.utf8).write(to: file, options: .atomic)
				try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
				self.file = file
				self.text = text
				let lines = text.split(separator: "\n", omittingEmptySubsequences: false).count
				Log.info(
					message:
						"report: written \(file.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")) (\(lines) lines; words \(includesWords ? "yes" : "no"); screenshot \(hasScreenshot ? "yes" : "no"))"
				)
			} catch {
				self.status = "Couldn't write the report: \(error.localizedDescription)"
				Log.info(message: "report: couldn't write: \(error.localizedDescription)")
			}
			done?()
		}
	}

	/// A draft in Mail to hello@pixelzen.app with the report (and screenshot) attached. Without Mail set up, an email
	/// opens without them and Finder shows the files to attach.
	func email() {
		guard let file else { return }
		var items: [Any] = [Self.body(facts: facts) as NSString, file as NSURL]
		if let screenshot { items.append(screenshot as NSURL) }
		if let service = NSSharingService(named: .composeEmail), service.canPerform(withItems: items) {
			service.recipients = [ProblemReport.address]
			service.subject = "PixelZen problem report (\(facts?.app ?? ""))"
			service.perform(withItems: items)
			status = "A draft is open in Mail. Nothing is sent until you press Send."
			Log.info(message: "report: mail draft opened")
		} else {
			var parts = URLComponents()
			parts.scheme = "mailto"
			parts.path = ProblemReport.address
			parts.queryItems = [
				URLQueryItem(name: "subject", value: "PixelZen problem report (\(facts?.app ?? ""))"),
				URLQueryItem(name: "body", value: Self.body(facts: facts)),
			]
			if let url = parts.url { NSWorkspace.shared.open(url) }
			NSWorkspace.shared.activateFileViewerSelecting([file] + (screenshot.map { [$0] } ?? []))
			status = "Attach the report from Finder to the email that opened."
			Log.info(message: "report: no Mail draft; opened an email and showed the files")
		}
	}

	func showInFinder() {
		guard let file else { return }
		NSWorkspace.shared.activateFileViewerSelecting([file] + (screenshot.map { [$0] } ?? []))
	}

	static func body(facts: ProblemReport.Facts?) -> String {
		"""
		Hi PixelZen team,

		What went wrong:


		The report is attached (PixelZen \(facts?.app ?? ""), macOS \(facts?.macOS ?? "")).
		"""
	}

	// MARK: Reading the Mac

	/// The last two log files, oldest first.
	nonisolated static func readLog() -> [String] {
		let files = [Constants.logFile.appendingPathExtension("1"), Constants.logFile]
		return files.flatMap { file -> [String] in
			guard let data = try? Data(contentsOf: file) else { return [] }
			return String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
		}
	}

	/// Local voice providers actually in use (stored legacy cloud choices map to Parakeet / Kokoro).
	static func voiceSummary(config: Config) -> String {
		"Voice: hears with \(SpeechToTextProviders.chosen(config: config).id.rawValue), "
			+ "speaks with \(TextToSpeechProviders.chosen(config: config).id.rawValue)"
	}

	static func gather(config: Config) async -> ProblemReport.Facts {
		var facts = ProblemReport.Facts()
		let info = Bundle.main.infoDictionary
		let version = info?["CFBundleShortVersionString"] as? String ?? "dev"
		facts.app = "\(version) (\(info?["CFBundleVersion"] as? String ?? "?"))"
		facts.macOS = ProcessInfo.processInfo.operatingSystemVersionString
			.replacingOccurrences(of: "Version ", with: "")
		let memory = "\(ProcessInfo.processInfo.physicalMemory / 1_073_741_824) GB memory"
		facts.mac = [sysctl("hw.model"), sysctl("machdep.cpu.brand_string"), memory].compactMap { $0 }
			.joined(separator: " · ")
		facts.freeDisk = DiskWarning.freeBytes()
		async let claude = ClaudeCode.version()
		async let codex = CodexCLI.version()
		let signIn: String
		switch ServiceHealth.shared.status(item: .engineAccount) {
		case .ok(let plan): signIn = "signed in (\(plan))"
		case .problem(let problem): signIn = problem.title
		case .unknown, .checking: signIn = "sign-in not checked yet"
		}
		facts.engines = [
			"Engine: \(config.engine.title), \(signIn)\(config.isEngineFallbackEnabled ? "; offers the other at a limit" : "")",
			"Claude Code \(await claude ?? "not installed") · Codex \(await codex ?? "not installed")",
		]
		let models = VoiceModels.shared
		facts.voice = [
			voiceSummary(config: config),
			VoiceModels.Model.allCases.map { model in
				let state: String
				switch models.state(model) {
				case .ready: state = "ready"
				case .waiting: state = "waiting"
				case .downloading(let fraction): state = "downloading \(Int(fraction * 100))%"
				case .preparing: state = "getting ready"
				case .failed(let reason): state = "failed: \(reason)"
				}
				return "\(model.name) \(state)"
			}.joined(separator: " · "),
		]
		facts.permissions = [MacPermission.microphone, .accessibility, .screenRecording, .systemAudio].map {
			"\($0.title) \($0.isGranted ? "on" : "off")"
		}
		facts.settings = [
			"Hey Zen \(config.wake.isEnabled ? "on" : "off")", "silent mode \(config.isSilentMode ? "on" : "off")",
			"dictation \(config.dictation.isEnabled ? "on" : "off")",
			"mic \(config.microphone == nil ? "the system's" : "chosen")",
			"follow-up listening \(config.isFollowUpEnabled ? "on" : "off")",
			"Zen on the desktop \(config.pet.enabled ? "on" : "off")",
		]
		return facts
	}

	private static func sysctl(_ name: String) -> String? {
		var size = 0
		guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
		var value = [CChar](repeating: 0, count: size)
		guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
		return String(cString: value)
	}

	/// The main display as a PNG, without this window. False without Screen Recording.
	static func captureScreen(to url: URL, leavingOut window: NSWindow?) async -> Bool {
		guard CGPreflightScreenCaptureAccess() else { return false }
		do {
			let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
			let mainID = CGMainDisplayID()
			guard let display = content.displays.first(where: { $0.displayID == mainID }) ?? content.displays.first
			else { return false }
			let left = content.windows.filter { $0.windowID == CGWindowID(window?.windowNumber ?? -1) }
			let filter = SCContentFilter(display: display, excludingWindows: left)
			let config = SCStreamConfiguration()
			config.width = Int(CGFloat(display.width) * CGFloat(filter.pointPixelScale))
			config.height = Int(CGFloat(display.height) * CGFloat(filter.pointPixelScale))
			let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
			guard
				let destination = CGImageDestinationCreateWithURL(
					url as CFURL, UTType.png.identifier as CFString, 1, nil)
			else { return false }
			CGImageDestinationAddImage(destination, image, nil)
			guard CGImageDestinationFinalize(destination) else { return false }
			try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
			return true
		} catch {
			Log.info(message: "report: no screenshot: \(error.localizedDescription)")
			return false
		}
	}
}

struct ReportView: View {
	@ObservedObject var model: ReportModel

	var body: some View {
		VStack(alignment: .leading, spacing: 12) {
			PixelText("Report a problem", size: 26, tracking: 0.04)
			Text(
				"This is everything the report holds. Nothing leaves this Mac until you press Send in Mail, and it only goes to \(ProblemReport.address)."
			)
			.font(.system(size: 12)).foregroundStyle(ZenColor.muted).fixedSize(horizontal: false, vertical: true)
			ScrollView {
				Text(model.text)
					.font(.system(size: 11, design: .monospaced))
					.foregroundStyle(ZenColor.dial)
					.textSelection(.enabled)
					.frame(maxWidth: .infinity, alignment: .leading)
					.padding(12)
			}
			.background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.06)))
			Toggle("Add what you said and Zen's replies (the last two days)", isOn: $model.includesWords)
			Toggle("Add a screenshot of your screen", isOn: $model.includesScreenshot)
			Text("No audio goes with it: Zen doesn't keep any.").font(.system(size: 11)).foregroundStyle(ZenColor.muted)
			HStack(spacing: 10) {
				Text(model.status).font(.system(size: 11)).foregroundStyle(ZenColor.muted).lineLimit(2)
				Spacer()
				Button("Show in Finder") { model.showInFinder() }.disabled(model.file == nil)
				Button("Email Report…") { model.email() }.keyboardShortcut(.defaultAction).disabled(model.file == nil)
			}
		}
		.padding(.horizontal, 22)
		.padding(.top, 30)
		.padding(.bottom, 18)
		.frame(minWidth: 520, minHeight: 480)
		.environment(\.colorScheme, .dark)
	}
}
