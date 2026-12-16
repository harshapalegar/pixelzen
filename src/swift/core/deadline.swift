import Foundation
import os

/// Waiting for work that may never end: a model stuck on the Neural Engine answers no one, and no cancellation
/// reaches it. (A task group waits for all its tasks, however long they take to notice they were cancelled.)
enum Deadline {
	struct Passed: LocalizedError {
		var errorDescription: String? { "it took too long" }
	}

	/// What `work` gives, or `Passed` once `seconds` have gone by (the Mac's sleep not counted), whichever comes first.
	/// `stopsLate`: overdue work is told to stop.
	static func run<T: Sendable>(
		within seconds: Double, stopsLate: Bool = false, _ work: @escaping @Sendable () async throws -> T
	) async throws -> T {
		try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
			let isAnswered = OSAllocatedUnfairLock(initialState: false)
			@Sendable func answer(_ result: Result<T, Error>) -> Bool {
				let isFirst = isAnswered.withLock { answered in
					defer { answered = true }
					return !answered
				}
				if isFirst { continuation.resume(with: result) }
				return isFirst
			}
			let working = Task {
				do { _ = answer(.success(try await work())) } catch { _ = answer(.failure(error)) }
			}
			DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + seconds) {
				if answer(.failure(Passed())), stopsLate { working.cancel() }
			}
		}
	}
}
