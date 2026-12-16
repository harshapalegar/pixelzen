import Foundation

struct ShowSettings: Codable, Equatable {
	var isEnabled = true
	/// Unused: Show Zen draws a plain ring, never flames. Kept so existing config files round-trip.
	var isFlamesEnabled = true

	init() {}

	init(from decoder: Decoder) throws {
		let fields = try decoder.container(keyedBy: CodingKeys.self)
		isEnabled = (try? fields.decode(Bool.self, forKey: .isEnabled)) ?? true
		isFlamesEnabled = (try? fields.decode(Bool.self, forKey: .isFlamesEnabled)) ?? true
	}
}

enum ShowCancellation: String, Equatable {
	case key, escape, tap
}
