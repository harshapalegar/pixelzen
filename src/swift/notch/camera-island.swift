import AppKit

/// The camera island of the MacBook Pro with the PROLED XDR display (FOUNDATION-PLAN §12). Where other MacBooks have a
/// notch, it has a small black capsule cut into the screen a few points under its top edge. macOS 27 draws its own
/// Dynamic Island around it (Spotlight, Live Activities, Siri AI) in a window above every app's, so whatever Apple shows
/// there wins the space it uses. Zen grows out of the camera as it grows out of a notch. It floats a little under the
/// top edge as Apple's island does, keeps its words under the camera's floor, and never draws over the camera.
///
/// The sizes were measured on the 16-inch at its default 1,736-point width, on macOS 27.3. We have no such Mac yet, so
/// they're another developer's published measurements; the plan lists the sources. macOS keeps a 59-point slot in the
/// menu bar for the camera. The capsule is 58 by 31 points, and its top is 8.5 points under the screen's edge. Apple's
/// island grows 2 points upward around the capsule to show something beside the camera, keeps that 8 points clear of
/// it, and opens from 2.5 points above it. The 14-inch has the same camera at the same pixel density. The camera's
/// sizes are scaled from the slot macOS reports, so they hold at every resolution setting; Apple's gaps are points of
/// its own and don't scale.
enum CameraIsland {
	/// The 16-inch at its default resolution, as measured.
	static let measuredSlot: CGFloat = 59
	static let measuredScreenWidth: CGFloat = 1736
	static let measuredPill = CGSize(width: 58, height: 31)
	static let measuredPillTop: CGFloat = 8.5
	/// Apple's island grows this much upward from the capsule to show something beside the camera.
	static let compactRise: CGFloat = 2
	/// Apple's open island starts this far above the capsule.
	static let openRise: CGFloat = 2.5
	/// Apple keeps content this far from the camera, each side.
	static let cameraGap: CGFloat = 8
	/// Content under the camera starts this far below its floor.
	static let floorGap: CGFloat = 6
	/// While an app has the microphone open, macOS puts its capsule (the app's glyph and its microphone mode) around the
	/// camera. Zen's pill leaves this much more room for it on each side. It's an estimate until it's measured on the
	/// hardware.
	static let appleWing: CGFloat = 40

	/// The Macs with a camera island, from Apple's "Identify your MacBook Pro model" (5 November 2026): the 14-inch
	/// (Mac17,11 and Mac17,13) and 16-inch (Mac17,10 and Mac17,12) MacBook Pro with the PROLED XDR display.
	static let models: Set<String> = ["Mac17,10", "Mac17,11", "Mac17,12", "Mac17,13"]

	/// A notch takes about 10.7 % of the screen's width (185 of 1,728 points on the 16-inch, 220 of 2,056), the camera
	/// island's slot 3.4 % (59 of 1,736). Both shares stay the same at every resolution setting.
	static let maxSlotShare: CGFloat = 0.06

	/// Whether the slot macOS keeps in the menu bar for the camera is a camera island's rather than a notch's. A Mac on
	/// Apple's list always has the island; a newer one is told by the slot's share of the screen.
	static func isIsland(slotWidth: CGFloat, screenWidth: CGFloat, model: String?) -> Bool {
		guard slotWidth > 0, screenWidth > 0 else { return false }
		if let model, models.contains(model) { return true }
		return slotWidth / screenWidth < maxSlotShare
	}

	/// The camera's capsule in screen coordinates (bottom-left origin), centred in the slot and scaled with it.
	static func pill(slotMidX: CGFloat, slotWidth: CGFloat, screenTop: CGFloat) -> CGRect {
		let scale = slotWidth / measuredSlot
		let size = CGSize(width: measuredPill.width * scale, height: measuredPill.height * scale)
		return CGRect(
			x: slotMidX - size.width / 2, y: screenTop - measuredPillTop * scale - size.height, width: size.width,
			height: size.height)
	}

	/// This Mac's model ("Mac17,10"), nil when macOS doesn't say.
	static let thisMac: String? = {
		var size = 0
		guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 1 else { return nil }
		var bytes = [CChar](repeating: 0, count: size)
		guard sysctlbyname("hw.model", &bytes, &size, nil, 0) == 0 else { return nil }
		return String(cString: bytes)
	}()

	/// Dev hook `cameraIsland`: every screen plays the 16-inch's camera island, at its measured size.
	struct Simulation: Equatable {
		/// The screen takes touch (the island's touch target is up).
		var takesTouch = false
		/// Apple's island has something beside the camera (an app has the microphone open); nil: the real check.
		var isAppleBusy: Bool?
	}

	nonisolated(unsafe) static var simulation: Simulation?

	/// What the screen's touch capabilities are (NSScreen.touchCapabilities, macOS 27: 0 none, else multi-touch), or nil
	/// before macOS 27. Read through the Objective-C runtime: the SDK this is built with predates it.
	static func touchCapabilities(of screen: NSScreen) -> UInt? {
		let selector = NSSelectorFromString("touchCapabilities")
		guard screen.responds(to: selector) else { return nil }
		typealias Getter = @convention(c) (AnyObject, Selector) -> UInt
		return unsafeBitCast(screen.method(for: selector), to: Getter.self)(screen, selector)
	}

	/// Whether a finger can reach Zen's pill on `screen`: the camera-island MacBook Pro, or an iPad used as a display.
	static func takesTouch(_ screen: NSScreen) -> Bool {
		if let simulation { return simulation.takesTouch }
		return (touchCapabilities(of: screen) ?? 0) != 0
	}

	/// Whether Apple's island has something beside the camera now: macOS puts an app's capsule there while it has the
	/// microphone open (Zen's own listening included). Camera-only use isn't checked.
	static func isAppleBusy() -> Bool {
		simulation?.isAppleBusy ?? RecordingApps.isAnyAppRecording()
	}

	/// One line about how Zen sees `screen`, logged when it changes and in the dev hook `screens`: what a camera-island
	/// Mac reports is the thing to check first on the hardware.
	@MainActor static func describe(screen: NSScreen) -> String {
		let geometry = NotchGeometry.of(screen: screen)
		let frame = screen.frame
		let points = "\(Int(frame.width))×\(Int(frame.height))"
		let native = nativePixels(of: screen).map { " (\($0.width)×\($0.height) px)" } ?? ""
		let slot = slotWidth(of: screen).map { width in
			" · slot \(format(width)) (\(String(format: "%.1f", 100 * width / frame.width)) %)"
		}
		let menuBar = format(frame.maxY - screen.visibleFrame.maxY)
		let touch = touchCapabilities(of: screen).map { " · touch \($0)" } ?? ""
		let simulated = simulation == nil ? "" : " · simulated"
		let shape: String
		switch geometry.kind {
		case .cameraIsland:
			let top = format(frame.maxY - geometry.rect.maxY)
			shape = "camera island · pill \(format(geometry.rect.width))×\(format(geometry.rect.height)) at \(top)"
		case .notch: shape = "notch \(format(geometry.rect.width))×\(format(geometry.rect.height))"
		case .virtual: shape = "no notch"
		}
		return
			"\(screen.localizedName) \(points)\(native) · \(shape)\(slot ?? "") · safe top \(format(screen.safeAreaInsets.top)) · menu bar \(menuBar) · \(thisMac ?? "model ?")\(touch)\(simulated)"
	}

	private static func slotWidth(of screen: NSScreen) -> CGFloat? {
		// The dev hook plays the 16-inch's slot on every screen (`NotchGeometry.of`): the line says what Zen goes by.
		if simulation != nil { return measuredSlot }
		guard let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea else { return nil }
		return screen.frame.width - left.width - right.width
	}

	/// The panel's own pixels: the mode macOS marks native (kDisplayModeNativeFlag in IOGraphicsTypes.h). The largest
	/// mode is no guide: a scaled setting can be drawn at more pixels than the panel has (3420 × 2224 on a 2560 × 1664
	/// MacBook Air).
	private static func nativePixels(of screen: NSScreen) -> (width: Int, height: Int)? {
		let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
		guard let modes = CGDisplayCopyAllDisplayModes(screen.displayID, options) as? [CGDisplayMode] else {
			return nil
		}
		return modes.filter { $0.ioFlags & 0x0200_0000 != 0 }
			.max { $0.pixelWidth * $0.pixelHeight < $1.pixelWidth * $1.pixelHeight }
			.map { (width: $0.pixelWidth, height: $0.pixelHeight) }
	}

	private static func format(_ value: CGFloat) -> String {
		value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
	}
}

/// How Zen's surfaces hang from a camera island, in points from the screen's top edge. Apple's island shows the way:
/// to show something beside the camera it grows 2 points upward around it; open, it starts 2.5 points above it.
struct IslandChrome: Equatable {
	/// The camera's capsule, and how far under the screen's top edge it starts.
	var pill: CGSize
	var pillTop: CGFloat

	/// Where the open surfaces (the conversation card, the voice bar) start.
	var surfaceTop: CGFloat { max(0, pillTop - CameraIsland.openRise) }
	/// The capsule, from the top of an open surface.
	var pillTopInSurface: CGFloat { pillTop - surfaceTop }
	/// Where an open surface's content may start, from its top: under the camera's floor, with a little air.
	var contentInset: CGFloat { pillTopInSurface + pill.height + CameraIsland.floorGap }
	/// The resting pill: the capsule grown upward.
	var compactTop: CGFloat { max(0, pillTop - CameraIsland.compactRise) }
	var compactHeight: CGFloat { pill.height + pillTop - compactTop }
}
