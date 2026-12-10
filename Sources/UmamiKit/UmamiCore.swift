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
    /// Umami v2, v3 and self-hosted deployments accept `/api/batch`. Umami Cloud
    /// does not, so the client falls back to one envelope per request through
    /// `/api/send` the first time batch is unavailable.
    private enum CollectionMode: Sendable {
        case batch
        case single
    }

    private let configuration: UmamiConfiguration
    private let transport: any UmamiTransport

    private let lock = NSLock()
    private var queue: [UmamiEnvelope] = []
    private var flushTask: Task<Void, Never>?
    private var drainTask: Task<Bool, Never>?
    private var cacheToken: String?
    private var collectionMode: CollectionMode = .batch
    private var failureCount = 0

    init(configuration: UmamiConfiguration, transport: any UmamiTransport) {
        self.configuration = configuration
        self.transport = transport
    }

    deinit {
        flushTask?.cancel()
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

    /// `true` while events are waiting in the queue or an upload is already in flight.
    var hasPendingWork: Bool {
        withLock { !queue.isEmpty || drainTask != nil }
    }

    private func scheduleFlush(after delay: Duration? = nil) {
        withLock {
            guard flushTask == nil else { return }

            let interval = delay ?? configuration.flushInterval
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
        //
        // The drain clears its own handle in the same critical section that
        // observes an empty queue (see `takeBatchOrFinish`), so a caller can
        // never join a drain that has already decided to stop.
        let task: Task<Bool, Never> = withLock {
            if let drainTask { return drainTask }

            let created = Task { await self.drainBody() }
            drainTask = created
            return created
        }

        _ = await task.value
    }

    /// - Returns: `true` when the queue reaches empty, `false` when a transient
    ///   failure stopped the drain and the remaining events were scheduled for
    ///   a retry.
    private func drainBody() async -> Bool {
        while true {
            guard let (batch, mode) = takeBatchOrFinish() else { return true }

            guard let request = makeRequest(for: batch, mode: mode) else {
                // Encoding failure means this batch can never succeed.
                continue
            }

            do {
                let response = try await transport.send(request)

                if let token = response.cacheToken {
                    withLock { cacheToken = token }
                }

                if response.isBotReply {
                    // Umami's bot filter discarded the request. The same bytes
                    // would be discarded again.
                    report("Umami ignored \(batch.count) event(s) as bot traffic; check the user agent.")
                    withLock { failureCount = 0 }
                    continue
                }

                if response.isCollectionReply {
                    if response.rejectedCount > 0 {
                        report("Umami rejected \(response.rejectedCount) of \(batch.count) event(s) in the batch.")
                    }
                    withLock { failureCount = 0 }
                    continue
                }

                // A 2xx that is not a collector: an HTML app shell, a login
                // page, a captive portal. In batch mode, replay through
                // /api/send, which every Umami deployment has.
                if mode == .batch {
                    report("/api/batch did not answer like Umami; falling back to /api/send.")
                    withLock { collectionMode = .single }
                    restore(batch)
                    continue
                }

                // Already one-at-a-time and still no collector. This may be a
                // captive portal rather than a wrong endpoint, so keep the
                // events and retry later instead of dropping or looping.
                report("/api/send did not answer like Umami; will retry.")
                restore(batch)
                return finishAfterFailure()
            } catch {
                let transportError = error as? UmamiTransportError

                if case .http(let status)? = transportError {
                    if mode == .batch, status == 404 || status == 405 {
                        withLock { collectionMode = .single }
                        restore(batch)
                        continue
                    }

                    if (400..<500).contains(status), !Self.isRetryable(status) {
                        // Umami rejected the payload itself. Retrying the same
                        // bytes would be rejected identically.
                        report("Umami rejected a request with HTTP \(status); dropped \(batch.count) event(s).")
                        continue
                    }
                }

                // Transient (offline, 5xx, timeout, rate limit): keep the batch
                // and retry with backoff.
                restore(batch)
                return finishAfterFailure()
            }
        }
    }

    /// Ends the drain after a transient failure and schedules a retry, backing
    /// off from `flushInterval` up to one minute.
    private func finishAfterFailure() -> Bool {
        let delay: Duration = withLock {
            failureCount += 1
            drainTask = nil
            let exponent = min(failureCount - 1, 6)
            return min(configuration.flushInterval * (1 << exponent), .seconds(60))
        }

        scheduleFlush(after: delay)
        return false
    }

    /// Takes the next batch, or, when the queue is empty, clears the drain
    /// handle in the same critical section so a concurrent enqueue or flush
    /// starts a fresh drain instead of joining one that is finishing.
    private func takeBatchOrFinish() -> ([UmamiEnvelope], CollectionMode)? {
        withLock {
            let limit = collectionMode == .single ? 1 : configuration.maxBatchSize
            let count = min(limit, queue.count)

            guard count > 0 else {
                drainTask = nil
                return nil
            }

            let batch = Array(queue.prefix(count))
            queue.removeFirst(count)
            return (batch, collectionMode)
        }
    }

    private func report(_ message: String) {
        configuration.diagnosticHandler?(message)
    }

    private static func isRetryable(_ status: Int) -> Bool {
        // 408 timeout, 425 too early, 429 rate limited.
        status == 408 || status == 425 || status == 429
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

    private func makeRequest(for batch: [UmamiEnvelope], mode: CollectionMode) -> UmamiRequest? {
        let body: Data?

        switch mode {
        case .batch:
            body = try? JSONEncoder().encode(batch)
        case .single:
            guard let envelope = batch.first else { return nil }
            body = try? JSONEncoder().encode(envelope)
        }

        guard let body else { return nil }

        var headers = configuration.headers

        // Umami hands back a signed session token. Keeping it in memory (never
        // on disk) gives one stable session per app run, even when the device
        // changes network mid-funnel.
        if let token = withLock({ cacheToken }) {
            headers["x-umami-cache"] = token
        }

        return UmamiRequest(
            url: mode == .batch ? configuration.batchURL : configuration.sendURL,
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
