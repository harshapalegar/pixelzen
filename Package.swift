// swift-tools-version:5.9
import PackageDescription

let package = Package(
	name: "PixelZen",
	platforms: [.macOS(.v14)],
	dependencies: [
		// On-device speech: Parakeet TDT (ASR) and Silero VAD on the Neural Engine.
		// FluidAudio v0.18.4 as a source snapshot (./Scripts/fetch-deps.sh): its git history is too large to clone.
		// PixelZen's one change to it is in Scripts/patches.
		.package(path: ".deps/FluidAudio")
	],
	targets: [
		.executableTarget(
			name: "PixelZen",
			dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
			path: "src/swift",
			linkerSettings: [
				.linkedFramework("AppKit"),
				.linkedFramework("AVFoundation"),
				.linkedFramework("IOBluetooth"),
				.linkedFramework("ServiceManagement"),
				// Small talk on Apple's on-device model (macOS 26+): weak, so Zen still opens on macOS 14 and 15.
				.unsafeFlags(["-Xlinker", "-weak_framework", "-Xlinker", "FoundationModels"]),
			]
		),
		.testTarget(
			name: "PixelZenTests",
			dependencies: ["PixelZen", .product(name: "FluidAudio", package: "FluidAudio")],
			path: "tests/swift"),
	]
)
