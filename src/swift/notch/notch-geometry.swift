import AppKit
import SwiftUI

/// Where the island lives on a screen: the hardware notch on MacBooks that have one, the camera island on the MacBook
/// Pro with the PROLED XDR display (`CameraIsland`), or a "virtual notch" (a pill flush with the top-centre of the menu
/// bar) on every other display.
struct NotchGeometry: Equatable {
	enum Kind: Equatable {
		case virtual, notch, cameraIsland
	}

	/// The notch, the camera island's capsule, or the virtual notch, in screen coordinates (bottom-left origin).
	let rect: CGRect
	let kind: Kind
	/// How Zen's surfaces hang from a camera island (nil for a notch or the virtual notch, which they're flush with).
	var island: IslandChrome?

	static let virtualWidth: CGFloat = 200

	/// True when the screen has a real camera to grow out of: a notch or a camera island.
	var isHardware: Bool { kind != .virtual }

	/// How far down an open surface's content must start so nothing sits behind the camera: the housing's own height
	/// (the menu bar height on that display and scaling, 32–38 pt on today's MacBooks); under the camera island's floor;
	/// or 0 on displays without either, where the island is a pill drawn over the menu bar.
	var contentInset: CGFloat {
		switch kind {
		case .notch: return rect.height
		case .cameraIsland: return island?.contentInset ?? rect.height
		case .virtual: return 0
		}
	}

	/// The width of the area no content may enter, with a little air either side of the camera (Apple keeps 8 points
	/// beside the camera island's).
	var keepOutWidth: CGFloat { isHardware ? rect.width + 16 : 0 }

	/// From the top of the screen to the top of Zen's open surfaces: they hang flush from a notch or the menu bar, and
	/// float a little under the top edge from a camera island.
	var surfaceTop: CGFloat { island?.surfaceTop ?? 0 }

	/// The geometry for `screen`. A hardware notch or camera island is the gap between the two auxiliary top areas that
	/// macOS reports beside the camera (macOS 12+); a notch's height is the top safe-area inset.
	static func of(screen: NSScreen) -> NotchGeometry {
		var left = screen.auxiliaryTopLeftArea?.width
		var right = screen.auxiliaryTopRightArea?.width
		var safeTop = screen.safeAreaInsets.top
		var model = CameraIsland.thisMac
		if CameraIsland.simulation != nil {
			// Dev hook `cameraIsland`: this screen plays the 16-inch's camera island, at its measured size.
			left = (screen.frame.width - CameraIsland.measuredSlot) / 2
			right = left
			safeTop = max(safeTop, screen.frame.maxY - screen.visibleFrame.maxY, 1)
			model = nil
		}
		return compute(
			frame: screen.frame, visibleFrame: screen.visibleFrame, safeTop: safeTop, leftAuxWidth: left,
			rightAuxWidth: right, model: model)
	}

	/// Pure geometry (testable without a real screen). `model` is the Mac's ("Mac17,10"), which tells a camera island
	/// from a notch when the slot's share of the screen can't.
	static func compute(
		frame: CGRect, visibleFrame: CGRect, safeTop: CGFloat, leftAuxWidth: CGFloat?, rightAuxWidth: CGFloat?,
		model: String? = nil
	) -> NotchGeometry {
		if safeTop > 0, let left = leftAuxWidth, let right = rightAuxWidth {
			let minX = frame.minX + left
			let maxX = frame.maxX - right
			if CameraIsland.isIsland(slotWidth: maxX - minX, screenWidth: frame.width, model: model) {
				let pill = CameraIsland.pill(slotMidX: (minX + maxX) / 2, slotWidth: maxX - minX, screenTop: frame.maxY)
				return NotchGeometry(
					rect: pill, kind: .cameraIsland,
					island: IslandChrome(pill: pill.size, pillTop: frame.maxY - pill.maxY))
			}
			return NotchGeometry(
				rect: CGRect(x: minX, y: frame.maxY - safeTop, width: maxX - minX, height: safeTop), kind: .notch)
		}
		let menuBar = max(24, frame.maxY - visibleFrame.maxY)
		return NotchGeometry(
			rect: CGRect(
				x: frame.midX - virtualWidth / 2, y: frame.maxY - menuBar, width: virtualWidth, height: menuBar),
			kind: .virtual)
	}

	/// The screen the pointer is on (where your attention is), falling back to the main screen.
	static func activeScreen() -> NSScreen? {
		let mouse = NSEvent.mouseLocation
		return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
	}
}

extension NSScreen {
	/// The display's number (0 if macOS doesn't say), which stays the same while NSScreens come and go.
	var displayID: CGDirectDisplayID {
		(deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
	}
}

/// A borderless panel that may sit over the menu bar (AppKit would otherwise push it below it).
/// It never activates Zen; with `allowsKey` it can still take the keyboard when a control needs it.
final class NotchPanel: NSPanel {
	var allowsKey = false
	override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
	override var canBecomeKey: Bool { allowsKey }
	override var canBecomeMain: Bool { false }
}

/// SwiftUI content in Zen's notch panels. Those panels never become the active window, so AppKit treats every
/// click on them as a "first click", which by default only focuses the window: buttons, links and the
/// scroll bar did nothing. Accepting the first mouse lets each click act straight away.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
	override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

	override func layout() {
		super.layout()
		if LayoutCounter.isCounting { LayoutCounter.count(window: window) }
	}
}

/// Dev hook `countLayouts`: how often each of Zen's always-there windows redraws its SwiftUI, to find one that keeps
/// drawing while nothing changes (that is what idle CPU is made of).
enum LayoutCounter {
	nonisolated(unsafe) static var isCounting = false
	nonisolated(unsafe) private static var counts: [Int: Int] = [:]

	static func count(window: NSWindow?) { counts[window?.windowNumber ?? 0, default: 0] += 1 }

	static func run(seconds: Double) {
		counts = [:]
		isCounting = true
		DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
			isCounting = false
			let lines = counts.sorted { $0.value > $1.value }.map { "\($0.key): \($0.value)" }
			Log.info(
				message: "dev layouts in \(Int(seconds)) s: \(lines.isEmpty ? "none" : lines.joined(separator: ", "))")
		}
	}
}

extension NSWindow.Level {
	/// Above the menu bar (and its extras), so the island can grow out of the notch.
	static let notch = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
}
