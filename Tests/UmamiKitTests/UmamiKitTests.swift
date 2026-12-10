import Foundation
import Testing
@testable import UmamiKit

// MARK: - Helpers

let productionWebsiteID = "0f8fad5b-d9cb-469f-a165-70867728950e"
let debugWebsiteID = "11111111-2222-3333-4444-555555555555"

enum Outcome: Sendable {
    case success
    case failure(status: Int)
    case offline
}

actor RecordingTransport: UmamiTransport {
    private(set) var requests: [UmamiRequest] = []
    private var outcomes: [Outcome]
    private var responses: [UmamiResponse]

    init(outcomes: [Outcome] = [], responses: [UmamiResponse] = []) {
        self.outcomes = outcomes
        self.responses = responses
    }

    func send(_ request: UmamiRequest) async throws -> UmamiResponse {
        requests.append(request)

        if !outcomes.isEmpty {
            switch outcomes.removeFirst() {
            case .success:
                break
            case .failure(let status):
                throw UmamiTransportError.http(status: status)
            case .offline:
                throw UmamiTransportError.network("offline")
            }
        }

        return responses.isEmpty ? UmamiResponse() : responses.removeFirst()
    }

    var requestCount: Int {
        requests.count
    }

    var bodies: [Data] {
        requests.map(\.body)
    }

    var batchSizes: [Int] {
        bodies.compactMap { body in
            (try? JSONSerialization.jsonObject(with: body) as? [[String: Any]])?.count
        }
    }

    /// Works for both `/api/batch` arrays and `/api/send` single envelopes.
    var envelopeCounts: [Int] {
        bodies.map { body in
            let object = try? JSONSerialization.jsonObject(with: body)
            if let array = object as? [[String: Any]] { return array.count }
            if object is [String: Any] { return 1 }
            return 0
        }
    }
}

func makeConfiguration(
    maxBatchSize: Int = 20,
    allowedPropertyKeys: Set<String> = UmamiDefaults.allowedPropertyKeys,
    identifierPolicy: UmamiIdentifierPolicy = .none
) -> UmamiConfiguration {
    UmamiConfiguration(
        endpoint: URL(string: "https://analytics.example.com")!,
        websiteID: productionWebsiteID,
        hostname: "myapp.example.com",
        isDebug: false,
        allowedPropertyKeys: allowedPropertyKeys,
        identifierPolicy: identifierPolicy,
        flushInterval: .seconds(60),
        maxBatchSize: maxBatchSize,
        language: "en-US",
        userAgent: "TestAgent/1.0"
    )!
}

func decodedBodies(_ transport: RecordingTransport) async -> [[[String: Any]]] {
    await transport.bodies.compactMap { body in
        try? JSONSerialization.jsonObject(with: body) as? [[String: Any]]
    }
}

// MARK: - Wire format

@Suite("Wire format")
struct WireFormatTests {
    @Test("encodes the Umami v3 batch envelope")
    func encodesBatchEnvelope() async throws {
        let transport = RecordingTransport()
        let client = UmamiClient(configuration: makeConfiguration(), transport: transport)

        client.track(
            "paywall_viewed",
            url: "/paywall",
            title: "Paywall",
            properties: ["source": "onboarding", "hasTrial": true]
        )
        await client.flush()

        #expect(await transport.requestCount == 1)
        let request = try #require(await transport.requests.first)
        #expect(request.url.absoluteString == "https://analytics.example.com/api/batch")
        #expect(request.headers["Content-Type"] == "application/json")
        #expect(request.headers["User-Agent"] == "TestAgent/1.0")
        #expect(request.headers["Accept-Language"] == "en-US")

        let batches = await decodedBodies(transport)
        let envelope = try #require(batches.first?.first)

        #expect(envelope["type"] as? String == "event")

        let payload = try #require(envelope["payload"] as? [String: Any])
        #expect(payload["website"] as? String == productionWebsiteID)
        #expect(payload["hostname"] as? String == "myapp.example.com")
        #expect(payload["url"] as? String == "/paywall")
        #expect(payload["name"] as? String == "paywall_viewed")
        #expect(payload["title"] as? String == "Paywall")
        #expect(payload["language"] as? String == "en-US")

        let data = try #require(payload["data"] as? [String: Any])
        #expect(data["source"] as? String == "onboarding")
        #expect(data["hasTrial"] as? Bool == true)

        // Nothing that could identify a person or a device may be present.
        for forbidden in ["distinctId", "ip", "sessionId", "userAgent", "screen", "tag"] {
            #expect(payload[forbidden] == nil)
        }
    }

    @Test("omits data when every property is rejected")
    func omitsEmptyData() async throws {
        let transport = RecordingTransport()
        let client = UmamiClient(configuration: makeConfiguration(), transport: transport)

        client.track("feature_used", url: "/people", properties: ["name": "Alice", "note": "met at school"])
        await client.flush()

        let envelope = try #require(await decodedBodies(transport).first?.first)
        let payload = try #require(envelope["payload"] as? [String: Any])
        #expect(payload["data"] == nil)
    }
}

// MARK: - PII rules

@Suite("PII rules")
struct PrivacyTests {
    @Test("keeps allowlisted keys and drops everything else")
    func allowlist() {
        let result = UmamiSanitizer.properties(
            [
                "source": "onboarding",
                "plan": "yearly",
                "email": "a@b.com",
                "name": "Alice",
                "reason": "because my mother asked me to",
            ],
            allowedKeys: UmamiDefaults.allowedPropertyKeys
        )

        #expect(Set(result.keys) == ["source", "plan"])
    }

    @Test("drops values that look like contact details or notes")
    func suspiciousValues() {
        let result = UmamiSanitizer.properties(
            [
                "source": "alice@example.com",
                "product": "555-012-3456",
                "status": "a multi line\nnote",
                "screen": "settings",
                "count": 3,
            ],
            allowedKeys: UmamiDefaults.allowedPropertyKeys
        )

        #expect(Set(result.keys) == ["screen", "count"])
        #expect(result["count"] == .int(3))    }

    @Test("drops oversized strings instead of truncating them")
    func oversizedStrings() {
        let longNote = String(repeating: "a", count: 200)
        let result = UmamiSanitizer.properties(
            ["source": .string(longNote)],
            allowedKeys: UmamiDefaults.allowedPropertyKeys
        )

        #expect(result.isEmpty)
    }

    @Test("caps property count")
    func propertyCap() {
        var properties: [String: UmamiValue] = [:]
        for index in 0..<40 {
            properties["count"] = .int(index)
        }
        properties["source"] = "onboarding"

        let result = UmamiSanitizer.properties(
            properties,
            allowedKeys: ["count", "source"]
        )

        #expect(result.count == 2)
    }

    @Test("rejects malformed event names and urls")
    func malformedInput() {
        #expect(UmamiSanitizer.eventName("paywall viewed") == nil)
        #expect(UmamiSanitizer.eventName("=cmd|calc") == nil)
        #expect(UmamiSanitizer.eventName("") == nil)
        #expect(UmamiSanitizer.eventName("paywall.viewed:pro") == "paywall.viewed:pro")

        #expect(UmamiSanitizer.url("paywall") == nil)
        #expect(UmamiSanitizer.url("//evil.example.com") == nil)
        #expect(UmamiSanitizer.url("/paywall") == "/paywall")
        #expect(UmamiSanitizer.url("myapp://paywall") == nil)
    }
}

// MARK: - Queue behaviour

@Suite("Queue behaviour")
struct QueueTests {
    @Test("sends queued events in one batch")
    func singleBatch() async throws {
        let transport = RecordingTransport()
        let client = UmamiClient(
            configuration: makeConfiguration(maxBatchSize: 100),
            transport: transport
        )

        for step in 0..<5 {
            client.track("onboarding_step_completed", url: "/onboarding", properties: ["step": .int(step)])
        }
        await client.flush()

        #expect(await transport.requestCount == 1)
        #expect(await transport.batchSizes == [5])
        #expect(await client.pendingEventCount() == 0)
    }

    @Test("never exceeds the configured batch size")
    func batchSize() async throws {
        let transport = RecordingTransport()
        let client = UmamiClient(
            configuration: makeConfiguration(maxBatchSize: 2),
            transport: transport
        )

        for _ in 0..<5 {
            client.track("feature_used", url: "/gifts")
        }

        await client.flush()
        try? await Task.sleep(for: .milliseconds(300))
        await client.flush()

        let sizes = await transport.batchSizes
        #expect(sizes.allSatisfy { $0 <= 2 })
        #expect(sizes.reduce(0, +) == 5)
        #expect(await client.pendingEventCount() == 0)
    }

    @Test("keeps the batch when the network is unavailable")
    func transientFailure() async throws {
        let transport = RecordingTransport(outcomes: [.offline, .success])
        let client = UmamiClient(
            configuration: makeConfiguration(maxBatchSize: 100),
            transport: transport
        )

        client.track("feature_used", url: "/gifts")
        await client.flush()
        #expect(await client.pendingEventCount() == 1)

        await client.flush()
        #expect(await client.pendingEventCount() == 0)
        #expect(await transport.requestCount == 2)
    }

    @Test("drops the batch when Umami rejects the payload")
    func permanentFailure() async throws {
        let transport = RecordingTransport(outcomes: [.failure(status: 400), .success])
        let client = UmamiClient(
            configuration: makeConfiguration(maxBatchSize: 100),
            transport: transport
        )

        client.track("feature_used", url: "/gifts")
        await client.flush()

        #expect(await client.pendingEventCount() == 0)
        #expect(await transport.requestCount == 1)
    }

    @Test("drops the oldest events once the queue is full")
    func boundedQueue() async throws {
        let transport = RecordingTransport()
        let configuration = UmamiConfiguration(
            endpoint: URL(string: "https://analytics.example.com")!,
            websiteID: productionWebsiteID,
            hostname: "myapp.example.com",
            isDebug: false,
            flushInterval: .seconds(60),
            maxBatchSize: 100,
            maxQueueSize: 3
        )!
        let client = UmamiClient(configuration: configuration, transport: transport)

        for step in 0..<5 {
            client.track("feature_used", url: "/gifts", properties: ["index": .int(step)])
        }

        #expect(await client.pendingEventCount() == 3)
    }

    @Test("a concurrent flush waits for the upload already in progress")
    func flushJoinsInFlightDrain() async throws {
        let transport = GatedTransport()
        let client = UmamiClient(
            configuration: makeConfiguration(maxBatchSize: 100),
            transport: transport
        )

        client.track("feature_used", url: "/gifts")

        let firstFlush = Task { await client.flush() }
        await transport.waitUntilSending()

        let secondFlushFinished = Flag()
        let secondFlush = Task {
            await client.flush()
            await secondFlushFinished.set()
        }

        try? await Task.sleep(for: .milliseconds(100))
        #expect(await secondFlushFinished.value == false)

        await transport.release()
        await firstFlush.value
        await secondFlush.value

        #expect(await secondFlushFinished.value == true)
        #expect(await transport.requestCount == 1)
    }
}

actor GatedTransport: UmamiTransport {
    private var continuation: CheckedContinuation<Void, Never>?
    private var sending = false
    private(set) var requestCount = 0

    func send(_ request: UmamiRequest) async throws -> UmamiResponse {
        requestCount += 1
        sending = true

        await withCheckedContinuation { continuation in
            self.continuation = continuation
        }

        return UmamiResponse()
    }

    func waitUntilSending() async {
        while !sending {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    func release() {
        continuation?.resume()
        continuation = nil
    }
}

actor Flag {
    private(set) var value = false

    func set() {
        value = true
    }
}

// MARK: - Identity and session

final class MemoryIdentifierStore: UmamiIdentifierStore, @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?

    init(_ value: String? = nil) {
        self.value = value
    }

    func load() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func save(_ newValue: String) {
        lock.lock()
        value = newValue
        lock.unlock()
    }
}

@Suite("Identity and session")
struct IdentityTests {
    @Test("sends one stable anonymous id per install")
    func persistentIdentifier() async throws {
        let store = MemoryIdentifierStore()
        let transport = RecordingTransport()

        let first = UmamiClient(
            configuration: makeConfiguration(identifierPolicy: .persistent),
            transport: transport,
            identifierStore: store
        )
        first.track("paywall_viewed", url: "/paywall")
        await first.flush()

        let second = UmamiClient(
            configuration: makeConfiguration(identifierPolicy: .persistent),
            transport: transport,
            identifierStore: store
        )
        second.track("purchase_completed", url: "/paywall")
        await second.flush()

        let payloads = await decodedBodies(transport).compactMap { $0.first?["payload"] as? [String: Any] }
        let ids = payloads.compactMap { $0["id"] as? String }

        #expect(ids.count == 2)
        #expect(ids.first == ids.last)
        #expect(UUID(uuidString: try #require(ids.first)) != nil)
        #expect(store.load() == ids.first)
    }

    @Test("sends no id when the policy is none")
    func noIdentifier() async throws {
        let transport = RecordingTransport()
        let client = UmamiClient(
            configuration: makeConfiguration(identifierPolicy: .none),
            transport: transport
        )

        client.track("paywall_viewed", url: "/paywall")
        await client.flush()

        let payloads = await decodedBodies(transport).compactMap { $0.first?["payload"] as? [String: Any] }
        #expect(payloads.first?["id"] == nil)
    }

    @Test("reuses the session cache token on later batches")
    func cacheToken() async throws {
        let transport = RecordingTransport(responses: [
            UmamiResponse(cacheToken: "tok-1"),
            UmamiResponse(),
        ])
        let client = UmamiClient(
            configuration: makeConfiguration(maxBatchSize: 100),
            transport: transport
        )

        client.track("paywall_viewed", url: "/paywall")
        await client.flush()

        client.track("purchase_completed", url: "/paywall")
        await client.flush()

        let requests = await transport.requests
        #expect(requests.count == 2)
        #expect(requests[0].headers["x-umami-cache"] == nil)
        #expect(requests[1].headers["x-umami-cache"] == "tok-1")
    }

    @Test("falls back to /api/send when the instance has no batch endpoint")
    func singleEnvelopeFallback() async throws {
        // Umami Cloud answers /api/batch with an HTML page and a 200.
        let transport = RecordingTransport(responses: [
            UmamiResponse(isCollectionReply: false),
        ])
        let client = UmamiClient(
            configuration: makeConfiguration(maxBatchSize: 100),
            transport: transport
        )

        client.track("onboarding_started", url: "/onboarding")
        client.track("onboarding_completed", url: "/onboarding")
        await client.flush()

        let requests = await transport.requests
        #expect(requests.count == 3)
        #expect(requests[0].url.absoluteString.hasSuffix("/api/batch"))
        #expect(requests[1].url.absoluteString.hasSuffix("/api/send"))
        #expect(requests[2].url.absoluteString.hasSuffix("/api/send"))
        #expect(await transport.envelopeCounts == [2, 1, 1])
        #expect(await client.pendingEventCount() == 0)
    }

    @Test("falls back to /api/send on a 404 from batch")
    func fallbackOnMissingBatch() async throws {
        let transport = RecordingTransport(outcomes: [.failure(status: 404)])
        let client = UmamiClient(
            configuration: makeConfiguration(maxBatchSize: 100),
            transport: transport
        )

        client.track("feature_used", url: "/gifts")
        await client.flush()

        let requests = await transport.requests
        #expect(requests.count == 2)
        #expect(requests[1].url.absoluteString.hasSuffix("/api/send"))
        #expect(await client.pendingEventCount() == 0)
    }

    @Test("rate limits are retried, not dropped")
    func retriesRateLimit() async throws {
        let transport = RecordingTransport(outcomes: [.failure(status: 429), .success])
        let client = UmamiClient(
            configuration: makeConfiguration(maxBatchSize: 100),
            transport: transport
        )

        client.track("paywall_viewed", url: "/paywall")
        await client.flush()
        #expect(await client.pendingEventCount() == 1)

        await client.flush()
        #expect(await client.pendingEventCount() == 0)
    }
}

// MARK: - Configuration
@Suite("Configuration")
struct ConfigurationTests {
    @Test("a missing configuration disables the client")
    func disabledClient() async {
        let transport = RecordingTransport()
        let client = UmamiClient(configuration: nil, transport: transport)

        #expect(client.isEnabled == false)
        #expect(client.track("paywall_viewed", url: "/paywall") == false)
        await client.flush()

        #expect(await client.pendingEventCount() == 0)
        #expect(await transport.requestCount == 0)
    }

    @Test("rejects a malformed website id and a plaintext remote endpoint")
    func rejectsUnsafeConfiguration() {
        #expect(
            UmamiConfiguration(
                endpoint: URL(string: "https://analytics.example.com")!,
                websiteID: "not-a-uuid",
                hostname: "myapp.example.com",
                isDebug: false
            ) == nil
        )

        #expect(
            UmamiConfiguration(
                endpoint: URL(string: "http://analytics.example.com")!,
                websiteID: productionWebsiteID,
                hostname: "myapp.example.com",
                isDebug: false
            ) == nil
        )

        #expect(
            UmamiConfiguration(
                endpoint: URL(string: "http://localhost:3000")!,
                websiteID: productionWebsiteID,
                hostname: "myapp.example.com",
                isDebug: true
            ) != nil
        )
    }

    @Test("debug builds only read the debug website id")
    func debugIsolation() {
        let info: [String: Any] = [
            "UmamiEndpointURL": "https://analytics.example.com",
            "UmamiWebsiteID": productionWebsiteID,
            "UmamiDebugWebsiteID": debugWebsiteID,
            "UmamiHostname": "myapp.example.com",
        ]

        let debug = UmamiConfiguration.resolve(info: info, bundleIdentifier: "com.example.app", isDebug: true)
        #expect(debug?.websiteID == debugWebsiteID)

        let release = UmamiConfiguration.resolve(info: info, bundleIdentifier: "com.example.app", isDebug: false)
        #expect(release?.websiteID == productionWebsiteID)
    }

    @Test("debug builds stay silent without a debug website id")
    func debugWithoutDebugID() {
        let info: [String: Any] = [
            "UmamiEndpointURL": "https://analytics.example.com",
            "UmamiWebsiteID": productionWebsiteID,
        ]

        #expect(UmamiConfiguration.resolve(info: info, bundleIdentifier: "com.example.app", isDebug: true) == nil)
        #expect(UmamiConfiguration.resolve(info: info, bundleIdentifier: "com.example.app", isDebug: false) != nil)
    }

    @Test("falls back to the bundle identifier for hostname")
    func hostnameFallback() {
        let info: [String: Any] = [
            "UmamiEndpointURL": "https://analytics.example.com",
            "UmamiWebsiteID": productionWebsiteID,
        ]

        let configuration = UmamiConfiguration.resolve(
            info: info,
            bundleIdentifier: "com.example.app",
            isDebug: false
        )
        #expect(configuration?.hostname == "com.example.app")
    }

    @Test("user agent looks like Safari, not CFNetwork")
    func userAgent() {
        let agent = UmamiConfiguration.defaultUserAgent(
            osVersion: OperatingSystemVersion(majorVersion: 18, minorVersion: 2, patchVersion: 0)
        )

        #expect(agent.contains("Mozilla/5.0"))
        #expect(agent.contains("AppleWebKit"))
        #expect(!agent.contains("CFNetwork"))

        #if os(macOS)
        #expect(agent.contains("Macintosh"))
        #else
        #expect(agent.contains("18_2"))
        #endif
    }
}
