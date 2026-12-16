import AVFoundation
import AppKit
import ApplicationServices

/// The macOS privacy permissions Zen uses. Child processes (the brain, Claude Code, osascript)
/// inherit them from PixelZen.app. Automation prompts appear per app the first time Zen controls it.
enum MacPermission: String, CaseIterable, Identifiable {
	case microphone, accessibility, screenRecording, systemAudio, folders, fullDiskAccess

	var id: String { rawValue }

	var title: String {
		switch self {
		case .microphone: return "Microphone"
		case .accessibility: return "Accessibility"
		case .screenRecording: return "Screen Recording"
		case .systemAudio: return "System Audio Recording"
		case .folders: return "Desktop, Documents & Downloads"
		case .fullDiskAccess: return "Full Disk Access"
		}
	}

	var icon: String {
		switch self {
		case .microphone: return "mic"
		case .accessibility: return "accessibility"
		case .screenRecording: return "rectangle.dashed"
		case .systemAudio: return "speaker.wave.2"
		case .folders: return "folder"
		case .fullDiskAccess: return "internaldrive"
		}
	}

	/// Why Zen asks, in a few words.
	var purpose: String {
		switch self {
		case .microphone: return "Hear you when you \(ShortcutState.shared.talkText)"
		case .accessibility: return "Notice the talk key in any app, and click and type for you"
		case .screenRecording: return "See your screen when a request needs it"
		case .systemAudio: return "Turn other apps down while you talk and Zen speaks"
		case .folders: return "Work with your files without stopping to ask mid-task"
		case .fullDiskAccess: return "Read Mail, Messages, Safari and other app data"
		}
	}

	enum Importance {
		/// Zen can't work without it.
		case required
		/// Zen works without it, but can't do much of what it's for.
		case recommended
		/// Extra reach for some requests.
		case optional

		var title: String {
			switch self {
			case .required: return "Required"
			case .recommended: return "Recommended"
			case .optional: return "Optional"
			}
		}
	}

	var importance: Importance {
		switch self {
		case .microphone: return .required
		case .accessibility, .screenRecording, .folders: return .recommended
		case .systemAudio, .fullDiskAccess: return .optional
		}
	}

	private var settingsAnchor: String {
		switch self {
		case .microphone: return "Privacy_Microphone"
		case .accessibility: return "Privacy_Accessibility"
		case .screenRecording: return "Privacy_ScreenCapture"
		case .systemAudio: return "Privacy_AudioCapture"
		case .folders: return "Privacy_FilesAndFolders"
		case .fullDiskAccess: return "Privacy_AllFiles"
		}
	}

	/// The folders macOS guards with a per-app prompt. Zen's tools read them through Zen, so an
	/// unanswered prompt would silently stall a request (worst of all a background one).
	private static let guardedFolders = ["Desktop", "Documents", "Downloads"].map {
		URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent($0)
	}
	/// Their TCC services, in the same order.
	private static let folderServices = ["Desktop", "Documents", "Downloads"].map {
		"kTCCServiceSystemPolicy\($0)Folder"
	}
	/// Whether Zen has asked for the folders. Only read when TCC's preflight isn't there. Cleared with the grants on
	/// a signer change (`SignerChange`).
	static let foldersRequestedKey = "hasRequestedFolderAccess"

	var isGranted: Bool {
		switch self {
		case .microphone:
			return AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
		case .accessibility:
			return AXIsProcessTrusted()
		case .screenRecording:
			return CGPreflightScreenCaptureAccess()
		case .systemAudio:
			return SystemAudioAccess.status() == .granted
		case .fullDiskAccess:
			// TCC's preflight answers without touching anything. Only when it can't say: try the TCC database, which is
			// readable only with it (each refused read is a sandbox denial in the system log, so not every few seconds).
			switch TCCPreflight.status(service: "kTCCServiceSystemPolicyAllFiles") {
			case .granted: return true
			case .denied: return false
			case .unknown, nil:
				let tcc = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db")
				return (try? FileHandle(forReadingFrom: tcc))?.readData(ofLength: 1).isEmpty == false
			}
		case .folders:
			// Never by reading a folder: when macOS hasn't asked yet (a fresh grant, or after a reset), a read shows the
			// prompt and blocks until it's answered. On the main thread at launch, that froze Zen until the watchdog
			// restarted it, again and again. TCC's preflight answers in a few ms and never prompts.
			return Self.areFoldersGranted(
				statuses: Self.folderServices.map { TCCPreflight.status(service: $0) },
				hasAsked: UserDefaults.standard.bool(forKey: Self.foldersRequestedKey),
				hasFullDiskAccess: { MacPermission.fullDiskAccess.isGranted })
		}
	}

	/// Desktop, Documents and Downloads are readable without a prompt: each granted, or Full Disk Access, which
	/// covers them. Without TCC's preflight (nil), Zen takes having asked as granted rather than read a folder.
	static func areFoldersGranted(
		statuses: [TCCPreflight.Status?], hasAsked: Bool, hasFullDiskAccess: () -> Bool
	) -> Bool {
		if statuses.contains(where: { $0 == nil }) { return hasAsked || hasFullDiskAccess() }
		return statuses.allSatisfy { $0 == .granted } || hasFullDiskAccess()
	}

	/// Shows the system prompt where macOS has one, otherwise opens the right System Settings pane.
	func request() {
		switch self {
		case .microphone:
			switch AVCaptureDevice.authorizationStatus(for: .audio) {
			case .notDetermined: AVCaptureDevice.requestAccess(for: .audio) { _ in }
			case .denied, .restricted, .authorized: openSettings()
			@unknown default: openSettings()
			}
		case .accessibility:
			guard !isGranted else { return }
			_ = AXIsProcessTrustedWithOptions(
				[kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
		case .screenRecording:
			guard !isGranted else { return }
			if !CGRequestScreenCaptureAccess() { openSettings() }
		case .systemAudio:
			switch SystemAudioAccess.status() {
			case .unknown: SystemAudioAccess.request()
			case .granted, .denied: openSettings()
			}
		case .folders:
			UserDefaults.standard.set(true, forKey: Self.foldersRequestedKey)
			// Each first read shows its prompt and waits for the answer, so ask off the main thread.
			DispatchQueue.global(qos: .userInitiated).async {
				for folder in Self.guardedFolders {
					_ = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
				}
				if !MacPermission.folders.isGranted {
					DispatchQueue.main.async { MacPermission.folders.openSettings() }
				}
			}
		case .fullDiskAccess:
			openSettings()
		}
	}

	func openSettings() {
		guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(settingsAnchor)") else {
			return
		}
		NSWorkspace.shared.open(url)
	}
}

/// "System Audio Recording": what lets Zen turn other apps down (an audio tap of everything but
/// Zen). macOS has no public call to check or ask for it, so this uses TCC's own, as Apple's sample
/// code for audio taps does. A tap without it would hand Zen silence while muting the Mac.
enum SystemAudioAccess {
	typealias Status = TCCPreflight.Status

	private static let service = "kTCCServiceAudioCapture"
	private typealias Request = @convention(c) (CFString, CFDictionary?, @escaping (Bool) -> Void) -> Void

	static func status() -> Status { TCCPreflight.status(service: service) ?? .unknown }

	/// Shows the system prompt (once; after that only System Settings can change it).
	static func request() {
		guard let symbol = dlsym(TCCPreflight.tcc, "TCCAccessRequest") else {
			MacPermission.systemAudio.openSettings()
			return
		}
		unsafeBitCast(symbol, to: Request.self)(service as CFString, nil) { isGranted in
			Log.info(message: "system audio access: \(isGranted ? "granted" : "denied")")
		}
	}
}

/// A privacy permission's state as TCC has it, read without ever showing its prompt (`TCCAccessPreflight`, the call
/// Apple's sample code for audio taps uses). Takes a few ms.
enum TCCPreflight {
	enum Status { case granted, denied, unknown }

	fileprivate static let tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)
	private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
	private static let preflight = dlsym(tcc, "TCCAccessPreflight").map { unsafeBitCast($0, to: Preflight.self) }

	/// Nil when this macOS has no preflight.
	static func status(service: String) -> Status? {
		preflight.map { status(code: $0(service as CFString, nil)) }
	}

	/// 0: granted, 1: denied, anything else: macOS hasn't asked yet.
	static func status(code: Int) -> Status {
		switch code {
		case 0: return .granted
		case 1: return .denied
		default: return .unknown
		}
	}
}

/// Which permissions are granted right now.
struct PermissionStatus: Equatable {
	let granted: Set<MacPermission>

	static func current(of permissions: [MacPermission] = MacPermission.allCases) -> PermissionStatus {
		PermissionStatus(granted: Set(permissions.filter(\.isGranted)))
	}

	/// The ones Zen keeps an eye on in the background (and says so when macOS turns one off).
	static let watched: [MacPermission] = [.accessibility, .screenRecording, .microphone]

	func isGranted(permission: MacPermission) -> Bool { granted.contains(permission) }

	/// What Zen asks for when it starts: Accessibility first (without it the talk key does nothing at all), then the
	/// microphone. Nil when both are on.
	var missingAtLaunch: MacPermission? {
		[MacPermission.accessibility, .microphone].first { !isGranted(permission: $0) }
	}
}
