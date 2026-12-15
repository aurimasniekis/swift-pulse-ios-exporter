import Foundation

/// A coalescing wake-up signal for long-running worker loops.
///
/// `signal(_:)` wakes every current waiter with the reason; when nobody is waiting, the most recent reason is kept
/// (only one) and delivered to the next `wait`. `wait(timeout:)` returns nil when the timeout elapsed first.
/// Cancellation of the waiting task wakes it immediately (returning nil).
public actor WakeSignal<Reason: Sendable> {
    private var waiters: [UUID: CheckedContinuation<Reason?, Never>] = [:]
    private var pendingReason: Reason?
    private var resolvedEarly: Set<UUID> = []
    private var active: Set<UUID> = []
    private let sleeper: any Sleeper

    public init(sleeper: any Sleeper = TaskSleeper()) {
        self.sleeper = sleeper
    }

    public func signal(_ reason: Reason) {
        if waiters.isEmpty {
            pendingReason = reason
            return
        }
        let current = waiters
        waiters = [:]
        for continuation in current.values { continuation.resume(returning: reason) }
    }

    /// Drops a reason that arrived while nobody was waiting.
    public func clearPending() { pendingReason = nil }

    public func wait(timeout: Duration? = nil) async -> Reason? {
        if let reason = pendingReason {
            pendingReason = nil
            return reason
        }
        let id = UUID()
        active.insert(id)
        defer {
            active.remove(id)
            resolvedEarly.remove(id)
        }
        var timer: Task<Void, Never>?
        if let timeout {
            let sleeper = self.sleeper
            timer = Task { [weak self] in
                do {
                    try await sleeper.sleep(for: timeout)
                } catch {
                    return  // cancelled: the wait already finished
                }
                await self?.resolve(id, with: nil)
            }
        }
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Reason?, Never>) in
                if resolvedEarly.remove(id) != nil {
                    continuation.resume(returning: nil)
                } else {
                    waiters[id] = continuation
                }
            }
        } onCancel: {
            Task { [weak self] in await self?.resolve(id, with: nil) }
        }
        timer?.cancel()
        return result
    }

    private func resolve(_ id: UUID, with reason: Reason?) {
        if let continuation = waiters.removeValue(forKey: id) {
            continuation.resume(returning: reason)
        } else if active.contains(id) {
            // Timer or cancellation fired before the continuation was registered.
            resolvedEarly.insert(id)
        }
    }
}
