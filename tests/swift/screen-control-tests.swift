import ApplicationServices
import Foundation
import Testing

@testable import PixelZen

@Suite struct ScreenControlTests {
	private func element(
		_ kind: String, _ label: String, value: String? = nil, place: UIElements.Place = .page, isVisible: Bool = true
	) -> UIElements.Element {
		UIElements.Element(
			ref: AXUIElementCreateSystemWide(), kind: kind, label: label, value: value,
			frame: CGRect(x: 10, y: 10, width: 40, height: 20), place: place, isVisible: isVisible)
	}

	@Test func filterTakesSeveralWords() {
		#expect(UIElements.terms("brooklyn|Continue Watching") == ["brooklyn", "continue watching"])
		#expect(UIElements.terms("play, pause") == ["play", "pause"])
		#expect(UIElements.terms(nil).isEmpty)
		#expect(UIElements.terms(" | ").isEmpty)
		#expect(UIElements.matches(["brooklyn"], label: "Brooklyn Nine-Nine", value: nil))
		#expect(UIElements.matches(["netflix.com"], label: "Address and search bar", value: "netflix.com/browse"))
		#expect(!UIElements.matches(["taxi"], label: "Brooklyn Nine-Nine", value: nil))
	}

	@Test func theListReadsByPlaceWithHeadingsAndWhatWasLeftOut() {
		var listing = UIElements.Listing()
		listing.title = "Home - Netflix"
		listing.address = "netflix.com/browse"
		listing.elements = [
			element("button", "Cancel", place: .dialog),
			element("link", "Taxi Driver"),
			element("link", "Brooklyn Nine-Nine"),
			element("checkbox", "Autoplay", value: "off"),
			element("text field", "Address and search bar", value: "netflix.com/browse", place: .browser),
			element("tab", "Netflix", value: "selected", place: .browser),
		]
		listing.headings = [(1, "Continue Watching for Harsha")]
		listing.outOfView = 12
		listing.hiddenBrowserControls = 30
		let text = UIElements.describe(listing, app: "Google Chrome")
		#expect(
			text == """
				Google Chrome — "Home - Netflix" · netflix.com/browse
				Dialog (answer it first):
				[1] button "Cancel"
				Page:
				— Continue Watching for Harsha
				[2] link "Taxi Driver"
				[3] link "Brooklyn Nine-Nine"
				[4] checkbox "Autoplay" = "off"
				Browser:
				[5] text field "Address and search bar" = "netflix.com/browse"
				[6] tab "Netflix" (selected)
				(12+ more controls are out of view: scroll, or pass a filter to search the whole window.)
				(30 more browser controls, like bookmarks and extensions: scope "browser" lists them.)
				Press or type into them by number.
				""")
	}

	@Test func aNativeAppsListHasNoSectionHeader() {
		var listing = UIElements.Listing()
		listing.elements = [element("button", "Save", place: .app), element("text field", "", place: .app)]
		let text = UIElements.describe(listing, app: "Notes")
		#expect(text == "Notes\n[1] button \"Save\"\n[2] text field\nPress or type into them by number.")
	}

	@Test func anEmptyListSaysToLook() {
		#expect(UIElements.describe(UIElements.Listing(), app: "Preview").hasSuffix("Take a screenshot instead."))
	}

	@Test func outOfViewMatchesAreMarked() {
		let line = UIElements.line(for: element("link", "Episode 150", isVisible: false), number: 4)
		#expect(line == "[4] link \"Episode 150\" (out of view)")
	}

	@Test func marksLandOnTheirControlsInTheImage() {
		// A 1470-point-wide display shot at 1470 pixels: points and pixels agree.
		let captured = CGRect(x: 0, y: 0, width: 1470, height: 956)
		let size = CGSize(width: 1470, height: 956)
		#expect(
			ScreenMarks.imageRect(
				CGRect(x: 100, y: 200, width: 50, height: 20), capturedRect: captured, imageSize: size)
				== CGRect(x: 100, y: 200, width: 50, height: 20))
		// A second display to the left, shot at half scale: the frame moves and shrinks with it.
		let left = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
		#expect(
			ScreenMarks.imageRect(
				CGRect(x: -1820, y: 100, width: 200, height: 40), capturedRect: left,
				imageSize: CGSize(width: 960, height: 540)) == CGRect(x: 50, y: 50, width: 100, height: 20))
		// Off the image: no mark.
		#expect(
			ScreenMarks.imageRect(
				CGRect(x: 2000, y: 10, width: 50, height: 20), capturedRect: captured, imageSize: size)
				== nil)
	}

	@Test func aMarksNumberIsAlwaysWholeInTheImage() {
		let image = CGSize(width: 200, height: 100)
		let tag = CGSize(width: 24, height: 17)
		func rect(_ x: CGFloat, _ y: CGFloat) -> CGRect {
			ScreenMarks.tagRect(size: tag, corner: CGPoint(x: x, y: y), imageSize: image)
		}
		#expect(rect(50, 40) == CGRect(x: 50, y: 40, width: 24, height: 17))  // above its box
		#expect(rect(50, 100) == CGRect(x: 50, y: 83, width: 24, height: 17))  // no room there: inside it
		// A narrow control at the right edge: "12" was cut to "1".
		#expect(rect(195, 40) == CGRect(x: 176, y: 40, width: 24, height: 17))
		#expect(
			ScreenMarks.tagRect(size: tag, corner: CGPoint(x: 4, y: 0), imageSize: CGSize(width: 10, height: 50)).minX
				== 0)
	}

	@Test func drawingMarksKeepsTheImageSize() throws {
		let context = try #require(
			CGContext(
				data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
				space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
		let image = try #require(context.makeImage())
		let marked = try #require(
			ScreenMarks.draw(
				[(1, CGRect(x: 10, y: 10, width: 60, height: 30))], on: image,
				capturedRect: CGRect(x: 0, y: 0, width: 200, height: 100)))
		#expect(marked.width == 200 && marked.height == 100)
	}

	@Test func anActionSaysWhatChanged() {
		let checkbox = element("checkbox", "Autoplay", value: "off")
		var before = UIElements.Listing()
		before.title = "Zen test"
		before.address = "file:///test.html"
		before.elements = [checkbox]
		var after = before
		after.address = "file:///test.html#b99"
		after.elements = [
			UIElements.Element(
				ref: checkbox.ref, kind: "checkbox", label: "Autoplay", value: "on", frame: checkbox.frame,
				place: .page, isVisible: true),
			element("button", "Cancel", place: .dialog),
		]
		#expect(
			UIElements.changes(before: before, after: after, acted: checkbox)
				== "The address is now file:///test.html#b99. A dialog opened. \"Autoplay\" is now \"on\".")
		#expect(
			UIElements.changes(before: before, after: before, acted: nil)
				== "Nothing Zen can see changed: the same title, address and controls.")
		#expect(UIElements.changes(before: nil, after: after, acted: nil).isEmpty)
	}

	@Test func longAddressesKeepTheirEnd() {
		let url = "file:///Users/harshapalegar/pixelzen/tests/fixtures/screen-control.html#b99"
		let cut = UIElements.middleCut(url, limit: 50) ?? ""
		#expect(cut.count == 50)
		#expect(cut.hasPrefix("file:///Users/harsha"))
		#expect(cut.hasSuffix("screen-control.html#b99"))
		#expect(UIElements.middleCut("netflix.com/browse", limit: 50) == "netflix.com/browse")
	}

	@Test func browsersAreKnownByBundle() {
		#expect(UIElements.browserBundleIDs.contains("com.google.Chrome"))
		#expect(UIElements.browserBundleIDs.contains("com.apple.Safari"))
		#expect(!UIElements.browserBundleIDs.contains("com.apple.Notes"))
	}
}
