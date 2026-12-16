import FluidAudio
import Foundation

/// Zen's three on-device voice models and where each one is: hearing (Parakeet), speaking (Kokoro) and
/// silence detection (Silero VAD). All download once, in the background, and then run offline.
@MainActor final class VoiceModels: ObservableObject {
	static let shared = VoiceModels()

	enum Model: String, CaseIterable, Identifiable {
		case hearing, speaking, silence
		var id: String { rawValue }

		var title: String {
			switch self {
			case .hearing: return "Hearing"
			case .speaking: return "Speaking"
			case .silence: return "Silence detection"
			}
		}

		var name: String {
			switch self {
			case .hearing: return "Parakeet"
			case .speaking: return "Kokoro"
			case .silence: return "Silero"
			}
		}

		/// Download size, as shown in setup and Settings.
		var size: String {
			switch self {
			case .hearing: return "0.5 GB"
			case .speaking: return "0.4 GB"
			case .silence: return "2 MB"
			}
		}
	}

	enum State: Equatable {
		case waiting
		case downloading(Double)
		/// All on this Mac, getting ready to run: a few seconds, or up to a minute the first time after an update, while
		/// macOS compiles it for the Neural Engine. There's nothing left to count, so no percentage (it showed "99%").
		case preparing
		case ready
		case failed(String)

		var fraction: Double {
			switch self {
			case .waiting, .failed: return 0
			case .downloading(let f): return f
			case .preparing, .ready: return 1
			}
		}
	}

	@Published private(set) var states: [Model: State] = [.hearing: .waiting, .speaking: .waiting, .silence: .waiting]
	private var isStarted = false
	private var kokoroWatcher: Task<Void, Never>?
	private var statusObserver: NSObjectProtocol?

	init() {
		// Parakeet loads at launch outside `startAll`: follow it, so Settings and the download card see it finish.
		statusObserver = NotificationCenter.default.addObserver(
			forName: .parakeetStatusChanged, object: nil, queue: .main
		) { [weak self] _ in
			MainActor.assumeIsolated {
				guard let self else { return }
				if Self.isLoaded(.hearing) {
					if self.states[.hearing] != .ready { self.states[.hearing] = .ready }
				} else if case .failed(let reason) = ParakeetEngine.status {
					self.states[.hearing] = .failed(reason)
				}
			}
		}
	}

	/// A model can load without `startAll` (the app loads Parakeet itself at launch, reporting progress as it goes):
	/// the engine's own flag is the truth, so a loaded model never shows as stuck at 99%.
	func state(_ model: Model) -> State { Self.isLoaded(model) ? .ready : states[model] ?? .waiting }

	nonisolated static func isLoaded(_ model: Model) -> Bool {
		switch model {
		case .hearing: return ParakeetEngine.isReady
		case .speaking: return KokoroEngine.isReady
		case .silence: return SileroEngine.isReady
		}
	}

	var isAllReady: Bool { Model.allCases.allSatisfy { state($0) == .ready } }

	/// "Parakeet · 0.5 GB · 62%"
	func detail(_ model: Model) -> String {
		switch state(model) {
		case .waiting: return "\(model.name) · \(model.size)"
		case .downloading(let f): return "\(model.name) · \(model.size) · \(Int(f * 100))%"
		case .preparing: return "\(model.name) · \(model.size) · getting ready"
		case .ready: return "\(model.name) · \(model.size)"
		case .failed(let reason):
			return reason.hasPrefix("Needs ") ? "\(model.name) · \(reason)" : "\(model.name) · couldn't download"
		}
	}

	/// Downloads and loads everything (safe to call again: a failed model is retried).
	func startAll() {
		if isStarted, !states.values.contains(where: { if case .failed = $0 { return true } else { return false } }) {
			return
		}
		isStarted = true
		if ParakeetEngine.isReady { states[.hearing] = .ready } else { load(.hearing) }
		if KokoroEngine.isReady { states[.speaking] = .ready } else { load(.speaking) }
		if SileroEngine.isReady { states[.silence] = .ready } else { load(.silence) }
	}

	/// Room each download needs, with some to spare for unpacking.
	nonisolated static func bytesNeeded(_ model: Model) -> Int64 {
		switch model {
		case .hearing: return 900_000_000
		case .speaking: return 700_000_000
		case .silence: return 50_000_000
		}
	}

	/// "Needs 0.9 GB free; this Mac has 0.3 GB" when the disk is too full to download `model`, else nil. A full
	/// disk used to show as a download stuck at 0% that never explained itself.
	nonisolated static func diskShortfall(for model: Model, available: Int64? = availableBytes()) -> String? {
		guard let available, available < bytesNeeded(model) else { return nil }
		func gb(_ bytes: Int64) -> String { String(format: "%.1f GB", Double(bytes) / 1_000_000_000) }
		return "Needs \(gb(bytesNeeded(model))) free; this Mac has \(gb(max(0, available)))"
	}

	nonisolated static func availableBytes() -> Int64? {
		let home = URL(fileURLWithPath: NSHomeDirectory())
		let values = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
		return values?.volumeAvailableCapacityForImportantUsage
	}

	private func load(_ model: Model) {
		switch state(model) {
		case .ready: return
		// Already on its way: another model's "Try again" showed this one starting over.
		case .downloading where model != .hearing || ParakeetEngine.status == .loading: return
		case .preparing: return
		case .waiting, .downloading, .failed: break
		}
		if let shortfall = Self.diskShortfall(for: model) {
			Log.info(message: "voice: \(model.name) not downloaded: \(shortfall)")
			states[model] = .failed(shortfall)
			return
		}
		states[model] = .downloading(0)
		if model == .speaking { watchKokoroDownload() }
		Task.detached(priority: .utility) {
			do {
				switch model {
				case .hearing: try await ParakeetEngine.shared.prepare()
				case .speaking: try await KokoroEngine.shared.prepare()
				case .silence: try await SileroEngine.shared.prepare()
				}
				await MainActor.run { self.states[model] = .ready }
			} catch {
				await MainActor.run { self.states[model] = .failed(error.localizedDescription) }
			}
		}
	}

	/// FluidAudio reports progress for Parakeet; called from its download.
	func report(model: Model, fraction: Double) {
		guard state(model) != .ready else {
			if states[model] != .ready { states[model] = .ready }
			return
		}
		// Reported just before it failed, heard just after: it showed as downloading for good, with no way to retry.
		if model == .hearing, case .failed = ParakeetEngine.status { return }
		// All here (at every launch, Parakeet reports its files present): what's left is getting it ready.
		if state(model) == .preparing || fraction >= Self.downloadedFraction {
			states[model] = .preparing
			return
		}
		states[model] = .downloading(min(0.99, max(state(model).fraction, fraction)))
	}

	/// From here on a download is done, and the model is being got ready.
	nonisolated static let downloadedFraction = 0.99

	/// Kokoro's downloader doesn't report progress: estimate it from the bytes on disk.
	private func watchKokoroDownload() {
		kokoroWatcher?.cancel()
		kokoroWatcher = Task { [weak self] in
			while !Task.isCancelled {
				let bytes = await Task.detached { Self.kokoroBytesOnDisk() }.value
				guard let self, case .downloading = self.state(.speaking) else { return }
				self.report(model: .speaking, fraction: Double(bytes) / Self.kokoroExpectedBytes)
				try? await Task.sleep(nanoseconds: 700_000_000)
			}
		}
	}

	nonisolated static let kokoroExpectedBytes = 400_000_000.0

	nonisolated static func kokoroBytesOnDisk() -> Int64 {
		let root = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".cache/fluidaudio/Models")
		guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return 0 }
		return names.filter { $0.hasPrefix("kokoro") }.reduce(0) { total, name in
			total + directorySize(url: root.appendingPathComponent(name))
		}
	}

	nonisolated static func directorySize(url: URL) -> Int64 {
		guard
			let files = FileManager.default.enumerator(
				at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey], options: [.skipsHiddenFiles])
		else { return 0 }
		var total: Int64 = 0
		for case let file as URL in files {
			total += Int64(
				(try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0)
		}
		return total
	}

	/// Total size of the downloaded models ("1.6 GB"), for Settings → Voice.
	nonisolated static func bytesOnDisk() -> Int64 {
		let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
			.appendingPathComponent("FluidAudio/Models")
		return directorySize(url: support) + kokoroBytesOnDisk()
	}
}

/// Silero VAD (MIT) through FluidAudio: hears where speech stops, so hands-free turns can end on silence.
actor SileroEngine {
	static let shared = SileroEngine()
	nonisolated(unsafe) static var isReady = false
	private var manager: VadManager?
	private var loading: Task<VadManager, Error>?

	/// Downloads (first time) and loads it, once: setup and the first listen can ask at the same moment.
	@discardableResult
	func prepare() async throws -> VadManager {
		if let manager { return manager }
		if let loading { return try await loading.value }
		let task = Task { try await VadManager() }
		loading = task
		defer { loading = nil }
		let manager = try await task.value
		self.manager = manager
		Self.isReady = true
		Log.info(message: "silero: ready")
		return manager
	}

	/// Speech probability for each 256 ms chunk of 16 kHz samples.
	func speechProbabilities(samples: [Float]) async throws -> [Float] {
		let manager = try await prepare()
		return try await manager.process(samples).map(\.probability)
	}

	/// One 256 ms chunk of live audio (`VadManager.chunkSize` samples at 16 kHz), carrying the model's state along.
	func stream(chunk: [Float], state: VadStreamState) async throws -> (Float, VadStreamState) {
		let manager = try await prepare()
		let result = try await manager.processStreamingChunk(chunk, state: state)
		return (result.probability, result.state)
	}
}
