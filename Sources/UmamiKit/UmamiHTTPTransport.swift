import Foundation

/// The only seam between the SDK and the network. Swap it in tests, or when an
/// app wants to reuse its own `URLSession`.
public protocol UmamiTransport: Sendable {
    func send(_ request: UmamiRequest) async throws -> UmamiResponse
}

/// Default transport: ephemeral `URLSession`, no cookies, no disk cache.
///
/// Nothing the SDK sends is ever stored on the device, and nothing from a
/// previous request is reused, so there is no cross-launch identifier of any
/// kind.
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

        return UmamiResponse(cacheToken: UmamiBatchReply.decodeCacheToken(from: data))
    }
}

/// Umami answers a batch with `{size, processed, errors, cache}`. Only `cache`
/// is useful here, and a missing or unparsable body is not an error: the events
/// were still accepted.
private enum UmamiBatchReply: Decodable {
    case reply(cache: String?)

    private enum CodingKeys: String, CodingKey {
        case cache
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self = .reply(cache: try container.decodeIfPresent(String.self, forKey: .cache))
    }

    static func decodeCacheToken(from data: Data) -> String? {
        guard let reply = try? JSONDecoder().decode(UmamiBatchReply.self, from: data) else {
            return nil
        }

        if case .reply(let cache) = reply {
            return cache
        }

        return nil
    }
}
