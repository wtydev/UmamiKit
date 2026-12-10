import Foundation

/// How the SDK identifies an install.
///
/// The identifier is an app-generated random UUID. It is not the advertising
/// identifier, not the vendor identifier, and it is not derived from anything
/// about the device. It exists so Umami can keep one install's events in one
/// session instead of merging everyone behind the same carrier NAT.
public enum UmamiIdentifierPolicy: Sendable {
    /// No identifier is sent. Umami falls back to fingerprinting (IP + user
    /// agent), so sessions merge on shared networks.
    case none

    /// One random UUID per install, stored on the device and reused.
    case persistent
}

/// Where the install identifier lives. Swap this for a Keychain-backed
/// implementation if you want it to survive reinstalls.
public protocol UmamiIdentifierStore: Sendable {
    func load() -> String?
    func save(_ value: String)
}

/// Default store: `UserDefaults`. An uninstall clears it, so reinstalling
/// produces a new identifier. That is deliberate and easy to explain in a
/// privacy policy.
public struct UmamiUserDefaultsIdentifierStore: UmamiIdentifierStore, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String

    public init(
        defaults: UserDefaults = .standard,
        key: String = "UmamiKit.anonymousID"
    ) {
        self.defaults = defaults
        self.key = key
    }

    public func load() -> String? {
        defaults.string(forKey: key)
    }

    public func save(_ value: String) {
        defaults.set(value, forKey: key)
    }
}

enum UmamiIdentifier {
    /// Returns the stored identifier, creating and saving one on first use.
    static func resolve(using store: any UmamiIdentifierStore) -> String {
        if let existing = store.load(), !existing.isEmpty {
            return existing
        }

        let created = UUID().uuidString.lowercased()
        store.save(created)
        return created
    }
}
