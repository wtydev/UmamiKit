import Foundation

/// Defaults that make accidental PII leakage hard.
public enum UmamiDefaults {
    /// Property keys the SDK will forward unless an app opts into more.
    ///
    /// Every key here is chosen to hold a category, a boolean or a number.
    /// Nothing in this list can hold free text or a person.
    public static let allowedPropertyKeys: Set<String> = [
        "source",
        "step",
        "plan",
        "product",
        "trialDays",
        "hasTrial",
        "screen",
        "feature",
        "status",
        "success",
        "count",
        "index",
        "entryPoint",
        "category",
        "duration",
        "isFirstRun",
    ]

    public static let maxEventNameLength = 50
    public static let maxURLLength = 500
    public static let maxKeyLength = 40
    public static let maxStringLength = 64
    public static let maxPropertyCount = 20
    public static let maxTitleLength = 100
    public static let maxHostnameLength = 100
}

/// Enforces the "no personal data leaves the device" rule.
///
/// This is deliberately opinionated and lossy: an event with a suspicious
/// property is still sent, minus that property. Analytics is never allowed to
/// be the reason free text typed by a user ends up on a server.
///
/// The length limits sit at or below Umami's own column limits (event name 50,
/// URL 500, title 500, hostname 100) so nothing is silently truncated server
/// side.
enum UmamiSanitizer {
    /// Event names must be short and machine-readable so funnels stay stable.
    static func eventName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= UmamiDefaults.maxEventNameLength else {
            return nil
        }

        // Umami rejects values starting with a spreadsheet formula trigger.
        if let first = trimmed.first, "=+-@\t\r".contains(first) {
            return nil
        }

        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.:-")
        guard trimmed.unicodeScalars.allSatisfy(allowed.contains) else {
            return nil
        }

        return trimmed
    }

    /// In-app screens are paths (`/paywall`) or absolute URLs.
    static func url(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= UmamiDefaults.maxURLLength else {
            return nil
        }

        if trimmed.hasPrefix("/") {
            // Reject protocol-relative URLs (`//host`) which would change the domain.
            return trimmed.hasPrefix("//") ? nil : trimmed
        }

        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              url.host != nil
        else {
            return nil
        }

        return trimmed
    }

    static func title(_ raw: String?) -> String? {
        guard let raw else { return nil }

        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\n"), !trimmed.contains("\r") else {
            return nil
        }

        return String(trimmed.prefix(UmamiDefaults.maxTitleLength))
    }

    static func properties(
        _ raw: [String: UmamiValue],
        allowedKeys: Set<String>
    ) -> [String: UmamiValue] {
        var result: [String: UmamiValue] = [:]

        // Sorting keeps encoded bodies deterministic, which makes tests and
        // server-side debugging far easier.
        for key in raw.keys.sorted() {
            guard result.count < UmamiDefaults.maxPropertyCount else { break }
            guard let value = raw[key] else { continue }
            guard isAllowedKey(key, allowedKeys: allowedKeys) else { continue }
            guard let cleanValue = sanitize(value) else { continue }
            result[key] = cleanValue
        }

        return result
    }

    static func isAllowedKey(_ key: String, allowedKeys: Set<String>) -> Bool {
        guard allowedKeys.contains(key), key.count <= UmamiDefaults.maxKeyLength else {
            return false
        }

        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-")
        guard key.unicodeScalars.allSatisfy(allowed.contains) else { return false }
        guard let first = key.first, first.isLetter else { return false }

        return true
    }

    static func sanitize(_ value: UmamiValue) -> UmamiValue? {
        switch value {
        case .string(let raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  trimmed.count <= UmamiDefaults.maxStringLength,
                  !looksSensitive(trimmed)
            else {
                return nil
            }
            return .string(trimmed)

        case .int:
            return value

        case .double(let number):
            return number.isFinite ? value : nil

        case .bool:
            return value
        }
    }

    /// Cheap heuristics for the shapes that hurt most in a leak: an email, a
    /// phone number, a postal address or a multi-line note.
    ///
    /// This is defence in depth, not a guarantee. The real guarantee is the
    /// key allowlist above: if a key cannot hold free text, a note cannot leak.
    static func looksSensitive(_ value: String) -> Bool {
        if value.contains("@") { return true }
        if value.contains("\n") || value.contains("\r") { return true }

        var digitCount = 0
        for character in value {
            if character.isNumber {
                digitCount += 1
                if digitCount >= 7 { return true }
            }
        }

        return false
    }
}
