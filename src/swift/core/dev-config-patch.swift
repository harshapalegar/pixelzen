import Foundation

/// Dev hook `setConfig`: lays part of a config (JSON) over the current one, as if changed in Settings. Scripts use it to
/// flip settings quickly and check nothing breaks.
enum DevConfigPatch {
	static func apply(json: String, to config: Config) -> Config? {
		guard let patch = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
			let data = try? JSONEncoder().encode(config),
			let current = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
			let merged = try? JSONSerialization.data(withJSONObject: merge(current, patch)),
			let read = try? Config.read(data: merged),
			read.reset.isEmpty  // a value Settings couldn't set is refused, not quietly reset to its default
		else { return nil }
		return read.config
	}

	/// `patch` over `base`, object by object (so {"wake": {"isEnabled": true}} keeps the other wake settings).
	static func merge(_ base: [String: Any], _ patch: [String: Any]) -> [String: Any] {
		var merged = base
		for (key, value) in patch {
			if let inner = value as? [String: Any], let existing = base[key] as? [String: Any] {
				merged[key] = merge(existing, inner)
			} else {
				merged[key] = value
			}
		}
		return merged
	}
}
