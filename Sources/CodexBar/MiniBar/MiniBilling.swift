import CodexBarCore
import Foundation

enum MiniBillingEvent: Equatable, Codable {
    case renewal(Date)
    case expiration(Date)

    var date: Date {
        switch self {
        case let .renewal(date), let .expiration(date): date
        }
    }

    var label: String {
        switch self {
        case .renewal: "Renews"
        case .expiration: "Expires"
        }
    }

    static func reported(_ snapshot: UsageSnapshot?, calendar: Calendar = .current) -> Self? {
        guard let snapshot else { return nil }
        if let date = snapshot.subscriptionExpiresAt {
            return .expiration(self.local(date, onlyDay: snapshot.subscriptionExpiresAtIsDateOnly, calendar: calendar))
        }
        if let date = snapshot.subscriptionRenewsAt {
            return .renewal(self.local(date, onlyDay: snapshot.subscriptionRenewsAtIsDateOnly, calendar: calendar))
        }
        return nil
    }

    static func claude(_ metadata: ClaudeSubscriptionMetadata) -> Self? {
        if let end = metadata.expires { return .expiration(self.local(end.date, onlyDay: end.isDateOnly)) }
        return metadata.renews.map { .renewal(self.local($0.date, onlyDay: $0.isDateOnly)) }
    }

    /// A provider's date without a time is stored as UTC midnight. Preserve the printed day in every time zone.
    private static func local(_ date: Date, onlyDay: Bool, calendar: Calendar = .current) -> Date {
        guard onlyDay else { return date }
        var utc = calendar
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: utc.dateComponents([.year, .month, .day], from: date)) ?? date
    }

    static func google(_ text: String) -> Self? {
        let pattern = #"(?i)\b(next (?:payment|charge|billing)(?: date)?|renews|expires|ends)\s*:?\s*"#
            + #"(?:[a-z]{3}\s*[\d,.]+\s+on\s+|\p{Sc}\s*[\d,.]+\s+on\s+|on\s+)?"#
        return Self.parse(text, prefix: pattern)
    }

    static func chatGPT(_ text: String) -> Self? {
        let pattern = #"(?i)\byour plan (renews|expires|ends)(?: \(at [^()\n]{1,50}\))? on "#
        return Self.parse(text, prefix: pattern)
    }

    private static func parse(_ text: String, prefix: String) -> Self? {
        let pattern = prefix
            + #"([a-z]{3,9} \d{1,2}, \d{4}|\d{1,2} [a-z]{3,9} \d{4})\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard matches.count == 1, let match = matches.first,
              let label = Range(match.range(at: 1), in: text), let date = Range(match.range(at: 2), in: text)
        else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.isLenient = false
        let value = String(text[date])
        formatter.dateFormat = value.contains(",") ? "MMM d, yyyy" : "d MMM yyyy"
        guard let parsed = formatter.date(from: value) else { return nil }
        return ["expires", "ends"].contains(text[label].lowercased()) ? .expiration(parsed) : .renewal(parsed)
    }
}

struct MiniBillingAccount: Hashable {
    enum Service: String { case claude, google, chatGPT }
    let service: Service
    let email: String
    let owner: String?

    init?(_ service: Service, email: String?, owner: String? = nil) {
        guard let email = email?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines),
              email.contains("@"), !email.contains(" ") else { return nil }
        self.service = service
        self.email = email
        self.owner = owner
    }

    /// Antigravity's status-line provider may omit the identity. Only use the desktop
    /// login as a hint. Google Play must independently confirm the billing owner.
    static func antigravityLogin() -> String? {
        let url = URL.applicationSupportDirectory.appending(path: "Antigravity/app_storage.json")
        guard let data = try? Data(contentsOf: url),
              let storage = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return storage["agy.onboarding.lastLoginUsername"] as? String
    }

    var key: String {
        self.service.rawValue + ":" + self.email
    }

    var url: URL {
        switch self.service {
        case .claude: URL(string: "https://claude.ai/settings/billing")!
        case .chatGPT: URL(string: "https://chatgpt.com/settings/billing")!
        case .google: URL(string: "https://play.google.com/store/account/subscriptions?hl=en")!
        }
    }
}
