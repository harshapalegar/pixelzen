import Foundation

/// Third-party API keys. One key can serve several providers (OpenAI: speech-to-text and voice).
enum APIKeyID: String, CaseIterable, Identifiable {
	case openai

	var id: String { rawValue }

	var title: String {
		switch self {
		case .openai: return "OpenAI"
		}
	}

	/// A cheap authenticated request that tells whether the key works.
	fileprivate func validationRequest(key: String) -> URLRequest {
		var request: URLRequest
		switch self {
		case .openai:
			request = URLRequest(url: URL(string: "https://api.openai.com/v1/models/gpt-4o-mini-tts")!)
			request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
		}
		request.timeoutInterval = 12
		return request
	}
}

/// Keys are either absent (nil) or non-empty: empty strings never get stored.
struct APIKeys: Codable, Equatable {
	private var openai: String? = nil

	subscript(id: APIKeyID) -> String? {
		get {
			switch id {
			case .openai: return openai
			}
		}
		set {
			let key = newValue?.trimmingCharacters(in: .whitespacesAndNewlines)
			let normalized = key?.isEmpty == true ? nil : key
			switch id {
			case .openai: openai = normalized
			}
		}
	}
}

enum KeyValidation: Equatable {
	case missing, checking, valid
	case invalid(reason: String)
}

extension APIKeyID {
	/// Whether a provider Zen offers needs this key. None does (voice stays on this Mac), so a key left in an old
	/// config is never sent anywhere, not even to check it.
	var isUsed: Bool {
		SpeechToTextProviderID.offered.contains { SpeechToTextProviders.provider(id: $0).credential == .apiKey(self) }
			|| TextToSpeechProviderID.offered.contains {
				TextToSpeechProviders.provider(id: $0).credential == .apiKey(self)
			}
	}

	func validate(key: String) async -> KeyValidation {
		do {
			let (_, response) = try await URLSession.shared.data(for: validationRequest(key: key))
			let status = (response as? HTTPURLResponse)?.statusCode ?? 0
			if status == 401 || status == 403 { return .invalid(reason: "Key was rejected") }
			if status == 429 || status == 200 { return .valid }  // 429: rate-limited but authenticated
			return .invalid(reason: "Unexpected response (\(status))")
		} catch {
			return .invalid(reason: "Couldn't reach the service")
		}
	}
}

/// What a speech provider needs before it can run.
enum ProviderCredential: Equatable {
	case none
	case apiKey(APIKeyID)
	/// The Claude Code login (subscription OAuth token).
	case claudeSubscription

	func isSatisfied(by config: Config) -> Bool {
		switch self {
		case .none, .claudeSubscription: return true
		case .apiKey(let id): return config.apiKeys[id] != nil
		}
	}
}
