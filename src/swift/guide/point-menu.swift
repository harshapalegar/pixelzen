import AppKit
import ApplicationServices

/// The item stays unpressed. Only the containers above it can receive AXPress.
struct PointMenu {
	let menus: [AXUIElement]
	private let openers: [AXUIElement]

	init?(item: AXUIElement, listedPath: String? = nil) {
		var titles: [String] = []
		var menus: [AXUIElement] = []
		var openers: [AXUIElement] = []
		var element = item
		for _ in 0..<16 {
			let role: String? = UIElements.attribute(element, kAXRoleAttribute)
			switch role {
			case "AXMenu": menus.append(element)
			case "AXMenuItem", "AXMenuBarItem":
				guard let title: String = UIElements.attribute(element, kAXTitleAttribute),
					let title = UIElements.cleaned(title)
				else { return nil }
				titles.append(title)
				if !CFEqual(element, item) { openers.append(element) }
				if role == "AXMenuBarItem" {
					guard
						!menus.isEmpty,
						listedPath.map({ $0 == titles.reversed().joined(separator: " > ") }) ?? true
					else { return nil }
					self.menus = menus
					self.openers = openers.reversed()
					return
				}
			default: return nil
			}
			guard let parent: AXUIElement = UIElements.attribute(element, kAXParentAttribute),
				!CFEqual(parent, element)
			else { return nil }
			element = parent
		}
		return nil
	}

	func open(in app: NSRunningApplication) throws {
		if !app.isActive {
			guard app.activate() else { throw Self.cannotOpen }
			let deadline = ProcessInfo.processInfo.systemUptime + 0.5
			while !app.isActive, ProcessInfo.processInfo.systemUptime < deadline {
				Thread.sleep(forTimeInterval: 0.025)
			}
			guard app.isActive else { throw Self.cannotOpen }
		}
		for (opener, menu) in zip(openers, menus.reversed()) {
			if PointTarget.frame(of: menu) != nil { continue }
			AXUIElementSetMessagingTimeout(opener, 0.2)
			let outcome = AXUIElementPerformAction(opener, kAXPressAction as CFString)
			AXUIElementSetMessagingTimeout(opener, 0)
			guard outcome == .success || outcome == .cannotComplete else { throw Self.cannotOpen }
			let deadline = ProcessInfo.processInfo.systemUptime + 0.4
			while PointTarget.frame(of: menu) == nil {
				guard ProcessInfo.processInfo.systemUptime < deadline else { throw Self.cannotOpen }
				Thread.sleep(forTimeInterval: 0.025)
			}
		}
	}

	private static let cannotOpen = ControlError(message: "Zen couldn't open that menu. Open it and ask again.")
}
