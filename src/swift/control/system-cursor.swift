import AppKit
import Darwin

/// Hides the Mac's own pointer while Zen's pointer stands in for it, and always brings it back.
///
/// A background app can't hide the pointer with `CGDisplayHideCursor` alone: the window server first has to let this
/// connection set the cursor in the background ("SetsCursorInBackground", a private connection property, looked up
/// at run time so a Mac without it just keeps its pointer). Hides and shows are counted by the window server, so this
/// keeps its own flag and never hides twice. If Zen quits or crashes, the window server shows the pointer again
/// with the connection gone.
@MainActor enum SystemCursor {
	private typealias DefaultConnection = @convention(c) () -> Int32
	private typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32

	/// Whether the pointer is hidden by Zen now.
	private(set) static var isHidden = false
	/// How many hides the window server holds for Zen: more than one once `reassert` had to hide it again.
	private static var hides = 0
	private static var lastReassert = Date.distantPast

	/// Whether hiding can work here (the private symbols exist); looked up once.
	static let canHide: Bool = allowBackgroundCursor()

	/// Hides the pointer on every display. Does nothing if it's already hidden or hiding can't work.
	@discardableResult
	static func hide() -> Bool {
		guard !isHidden, canHide else { return isHidden }
		guard CGDisplayHideCursor(CGMainDisplayID()) == .success else { return false }
		isHidden = true
		hides = 1
		return true
	}

	/// Hidden, it may have come back anyway: an app coming to the front, or one that hid it while typing and showed
	/// it on the next mouse move, can show it again. Hides it again if it's visible (checked at most every 0.25 s).
	static func reassert() {
		guard isHidden, Date().timeIntervalSince(lastReassert) > 0.25 else { return }
		lastReassert = Date()
		guard isVisible() != false, CGDisplayHideCursor(CGMainDisplayID()) == .success else { return }
		hides += 1
	}

	/// Shows the pointer again if Zen hid it (as many times as it was hidden).
	static func show() {
		guard isHidden else { return }
		isHidden = false
		for _ in 0..<max(1, hides) { CGDisplayShowCursor(CGMainDisplayID()) }
		hides = 0
	}

	/// Whether the pointer shows now (`CGCursorIsVisible`, gone from Swift, looked up at run time); nil if unknown.
	private static func isVisible() -> Bool? {
		typealias IsVisible = @convention(c) () -> Int32
		guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGCursorIsVisible") else { return nil }
		return unsafeBitCast(symbol, to: IsVisible.self)() != 0
	}

	private static func allowBackgroundCursor() -> Bool {
		let everywhere = UnsafeMutableRawPointer(bitPattern: -2)  // RTLD_DEFAULT
		guard let connectionSymbol = dlsym(everywhere, "_CGSDefaultConnection"),
			let setSymbol = dlsym(everywhere, "CGSSetConnectionProperty")
		else {
			Log.info(message: "pointer: can't hide the system pointer here (no connection property)")
			return false
		}
		let connection = unsafeBitCast(connectionSymbol, to: DefaultConnection.self)()
		let setProperty = unsafeBitCast(setSymbol, to: SetProperty.self)
		let error = setProperty(connection, connection, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
		if error != 0 { Log.info(message: "pointer: SetsCursorInBackground failed (\(error))") }
		return error == 0
	}
}
