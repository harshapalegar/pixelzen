import AppKit
import CoreText

/// Numbered boxes drawn on a screenshot, one per listed control, so a model can look and then press by number
/// (set-of-marks; docs/zen/SCREEN-CONTROL-PLAN.md §6).
enum ScreenMarks {
	/// A strong colour that reads on light and dark screens.
	static let color = CGColor(red: 1, green: 0.18, blue: 0.55, alpha: 1)

	/// `image` with a box and a number tag on each mark. `marks` are (number, frame in global screen points);
	/// `capturedRect` is what the image shows, in the same points.
	static func draw(_ marks: [(Int, CGRect)], on image: CGImage, capturedRect: CGRect) -> CGImage? {
		let width = image.width
		let height = image.height
		guard capturedRect.width > 0,
			let context = CGContext(
				data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
				space: CGColorSpace(name: CGColorSpace.sRGB)!,
				bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
		else { return nil }
		context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
		for (number, frame) in marks {
			guard
				let box = imageRect(frame, capturedRect: capturedRect, imageSize: CGSize(width: width, height: height))
			else { continue }
			// Core Graphics counts up from the bottom; the screen counts down from the top.
			let flipped = CGRect(x: box.minX, y: CGFloat(height) - box.maxY, width: box.width, height: box.height)
			context.setStrokeColor(color)
			context.setLineWidth(2)
			context.stroke(flipped.insetBy(dx: 1, dy: 1))
			drawTag(
				"\(number)", at: CGPoint(x: flipped.minX, y: flipped.maxY), in: context,
				imageSize: CGSize(width: width, height: height))
		}
		return context.makeImage()
	}

	/// A frame in screen points as a rectangle in the image's pixels (top-left origin), or nil when it's not in it.
	static func imageRect(_ frame: CGRect, capturedRect: CGRect, imageSize: CGSize) -> CGRect? {
		let scale = imageSize.width / capturedRect.width
		let rect = CGRect(
			x: (frame.minX - capturedRect.minX) * scale, y: (frame.minY - capturedRect.minY) * scale,
			width: frame.width * scale, height: frame.height * scale)
		let visible = rect.intersection(CGRect(origin: .zero, size: imageSize))
		guard !visible.isNull, visible.width >= 2, visible.height >= 2 else { return nil }
		return visible
	}

	/// Where a tag goes (Core Graphics' coordinates): all of it in the image, or a narrow control at the right edge has
	/// "12" read as "1".
	static func tagRect(size tag: CGSize, corner: CGPoint, imageSize: CGSize) -> CGRect {
		let y = corner.y + tag.height <= imageSize.height ? corner.y : corner.y - tag.height
		return CGRect(x: max(0, min(corner.x, imageSize.width - tag.width)), y: y, width: tag.width, height: tag.height)
	}

	/// The number in a filled tag at the box's top-left corner (above it when there's room).
	private static func drawTag(_ text: String, at corner: CGPoint, in context: CGContext, imageSize: CGSize) {
		let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 13, nil)
		let attributes: [NSAttributedString.Key: Any] = [
			.font: font, .foregroundColor: CGColor(red: 1, green: 1, blue: 1, alpha: 1),
		]
		let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
		let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
		let rect = tagRect(
			size: CGSize(width: ceil(bounds.width) + 8, height: 17), corner: corner, imageSize: imageSize)
		context.setFillColor(color)
		context.fill(rect)
		context.textPosition = CGPoint(x: rect.minX + 4, y: rect.minY + 4)
		CTLineDraw(line, context)
	}
}
