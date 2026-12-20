import Foundation

/// Lets one scan, clean or restore run at a time, in the order they came. The user's own and the
/// ones agents ask for share it: two at once would fetch the same repositories and fight
/// over git's locks.
public final class WorkGate: @unchecked Sendable {
    private let lock = NSLock()
    private var busy = false
    private var waiting: [(id: UUID, turn: CheckedContinuation<Void, any Error>)] = []

    public init() {}

    /// Runs `body` when its turn comes; throws if the task is cancelled before.
    func run<T: Sendable>(_ body: () async throws -> T) async throws -> T {
        try await enter()
        defer { leave() }
        return try await body()
    }

    private func enter() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (turn: CheckedContinuation<Void, any Error>) in
                let now: Result<Void, any Error>? = lock.withLock {
                    // Asked here too: the handler below can run before this.
                    if Task.isCancelled { return .failure(CancellationError()) }
                    if !busy {
                        busy = true
                        return .success(())
                    }
                    waiting.append((id, turn))
                    return nil
                }
                if let now { turn.resume(with: now) }
            }
        } onCancel: {
            let gone = lock.withLock { () -> CheckedContinuation<Void, any Error>? in
                guard let i = waiting.firstIndex(where: { $0.id == id }) else { return nil }
                return waiting.remove(at: i).turn
            }
            gone?.resume(throwing: CancellationError())
        }
    }

    private func leave() {
        let next = lock.withLock { () -> CheckedContinuation<Void, any Error>? in
            if waiting.isEmpty {
                busy = false
                return nil
            }
            return waiting.removeFirst().turn
        }
        next?.resume()
    }
}
