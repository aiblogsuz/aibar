import CodexBarCore
import Foundation

enum MiniReadingHealth: Equatable {
    case ok
    case offline
    case expiredAuth
}

struct MiniReading: Identifiable {
    let id: String
    let label: String
    let provider: UsageProvider
    var reported: MiniBillingEvent?
    var billingAccount: MiniBillingAccount?
    var values: [String] = []
    var stale = false
    var creditsStale = false
    var health: MiniReadingHealth = .ok
    var external = false
    var quota: MiniQuota?
    var snapshot: UsageSnapshot?
    var creditsRemaining: Double?
    var apiKeyCapText: String?

    var paymentKey: String {
        self.billingAccount?.key ?? self.id
    }

    /// The dropdown shows the provider's measurements. Only usable quota may drive the status item.
    var reportedFable: Double? {
        guard self.provider == .claude,
              let window = self.snapshot?.extraRateWindows?.first(where: {
                  $0.id == "claude-weekly-scoped-fable" && $0.usageKnown
              })?.window.measured, window.usedPercent.isFinite else { return nil }
        return min(100, max(0, window.remainingPercent))
    }

    var fableLabel: String? {
        guard self.provider == .claude else { return nil }
        return (self.reportedFable.map { MiniDisplay.fable($0).caption } ?? "—") + " F"
    }

    var visibleClaudeByDefault: Bool {
        self.stale || self.quota?.weekly != 0
    }

    var exhaustedPeriod: MiniPeriod? {
        guard self.provider == .claude, !self.stale, let quota else { return nil }
        if quota.weekly == 0 { return .weekly }
        if quota.hourly == 0 { return .hourly }
        return nil
    }

    var fableRemaining: Double? {
        guard !self.stale, self.quota?.hasWeeklyCapacity == true else { return nil }
        return self.reportedFable
    }

    var dropdownText: String {
        self.values.joined(separator: " | ")
    }

    var plan: String? {
        guard self.provider == .claude, let method = self.snapshot?.loginMethod(for: .claude) else { return nil }
        if method.lowercased().split(whereSeparator: { !$0.isLetter }).contains("free") { return "Free" }
        return ClaudePlan.fromCompatibilityLoginMethod(method)?.compactLoginMethod
    }

    var hasBillingDate: Bool {
        !self.external && self.provider != .openrouter && self.provider != .deepseek &&
            self.plan != "Free" && (self.provider != .codex || self.id == "codex")
    }

    /// API-only and external rows omit the calendar badge while reserving its 54pt rail.
    var reservesEmptyBillingRail: Bool {
        self.external || self.provider == .openrouter || self.provider == .deepseek ||
            self.provider == .claudeplatform || (self.provider == .codex && self.id != "codex")
    }

    static func classifyError(_ message: String?) -> MiniReadingHealth {
        guard let raw = message?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return .ok
        }
        let lower = raw.lowercased()
        let authMarkers = [
            "unauthorized", "401", "403", "expired", "sign in", "reauth",
            "re-auth", "login", "invalid api key", "token expired", "missing key",
        ]
        return authMarkers.contains(where: lower.contains) ? .expiredAuth : .offline
    }

    static func formatMenuBarMoney(_ value: String?) -> String? {
        guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if raw.hasSuffix(".00") {
            return String(raw.dropLast(3))
        }
        return raw
    }

    static func formatCompactCredits(_ amount: Double) -> String {
        guard amount.isFinite else { return "—" }
        let clamped = max(0, amount)
        if clamped >= 100_000 {
            if clamped >= 1_000_000 {
                let millions = clamped / 1_000_000
                let rounded = (millions * 10).rounded() / 10
                return rounded.truncatingRemainder(dividingBy: 1) == 0
                    ? "\(Int(rounded))m"
                    : String(format: "%.1fm", rounded)
            }
            return "\(Int((clamped / 1000).rounded()))k"
        }
        return "\(Int(clamped.rounded()))"
    }

    static func days(to date: Date, from now: Date, calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        if days == 0 { return "Today" }
        return days < 0 ? "Past" : "\(days)d"
    }

    static func percent(_ window: RateWindow?) -> String? {
        guard let window, !window.isSyntheticPlaceholder, window.usedPercent.isFinite else { return nil }
        let remaining = min(100, max(0, window.remainingPercent))
        if remaining == 0 { return "0%" }
        if remaining < 1 { return "<1%" }
        return "\(Int(remaining.rounded()))%"
    }

    static func limits(
        _ snapshot: UsageSnapshot?,
        geminiOnly: Bool = false,
        omitMissingHourly: Bool = false) -> [String]
    {
        guard let snapshot else { return [] }
        let quota = MiniQuota(snapshot, geminiOnly: geminiOnly)
        let day = geminiOnly ? nil : self.dailyLimit(snapshot)
        guard quota.hourly != nil || quota.weekly != nil || day != nil else { return [] }
        let weekly = quota.weekly.map { MiniDisplay.meter(.weekly, $0).caption } ?? "—"
        let hourly = quota.hourly.map { MiniDisplay.meter(.hourly, $0).caption } ?? "—"
        var values = [weekly + " w"]
        if !omitMissingHourly || quota.hourly != nil { values.append(hourly + " hourly") }
        if let day { values.append(day + " day") }
        return values
    }

    private static func dailyLimit(_ snapshot: UsageSnapshot) -> String? {
        let main = [snapshot.primary, snapshot.secondary, snapshot.tertiary].compactMap(\.self)
        let extra = (snapshot.extraRateWindows ?? []).filter(\.usageKnown).map(\.window)
        return (main + extra).filter { $0.windowMinutes == 1440 }.compactMap { self.percent($0) }.first
    }

    static func otherApps(_ windows: [NamedRateWindow]) -> [NamedRateWindow] {
        windows.filter { window in
            guard window.usageKnown, Self.percent(window.window) != nil else { return false }
            let name = (window.id + " " + window.title).lowercased()
                .replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
            return ["third party", "external app", "other apps", "other services", "app limit"]
                .contains(where: name.contains)
        }
    }

    /// A verified Console end date is scoped to one organization and one reported grant.
    static func confirmedExpiry(_ feed: Date?, organization: String?, defaults: UserDefaults) -> Date? {
        guard let feed, let organization,
              let record = defaults.dictionary(forKey: "miniVerifiedGrant"),
              record["organization"] as? String == organization,
              record["feed"] as? Date == feed, let verified = record["expires"] as? Date,
              verified < feed else { return feed }
        return verified
    }

    static func grant(_ window: RateWindow?, now: Date = Date()) -> (String, Date?)? {
        guard let detail = window?.resetDescription, let range = detail.range(of: " of ") else { return nil }
        let amount = String(detail[..<range.lowerBound])
        guard let expiry = detail.components(separatedBy: "Expires ").dropFirst().first else {
            return (amount, nil)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = formatter.timeZone
        let today = utc.startOfDay(for: now)
        formatter.defaultDate = today
        let hasExplicitYear = expiry.contains(",")
        formatter.dateFormat = hasExplicitYear ? "MMM d, yyyy '(UTC)'" : "MMM d '(UTC)'"
        guard var parsed = formatter.date(from: expiry) else { return (amount, nil) }
        // Roll Dec->Jan expiries forward when the provider omits the year.
        if !hasExplicitYear, let gapDays = utc.dateComponents([.day], from: today, to: parsed).day, gapDays < -180 {
            parsed = utc.date(byAdding: .year, value: 1, to: parsed) ?? parsed
        }
        return (amount, parsed)
    }
}

extension MiniBarController {
    var geminiSource: UsageProvider {
        self.store.isEnabled(.antigravity) ? .antigravity : .gemini
    }

    var provider: UsageProvider {
        self.selection == .gemini ? self.geminiSource : self.selection.icon
    }

    var rows: [MiniReading] {
        let provider = self.provider
        let snapshot = self.store.presentationSnapshot(for: provider)
        let providerError = self.store.error(for: provider)
        let stale = providerError != nil
        let health = MiniReading.classifyError(providerError)
        switch self.selection {
        case .claude:
            // Keep pending and unconnected Claude accounts visible on their locked row height.
            let subscriptions = self.claudeRows.filter {
                self.showAllClaude || $0.visibleClaudeByDefault
            }
            return subscriptions + [self.apiRow]
        case .codex:
            var values: [String] = []
            let creditsAmount: Double?
            if let amount = MiniDisplay.usableCredits(self.store.credits) {
                creditsAmount = amount
                values.append(MiniReading.formatCompactCredits(amount) + " credits")
            } else if self.store.credits?.balanceReadSucceeded == true {
                creditsAmount = 0
                values.append("0 credits")
            } else {
                creditsAmount = nil
            }
            values += MiniReading.limits(snapshot)
            let first = MiniReading(
                id: "codex",
                label: "Codex",
                provider: .codex,
                reported: MiniBillingEvent.reported(snapshot),
                billingAccount: self.chatGPTBillingAccount,
                values: values,
                stale: stale,
                creditsStale: self.store.lastCreditsError != nil,
                health: health,
                quota: MiniQuota(snapshot),
                snapshot: snapshot,
                creditsRemaining: creditsAmount)
            let external = MiniReading.otherApps(snapshot?.extraRateWindows ?? [])
            if external.isEmpty {
                return [first, MiniReading(id: "apps", label: "Other apps", provider: .codex, external: true)]
            }
            return [first] + external.map { window in
                MiniReading(
                    id: window.id,
                    label: window.title,
                    provider: .codex,
                    values: [MiniReading.percent(window.window)].compactMap(\.self),
                    stale: stale,
                    health: health)
            }
        case .gemini:
            return [self.geminiRow]
        case .openRouter, .deepSeek:
            let rawBalance = MenuBarLayoutBalanceResolver.balance(provider: provider, snapshot: snapshot)
            let balance = MiniReading.formatMenuBarMoney(rawBalance)
            let values = [balance].compactMap(\.self)
            let keyCap = provider == .openrouter
                ? snapshot?.detailRow(label: "API key remaining")?.value
                : nil
            return [MiniReading(
                id: provider.rawValue,
                label: "Balance",
                provider: provider,
                values: values,
                stale: stale,
                health: health,
                snapshot: snapshot,
                apiKeyCapText: keyCap)]
        }
    }

    var chatGPTBillingAccount: MiniBillingAccount? {
        let email = self.store.presentationSnapshot(for: .codex)?.accountEmail(for: .codex)
            ?? self.store.accountInfo(for: .codex).email
        return MiniBillingAccount(.chatGPT, email: email)
    }

    var geminiRow: MiniReading {
        let provider = self.geminiSource
        let snapshot = self.store.presentationSnapshot(for: provider)
        let providerError = self.store.error(for: provider)
        let values = MiniReading.limits(snapshot, geminiOnly: provider == .antigravity)
        return MiniReading(
            id: "gemini",
            label: "Gemini",
            provider: provider,
            reported: MiniBillingEvent.reported(snapshot),
            billingAccount: MiniBillingAccount(
                .google,
                email: snapshot?.accountEmail(for: provider)
                    ?? (provider == .antigravity ? MiniBillingAccount.antigravityLogin() : nil)),
            values: values,
            stale: providerError != nil,
            health: MiniReading.classifyError(providerError),
            quota: MiniQuota(snapshot, geminiOnly: provider == .antigravity),
            snapshot: snapshot)
    }

    var apiRow: MiniReading {
        let api = self.store.presentationSnapshot(for: .claudeplatform)
        let grant = MiniReading.grant(api?.primary)
        let prepaid = MiniReading.formatMenuBarMoney(
            MenuBarLayoutBalanceResolver.balance(provider: .claudeplatform, snapshot: api))
        let providerError = self.store.error(for: .claudeplatform)
        let expiry = MiniReading.confirmedExpiry(
            grant?.1,
            organization: api?.identity(for: .claudeplatform)?.accountOrganization,
            defaults: self.settings.userDefaults)
        return MiniReading(
            id: UsageProvider.claudeplatform.rawValue,
            label: "Claude Platform",
            provider: .claudeplatform,
            reported: expiry.map(MiniBillingEvent.expiration),
            values: [grant?.0 ?? prepaid].compactMap(\.self),
            stale: providerError != nil,
            health: MiniReading.classifyError(providerError),
            snapshot: api)
    }

    var claudeRows: [MiniReading] {
        let accounts = self.store.tokenAccounts(for: .claude)
        let saved = self.store.validTokenAccountSnapshots(provider: .claude, accounts: accounts)
        var rows: [MiniReading] = []
        if self.settings.claudeSwapEnabled, !self.store.claudeSwapAccountSnapshots.isEmpty {
            for account in self.store.claudeSwapAccountSnapshots {
                let isStale = account.usesLastKnownUsage || account.error != nil
                rows.append(self.accountRow(
                    account.accountEmail ?? account.displayLabel,
                    snapshot: account.snapshot,
                    stale: isStale,
                    health: isStale ? MiniReading.classifyError(account.error ?? "offline") : .ok))
            }
        } else if accounts.count > 1, self.settings.effectiveSelectedTokenAccount(for: .claude) != nil {
            for account in accounts {
                let result = saved.first { $0.id == account.id }
                let error = result?.error
                rows.append(self.accountRow(
                    account.label,
                    snapshot: result?.snapshot,
                    stale: error != nil,
                    health: MiniReading.classifyError(error)))
            }
        } else {
            let snapshot = self.store.presentationSnapshot(for: .claude)
            let error = self.store.error(for: .claude)
            if snapshot != nil || self.expectedAccounts.isEmpty {
                rows.append(self.accountRow(
                    "Claude",
                    snapshot: snapshot,
                    stale: error != nil,
                    health: MiniReading.classifyError(error)))
            }
        }
        for address in self.expectedAccounts {
            let profile = self.profiles.readings[address]
            let failure = self.profiles.failures[address]
            let failed = failure != nil
            if let index = rows.firstIndex(where: { $0.id == address.lowercased() }) {
                if let profile, !failed {
                    rows[index] = self.accountRow(address, snapshot: profile, stale: false, health: .ok)
                }
            } else {
                rows.append(self.accountRow(
                    address,
                    snapshot: profile,
                    stale: failed,
                    health: MiniReading.classifyError(failure)))
            }
        }
        let order = self.expectedAccounts
        return rows.sorted { (order.firstIndex(of: $0.id) ?? Int.max) < (order.firstIndex(of: $1.id) ?? Int.max) }
    }

    private var expectedAccounts: [String] {
        self.profiles.addresses
    }

    private func accountRow(
        _ label: String,
        snapshot: UsageSnapshot?,
        stale: Bool,
        health: MiniReadingHealth = .ok) -> MiniReading
    {
        let address = snapshot?.accountEmail(for: .claude) ?? label
        let id = address.lowercased()
        let display = address.split(separator: "@").first.map(String.init) ?? label
        return MiniReading(
            id: id,
            label: display,
            provider: .claude,
            reported: MiniBillingEvent.reported(snapshot),
            billingAccount: MiniBillingAccount(
                .claude, email: address, owner: snapshot?.identity(for: .claude)?.widgetAccountOwnerID),
            values: MiniReading.limits(snapshot, omitMissingHourly: true),
            stale: stale,
            health: health,
            quota: snapshot.map { MiniQuota($0) },
            snapshot: snapshot)
    }
}
