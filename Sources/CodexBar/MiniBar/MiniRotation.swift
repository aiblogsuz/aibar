import CodexBarCore
import Foundation

struct MiniActivity {
    let requests: Int
    let tokens: Int
    let quota: MiniQuota
    let hasCredits: Bool

    init(requests: Int = 0, tokens: Int = 0, quota: MiniQuota, hasCredits: Bool = false) {
        self.requests = max(requests, 0)
        self.tokens = max(tokens, 0)
        self.quota = quota
        self.hasCredits = hasCredits
    }

    func isAvailable(_ tab: MiniTab) -> Bool {
        if tab == .codex { return self.hasCredits || (self.quota.remaining ?? 0) > 0 }
        return self.quota.hasWeeklyCapacity
    }
}

struct MiniRotation {
    static let interval: Duration = .seconds(7)
    private var lastOrder: [MiniTab] = []
    private var index = 0

    static func allowsAutoCycle(lowPowerModeEnabled: Bool) -> Bool {
        !lowPowerModeEnabled
    }

    static func order(_ readings: [MiniTab: MiniActivity]) -> [MiniTab] {
        let subscriptions: [MiniTab] = [.claude, .codex, .gemini]
        let available = subscriptions.filter { readings[$0]?.isAvailable($0) == true }
        let maxRequests = available.compactMap { readings[$0]?.requests }.max() ?? 0
        let maxTokens = available.compactMap { readings[$0]?.tokens }.max() ?? 0
        func score(_ tab: MiniTab) -> Double {
            guard let reading = readings[tab], reading.isAvailable(tab) else { return -1 }
            let requests = Double(reading.requests) / Double(max(1, maxRequests))
            let tokens = Double(reading.tokens) / Double(max(1, maxTokens))
            let recentUse = (100 - (reading.quota.hourly ?? reading.quota.weekly ?? 100)) / 100
            let spare = (reading.quota.remaining ?? 0) / 100
            let activity = 0.45 * requests + 0.2 * tokens + 0.1 * recentUse + 0.05 * spare
            return activity + (tab == .codex && reading.hasCredits ? 0.3 : 0)
        }
        return subscriptions.sorted { score($0) > score($1) } + [.openRouter, .deepSeek]
    }

    /// Re-evaluate eligibility on every tick. An exhausted account never keeps a queued turn.
    mutating func tick(current: MiniTab, readings: [MiniTab: MiniActivity]) -> MiniTab {
        let ranked = Self.order(readings).filter { readings[$0]?.isAvailable($0) == true }
        guard !ranked.isEmpty else {
            self.lastOrder = []
            return .codex
        }
        let slots: [Int] = switch ranked.count {
        case 1: [0]
        case 2: [0, 1, 0]
        default: [0, 1, 0, 2, 0, 1]
        }
        if ranked != self.lastOrder {
            self.lastOrder = ranked
            self.index = ranked.first == current && ranked.count > 1 ? 1 : 0
        }
        let next = ranked[slots[self.index]]
        self.index = (self.index + 1) % slots.count
        return next
    }
}

struct MiniTarget: Equatable {
    let tab: MiniTab
    var account: String?

    static func eligibleClaude(_ rows: [MiniReading]) -> [MiniReading] {
        rows.filter { !$0.stale && $0.quota?.hasWeeklyCapacity == true }
            .sorted { ($0.quota?.remaining ?? 0) > ($1.quota?.remaining ?? 0) }
    }

    static let platform = Self(tab: .claude, account: UsageProvider.claudeplatform.rawValue)

    static func manualExtras(claude: [MiniReading], enabled: (UsageProvider) -> Bool) -> [Self] {
        var extras: [Self] = []
        if enabled(.claudeplatform) { extras.append(.platform) }
        if enabled(.deepseek) { extras.append(Self(tab: .deepSeek)) }
        if enabled(.openrouter) { extras.append(Self(tab: .openRouter)) }
        if enabled(.claude) {
            for row in claude where row.exhaustedPeriod != nil {
                extras.append(Self(tab: .claude, account: row.id))
            }
        }
        return extras
    }

    static func step(_ direction: Int, from current: Self, in targets: [Self]) -> Self {
        guard !targets.isEmpty else { return current }
        let index = targets.firstIndex(of: current) ?? (direction > 0 ? -1 : 0)
        return targets[(index + direction + targets.count) % targets.count]
    }
}

extension MiniBarController {
    var activities: [MiniTab: MiniActivity] {
        var readings: [MiniTab: MiniActivity] = [:]
        for tab in [MiniTab.claude, .codex, .gemini] {
            let provider = tab == .gemini ? self.geminiSource : tab.icon
            guard self.store.isEnabled(provider) else { continue }
            let snapshot = self.liveSnapshot(for: provider)
            let claude = tab == .claude ? self.availableClaude.first : nil
            // Activity from the CLI account must not boost a different account after failover.
            let sameAccount = tab != .claude || claude?.id == snapshot?.accountEmail(for: .claude)?.lowercased()
            let report = sameAccount ? snapshot?.costUsage ?? self.store.tokenSnapshot(for: provider) : nil
            let quota = tab == .claude ? (claude?.quota ?? MiniQuota(nil)) :
                MiniQuota(snapshot, geminiOnly: provider == .antigravity)
            readings[tab] = MiniActivity(
                requests: report?.sessionRequests ?? 0,
                tokens: report?.sessionTokens ?? 0,
                quota: quota,
                hasCredits: tab == .codex && self.liveCredits != nil)
        }
        return readings
    }

    var availableClaude: [MiniReading] {
        MiniTarget.eligibleClaude(self.claudeRows)
    }

    var selectedClaude: MiniReading? {
        if self.selectedClaudeID == MiniTarget.platform.account { return self.apiRow }
        // Preserve a manual account choice even while its reading is temporarily unavailable.
        if let id = self.selectedClaudeID { return self.claudeRows.first { $0.id == id } }
        return self.availableClaude.first
    }

    /// The dropdown can mark cached readings as stale. The rotating icon cannot.
    func liveSnapshot(for provider: UsageProvider) -> UsageSnapshot? {
        guard self.store.isEnabled(provider), self.store.error(for: provider) == nil else { return nil }
        return self.store.menuBarSnapshot(for: provider.instanceID)
    }

    var liveCredits: Double? {
        guard self.store.isEnabled(.codex), self.store.lastCreditsError == nil else { return nil }
        return MiniDisplay.usableCredits(self.store.credits)
    }

    var subscriptionTargets: [MiniTarget] {
        let readings = self.activities
        return MiniRotation.order(readings).flatMap { tab -> [MiniTarget] in
            if tab == .claude, readings[tab] != nil {
                return self.availableClaude.map { MiniTarget(tab: .claude, account: $0.id) }
            }
            guard readings[tab]?.isAvailable(tab) == true else { return [] }
            return [MiniTarget(tab: tab)]
        }
    }
}
