import Foundation

/// The only seam between the SDK and the network. Swap it in tests, or when an
/// app wants to reuse its own `URLSession`.
public protocol UmamiTransport: Sendable {
    func send(_ request: UmamiRequest) async throws -> UmamiResponse
}

/// Default transport: ephemeral `URLSession`, no cookies, no disk cache.
///
/// The transport stores nothing on the device and reuses nothing from a
/// previous request. The only cross-launch identifier is the optional
/// anonymous install ID that `UmamiClient` attaches to the payload itself.
public struct UmamiHTTPTransport: UmamiTransport {
    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
            return
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 20

        self.session = URLSession(configuration: configuration)
    }

    public func send(_ request: UmamiRequest) async throws -> UmamiResponse {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = "POST"
        urlRequest.httpBody = request.body

        for (field, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: field)
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: urlRequest)
        } catch {
            throw UmamiTransportError.network(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw UmamiTransportError.invalidResponse
        }

        guard (200..<300).contains(http.statusCode) else {
            throw UmamiTransportError.http(status: http.statusCode)
        }

        return Self.parse(data)
    }

    /// Umami answers `/api/send` with `{cache, sessionId, visitId}` and
    /// `/api/batch` with `{size, processed, errors, details, cache}`, and older
    /// self-hosted versions use other small JSON objects. A bot verdict is
    /// `{"beep":"boop"}`. Any other JSON object is a collector; a non-JSON body
    /// (an HTML page, a proxy login) is not.
    static func parse(_ data: Data) -> UmamiResponse {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return UmamiResponse(isCollectionReply: false)
        }

        if object["beep"] != nil {
            return UmamiResponse(isCollectionReply: true, isBotReply: true)
        }

        return UmamiResponse(
            cacheToken: object["cache"] as? String,
            isCollectionReply: true,
            rejectedCount: object["errors"] as? Int ?? 0
        )
    }
}
