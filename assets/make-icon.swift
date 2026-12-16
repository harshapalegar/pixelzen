// Builds Zen's macOS icon set from the Paper exports in assets/icon (board 11 · App icon: Zen rising from the bottom
// edge of a pearl squircle). The art is full-bleed, so it's inset to Apple's 824 pt icon grid with a soft shadow.
// 32 px and below use the tighter crops from the size ladder so the eyes still read.
// Usage: swift assets/make-icon.swift <out.iconset> [light|dark|tinted]
import AppKit

let args = Array(CommandLine.arguments.dropFirst())
let out = URL(fileURLWithPath: args.first ?? "zen.iconset")
let variant = args.count > 1 ? args[1] : "light"
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("icon")

func load(_ name: String) -> NSImage {
	guard let image = NSImage(contentsOf: root.appendingPathComponent(name)) else {
		FileHandle.standardError.write("missing assets/icon/\(name)\n".data(using: .utf8)!)
		exit(1)
	}
	return image
}

/// The squircle drawn on the icon grid: 100/1024 margin, a shadow 12/1024 below.
func render(art: NSImage, pixels: Int) -> Data {
	let rep = NSBitmapImageRep(
		bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
		hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
	NSGraphicsContext.saveGraphicsState()
	NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
	NSGraphicsContext.current?.imageInterpolation = .high
	let s = CGFloat(pixels) / 1024
	let body = NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
	let shadow = NSShadow()
	shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
	shadow.shadowOffset = NSSize(width: 0, height: -12 * s)
	shadow.shadowBlurRadius = 24 * s
	NSGraphicsContext.saveGraphicsState()
	if pixels >= 64 { shadow.set() }
	art.draw(in: body, from: .zero, operation: .sourceOver, fraction: 1)
	NSGraphicsContext.restoreGraphicsState()
	NSGraphicsContext.restoreGraphicsState()
	return rep.representation(using: .png, properties: [:])!
}

let hero = load("\(variant)-1024.png")
let small32 = variant == "light" ? load("light-32@2x.png") : hero
let small16 = variant == "light" ? load("light-16@2x.png") : hero

try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
	for scale in [1, 2] {
		let pixels = size * scale
		let art = pixels <= 32 ? small16 : pixels <= 64 ? small32 : hero
		let name = scale == 1 ? "icon_\(size)x\(size).png" : "icon_\(size)x\(size)@2x.png"
		try! render(art: art, pixels: pixels).write(to: out.appendingPathComponent(name))
	}
}
