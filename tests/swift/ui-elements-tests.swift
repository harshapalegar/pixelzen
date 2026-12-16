import AppKit
import ApplicationServices
import Testing

@testable import PixelZen

@Suite struct UIElementsTests {
	@Test(arguments: ["AXSecureTextField", "AXTextField"])
	func readsSecureRoleBeforeRequestingAnyValueOrChildren(role: String) throws {
		let ref = AXUIElementCreateSystemWide()
		let subrole = role == "AXTextField" ? "AXSecureTextField" : nil
		var reads: [[String]] = []
		let node = try #require(
			UIElements.readInTree(ref) { _, keys, _ in
				reads.append(keys)
				return keys.map { key -> CFTypeRef? in
					switch key {
					case kAXRoleAttribute: return role as CFString
					case kAXSubroleAttribute: return subrole.map { $0 as CFString }
					case kAXValueAttribute: return "secret" as CFString
					case kAXChildrenAttribute: return [ref] as CFArray
					default: return nil
					}
				}
			})
		#expect(reads.first == [kAXRoleAttribute, kAXSubroleAttribute])
		#expect(!reads.flatMap { $0 }.contains(kAXValueAttribute))
		#expect(!reads.flatMap { $0 }.contains(kAXChildrenAttribute))
		#expect(node.isSecure && node.value == nil && node.children.isEmpty)
	}

	@Test func aPasswordValueCannotAppearInTheListOrMarkedScreenshotLegend() {
		let entry = UIElements.Element(
			ref: AXUIElementCreateSystemWide(), kind: "password field", label: "Password", value: "secret",
			frame: nil, place: .app, isVisible: true)
		#expect(UIElements.line(for: entry, number: 1) == "[1] password field \"Password\"")
	}

	@Test func aDirectReferenceToAPasswordDescendantIsPrivate() {
		let child = AXUIElementCreateSystemWide()
		let parent = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
		let isPrivate = UIElements.isInsideSecureField(child) { ref, keys, _ in
			if keys == [kAXParentAttribute], CFEqual(ref, child) { return [parent] }
			#expect(keys == [kAXRoleAttribute, kAXSubroleAttribute])
			return CFEqual(ref, child)
				? ["AXStaticText" as CFString, nil]
				: ["AXTextField" as CFString, "AXSecureTextField" as CFString]
		}
		#expect(isPrivate)
	}

	/// Desktop & Dock's rows label their pop-ups and switches with the text beside them (live, 2026-12-07).
	@Test func aControlWithNoLabelTakesItsRowsText() {
		let texts: [(text: String, frame: CGRect)] = [
			("Default web browser", CGRect(x: 600, y: 452, width: 140, height: 16)),
			("Windows", CGRect(x: 600, y: 500, width: 80, height: 18)),
			("Prefer tabs when opening documents", CGRect(x: 600, y: 540, width: 240, height: 16)),
			("Tabs open in the same window", CGRect(x: 600, y: 557, width: 200, height: 12)),
			("Name", CGRect(x: 600, y: 600, width: 60, height: 14)),
		]
		let popUp = CGRect(x: 894, y: 447, width: 160, height: 24)
		#expect(UIElements.rowLabel(for: popUp, among: Array(texts.prefix(1))) == "Default web browser")
		// A label with a subtitle under it: the label, nearer the control's middle.
		let tabs = CGRect(x: 920, y: 541, width: 130, height: 24)
		#expect(UIElements.rowLabel(for: tabs, among: Array(texts.prefix(4))) == "Prefer tabs when opening documents")
		// A field under its caption.
		let field = CGRect(x: 600, y: 620, width: 200, height: 22)
		#expect(UIElements.rowLabel(for: field, among: texts) == "Name")
		// Text to the right, or far above, isn't its label.
		#expect(UIElements.rowLabel(for: CGRect(x: 400, y: 447, width: 100, height: 24), among: texts) == nil)
		#expect(UIElements.rowLabel(for: CGRect(x: 600, y: 700, width: 100, height: 24), among: texts) == nil)
	}
}
