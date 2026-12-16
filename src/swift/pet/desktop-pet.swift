import AppKit
import SwiftUI

struct PetSettings: Codable, Equatable {
	enum Perch: String, Codable, CaseIterable { case dock, windows, anywhere }
	enum Size: String, Codable, CaseIterable {
		case small, medium, large
		var points: CGFloat {
			switch self {
			case .small: return 64
			case .medium: return 88
			case .large: return 104
			}
		}
	}
	var enabled = false
	var perch = Perch.windows
	var size = Size.medium
	var followsCursor = true
	var napsWhenAway = true
	var wanders = true
	var speakUp = false
	var hideWhenMirrored = true
	/// Off by default: Zen stays on screen over full-screen apps (Chrome, videos, presentations). On, it moves to
	/// a display that's free, and hides when there's none.
	var hidesInFullScreen = false
	var position: CGPoint?
}

struct PetSettingsGroup: View {
	@ObservedObject var model: SettingsModel
	var body: some View {
		SettingsGroup(title: "Desktop Pet", icon: "macwindow.on.rectangle") {
			SettingsRow(
				"Let Zen out", icon: "macwindow.on.rectangle",
				help: "Drag down from the notch, or say “come out”"
			) {
				Toggle(
					"",
					isOn: Binding(
						get: { model.config.pet.enabled },
						set: { isOn in withAnimation(.easeOut(duration: 0.18)) { model.config.pet.enabled = isOn } })
				)
				.labelsHidden()
			}
			if model.config.pet.enabled {
				SubSettings {
					SettingsRow("Perch", icon: "pin") {
						IconSegmented(
							options: [
								.init(
									value: PetSettings.Perch.dock, symbol: "dock.rectangle", label: "Dock",
									help: "Sit on the Dock"),
								.init(
									value: PetSettings.Perch.windows, symbol: "macwindow", label: "Windows",
									help: "Hop onto the front window"),
								.init(
									value: PetSettings.Perch.anywhere, symbol: "hand.draw", label: "Free",
									help: "Stay wherever you drag Zen"),
							],
							selection: $model.config.pet.perch)
					}
					SettingsRow("Size", icon: "arrow.up.left.and.arrow.down.right") {
						IconSegmented(
							options: [
								.init(
									value: PetSettings.Size.small, symbol: "s.square", label: "", help: "Small (64 pt)"),
								.init(
									value: PetSettings.Size.medium, symbol: "m.square", label: "",
									help: "Medium (88 pt)"),
								.init(
									value: PetSettings.Size.large, symbol: "l.square", label: "", help: "Large (104 pt)"
								),
							],
							selection: $model.config.pet.size, isIconOnly: true)
					}
					SettingsRow("Wander around", icon: "figure.walk") {
						Toggle("", isOn: $model.config.pet.wanders).labelsHidden()
					}
					SettingsRow("Eyes follow cursor", icon: "eye") {
						Toggle("", isOn: $model.config.pet.followsCursor).labelsHidden()
					}
					SettingsRow("Nap when idle", icon: "moon.zzz", help: "Sleeps after 5 quiet min") {
						Toggle("", isOn: $model.config.pet.napsWhenAway).labelsHidden()
					}
					SettingsRow("Speak up", icon: "text.bubble", help: "Reads task progress aloud while idle") {
						Toggle("", isOn: $model.config.pet.speakUp).labelsHidden()
					}
					SettingsRow("Hide in full screen", icon: "rectangle.inset.filled") {
						Toggle("", isOn: $model.config.pet.hidesInFullScreen).labelsHidden()
					}
					SettingsRow("Hide when mirrored", icon: "rectangle.on.rectangle.slash") {
						Toggle("", isOn: $model.config.pet.hideWhenMirrored).labelsHidden()
					}
				}
			}
		}
	}
}

enum PetGeometry {
	static func constrained(_ origin: CGPoint, size: CGFloat, in frame: CGRect) -> CGPoint {
		CGPoint(
			x: min(max(origin.x, frame.minX), max(frame.minX, frame.maxX - size)),
			y: min(max(origin.y, frame.minY), max(frame.minY, frame.maxY - size)))
	}

	/// Where the options bar goes: centred above Zen, but kept on the screen. It's wider than Zen, so with Zen by an edge
	/// it slides along to stay whole (it used to hang off the left edge, Talk out of reach), and with Zen at the top it
	/// goes below instead.
	static func barOrigin(pet: CGRect, bar: CGSize, in screen: CGRect) -> CGPoint {
		let above = pet.maxY + 2
		let y = above + bar.height <= screen.maxY ? above : max(screen.minY, pet.minY - 2 - bar.height)
		let x = min(max(pet.midX - bar.width / 2, screen.minX), max(screen.minX, screen.maxX - bar.width))
		return CGPoint(x: x, y: y)
	}

	static func containsBody(_ point: CGPoint, size: CGFloat) -> Bool {
		let x = point.x * 100 / size
		let y = 100 - point.y * 100 / size
		return ZenArt.lobes.contains { cx, cy, radius in
			hypot(x - cx, y - cy) <= radius + 1
		}
	}

	/// Hit-tests a panel-local point against Zen's body inside the padded `PetStage`.
	static func containsBodyInPanel(_ panelPoint: CGPoint, bodySize: CGFloat) -> Bool {
		let local = PetStage.bodyLocalPoint(fromPanelLocal: panelPoint, bodySize: bodySize)
		guard local.x >= 0, local.x <= bodySize, local.y >= 0, local.y <= bodySize else { return false }
		return containsBody(local, size: bodySize)
	}
}

private final class PetPose: ObservableObject {
	@Published var idleMood = ZenMood.awake
	@Published var gaze = CGPoint.zero
	@Published var landed = true
	/// Degrees Zen leans while moving, dangling on drag, or peeking curiously.
	@Published var tilt: Double = 0
	/// Height above the perch during a parabolic hop (in points).
	@Published var elevation: CGFloat = 0
	/// Logical cloud size (the panel is `PetStage.panelSize(for: bodySize)` so nothing clips).
	@Published var bodySize: CGFloat = PetSettings.Size.medium.points
	/// Active celebratory or reaction prop (orbiting dizzy stars, hearts, confetti).
	@Published var extra = ZenPropExtra.none
	/// Incremented for instant boop/landing squash-and-stretch pops.
	@Published var squashTrigger = 0
	/// 0…1 magnetic pull while dragged into the notch dock zone.
	@Published var dockPull: CGFloat = 0
	/// True while `GuideFlight` owns Zen beside a ring.
	@Published var isGuided = false
}

private struct PetFace: View {
	@ObservedObject var pose: PetPose
	@ObservedObject var hud: HUDModel
	var body: some View {
		let reduced = NotchMotion.isReduced
		let insets = PetStage.bodyInsets(for: pose.bodySize)
		let dockScale: CGFloat = 1 - pose.dockPull * 0.16
		let elevationUnits = pose.bodySize > 0 ? pose.elevation * 100 / pose.bodySize : 0
		let isPerched = DesktopPet.isPerchedBesideRing(
			isGuided: pose.isGuided, isLanded: pose.landed, isHUDVisible: hud.isVisible)
		ZenMascotView(
			mood: hud.isVisible ? ZenFace.mood(for: hud) : pose.idleMood,
			level: hud.phase == .speaking ? hud.outputLevel : hud.inputLevel,
			isAnimating: !reduced,
			isPerched: isPerched,
			gaze: pose.gaze,
			elevation: elevationUnits,
			extra: hud.isVisible ? .none : pose.extra,
			squashTrigger: pose.squashTrigger,
			stageScale: PetStage.paddingRatio,
			stageBottomInset: insets.bottom,
			externalTilt: pose.tilt,
			externalScaleX: (pose.landed ? 1 : 0.86) * dockScale,
			externalScaleY: (pose.landed ? 1 : 1.14) * dockScale
		)
		.frame(maxWidth: .infinity, maxHeight: .infinity)
		.animation(reduced ? nil : .spring(response: 0.36, dampingFraction: 0.48), value: pose.landed)
		.animation(reduced ? nil : .spring(response: 0.25, dampingFraction: 0.8), value: pose.dockPull)
		.accessibilityLabel("Desktop Zen")
	}
}

private final class PetHost: NSHostingView<PetFace> {
	var onDoubleClick: () -> Void = {}
	var onMouseDown: () -> Void = {}
	/// Right-click, a two-finger tap, or Control-click.
	var onRightClick: () -> Void = {}

	override func rightMouseDown(with event: NSEvent) { onRightClick() }
	var onDrag: (CGPoint, Bool) -> Void = { _, _ in }
	private var down = CGPoint.zero
	private var offset = CGPoint.zero
	var dragging = false

	override func mouseDown(with event: NSEvent) {
		if event.modifierFlags.contains(.control) {
			onRightClick()
			return
		}
		onMouseDown()
		if event.clickCount == 2 {
			pendingClick?.cancel()
			onDoubleClick()
			return
		}
		down = NSEvent.mouseLocation
		offset = event.locationInWindow
	}
	override func mouseDragged(with event: NSEvent) {
		let p = NSEvent.mouseLocation
		guard dragging || hypot(p.x - down.x, p.y - down.y) > 3 else { return }
		dragging = true
		onDrag(CGPoint(x: p.x - offset.x, y: p.y - offset.y), false)
	}
	/// A single click (not a drag, not the first half of a double-click).
	var onClick: () -> Void = {}
	private var pendingClick: DispatchWorkItem?

	override func mouseUp(with event: NSEvent) {
		if dragging, let window {
			dragging = false
			onDrag(window.frame.origin, true)
			return
		}
		pendingClick?.cancel()
		guard event.clickCount == 1 else { return }
		let click = DispatchWorkItem { [weak self] in self?.onClick() }
		pendingClick = click
		DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: click)
	}
	override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Compact icon-first dock above Zen on the desktop (after right-click): talk, open conversation, threads, dock back
/// into the notch, or open the full menu. Preserves exact accessibility labels for VoiceOver and `ClickSelfTest`.
private struct PetBar: View {
	let talk: () -> Void
	let open: () -> Void
	let threads: () -> Void
	let more: () -> Void
	let home: () -> Void

	var body: some View {
		HStack(spacing: 4) {
			PetIconButton(symbol: "waveform", label: "Talk", help: "Talk to Zen", accent: ZenColor.sky, action: talk)
			PetIconButton(
				symbol: "bubble.left.and.text.bubble.right", label: "Open", help: "Open conversation", action: open)
			PetIconButton(symbol: "tray.full", label: "Threads", help: "All conversations", action: threads)
			PetIconButton(symbol: "arrow.up.to.line", label: "Notch", help: "Back to the notch", action: home)
			PetIconButton(symbol: "ellipsis", label: "More", help: "More options", action: more)
		}
		.padding(4)
		.background(
			RoundedRectangle(cornerRadius: 11, style: .continuous)
				.fill(ZenColor.island)
				.overlay(
					RoundedRectangle(cornerRadius: 11, style: .continuous)
						.strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
		)
		.environment(\.colorScheme, .dark)
	}
}

private struct PetIconButton: View {
	let symbol: String
	let label: String
	let help: String
	var accent: Color = ZenColor.dial
	let action: () -> Void
	@State private var isHovering = false

	var body: some View {
		Button(action: action) {
			Image(systemName: symbol)
				.font(.system(size: 12, weight: .semibold))
				.foregroundStyle(isHovering ? accent : ZenColor.dial.opacity(0.88))
				.frame(width: 28, height: 26)
				.background(
					RoundedRectangle(cornerRadius: 7, style: .continuous)
						.fill(isHovering ? accent.opacity(0.16) : ZenColor.buttonDark)
				)
				.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.onHover { isHovering = $0 }
		.animation(.easeOut(duration: 0.1), value: isHovering)
		.help(help)
		.accessibilityLabel(label)
	}
}

@MainActor final class DesktopPet: NSObject, NSMenuDelegate {
	/// Talk to Zen and open the expanded island, from the pet's hover bar.
	var onTalk: () -> Void = {}
	var onOpen: () -> Void = {}
	/// Folds the conversation card away: a click on Zen while it's open.
	var onClose: () -> Void = {}
	/// Dragging Desktop Zen near the top notch / camera island: lets the notch show a "Drop to dock" cue.
	var onDockHover: (NSScreen?) -> Void = { _ in }
	private var dockHoverDisplay: CGDirectDisplayID?
	private var barPanel: NSPanel
	private var lastNearAt = Date.distantPast
	private var panel: NSPanel
	private let pose = PetPose()
	private let host: PetHost
	private let settings: SettingsModel
	private let hud: HUD
	private let threads: () -> Void
	private let openSettings: () -> Void
	/// A new panel for `OverlayPanel.keepOnActiveSpace`, which moves the settings and content over.
	private static func makePanel(frame: NSRect, style: NSWindow.StyleMask) -> NSPanel {
		NSPanel(contentRect: frame, styleMask: style, backing: .buffered, defer: false)
	}
	private var timer: Timer?
	private var settingsValue = PetSettings()
	private var targetWindow: CGRect?
	private var nextSurvey = Date.distantPast
	private var nextWander = Date.distantPast
	private var wanderOffset: CGFloat = 0
	private var interactions = PetInteractionTracker()
	private var scheduler = PetActionScheduler()
	private var lastDragAt = Date.distantPast
	private var curiosityTilt: Double = 0
	private var lastLandedPulse = 0
	private var wasCardOpenAtMouseDown = false
	/// Whether the conversation card is open beside Zen (it holds still meanwhile).
	var isCardOpen: () -> Bool = { false }

	/// Logical cloud frame (`size × size`) inside the padded `PetStage` panel.
	private var bodyFrame: CGRect {
		PetStage.bodyFrame(fromPanel: panel.frame, bodySize: settingsValue.size.points)
	}

	private func setBodyOrigin(_ bodyOrigin: CGPoint) {
		let p = PetStage.panelOrigin(forBodyOrigin: bodyOrigin, bodySize: settingsValue.size.points)
		let scale = panel.screen?.backingScaleFactor ?? 2
		let rounded = CGPoint(x: (p.x * scale).rounded() / scale, y: (p.y * scale).rounded() / scale)
		if panel.frame.origin != rounded { panel.setFrameOrigin(rounded) }
	}

	// MARK: Motion

	private var motion = PetMotionEngine()
	private var lastStep: CFTimeInterval = 0
	private var displayLink: CADisplayLink?
	private var canAnimate: Bool {
		!NotchMotion.isReduced
			&& OnScreen.isSeen(
				isVisible: panel.isVisible, alpha: panel.alphaValue,
				isUncovered: panel.occlusionState.contains(.visible))
	}

	private final class DisplayLinkTarget: NSObject {
		weak var pet: DesktopPet?

		@MainActor @objc func step(_ link: CADisplayLink) {
			guard let pet else { return link.invalidate() }
			pet.step(link)
		}
	}

	/// Starts (or retargets) the spring glide, with an optional parabolic hop arc for longer window jumps.
	private func glide(to bodyEnd: CGPoint, withArc: Bool = false) {
		let here = bodyFrame.origin
		motion.glide(
			from: here, to: bodyEnd, withArc: withArc, isReducedMotion: NotchMotion.isReduced)
		guard motion.target != nil else { return }
		ensureDisplayLink()
	}

	private func ensureDisplayLink() {
		guard displayLink == nil, canAnimate else { return }
		let target = DisplayLinkTarget()
		target.pet = self
		let link = host.displayLink(target: target, selector: #selector(DisplayLinkTarget.step(_:)))
		link.add(to: .main, forMode: .common)
		displayLink = link
		lastStep = 0
	}

	/// Advances spring glide, parabolic hop arc, and drag/curiosity pendulum tilt at display refresh rate.
	/// Stops the display link as soon as Zen settles so idle CPU stays near zero.
	private func step(_ link: CADisplayLink) {
		let now = link.timestamp
		let dt = lastStep == 0 ? 1.0 / 60 : min(1.0 / 30, max(1.0 / 240, now - lastStep))
		lastStep = now
		guard timer != nil, canAnimate else {
			stopMotion()
			return
		}
		if !host.dragging, Date() >= landingUntil {
			let here = bodyFrame.origin
			if hypot(here.x - motion.bodyOrigin.x, here.y - motion.bodyOrigin.y) > 2 {
				motion.bodyOrigin = here
			}
		}
		let active = motion.step(dt: dt, curiosityTilt: curiosityTilt)
		if !host.dragging, Date() >= landingUntil {
			setBodyOrigin(motion.bodyOrigin)
		}
		if abs(motion.tilt - pose.tilt) > 0.08 { pose.tilt = motion.tilt }
		if abs(motion.elevation - pose.elevation) > 0.08 { pose.elevation = motion.elevation }
		if motion.landedPulseCount != lastLandedPulse {
			lastLandedPulse = motion.landedPulseCount
			pose.squashTrigger += 1
		}
		if !active {
			if pose.elevation != 0 { pose.elevation = 0 }
			if pose.tilt != motion.tilt { pose.tilt = motion.tilt }
			stopDisplayLink()
		}
	}

	private func stopDisplayLink() {
		displayLink?.invalidate()
		displayLink = nil
	}

	private func stopMotion() {
		stopDisplayLink()
		motion.reset()
		curiosityTilt = 0
		if pose.elevation != 0 { pose.elevation = 0 }
		if pose.tilt != 0 { pose.tilt = 0 }
	}

	private var flightGeneration = 0
	private var isReturningToNotch = false

	/// A celebratory or playful hop (with optional double-hop for task completion).
	private func hop(double: Bool = false) {
		guard canAnimate, !host.dragging, Date() >= landingUntil else { return }
		motion.hop(from: bodyFrame.origin, double: double)
		landingUntil = Date().addingTimeInterval(double ? 0.76 : 0.4)
		pose.landed = false
		pose.squashTrigger += 1
		ensureDisplayLink()
	}

	private var landingUntil = Date.distantPast
	private var isFullscreen = false
	private var captured = false

	init(settings: SettingsModel, hud: HUD, threads: @escaping () -> Void, openSettings: @escaping () -> Void) {
		self.settings = settings
		self.hud = hud
		self.threads = threads
		self.openSettings = openSettings
		host = PetHost(rootView: PetFace(pose: pose, hud: hud.model))
		panel = NSPanel(
			contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
		barPanel = NSPanel(
			contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
		super.init()
		let bar = FirstClickHostingView(
			rootView: PetBar(
				talk: { [weak self] in
					self?.hideBar()
					self?.onTalk()
				},
				open: { [weak self] in
					self?.hideBar()
					self?.onOpen()
				},
				threads: { [weak self] in
					self?.hideBar()
					self?.threads()
				},
				more: { [weak self] in
					guard let self else { return }
					self.hideBar()
					self.optionsMenu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
				},
				home: { [weak self] in self?.goBackToNotch() }))
		bar.frame = NSRect(origin: .zero, size: bar.fittingSize)
		barPanel.setContentSize(bar.fittingSize)
		barPanel.contentView = bar
		panel.level = .floating
		panel.isOpaque = false
		panel.backgroundColor = .clear
		panel.hasShadow = false
		panel.hidesOnDeactivate = false
		panel.isFloatingPanel = true
		panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
		panel.contentView = host
		panel.setAccessibilityLabel("Desktop Zen")
		barPanel.level = .floating
		barPanel.isOpaque = false
		barPanel.backgroundColor = .clear
		barPanel.hasShadow = true
		barPanel.hidesOnDeactivate = false
		barPanel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
		host.onDoubleClick = threads
		host.onClick = { [weak self] in
			guard let self else { return }
			// One click opens the conversation, the next folds it. Zen's window never takes the keyboard, so the card
			// doesn't fold by itself: fold it here. The state is read at mouse-down, before anything could change it.
			Log.info(message: "pet: click (card was open: \(self.wasCardOpenAtMouseDown))")
			if self.wasCardOpenAtMouseDown || self.isCardOpen() {
				self.onClose()
			} else {
				self.onOpen()
			}
		}
		host.onMouseDown = { [weak self] in
			guard let self else { return }
			self.wasCardOpenAtMouseDown = self.isCardOpen()
			// Instant tactile boop squish on press, even while distinguishing single vs double click.
			self.pose.squashTrigger += 1
		}
		host.onDrag = { [weak self] in self?.drag(to: $0, finished: $1) }
		optionsMenu.appearance = NSAppearance(named: .darkAqua)
		optionsMenu.delegate = self
		// Right-click (a two-finger tap on the trackpad, or Control-click) brings up the options bar; hovering doesn't.
		host.onRightClick = { [weak self] in self?.showBar() }
	}

	/// The full menu behind "•••" on the options bar.
	private let optionsMenu = NSMenu()
	/// The options bar was asked for (right-click) and hasn't been dismissed yet.
	private var isBarRequested = false

	private func showBar() {
		isBarRequested = true
		lastNearAt = Date()
		if timer != nil { tick() }
	}

	/// Why the pet isn't showing right now (logged when it changes).
	private var hiddenReason: String? = "not shown yet"

	func apply(_ value: PetSettings) {
		let wasEnabled = timer != nil
		settingsValue = value
		Log.info(message: "pet: \(value.enabled ? "out" : "in the notch") (sits on \(value.perch.rawValue))")
		guard value.enabled else {
			flightGeneration += 1
			isReturningToNotch = false
			isGuided = false
			pose.isGuided = false
			landingUntil = .distantPast
			stopMotion()
			setDockHover(nil)
			pose.dockPull = 0
			pose.landed = true
			host.dragging = false
			timer?.invalidate()
			timer = nil
			panel.orderOut(nil)
			panel.alphaValue = 1
			hideBar()
			hideWorkBubble()
			hud.setPetAnchor(nil)
			return
		}
		guard !isReturningToNotch else { return }
		let size = value.size.points
		let stageSize = PetStage.panelSize(for: size)
		pose.bodySize = size
		panel.setContentSize(NSSize(width: stageSize, height: stageSize))
		panel.sharingType = value.hideWhenMirrored ? .none : .readOnly
		if !wasEnabled {
			guard let screen = NotchGeometry.activeScreen() else { return }
			let startBody = value.position ?? CGPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY)
			panel.setFrameOrigin(PetStage.panelOrigin(forBodyOrigin: startBody, bodySize: size))
			nextSurvey = .distantPast
			tick()
			let destination = panel.frame
			if panel.isVisible && !NotchMotion.isReduced {
				flightGeneration += 1
				let generation = flightGeneration
				let notch = NotchGeometry.of(screen: screen).rect
				let notchBody = CGPoint(x: notch.midX - size / 2, y: notch.minY - size / 2)
				panel.setFrameOrigin(PetStage.panelOrigin(forBodyOrigin: notchBody, bodySize: size))
				pose.landed = false
				landingUntil = Date().addingTimeInterval(0.42)
				NSAnimationContext.runAnimationGroup(
					{ context in
						context.duration = 0.4
						context.timingFunction = CAMediaTimingFunction(controlPoints: 0.35, 0.0, 0.85, 0.35)
						panel.animator().setFrame(destination, display: true)
					},
					completionHandler: { [weak self] in
						DispatchQueue.main.async {
							guard let self, self.flightGeneration == generation, self.panel.isVisible else { return }
							self.pose.landed = true
							self.pose.squashTrigger += 1
						}
					})
			}
			let timer = Timer(timeInterval: 1 / 20, repeats: true) { [weak self] timer in
				MainActor.assumeIsolated {
					guard let self else { return timer.invalidate() }
					self.tick()
				}
			}
			self.timer = timer
			RunLoop.main.add(timer, forMode: .common)
		}
	}

	func setCapturing(_ value: Bool) {
		captured = value
		if timer != nil { tick() }
	}

	/// The display Zen lives on: its own, unless a full-screen app took it and another display is free. Kept by its
	/// number: macOS makes new NSScreens when displays change, and with the old one Zen went to sit where an unplugged
	/// display had been, out of sight, or no longer found the window to sit on.
	private var petDisplay: CGDirectDisplayID?
	private var petScreen: NSScreen? { NSScreen.screens.first { $0.displayID == petDisplay } }

	private func tick() {
		guard !isGuided else { return }
		let now = Date()
		if now >= nextSurvey || petScreen == nil {
			nextSurvey = now.addingTimeInterval(0.75)
			survey()
		}
		guard let screen = petScreen ?? panel.screen ?? NSScreen.main else { return }
		let isMirroring =
			settingsValue.hideWhenMirrored
			&& NSScreen.screens.contains { CGDisplayIsInMirrorSet($0.displayID) != 0 }
		let reason =
			isFullscreen ? "full screen" : isMirroring ? "screen mirrored" : captured ? "Zen is using the screen" : nil
		if reason != hiddenReason {
			hiddenReason = reason
			Log.info(message: reason.map { "pet: hidden (\($0))" } ?? "pet: showing at \(panel.frame.origin)")
		}
		guard reason == nil else {
			if panel.isVisible {
				flightGeneration += 1
				landingUntil = .distantPast
				stopMotion()
				setDockHover(nil)
				pose.dockPull = 0
				host.dragging = false
				panel.orderOut(nil)
			}
			hideBar()
			hideWorkBubble()
			hud.setPetAnchor(nil)
			return
		}
		if !panel.isVisible {
			panel.orderFrontRegardless()
			OverlayPanel.keepOnActiveSpace(&panel, name: "desktop Zen", make: Self.makePanel)
		}
		let animates = canAnimate
		if !animates, displayLink != nil { stopMotion() }
		let size = settingsValue.size.points
		let p = NSEvent.mouseLocation
		let body = bodyFrame
		let isNear = body.insetBy(dx: -24, dy: -24).contains(p)
		let isBusyBeside = hud.model.isVisible || barPanel.isVisible || workPanel.isVisible || isCardOpen()
		if now >= landingUntil, !host.dragging {
			if !pose.landed { pose.landed = true }
			if isBusyBeside { nextWander = now.addingTimeInterval(8) }
			if now >= nextWander, !isNear && !isBusyBeside {
				nextWander = now.addingTimeInterval(Double.random(in: 12...32))
				wanderOffset = CGFloat.random(in: -75...75)
			}
			let safe = screen.visibleFrame
			var origin: CGPoint
			switch settingsValue.perch {
			case .windows where targetWindow != nil:
				let window = targetWindow!
				origin = CGPoint(x: window.maxX - size * 1.4, y: window.maxY - size * 0.14)
			case .dock, .windows: origin = CGPoint(x: safe.midX + size, y: safe.minY - size * 0.05)
			case .anywhere:
				let saved = settingsValue.position.flatMap { screen.frame.contains($0) ? $0 : nil }
				origin = saved ?? CGPoint(x: safe.midX, y: safe.midY)
			}
			if settingsValue.wanders, !NotchMotion.isReduced {
				origin.x += wanderOffset
			}
			let end = PetGeometry.constrained(origin, size: size, in: safe)
			if isNear || isBusyBeside {
				if motion.target != nil { motion.target = nil }
			} else if !animates {
				if body.origin != end { setBodyOrigin(end) }
			} else {
				let shouldArc = settingsValue.perch == .windows || hypot(end.x - body.minX, end.y - body.minY) >= 110
				glide(to: end, withArc: shouldArc)
			}
		}
		let currentBody = bodyFrame
		let local = CGPoint(x: p.x - panel.frame.minX, y: p.y - panel.frame.minY - pose.elevation)
		let isOnBody = PetGeometry.containsBodyInPanel(local, bodySize: size)
		panel.ignoresMouseEvents = !host.dragging && !isOnBody
		if interactions.hoverMoved(pointerX: p.x, isOnBody: isOnBody, isDragging: host.dragging, now: now) {
			pose.squashTrigger += 1
		}
		updateBar(isOnBody: isOnBody, pointer: p)
		updateWorkBubble()
		let gaze =
			settingsValue.followsCursor
			? CGPoint(
				x: min(2.5, max(-2.5, (p.x - currentBody.midX) / 75)),
				y: min(2, max(-2, (currentBody.midY - p.y) / 90)))
			: .zero
		if pose.gaze != gaze { pose.gaze = gaze }
		let idle = [CGEventType.mouseMoved, .keyDown, .leftMouseDown, .scrollWheel].allSatisfy {
			CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) >= 300
		}
		let state = IslandState.shared
		let sleeping = state.pausedUntil != nil || (settingsValue.napsWhenAway && idle)
		let isWorking = state.backgroundWork != nil || !state.runningTasks.isEmpty
		let finished = state.tasks.filter { $0.isDoneWell }.compactMap(\.finishedAt).max()
		if let event = scheduler.update(
			now: now, isBusy: isBusyBeside || isWorking || host.dragging, isSleeping: sleeping,
			latestDoneWellTaskAt: finished)
		{
			switch event {
			case .celebrate: hop(double: true)
			case .miniHop: hop(double: false)
			case .wiggle:
				if animates {
					motion.tiltVelocity += 80
					ensureDisplayLink()
				}
			}
		}
		// Subtle curiosity lean when pointer lingers near Zen while awake.
		let nextCuriosity: Double =
			(isNear && !isOnBody && !host.dragging && !sleeping && animates)
			? Double(max(-3.0, min(3.0, (p.x - currentBody.midX) / 28))) : 0
		if abs(nextCuriosity - curiosityTilt) > 0.25 {
			curiosityTilt = nextCuriosity
			ensureDisplayLink()
		}
		let isDizzy = interactions.isDizzy(at: now)
		let isPetted = interactions.isPetted(at: now)
		let isCelebrating = scheduler.isCelebrating(at: now)
		let mood: ZenMood =
			host.dragging
			? (isDizzy ? .confused : .held)
			: isDizzy
				? .confused
				: isPetted
					? .blush
					: isCelebrating
						? .happy
						: isWorking
							? (state.backgroundWork == "Thinking" ? .think : .work) : (sleeping ? .sleep : .awake)
		let extra: ZenPropExtra =
			isDizzy ? .dizzyStars : isCelebrating ? .confetti : isPetted ? .hearts : .none
		if pose.idleMood != mood { pose.idleMood = mood }
		if pose.extra != extra { pose.extra = extra }
		hud.setPetAnchor(currentBody)
	}

	/// Picks Zen's display and the window it sits on. A display whose top window covers it is in full screen: Zen
	/// stays over it by default; with "Hide over full-screen apps" it moves to a free display instead, and only
	/// hides when every display is taken (board 08 · P6).
	private func survey() {
		let screens = NSScreen.screens
		guard !screens.isEmpty else { return }
		let tops = Dictionary(screens.map { ($0.displayID, Self.topWindow(on: $0)) }) { first, _ in first }
		func isTaken(_ screen: NSScreen) -> Bool {
			tops[screen.displayID]??.insetBy(dx: -1, dy: -1).contains(screen.frame) ?? false
		}
		let current = petScreen ?? panel.screen ?? NotchGeometry.activeScreen() ?? screens[0]
		var chosen = current
		let avoidsFullScreen = settingsValue.hidesInFullScreen
		if avoidsFullScreen, isTaken(current),
			let free = ([NSScreen.main].compactMap { $0 } + screens).first(where: { !isTaken($0) })
		{
			chosen = free
		}
		if chosen.displayID != petDisplay, petDisplay != nil || chosen != current {
			Log.info(message: "pet: moving to \(chosen.localizedName)")
			// Zen glides over to the other display (the next tick aims it at its spot there).
			wanderOffset = 0
		}
		petDisplay = chosen.displayID
		// Over a full-screen app Zen stays (unless you asked it to hide), sitting at the bottom of the screen: the
		// app's window covers the display, so there's no window top to sit on.
		isFullscreen = avoidsFullScreen && isTaken(chosen)
		targetWindow = isTaken(chosen) ? nil : tops[chosen.displayID] ?? nil
	}

	/// The front-most ordinary window on `screen` (any app but Zen), in AppKit coordinates.
	static func topWindow(on screen: NSScreen) -> CGRect? {
		guard let height = NSScreen.screens.first?.frame.maxY,
			let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
				as? [[String: Any]]
		else { return nil }
		let me = ProcessInfo.processInfo.processIdentifier
		for info in list where info[kCGWindowLayer as String] as? Int == 0 {
			guard info[kCGWindowOwnerPID as String] as? pid_t != me,
				let bounds = info[kCGWindowBounds as String] as? [String: Any],
				let raw = CGRect(dictionaryRepresentation: bounds as CFDictionary), raw.width > 100, raw.height > 70
			else { continue }
			let rect = CGRect(x: raw.minX, y: height - raw.maxY, width: raw.width, height: raw.height)
			if screen.frame.intersects(rect) { return rect }
		}
		return nil
	}

	private func setDockHover(_ screen: NSScreen?) {
		guard screen?.displayID != dockHoverDisplay else { return }
		dockHoverDisplay = screen?.displayID
		onDockHover(screen)
	}

	private func drag(to panelOrigin: CGPoint, finished: Bool) {
		let pointer = NSEvent.mouseLocation
		let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? panel.screen
		guard let screen else { return }
		let size = settingsValue.size.points
		let now = Date()
		let insets = PetStage.bodyInsets(for: size)
		let rawBody = CGPoint(x: panelOrigin.x + insets.x, y: panelOrigin.y + insets.bottom)
		let notch = NotchGeometry.of(screen: screen)
		let dock = NotchDockDetector.evaluate(pointer: pointer, screenFrame: screen.frame, notch: notch)
		// Allow dragging up into the top menu bar / notch when approaching the dock zone.
		let dragBounds = dock.isInZone ? screen.frame : screen.visibleFrame
		let bodyPoint = PetGeometry.constrained(rawBody, size: size, in: dragBounds)
		let dx = bodyPoint.x - bodyFrame.minX
		if !motion.isDragging {
			flightGeneration += 1
			landingUntil = .distantPast
			pose.landed = true
			motion.beginDrag(at: bodyFrame.origin)
			if pose.elevation != 0 { pose.elevation = 0 }
			lastDragAt = now
		}
		let dt = now.timeIntervalSince(lastDragAt)
		lastDragAt = now
		if interactions.dragDelta(dx, now: now) {
			pose.squashTrigger += 1
		}
		if canAnimate {
			motion.dragMoved(to: bodyPoint, dx: dx, dt: dt)
			ensureDisplayLink()
		}
		setBodyOrigin(bodyPoint)
		pose.dockPull = dock.isInZone ? dock.pull : 0
		setDockHover(dock.isInZone && !finished ? screen : nil)
		if finished {
			interactions.resetDrag()
			pose.dockPull = 0
			if dock.isInZone {
				motion.endDrag()
				goBackToNotch(on: screen)
				return
			}
			let safeBody = PetGeometry.constrained(bodyPoint, size: size, in: screen.visibleFrame)
			if safeBody != bodyPoint { setBodyOrigin(safeBody) }
			motion.endDrag()
			ensureDisplayLink()
			petDisplay = screen.displayID
			nextSurvey = .distantPast
			wanderOffset = 0
			nextWander = now.addingTimeInterval(20)
			var pet = settings.config.pet
			pet.position = safeBody
			pet.perch = .anywhere
			settings.config.pet = pet
		}
	}

	/// Accessibility clients can ask from a background thread; the menu then keeps its last contents.
	nonisolated func menuNeedsUpdate(_ menu: NSMenu) {
		guard Thread.isMainThread else { return }
		MainActor.assumeIsolated { fill(menu: menu) }
	}

	private func fill(menu: NSMenu) {
		menu.removeAllItems()
		func item(_ title: String, _ action: Selector, checked: Bool = false) -> NSMenuItem {
			let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
			item.target = self
			item.attributedTitle = NSAttributedString(
				string: PixelText.drawable(title.uppercased()), attributes: [.font: Pixel.nsFont(18)])
			item.state = checked ? .on : .off
			return item
		}
		menu.addItem(item("Back to the notch", #selector(goHome)))
		menu.addItem(item("Wander around", #selector(wander), checked: settingsValue.wanders))
		let perches = NSMenu()
		for perch in PetSettings.Perch.allCases {
			let title =
				["dock": "The Dock", "windows": "The front window", "anywhere": "Stay where I put it"][
					perch.rawValue] ?? perch.rawValue
			let option = item(title, #selector(sit(_:)), checked: settingsValue.perch == perch)
			option.representedObject = perch.rawValue
			perches.addItem(option)
		}
		let perchItem = NSMenuItem(title: "Sit on", action: nil, keyEquivalent: "")
		perchItem.attributedTitle = NSAttributedString(string: "SIT ON", attributes: [.font: Pixel.nsFont(18)])
		perchItem.submenu = perches
		menu.addItem(perchItem)
		let sizes = NSMenu()
		for size in PetSettings.Size.allCases {
			let option = item(size.rawValue.capitalized, #selector(resize(_:)), checked: settingsValue.size == size)
			option.representedObject = size.rawValue
			sizes.addItem(option)
		}
		let sizeItem = NSMenuItem(title: "Size", action: nil, keyEquivalent: "")
		sizeItem.attributedTitle = NSAttributedString(string: "SIZE", attributes: [.font: Pixel.nsFont(18)])
		sizeItem.submenu = sizes
		menu.addItem(sizeItem)
		menu.addItem(item("Mute voice", #selector(mute), checked: settings.config.isSilentMode))
		menu.addItem(.separator())
		menu.addItem(item("Nap for 1 hour", #selector(nap)))
		menu.addItem(item("Pet settings…", #selector(preferences)))
	}
	/// After a right-click, keeps the bar above Zen while the pointer is on Zen or the bar, and for a moment after
	/// it leaves; then it goes until the next right-click. Hovering alone never shows it.
	private func updateBar(isOnBody: Bool, pointer: CGPoint) {
		guard isBarRequested else {
			hideBar()
			return
		}
		let isOnBar = barPanel.isVisible && barPanel.frame.insetBy(dx: -6, dy: -6).contains(pointer)
		if (isOnBody && !host.dragging) || isOnBar { lastNearAt = Date() }
		let shouldShow = Date().timeIntervalSince(lastNearAt) < 1.5 && panel.isVisible && !host.dragging
		guard shouldShow else {
			hideBar()
			return
		}
		let origin = PetGeometry.barOrigin(
			pet: bodyFrame, bar: barPanel.frame.size, in: panel.screen?.visibleFrame ?? .infinite)
		if !barPanel.isVisible || barPanel.frame.origin != origin {
			barPanel.setFrameOrigin(origin)
			barPanel.orderFrontRegardless()
			OverlayPanel.keepOnActiveSpace(&barPanel, name: "desktop Zen's bar", make: Self.makePanel)
		}
	}

	/// For the click self-test: where Zen is and whether it takes the mouse.
	var clickDebug: String {
		"pet \(panel.frame) visible \(panel.isVisible) ignores \(panel.ignoresMouseEvents) level \(panel.level.rawValue) "
			+ "mouse \(NSEvent.mouseLocation)"
	}

	/// The options bar is up (the click self-test checks it).
	var isBarShowing: Bool { barPanel.isVisible }

	private func hideBar() {
		isBarRequested = false
		if barPanel.isVisible { barPanel.orderOut(nil) }
	}

	/// Zen's body frame on the desktop while it's out and showing (nil in the notch, or hidden).
	var visibleFrame: CGRect? { timer != nil && panel.isVisible ? bodyFrame : nil }

	// MARK: Working bubble (board 08 · P3): what Zen's doing, beside it, while it works out of sight.

	/// Whether the working bubble is up. Its contents (and the animated dots) exist only then: built at launch and
	/// hidden, the bubble redrew about 100 times a second with nothing to show, most of Zen's CPU while idle.
	private let workBubble = WorkBubbleModel()

	private lazy var workPanel: NSPanel = {
		let panel = NSPanel(
			contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
		panel.level = .floating
		panel.isOpaque = false
		panel.backgroundColor = .clear
		panel.hasShadow = true
		panel.hidesOnDeactivate = false
		panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
		let host = FirstClickHostingView(
			rootView: PetWorkBubble(state: IslandState.shared, bubble: workBubble) { [weak self] in self?.onOpen() })
		host.sizingOptions = [.intrinsicContentSize]
		panel.contentView = host
		return panel
	}()

	private func updateWorkBubble() {
		let state = IslandState.shared
		let isWorking = state.backgroundWork != nil || !state.runningTasks.isEmpty
		guard isWorking, panel.isVisible, !hud.model.isVisible, !barPanel.isVisible else {
			hideWorkBubble()
			return
		}
		if !workBubble.isShown {
			workBubble.isShown = true
			workPanel.contentView?.layoutSubtreeIfNeeded()
		}
		let size = workPanel.contentView?.fittingSize ?? .zero
		if workPanel.frame.size != size { workPanel.setContentSize(size) }
		let pet = bodyFrame
		let screen = panel.screen?.visibleFrame ?? .infinite
		var origin = CGPoint(x: pet.maxX - 6, y: pet.maxY - 8)
		if origin.x + size.width > screen.maxX { origin.x = pet.minX - size.width + 6 }
		origin.y = min(origin.y, screen.maxY - size.height)
		if workPanel.frame.origin != origin { workPanel.setFrameOrigin(origin) }
		if !workPanel.isVisible {
			workPanel.orderFrontRegardless()
			OverlayPanel.keepOnActiveSpace(&workPanel, name: "desktop Zen's bubble", make: Self.makePanel)
		}
	}

	private func hideWorkBubble() {
		if workBubble.isShown { workBubble.isShown = false }
		if workPanel.isVisible { workPanel.orderOut(nil) }
	}

	var onNap: () -> Void = {}
	@objc private func goHome() { goBackToNotch() }

	/// Zen flies back up into the notch, then the pet turns off.
	func goBackToNotch(on dockScreen: NSScreen? = nil) {
		guard !isReturningToNotch else { return }
		isGuided = false
		pose.isGuided = false
		hideBar()
		hideWorkBubble()
		guard panel.isVisible, !NotchMotion.isReduced,
			let screen = dockScreen ?? panel.screen ?? NSScreen.main
		else {
			settings.config.pet.enabled = false
			return
		}
		let notch = NotchGeometry.of(screen: screen).rect
		let stageSize = PetStage.panelSize(for: settingsValue.size.points)
		flightGeneration += 1
		let generation = flightGeneration
		isReturningToNotch = true
		setDockHover(nil)
		stopMotion()
		timer?.invalidate()  // stop perching while it flies
		timer = nil
		panel.ignoresMouseEvents = true
		hud.setPetAnchor(nil)
		pose.landed = false
		NSAnimationContext.runAnimationGroup(
			{ context in
				context.duration = 0.42
				context.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.6, 1)
				panel.animator().setFrame(
					NSRect(
						x: notch.midX - stageSize * 0.2, y: notch.minY - stageSize * 0.2, width: stageSize * 0.4,
						height: stageSize * 0.4),
					display: true)
				panel.animator().alphaValue = 0
			},
			completionHandler: { [weak self] in
				MainActor.assumeIsolated {
					guard let self, self.flightGeneration == generation else { return }
					self.panel.orderOut(nil)
					self.panel.setContentSize(NSSize(width: stageSize, height: stageSize))
					self.panel.alphaValue = 1
					self.pose.landed = true
					self.pose.dockPull = 0
					self.settings.config.pet.enabled = false
				}
			})
	}

	// MARK: Guide flight (docs/zen/SHOW-ME-PLAN.md §3): Zen flies itself to a ring and back to its spot.

	/// The guide is moving Zen: its own perching, wandering and hops wait, and clicks pass through it.
	private(set) var isGuided = false

	/// True when Desktop Zen is waiting beside a ring (not flying, not talking/listening), so it drops from the
	/// 30 fps SwiftUI canvas to Core Animation idle motion.
	static func isPerchedBesideRing(isGuided: Bool, isLanded: Bool, isHUDVisible: Bool) -> Bool {
		isGuided && isLanded && !isHUDVisible
	}

	/// Hands Zen to the guide. Returns its body frame (AppKit points), the spot it goes back to; nil when it isn't out.
	func beginGuide() -> CGRect? {
		guard let spot = visibleFrame, !isReturningToNotch, !host.dragging else { return nil }
		isGuided = true
		pose.isGuided = true
		timer?.fireDate = .distantFuture
		flightGeneration += 1
		landingUntil = .distantPast
		stopMotion()
		hideBar()
		hideWorkBubble()
		hud.setPetAnchor(nil)
		panel.ignoresMouseEvents = true
		panel.sharingType = .none
		return spot
	}

	/// Puts Zen's body at `bodyOrigin` (AppKit points) while guided, stretched like a hop while `isFlying`.
	func guide(bodyOrigin: CGPoint, isFlying: Bool) {
		guard isGuided else { return }
		setBodyOrigin(bodyOrigin)
		if pose.landed == isFlying {
			pose.landed = !isFlying
			if !isFlying { pose.squashTrigger += 1 }
		}
	}

	/// Gives Zen back: it carries on from where it is.
	func endGuide() {
		guard isGuided else { return }
		isGuided = false
		pose.isGuided = false
		pose.landed = true
		panel.sharingType = settingsValue.hideWhenMirrored ? .none : .readOnly
		nextSurvey = .distantPast
		nextWander = Date().addingTimeInterval(20)
		if let timer {
			timer.fireDate = Date()
			tick()
		}
	}

	@objc private func wander() { settings.config.pet.wanders.toggle() }
	@objc private func sit(_ sender: NSMenuItem) {
		guard let raw = sender.representedObject as? String, let perch = PetSettings.Perch(rawValue: raw) else {
			return
		}
		settings.config.pet.perch = perch
	}
	@objc private func mute() { settings.config.isSilentMode.toggle() }
	@objc private func nap() { onNap() }
	@objc private func preferences() { openSettings() }
	@objc private func resize(_ sender: NSMenuItem) {
		if let raw = sender.representedObject as? String, let size = PetSettings.Size(rawValue: raw) {
			settings.config.pet.size = size
		}
	}
}

/// The thought bubble beside the desktop Zen while it works out of sight: the current step and Zen's working dots.
/// Click it to open the conversation.
private final class WorkBubbleModel: ObservableObject {
	@Published var isShown = false
}

private struct PetWorkBubble: View {
	@ObservedObject var state: IslandState
	@ObservedObject var bubble: WorkBubbleModel
	let open: () -> Void

	var body: some View {
		if bubble.isShown { content }
	}

	@ViewBuilder private var content: some View {
		let running = state.runningTasks
		let text = state.backgroundWork ?? (running.count == 1 ? running[0].name : "\(running.count) tasks")
		Button(action: open) {
			HStack(spacing: 8) {
				PixelText(text, size: 17, color: ZenColor.dial, isUppercased: false)
					.lineLimit(1).truncationMode(.tail).frame(maxWidth: 220, alignment: .leading)
				WorkingDots()
			}
			.padding(.horizontal, 12).frame(height: 30)
			.background(
				UnevenRoundedRectangle(
					cornerRadii: .init(topLeading: 12, bottomLeading: 3, bottomTrailing: 12, topTrailing: 12),
					style: .continuous
				)
				.fill(ZenColor.island)
			)
			.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.help("Open the conversation")
		.environment(\.colorScheme, .dark)
	}
}
