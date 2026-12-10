import Foundation

#if canImport(UIKit) && !os(watchOS)
import UIKit
#endif

/// The public entry point.
///
/// ```swift
/// // App startup, once.
/// UmamiClient.shared.startBackgroundFlushObserver()
///
/// // Anywhere, from any thread, no `await`:
/// UmamiClient.shared.track("paywall_viewed", url: "/paywall", properties: ["source": "onboarding"])
/// ```
///
/// A client built from a missing or invalid `Info.plist` is a no-op: call sites
/// never need `if analyticsEnabled` branches, and a build with no analytics
/// configured sends nothing at all.
public final class UmamiClient: Sendable {
    /// Built from the main bundle's `Info.plist` on first use.
    public static let shared = UmamiClient(configuration: UmamiConfiguration.fromBundle())

    private let configuration: UmamiConfiguration?
    private let core: UmamiCore?
    private let anonymousID: String?

    #if canImport(UIKit) && !os(watchOS)
    private let observerState = ObserverState()
    #endif

    public init(
        configuration: UmamiConfiguration?,
        transport: any UmamiTransport = UmamiHTTPTransport(),
        identifierStore: any UmamiIdentifierStore = UmamiUserDefaultsIdentifierStore()
    ) {
        self.configuration = configuration

        if let configuration {
            self.anonymousID = configuration.identifierPolicy == .persistent
                ? UmamiIdentifier.resolve(using: identifierStore)
                : nil
            self.core = UmamiCore(configuration: configuration, transport: transport)
        } else {
            self.anonymousID = nil
            self.core = nil
        }
    }

    /// `false` when the build has no usable Umami configuration.
    public var isEnabled: Bool {
        core != nil
    }

    /// Records one event.
    ///
    /// Returns immediately. Events are queued and sent in small batches, so a
    /// four-step onboarding plus a paywall costs a single quiet request.
    ///
    /// - Parameters:
    ///   - name: A stable, snake_case event name, for example `paywall_viewed`.
    ///   - url: The virtual screen, for example `/paywall`. Feeds Umami Pages and Funnels.
    ///   - title: Optional human-readable screen title.
    ///   - properties: Allowlisted scalar properties. Unknown keys are dropped.
    @discardableResult
    public func track(
        _ name: String,
        url: String,
        title: String? = nil,
        properties: [String: UmamiValue] = [:]
    ) -> Bool {
        guard let configuration, let core else { return false }
        guard let eventName = UmamiSanitizer.eventName(name) else {
            configuration.diagnosticHandler?(
                "Event name \"\(name)\" rejected: use 1-\(UmamiDefaults.maxEventNameLength) characters of letters, digits and _ . : -, not starting with a symbol."
            )
            return false
        }

        guard let eventURL = UmamiSanitizer.url(url) else {
            configuration.diagnosticHandler?(
                "URL \"\(url)\" rejected for \"\(name)\": use a path like /paywall or an absolute http(s) URL of at most \(UmamiDefaults.maxURLLength) characters."
            )
            return false
        }

        let data = UmamiSanitizer.properties(
            properties,
            allowedKeys: configuration.allowedPropertyKeys
        )

        if data.count != properties.count, let report = configuration.diagnosticHandler {
            let dropped = properties.keys.filter { data[$0] == nil }.sorted()
            report("Dropped properties on \"\(name)\": \(dropped.joined(separator: ", ")). Keys must be allowlisted and values short, non-sensitive scalars.")
        }

        let payload = UmamiPayload(
            website: configuration.websiteID,
            hostname: configuration.hostname,
            url: eventURL,
            title: UmamiSanitizer.title(title),
            name: eventName,
            data: data.isEmpty ? nil : data,
            language: configuration.language,
            id: anonymousID
        )

        // Synchronous enqueue: a `flush()` on the very next line (for example
        // from `scenePhase == .background`) always sees this event.
        core.enqueue(UmamiEnvelope(payload: payload))

        return true
    }

    /// Sends everything queued right now.
    ///
    /// The SDK flushes every few seconds and whenever a batch fills, so this is
    /// only needed when the app is about to be suspended or terminated.
    public func flush() async {
        await core?.flush()
    }

    /// Number of events waiting to be sent. Exposed for tests and debug menus.
    public func pendingEventCount() async -> Int {
        guard let core else { return 0 }
        return core.pendingCount
    }

    var hasPendingWork: Bool {
        core?.hasPendingWork ?? false
    }

    #if canImport(UIKit) && !os(watchOS)
    /// Flushes pending events when the app goes to the background, inside a
    /// background task so the upload can finish after the app is suspended.
    ///
    /// Call once during app startup. Calling it again is harmless.
    public func startBackgroundFlushObserver() {
        guard core != nil else { return }

        observerState.installIfNeeded { [weak self] in
            NotificationCenter.default.addObserver(
                forName: UIApplication.didEnterBackgroundNotification,
                object: nil,
                queue: .main
            ) { _ in
                MainActor.assumeIsolated { self?.flushInBackgroundTask() }
            }
        }
    }

    @MainActor
    private func flushInBackgroundTask() {
        guard let core, core.hasPendingWork else { return }

        let application = UIApplication.shared
        var identifier = UIBackgroundTaskIdentifier.invalid

        identifier = application.beginBackgroundTask(withName: "UmamiKit.flush") {
            if identifier != .invalid {
                application.endBackgroundTask(identifier)
                identifier = .invalid
            }
        }

        Task { @MainActor [weak self] in
            await self?.flush()

            if identifier != .invalid {
                application.endBackgroundTask(identifier)
                identifier = .invalid
            }
        }
    }
    #endif
}

#if canImport(UIKit) && !os(watchOS)
/// Holds the notification token so the observer is registered at most once.
private final class ObserverState: @unchecked Sendable {
    private let lock = NSLock()
    private var token: (any NSObjectProtocol)?

    func installIfNeeded(_ register: () -> any NSObjectProtocol) {
        lock.lock()
        defer { lock.unlock() }

        guard token == nil else { return }
        token = register()
    }

    deinit {
        if let token {
            NotificationCenter.default.removeObserver(token)
        }
    }
}
#endif
