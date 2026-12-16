import AppKit
import ApplicationServices

/// Dev-only (defaults ZenDevHooks, action "clickTest"): shows each kind of island card with buttons, finds each
/// button through Accessibility, clicks it with a real mouse event posted through the window server, and logs
/// whether the button's action ran. Catches cards whose buttons look fine but swallow clicks.
@MainActor enum ClickSelfTest {
	/// The pointer wasn't where the test put it when it clicked (someone moved the mouse).
	nonisolated(unsafe) private static var interfered = false

	private enum Target {
		/// A button (or text) found by its title through Accessibility.
		case button(String)
		/// A point on screen (AppKit coordinates), worked out when it's time to click.
		case point(() -> CGPoint?)
	}

	private struct Case {
		let name: String
		let target: Target
		var isRightClick = false
		/// Shows what's to be clicked; `hit` is called when its action runs.
		let show: (@escaping () -> Void) -> Void
		/// Another way to tell the click worked (the island opened…).
		var check: (() -> Bool)? = nil
		var cleanup: () -> Void = {}
		/// Time for it to appear (Zen falling out takes a while).
		var settle: TimeInterval = 0.8
		/// Time for the click to act (Zen waits out a possible double-click).
		var wait: TimeInterval = 0.5
	}

	struct Hooks {
		let hud: HUD
		let island: NotchIsland
		let pet: DesktopPet
		let isPetEnabled: () -> Bool
		let setPetEnabled: (Bool) -> Void
	}

	static func run(_ hooks: Hooks, only: String? = nil) {
		let hud = hooks.hud
		let island = hooks.island
		let pet = hooks.pet
		let actions = island.actions
		let petTalk = pet.onTalk
		let wasPetEnabled = hooks.isPetEnabled()
		let petSpot: CGRect = {
			let v = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
			return CGRect(x: v.minX + 120, y: v.minY + 160, width: 64, height: 64)
		}()
		let petCentre: () -> CGPoint? = { pet.visibleFrame.map { CGPoint(x: $0.midX, y: $0.midY) } }
		let allCases: [Case] = [
			Case(name: "moment primary", target: .button("Open Settings")) { hit in
				hud.moment(
					HUDMoment(
						label: "Zen needs microphone access", text: "Self-test",
						primary: HUDAction(title: "Open Settings") { hit() }))
			},
			Case(name: "single-action card body", target: .button("Zen needs microphone access")) { hit in
				hud.moment(
					HUDMoment(
						label: "Zen needs microphone access", text: "Self-test",
						primary: HUDAction(title: "Open Settings") { hit() }))
			},
			Case(name: "moment secondary", target: .button("Try again")) { hit in
				hud.moment(
					HUDMoment(
						label: "I can't hear anything", text: "Self-test",
						primary: HUDAction(title: "Choose mic") {}, secondary: HUDAction(title: "Try again") { hit() }))
			},
			Case(name: "error chip", target: .button("Fix it")) { hit in
				hud.error(title: "Zen needs microphone access", action: HUDAction(title: "Fix it") { hit() })
			},
			Case(name: "notice chip", target: .button("Restart")) { hit in
				hud.notice(
					title: "Update ready", action: HUDAction(title: "Restart") { hit() },
					secondary: HUDAction(title: "Later") {}, hideAfter: 12)
			},
			Case(name: "confirm allow", target: .button("Allow")) { hit in
				hud.confirm(question: "Self-test: allow?", detail: "") { allowed in if allowed { hit() } }
			},
			Case(
				name: "pet bubble moment", target: .button("Show steps"),
				show: { hit in
					hud.setPetAnchor(petSpot)
					hud.moment(
						HUDMoment(
							label: "Task done", text: "Self-test", primary: HUDAction(title: "Show steps") { hit() },
							secondary: HUDAction(title: "OK") {}))
				},
				cleanup: { hud.setPetAnchor(nil) }),
			// The working pill: a task running puts it at the top of the screen; clicking it opens the island. It's clicked
			// in its right wing: on a camera-island Mac its middle is the camera, whose clicks go to Apple's island.
			Case(
				name: "working pill opens island",
				target: .point({ island.restingFrame.map { CGPoint(x: $0.maxX - min(24, $0.width / 4), y: $0.midY) } }),
				show: { _ in
					hooks.setPetEnabled(false)
					island.state.taskStarted(id: "clicktest", name: "Self-test")
				},
				check: { island.isExpanded },
				cleanup: {
					island.collapse()
					island.state.removeTask(id: "clicktest")
				}, settle: wasPetEnabled ? 2.5 : 1),
			// The camera-island MacBook Pro (FOUNDATION-PLAN §12), played by this Mac with a touch screen (dev hook
			// `cameraIsland`). A tap on the working pill's wing reaches Zen through its touch target; one on the camera
			// reaches the stand-in for Apple's island, above Zen's windows as Apple's is, and Zen stays shut.
			Case(
				name: "camera island tap opens island",
				target: .point({ island.restingFrame.map { CGPoint(x: $0.maxX - min(24, $0.width / 4), y: $0.midY) } }),
				show: { _ in
					hooks.setPetEnabled(false)
					CameraIsland.simulation = CameraIsland.Simulation(takesTouch: true, isAppleBusy: false)
					island.replace()
					island.state.taskStarted(id: "clicktest", name: "Self-test")
				},
				check: { island.isExpanded },
				cleanup: {
					island.collapse()
					island.state.removeTask(id: "clicktest")
					CameraIsland.simulation = nil
					island.replace()
				}, settle: wasPetEnabled ? 2.5 : 1.2),
			Case(
				name: "camera island keeps Apple's click",
				target: .point({ AppleIslandStandIn.shared.frame.map { CGPoint(x: $0.midX, y: $0.midY) } }),
				show: { hit in
					hooks.setPetEnabled(false)
					CameraIsland.simulation = CameraIsland.Simulation(takesTouch: true, isAppleBusy: false)
					island.replace()
					island.state.taskStarted(id: "clicktest", name: "Self-test")
					AppleIslandStandIn.shared.onClick = { if !island.isExpanded { hit() } }
				},
				cleanup: {
					AppleIslandStandIn.shared.onClick = {}
					island.collapse()
					island.state.removeTask(id: "clicktest")
					CameraIsland.simulation = nil
					island.replace()
				}, settle: 1.2),
			// A task cut off when Zen's brain stopped: its detail offers Continue and Discard (Continue only on the engine
			// it ran on, so this one ran on the engine Zen runs now).
			Case(
				name: "cut-off task Continue", target: .button("Continue"),
				show: { hit in
					island.state.taskCutOff(
						id: "clicktest", name: "Self-test", step: 2, labels: ["Step one", "Step two"],
						engine: island.state.engine.rawValue)
					island.actions.continueTask = { _ in hit() }
					island.show(task: "clicktest")
				},
				cleanup: {
					island.collapse()
					island.state.removeTask(id: "clicktest")
					island.actions = actions
				}, settle: wasPetEnabled ? 2.5 : 1),
			Case(
				name: "cut-off task Discard", target: .button("Discard"),
				show: { hit in
					island.state.taskCutOff(
						id: "clicktest", name: "Self-test", step: 2, labels: ["Step one", "Step two"])
					island.actions.discardTask = { _ in hit() }
					island.show(task: "clicktest")
				},
				cleanup: {
					island.collapse()
					island.state.removeTask(id: "clicktest")
					island.actions = actions
				}, settle: 1),
			Case(
				name: "expanded pop out", target: .button("Pop out"),
				show: { hit in
					island.actions.popOut = hit
					island.expand()
				},
				cleanup: {
					island.collapse()
					island.actions = actions
				}),
			Case(
				name: "expanded engine switch", target: .button("ChatGPT"),
				show: { hit in
					island.actions.setEngine = { _ in hit() }
					island.expand()
				},
				cleanup: {
					island.collapse()
					island.actions = actions
				}),
			// Zen on the desktop: a click opens the conversation beside it, a right-click its bar, whose chips work.
			Case(
				name: "pet click opens card", target: .point(petCentre),
				show: { _ in hooks.setPetEnabled(true) },
				check: { island.isExpanded },
				cleanup: { island.collapse() }, settle: 4, wait: 1.2),
			// Beside the desktop Zen the card offers "Notch" (back home), never "Pop out".
			Case(
				name: "floating card Notch", target: .button("Notch"),
				show: { hit in
					island.actions.goHome = hit
					island.expand()
				},
				cleanup: {
					island.collapse()
					island.actions = actions
				}, settle: 1),
			Case(
				name: "pet right-click shows bar", target: .point(petCentre), isRightClick: true,
				show: { _ in }, check: { pet.isBarShowing }, settle: 1.2),
			Case(
				name: "pet bar Talk", target: .button("Talk"),
				show: { hit in pet.onTalk = hit },
				cleanup: {
					pet.onTalk = petTalk
					hooks.setPetEnabled(wasPetEnabled)
				}, settle: 0.1),
		]
		// Every failure's card (FOUNDATION-PLAN §8), every button on it: one that's only wording can still lose clicks.
		var problemCases: [Case] = []
		for problem in Problem.examples(engine: .claude) {
			let (primary, secondary) = problem.fixes
			for fix in [primary] + (secondary.map { [$0] } ?? []) {
				problemCases.append(
					Case(name: "problem \(problem.variant) \(fix.title)", target: .button(fix.title)) { hit in
						hud.moment(problem.card { pressed in if pressed == fix { hit() } })
					})
			}
		}
		let everything = allCases + problemCases
		// "-problem": everything but those.
		let cases =
			only.map { filter in
				filter.hasPrefix("-")
					? everything.filter { !$0.name.contains(filter.dropFirst()) }
					: everything.filter { $0.name.contains(filter) }
			} ?? everything
		var results: [String] = []
		func next(_ i: Int) {
			guard i < cases.count else {
				hud.hide()
				if let monitor { NSEvent.removeMonitor(monitor) }
				Log.info(message: "clicktest: done · \(results.joined(separator: " · "))")
				return
			}
			let c = cases[i]
			var didHit = false
			c.show { didHit = true }
			DispatchQueue.main.asyncAfter(deadline: .now() + c.settle) {
				click(c.target, isRight: c.isRightClick) { found in
					DispatchQueue.main.async { Log.info(message: "clicktest: after \(pet.clickDebug)") }
					DispatchQueue.main.asyncAfter(deadline: .now() + c.wait) {
						let worked = didHit || (c.check?() ?? false)
						let verdict =
							!found ? "NOT FOUND" : worked ? "ok" : interfered ? "MOUSE MOVED (run again)" : "CLICK LOST"
						interfered = false
						results.append("\(c.name): \(verdict)")
						Log.info(message: "clicktest: \(c.name) → \(verdict)")
						if hud.isConfirming { hud.endConfirmation() }
						c.cleanup()
						if !hud.isConfirming { hud.hide() }
						DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { next(i + 1) }
					}
				}
			}
		}
		let monitor = NSEvent.addLocalMonitorForEvents(
			matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown]
		) { event in
			Log.info(
				message:
					"clicktest: event \(event.type.rawValue) in \(event.window.map { String(describing: type(of: $0)) } ?? "nil")"
			)
			return event
		}
		Log.info(message: "clicktest: start (accessibility \(AXIsProcessTrusted() ? "on" : "OFF"))")
		next(0)
	}

	/// Clicks the target like a person would: move there, press, release. Accessibility lookups run on the main
	/// thread (in-process calls run AppKit directly); the clicks are posted from a background thread so the panels
	/// can react between them.
	private static func click(_ target: Target, isRight: Bool, done: @escaping @Sendable (Bool) -> Void) {
		let point: CGPoint
		switch target {
		case .button(let title):
			guard let frame = find(title: title, in: AXUIElementCreateApplication(getpid()), depth: 0) else {
				done(false)
				return
			}
			// AX: top-left origin, as CGEvent wants. A pill's lone chip can report the whole pill's frame (aim at its
			// trailing end), and a card's lone button the whole card (aim at the button row at its bottom).
			point =
				frame.width > 200 && frame.height <= 48
				? CGPoint(x: frame.maxX - 40, y: frame.midY)
				: frame.height > 60 ? CGPoint(x: frame.midX, y: frame.maxY - 34) : CGPoint(x: frame.midX, y: frame.midY)
		case .point(let where_):
			guard let p = where_() else {
				done(false)
				return
			}
			let top = NSScreen.screens.first?.frame.maxY ?? 0
			point = CGPoint(x: p.x, y: top - p.y)  // AppKit (bottom-left) → CGEvent (top-left)
		}
		Log.info(message: "clicktest: clicking \(target) at \(point)")
		DispatchQueue.global().async {
			let source = CGEventSource(stateID: .hidSystemState)
			let types: [CGEventType] =
				isRight ? [.mouseMoved, .rightMouseDown, .rightMouseUp] : [.mouseMoved, .leftMouseDown, .leftMouseUp]
			for type in types {
				let event = CGEvent(
					mouseEventSource: source, mouseType: type, mouseCursorPosition: point,
					mouseButton: isRight ? .right : .left)
				// A real click says it's the first click; synthetic ones say 0 unless told.
				if type != .mouseMoved { event?.setIntegerValueField(.mouseEventClickState, value: 1) }
				event?.post(tap: .cghidEventTap)
				usleep(type == .mouseMoved ? 150_000 : 40_000)  // the panels poll the pointer at 15–20 Hz
			}
			// Someone moving the mouse mid-test sends the click elsewhere: report that, not a lost click.
			let now = CGEvent(source: nil)?.location ?? point
			if hypot(now.x - point.x, now.y - point.y) > 1.5 {
				Log.info(message: "clicktest: the pointer moved during the click")
				interfered = true
			}
			done(true)
		}
	}

	/// The smallest button whose title, description or text (any case) is `title`.
	private nonisolated static func find(title: String, in element: AXUIElement, depth: Int) -> CGRect? {
		var best: CGRect?
		walk(element, depth: 0) { el, role in
			guard role == kAXButtonRole || role == kAXStaticTextRole,
				label(of: el).localizedCaseInsensitiveCompare(title) == .orderedSame,
				let f = frame(of: el)
			else { return }
			if best == nil || f.width * f.height < best!.width * best!.height { best = f }
		}
		if best == nil {
			var names: [String] = []
			walk(element, depth: 0) { el, role in
				if names.count < 80 {
					names.append(
						"\(role):\(label(of: el).prefix(30))@\(frame(of: el).map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" } ?? "-")"
					)
				}
			}
			Log.info(message: "clicktest: tree: \(names)")
		}
		return best
	}

	/// Each element once. On a fresh launch macOS can list one of Zen's panels as the application again, so the tree
	/// contained itself: the walk went round it to its depth limit, branching at every level, and kept the main thread
	/// busy until the watchdog restarted Zen.
	private nonisolated static func walk(_ element: AXUIElement, depth: Int, visit: (AXUIElement, String) -> Void) {
		var seen = Set<AXUIElement>()
		walk(element, depth: depth, seen: &seen, visit: visit)
	}

	private nonisolated static func walk(
		_ element: AXUIElement, depth: Int, seen: inout Set<AXUIElement>, visit: (AXUIElement, String) -> Void
	) {
		guard depth < 40, seen.insert(element).inserted else { return }
		let isTop = seen.count == 1
		var role: CFTypeRef?
		AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
		let r = role as? String ?? ""
		// Only Zen's panels: walking the menu bar makes AppKit open its menus for inspection.
		if r.contains("Menu") { return }
		// The application again, below the top: the same windows over again.
		if r == kAXApplicationRole, !isTop { return }
		visit(element, r)
		var children: CFTypeRef?
		AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children)
		for child in (children as? [AXUIElement]) ?? [] { walk(child, depth: depth + 1, seen: &seen, visit: visit) }
	}

	/// A button's title, else its description, else the text inside it.
	private nonisolated static func label(of element: AXUIElement) -> String {
		for attribute in [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute] {
			var value: CFTypeRef?
			AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
			if let text = value as? String, !text.isEmpty { return text }
		}
		var text = ""
		walk(element, depth: 30) { el, role in
			guard text.isEmpty, role == kAXStaticTextRole else { return }
			var value: CFTypeRef?
			AXUIElementCopyAttributeValue(el, kAXValueAttribute as CFString, &value)
			text = value as? String ?? ""
		}
		return text
	}

	private nonisolated static func frame(of element: AXUIElement) -> CGRect? {
		var position: CFTypeRef?
		var size: CFTypeRef?
		AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position)
		AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size)
		guard let position, let size else { return nil }
		var p = CGPoint.zero
		var s = CGSize.zero
		AXValueGetValue(position as! AXValue, .cgPoint, &p)
		AXValueGetValue(size as! AXValue, .cgSize, &s)
		return CGRect(origin: p, size: s)
	}
}
