import Foundation

/// One item in the JSON array sent to Umami's `/api/batch` endpoint.
///
/// The shape mirrors Umami v2/v3 collection payloads exactly. The same envelope
/// is posted as an array to `/api/batch`, or alone to `/api/send` where the
/// batch endpoint does not exist (Umami Cloud).
public struct UmamiEnvelope: Encodable, Sendable, Hashable {
    public let type: String
    public let payload: UmamiPayload

    public init(payload: UmamiPayload) {
        self.type = "event"
        self.payload = payload
    }
}

/// The `payload` object Umami stores as an event.
///
/// `name` is what turns a page view into a custom event, `data` holds the
/// allowlisted properties, and `url` is the virtual in-app screen
/// (for example `/paywall`) so Umami's Pages and Funnels reports work natively.
public struct UmamiPayload: Encodable, Sendable, Hashable {
    public let website: String
    public let hostname: String
    public let url: String
    public let title: String?
    public let name: String?
    public let data: [String: UmamiValue]?
    public let language: String?
    /// App-generated random install identifier. Never a device or user ID.
    public let id: String?

    public init(
        website: String,
        hostname: String,
        url: String,
        title: String? = nil,
        name: String? = nil,
        data: [String: UmamiValue]? = nil,
        language: String? = nil,
        id: String? = nil
    ) {
        self.website = website
        self.hostname = hostname
        self.url = url
        self.title = title
        self.name = name
        self.data = data
        self.language = language
        self.id = id
    }
}

/// A fully prepared HTTP request handed to a transport.
///
/// Keeping the transport dumb (bytes in, bytes out) makes the queue, retry and
/// sanitising logic testable without a network or a URLProtocol.
public struct UmamiRequest: Sendable {
    public let url: URL
    public let headers: [String: String]
    public let body: Data

    public init(url: URL, headers: [String: String], body: Data) {
        self.url = url
        self.headers = headers
        self.body = body
    }
}

/// What the transport got back.
///
/// What matters: the session cache token, and whether the endpoint actually
/// answered like a Umami collector. A 200 that is an HTML page (a login screen,
/// a proxy, or Umami Cloud's app shell on an unknown path) is not a successful
/// collection and must not swallow events.
public struct UmamiResponse: Sendable {
    public let cacheToken: String?
    public let isCollectionReply: Bool
    /// Umami answered `{"beep":"boop"}`: it classified the request as a bot and
    /// discarded it. Retrying the same bytes cannot help.
    public let isBotReply: Bool
    /// Events inside a batch that Umami rejected individually.
    public let rejectedCount: Int

    public init(
        cacheToken: String? = nil,
        isCollectionReply: Bool = true,
        isBotReply: Bool = false,
        rejectedCount: Int = 0
    ) {
        self.cacheToken = cacheToken
        self.isCollectionReply = isCollectionReply
        self.isBotReply = isBotReply
        self.rejectedCount = rejectedCount
    }
}

/// Errors a transport can report back to the queue.
public enum UmamiTransportError: Error, Sendable {
    /// Non-2xx HTTP status. 4xx is treated as permanent (the payload was
    /// rejected), 5xx as transient (the server is unhealthy, retry later).
    case http(status: Int)
    case network(String)
    case invalidResponse
}
