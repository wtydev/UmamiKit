import Foundation
import Testing
@testable import UmamiKit

// MARK: - Helpers

final class DiagnosticLog: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [String] = []

    func append(_ message: String) {
        lock.lock()
        defer { lock.unlock() }
        messages.append(message)
    }

    var all: [String] {
        lock.lock()
        defer { lock.unlock() }
        return messages
    }
}

func makeConfiguration(
    flushInterval: Duration = .seconds(60),
    log: DiagnosticLog? = nil
) -> UmamiConfiguration {
    UmamiConfiguration(
        endpoint: URL(string: "https://analytics.example.com")!,
        websiteID: productionWebsiteID,
        hostname: "myapp.example.com",
        isDebug: false,
        identifierPolicy: .none,
        flushInterval: flushInterval,
        language: "en-US",
        userAgent: "TestAgent/1.0",
        diagnosticHandler: log.map { log in { @Sendable message in log.append(message) } }
    )!
}

/// Serves canned bodies so `UmamiHTTPTransport` is exercised end to end.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> (Int, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let (status, body) = Self.handler?(request) ?? (500, Data())
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

func stubbedTransport(status: Int, body: String) -> UmamiHTTPTransport {
    StubURLProtocol.handler = { _ in (status, Data(body.utf8)) }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubURLProtocol.self]
    return UmamiHTTPTransport(session: URLSession(configuration: configuration))
}

func sampleRequest() -> UmamiRequest {
    UmamiRequest(
        url: URL(string: "https://analytics.example.com/api/send")!,
        headers: ["Content-Type": "application/json"],
        body: Data("{}".utf8)
    )
}

// MARK: - Transport

@Suite("HTTP transport", .serialized)
struct HTTPTransportTests {
    @Test("parses a send reply and captures the cache token")
    func sendReply() async throws {
        let transport = stubbedTransport(status: 200, body: #"{"cache":"jwt","sessionId":"s","visitId":"v"}"#)
        let response = try await transport.send(sampleRequest())

        #expect(response.isCollectionReply)
        #expect(response.cacheToken == "jwt")
        #expect(!response.isBotReply)
    }

    @Test("reports per-event batch failures")
    func batchErrors() async throws {
        let transport = stubbedTransport(status: 200, body: #"{"size":3,"processed":2,"errors":1,"details":[],"cache":"jwt"}"#)
        let response = try await transport.send(sampleRequest())

        #expect(response.isCollectionReply)
        #expect(response.rejectedCount == 1)
    }

    @Test("recognises the bot reply")
    func botReply() async throws {
        let transport = stubbedTransport(status: 200, body: #"{"beep":"boop"}"#)
        let response = try await transport.send(sampleRequest())

        #expect(response.isBotReply)
        #expect(response.cacheToken == nil)
    }

    @Test("an HTML page is not a collector")
    func htmlReply() async throws {
        let transport = stubbedTransport(status: 200, body: "<!doctype html><html></html>")
        let response = try await transport.send(sampleRequest())

        #expect(!response.isCollectionReply)
    }

    @Test("a non-2xx status becomes an http error")
    func httpError() async {
        let transport = stubbedTransport(status: 429, body: "{}")

        await #expect(throws: UmamiTransportError.self) {
            try await transport.send(sampleRequest())
        }
    }
}

// MARK: - Core behaviour

@Suite("Failure handling")
struct FailureHandlingTests {
    @Test("a bot reply drops the batch without switching modes")
    func botReplyDrops() async {
        let log = DiagnosticLog()
        let transport = RecordingTransport(responses: [UmamiResponse(isBotReply: true)])
        let client = UmamiClient(configuration: makeConfiguration(log: log), transport: transport)

        client.track("feature_used", url: "/home")
        await client.flush()

        #expect(await client.pendingEventCount() == 0)
        #expect(await transport.requestCount == 1)
        #expect(log.all.contains { $0.contains("bot") })

        client.track("feature_used", url: "/home")
        await client.flush()

        let requests = await transport.requests
        #expect(requests.last?.url.absoluteString.hasSuffix("/api/batch") == true)
    }

    @Test("a non-collector reply in single mode keeps the events")
    func singleModeNonCollectorRetries() async {
        let transport = RecordingTransport(responses: [
            UmamiResponse(isCollectionReply: false),
            UmamiResponse(isCollectionReply: false),
        ])
        let client = UmamiClient(configuration: makeConfiguration(), transport: transport)

        client.track("feature_used", url: "/home")
        await client.flush()

        #expect(await client.pendingEventCount() == 1)
    }

    @Test("a transient failure schedules its own retry")
    func scheduledRetry() async throws {
        let transport = RecordingTransport(outcomes: [.offline])
        let client = UmamiClient(
            configuration: makeConfiguration(flushInterval: .milliseconds(50)),
            transport: transport
        )

        client.track("feature_used", url: "/home")
        await client.flush()
        #expect(await client.pendingEventCount() == 1)

        try await Task.sleep(for: .milliseconds(400))
        #expect(await client.pendingEventCount() == 0)
        #expect(await transport.requestCount == 2)
    }

    @Test("rejected batch events are reported")
    func rejectedEventsReported() async {
        let log = DiagnosticLog()
        let transport = RecordingTransport(responses: [UmamiResponse(rejectedCount: 1)])
        let client = UmamiClient(configuration: makeConfiguration(log: log), transport: transport)

        client.track("feature_used", url: "/home")
        await client.flush()

        #expect(log.all.contains { $0.contains("rejected 1") })
    }

    @Test("an event enqueued right after a drain still gets sent by flush")
    func flushAfterDrain() async {
        let transport = RecordingTransport()
        let client = UmamiClient(configuration: makeConfiguration(), transport: transport)

        for round in 1...50 {
            client.track("feature_used", url: "/home")
            await client.flush()
            #expect(await client.pendingEventCount() == 0, "round \(round)")
        }
    }
}

// MARK: - Diagnostics and limits

@Suite("Diagnostics and limits")
struct DiagnosticsTests {
    @Test("dropped properties are reported")
    func droppedProperties() {
        let log = DiagnosticLog()
        let client = UmamiClient(
            configuration: makeConfiguration(log: log),
            transport: RecordingTransport()
        )

        client.track("feature_used", url: "/home", properties: ["unknownKey": "x", "count": 1])

        #expect(log.all.contains { $0.contains("unknownKey") && !$0.contains("count") })
    }

    @Test("rejected names and urls are reported")
    func rejectedInput() {
        let log = DiagnosticLog()
        let client = UmamiClient(
            configuration: makeConfiguration(log: log),
            transport: RecordingTransport()
        )

        #expect(!client.track("bad name", url: "/home"))
        #expect(!client.track("ok_name", url: "home"))
        #expect(log.all.count == 2)
    }

    @Test("lengths stay within Umami's column limits")
    func lengthLimits() {
        #expect(UmamiSanitizer.eventName(String(repeating: "a", count: 50)) != nil)
        #expect(UmamiSanitizer.eventName(String(repeating: "a", count: 51)) == nil)
        #expect(UmamiSanitizer.url("/" + String(repeating: "a", count: 499)) != nil)
        #expect(UmamiSanitizer.url("/" + String(repeating: "a", count: 500)) == nil)

        let longHost = String(repeating: "a", count: 101)
        #expect(UmamiConfiguration(
            endpoint: URL(string: "https://analytics.example.com")!,
            websiteID: productionWebsiteID,
            hostname: longHost
        ) == nil)
    }

    @Test("Info.plist can extend the property allowlist")
    func additionalKeys() {
        let info: [String: Any] = [
            "UmamiEndpointURL": "https://analytics.example.com",
            "UmamiWebsiteID": productionWebsiteID,
            "UmamiAdditionalPropertyKeys": ["tier"],
        ]

        let configuration = UmamiConfiguration.resolve(info: info, bundleIdentifier: "com.example.app", isDebug: false)

        #expect(configuration?.allowedPropertyKeys.contains("tier") == true)
        #expect(configuration?.allowedPropertyKeys.contains("plan") == true)
    }

    @Test("the default allowlist has no app-specific keys")
    func genericDefaults() {
        #expect(!UmamiDefaults.allowedPropertyKeys.contains("reminderOn"))
    }

    @Test("hasPendingWork stays true while an upload is in flight")
    func hasPendingWorkWhileDraining() async throws {
        actor GateTransport: UmamiTransport {
            private var startedContinuation: CheckedContinuation<Void, Never>?
            private var releaseContinuation: CheckedContinuation<Void, Never>?
            private var hasStarted = false

            func send(_ request: UmamiRequest) async throws -> UmamiResponse {
                hasStarted = true
                startedContinuation?.resume()
                startedContinuation = nil
                await withCheckedContinuation { continuation in
                    releaseContinuation = continuation
                }
                return UmamiResponse(isCollectionReply: true)
            }

            func waitUntilStarted() async {
                if hasStarted { return }
                await withCheckedContinuation { continuation in
                    startedContinuation = continuation
                }
            }

            func release() {
                releaseContinuation?.resume()
                releaseContinuation = nil
            }
        }

        let transport = GateTransport()
        let client = UmamiClient(configuration: makeConfiguration(), transport: transport)
        #expect(!client.hasPendingWork)

        client.track("feature_used", url: "/home")
        #expect(client.hasPendingWork)

        let flushTask = Task { await client.flush() }
        await transport.waitUntilStarted()

        // The batch has already been dequeued (`pendingEventCount == 0`), but the upload is still running.
        #expect(await client.pendingEventCount() == 0)
        #expect(client.hasPendingWork)

        await transport.release()
        await flushTask.value

        #expect(!client.hasPendingWork)
    }
}
