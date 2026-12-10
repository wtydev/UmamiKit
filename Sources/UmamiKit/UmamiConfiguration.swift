import Foundation

/// Everything the SDK needs to talk to one Umami instance, self-hosted or Umami Cloud.
///
/// Configuration is read once at launch from `Info.plist`, so no app code has
/// to hard-code a host, a website ID or a privacy decision.
public struct UmamiConfiguration: Sendable {
    public let endpoint: URL
    public let websiteID: String
    public let hostname: String
    public let isDebug: Bool
    public let allowedPropertyKeys: Set<String>
    public let identifierPolicy: UmamiIdentifierPolicy
    public let flushInterval: Duration
    public let maxBatchSize: Int
    public let maxQueueSize: Int
    public let language: String?
    public let userAgent: String
    /// Receives human-readable notes about rejected events, dropped properties
    /// and server-side failures. `fromBundle` wires this to `print` in Debug
    /// builds and leaves it `nil` in Release.
    public let diagnosticHandler: (@Sendable (String) -> Void)?

    /// `true` in Debug builds, `false` in Release builds.
    public static var buildIsDebug: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    /// Creates a validated configuration.
    ///
    /// Returns `nil` when the instance would be unsafe or useless to talk to:
    /// a malformed website ID, a plaintext non-local endpoint outside Debug,
    /// or an empty hostname.
    public init?(
        endpoint: URL,
        websiteID: String,
        hostname: String,
        isDebug: Bool = UmamiConfiguration.buildIsDebug,
        allowedPropertyKeys: Set<String> = UmamiDefaults.allowedPropertyKeys,
        identifierPolicy: UmamiIdentifierPolicy = .persistent,
        flushInterval: Duration = .seconds(5),
        maxBatchSize: Int = 20,
        maxQueueSize: Int = 200,
        language: String? = Locale.preferredLanguages.first,
        userAgent: String = UmamiConfiguration.defaultUserAgent(),
        diagnosticHandler: (@Sendable (String) -> Void)? = nil
    ) {
        guard Self.isValidEndpoint(endpoint, isDebug: isDebug) else { return nil }
        guard UUID(uuidString: websiteID) != nil else { return nil }

        let trimmedHost = hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty, !trimmedHost.contains("/"), !trimmedHost.contains(" "),
              trimmedHost.count <= UmamiDefaults.maxHostnameLength
        else {
            return nil
        }

        self.endpoint = endpoint
        self.websiteID = websiteID
        self.hostname = trimmedHost
        self.isDebug = isDebug
        self.allowedPropertyKeys = allowedPropertyKeys
        self.identifierPolicy = identifierPolicy
        self.flushInterval = flushInterval
        self.maxBatchSize = min(max(maxBatchSize, 1), 100)
        self.maxQueueSize = max(maxQueueSize, 1)
        self.language = language
        self.userAgent = userAgent
        self.diagnosticHandler = diagnosticHandler
    }

    /// Reads `UmamiEndpointURL`, `UmamiWebsiteID`, `UmamiDebugWebsiteID` and
    /// the optional `UmamiHostname`, `UmamiAnonymousIDEnabled` and
    /// `UmamiAdditionalPropertyKeys` (an array of strings added to the default
    /// allowlist) from a bundle's `Info.plist`.
    ///
    /// Debug builds only ever use `UmamiDebugWebsiteID`, so simulator runs and
    /// TestFlight-style local builds can never pollute production dashboards.
    /// Release builds only ever use `UmamiWebsiteID`.
    public static func fromBundle(
        _ bundle: Bundle = .main,
        isDebug: Bool = UmamiConfiguration.buildIsDebug
    ) -> UmamiConfiguration? {
        resolve(
            info: bundle.infoDictionary ?? [:],
            bundleIdentifier: bundle.bundleIdentifier,
            isDebug: isDebug
        )
    }

    static func resolve(
        info: [String: Any],
        bundleIdentifier: String?,
        isDebug: Bool
    ) -> UmamiConfiguration? {
        func string(_ key: String) -> String? {
            guard let value = info[key] as? String else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }

        guard let endpointString = string("UmamiEndpointURL"),
              let endpoint = URL(string: endpointString),
              let websiteID = string(isDebug ? "UmamiDebugWebsiteID" : "UmamiWebsiteID"),
              let hostname = string("UmamiHostname") ?? bundleIdentifier
        else {
            return nil
        }

        let extraKeys = (info["UmamiAdditionalPropertyKeys"] as? [String]) ?? []
        let handler: (@Sendable (String) -> Void)? = isDebug ? Self.printDiagnostic : nil

        return UmamiConfiguration(
            endpoint: endpoint,
            websiteID: websiteID,
            hostname: hostname,
            isDebug: isDebug,
            allowedPropertyKeys: UmamiDefaults.allowedPropertyKeys.union(extraKeys),
            identifierPolicy: info["UmamiAnonymousIDEnabled"] as? Bool == false ? .none : .persistent,
            diagnosticHandler: handler
        )
    }

    @Sendable
    private static func printDiagnostic(_ message: String) {
        print("[UmamiKit] \(message)")
    }

    static func isValidEndpoint(_ endpoint: URL, isDebug: Bool) -> Bool {
        guard let scheme = endpoint.scheme?.lowercased(), let host = endpoint.host, !host.isEmpty else {
            return false
        }

        if scheme == "https" { return true }

        // Plaintext is only tolerated for a Umami instance running on this
        // machine during development.
        guard isDebug, scheme == "http" else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1"
    }

    /// Posts to `/api/batch`, present in Umami v2 and v3 and used when the
    /// instance supports it.
    var batchURL: URL {
        endpoint.appending(path: "api/batch")
    }

    /// Posts one envelope. Always present, including on Umami Cloud, which does
    /// not expose the batch endpoint.
    var sendURL: URL {
        endpoint.appending(path: "api/send")
    }

    var headers: [String: String] {
        var headers = [
            "Content-Type": "application/json",
            "User-Agent": userAgent,
        ]

        if let language {
            headers["Accept-Language"] = language
        }

        return headers
    }

    /// A generic Safari user agent.
    ///
    /// Umami runs `isbot()` on the user agent and silently drops requests it
    /// considers non-browser traffic. A `CFNetwork/...` agent also makes the
    /// dashboard label every session as an unknown browser and device. This
    /// string classifies the app as iOS Safari without describing the model,
    /// build or anything else that could fingerprint a device.
    public static func defaultUserAgent(
        osVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
    ) -> String {
        #if os(macOS)
        return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        #elseif os(watchOS)
        return "Mozilla/5.0 (Apple Watch; CPU WatchOS \(osVersion.majorVersion)_\(osVersion.minorVersion) like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        #elseif os(tvOS)
        return "Mozilla/5.0 (AppleTV; CPU OS \(osVersion.majorVersion)_\(osVersion.minorVersion) like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        #elseif os(visionOS)
        return "Mozilla/5.0 (Vision; CPU iPhone OS \(osVersion.majorVersion)_\(osVersion.minorVersion) like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        #else
        return "Mozilla/5.0 (iPhone; CPU iPhone OS \(osVersion.majorVersion)_\(osVersion.minorVersion) like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        #endif
    }
}
