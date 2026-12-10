import Foundation

/// The bounded in-memory queue and the batching state machine.
///
/// Deliberately memory-only: persisting analytics events to disk would create a
/// data store that has to be disclosed, encrypted, migrated and cleared. Losing
/// a handful of events on a crash is the cheaper trade.
///
/// Enqueue is synchronous (a lock, no `Task` hop) so `flush()` can never race a
/// just-recorded event. Concurrent flushes join the drain that is already
/// running instead of starting a second one.
final class UmamiCore: @unchecked Sendable {
    private let configuration: UmamiConfiguration
    private let transport: any UmamiTransport

    private let lock = NSLock()
    private var queue: [UmamiEnvelope] = []
    private var flushTask: Task<Void, Never>?
    private var drainTask: Task<Bool, Never>?
    private var cacheToken: String?

    init(configuration: UmamiConfiguration, transport: any UmamiTransport) {
        self.configuration = configuration
        self.transport = transport
    }

    func enqueue(_ envelope: UmamiEnvelope) {
        let flushNow = withLock { () -> Bool in
            queue.append(envelope)

            if queue.count > configuration.maxQueueSize {
                queue.removeFirst(queue.count - configuration.maxQueueSize)
            }

            let shouldFlush = queue.count >= configuration.maxBatchSize
            if shouldFlush {
                flushTask?.cancel()
                flushTask = nil
            }

            return shouldFlush
        }

        if flushNow {
            Task { await self.flush() }
        } else {
            scheduleFlush()
        }
    }

    func flush() async {
        withLock {
            flushTask?.cancel()
            flushTask = nil
        }

        await runDrain()
    }

    var pendingCount: Int {
        withLock { queue.count }
    }

    private func scheduleFlush() {
        withLock {
            guard flushTask == nil else { return }

            let interval = configuration.flushInterval
            flushTask = Task { [weak self] in
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }

                // Clear the handle before draining so `flush()` is not
                // cancelling the very task that is currently uploading.
                self.withLock { self.flushTask = nil }
                await self.runDrain()
            }
        }
    }

    private func runDrain() async {
        // One drain at a time. A caller that arrives mid-drain waits for it
        // rather than returning early, so `await flush()` really means the
        // queue was attempted.
        let task: Task<Bool, Never> = withLock {
            if let drainTask { return drainTask }

            let created = Task { await self.drainBody() }
            drainTask = created
            return created
        }

        _ = await task.value

        withLock { drainTask = nil }
    }

    /// - Returns: `true` when the queue reaches empty, `false` when a transient
    ///   failure stopped the drain and the remaining events should be retried
    ///   later.
    private func drainBody() async -> Bool {
        while true {
            // Remove the batch before sending. On a transient failure it goes
            // back to the head of the queue; that keeps "remove the first N"
            // correct while new events are appended concurrently.
            let batch = takeBatch()
            guard !batch.isEmpty else { return true }

            guard let request = makeRequest(for: batch) else {
                // Encoding failure means this batch can never succeed.
                continue
            }

            do {
                let response = try await transport.send(request)

                if let token = response.cacheToken {
                    withLock { cacheToken = token }
                }
            } catch {
                let transportError = error as? UmamiTransportError

                // A 4xx means Umami rejected the payload itself. Retrying the
                // same bytes will be rejected the same way, so drop the batch
                // instead of blocking the queue forever.
                if case .http(let status)? = transportError, (400..<500).contains(status) {
                    continue
                }

                // Transient (offline, 5xx, timeout): keep the batch for the
                // next event or the next explicit flush.
                restore(batch)
                return false
            }
        }
    }

    private func takeBatch() -> [UmamiEnvelope] {
        withLock {
            let count = min(configuration.maxBatchSize, queue.count)
            guard count > 0 else { return [] }

            let batch = Array(queue.prefix(count))
            queue.removeFirst(count)
            return batch
        }
    }

    private func restore(_ batch: [UmamiEnvelope]) {
        withLock {
            queue.insert(contentsOf: batch, at: 0)

            if queue.count > configuration.maxQueueSize {
                // Prefer keeping the retried (older) events and dropping the
                // newest unsent ones, so a burst cannot starve a retry.
                queue.removeLast(queue.count - configuration.maxQueueSize)
            }
        }
    }

    private func makeRequest(for batch: [UmamiEnvelope]) -> UmamiRequest? {
        guard let body = try? JSONEncoder().encode(batch) else { return nil }

        var headers = configuration.headers

        // Umami hands back a signed session token. Keeping it in memory (never
        // on disk) gives one stable session per app run, even when the device
        // changes network mid-funnel.
        let token = withLock { cacheToken }
        if let token {
            headers["x-umami-cache"] = token
        }

        return UmamiRequest(
            url: configuration.batchURL,
            headers: headers,
            body: body
        )
    }

    /// `NSLock` is unavailable directly in async contexts under Swift 6 strict
    /// concurrency, so every critical section goes through this synchronous
    /// helper. It must never be given a body that suspends.
    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
