import CodexBarCore
import Foundation

enum MiniBillingCycle: String, CaseIterable, Identifiable {
    case once, monthly, annually
    var id: Self {
        self
    }

    func projects(_ anchor: Date?, today: Date, calendar: Calendar = .current) -> Bool {
        guard let anchor else { return false }
        return self.next(after: anchor, today: today, calendar: calendar) != anchor
    }

    func next(after anchor: Date, today: Date, calendar: Calendar = .current) -> Date {
        let start = calendar.startOfDay(for: today)
        guard self != .once, anchor < start else { return anchor }
        let unit: Calendar.Component = self == .monthly ? .month : .year
        // Always advance from the original date to preserve end-of-month and leap-day anchors.
        let elapsed = max(0, calendar.dateComponents([unit], from: anchor, to: start).value(for: unit) ?? 0)
        let candidate = calendar.date(byAdding: unit, value: elapsed, to: anchor) ?? anchor
        if candidate >= start { return candidate }
        return calendar.date(byAdding: unit, value: elapsed + 1, to: anchor) ?? candidate
    }
}

enum MiniUsageSchedule {
    static let seconds: TimeInterval = 5
    static let tick = Duration.seconds(Self.seconds)

    static func allowsTick(manual: Bool, lowPowerModeEnabled: Bool) -> Bool {
        !manual && !lowPowerModeEnabled
    }

    static func interval(for quota: MiniQuota, visible: Bool, hasCredits: Bool = false) -> TimeInterval {
        guard visible, hasCredits || (quota.remaining ?? 0) > 0 else { return quota.pollInterval }
        return self.seconds
    }

    static func isVisible(
        _ provider: UsageProvider,
        selected: UsageProvider,
        selectedClaude: String?,
        accountEmail: String?) -> Bool
    {
        guard provider == selected else { return false }
        guard provider == .claude else { return true }
        guard let selectedClaude, selectedClaude != MiniTarget.platform.account else { return false }
        return selectedClaude == accountEmail?.lowercased()
    }

    static func due(now: Date, lastAttempt: Date?, snapshot: Date, interval: TimeInterval) -> Bool {
        // Measure fast checks from the start of each request. Response latency must not
        // turn a five-second cycle into ten seconds. A running request has its own guard.
        let previous = lastAttempt ?? snapshot
        let start = interval == Self.seconds ? previous : max(previous, snapshot)
        return now.timeIntervalSince(start) >= interval
    }
}

extension MiniBarController {
    var display: MiniDisplay {
        switch self.selection {
        case .claude:
            .manualClaude(self.selectedClaude, period: self.period)
        case .codex:
            .codex(
                MiniQuota(self.liveSnapshot(for: .codex)),
                period: self.period,
                usableCredits: self.liveCredits)
        case .gemini:
            .resolve(
                MiniQuota(
                    self.liveSnapshot(for: self.geminiSource),
                    geminiOnly: self.geminiSource == .antigravity),
                period: self.period)
        case .openRouter, .deepSeek:
            if self.store.error(for: self.provider) == nil {
                MiniDisplay.money(MenuBarLayoutBalanceResolver.balance(
                    provider: self.provider,
                    snapshot: self.store.presentationSnapshot(for: self.provider)))
            } else {
                MiniDisplay.iconOnly
            }
        }
    }

    func pollIfNeeded(now: Date) {
        let lowPower = self.settings.backgroundWorkLowPowerModeEnabled
            || ProcessInfo.processInfo.isLowPowerModeEnabled
        guard MiniUsageSchedule.allowsTick(
            manual: self.settings.refreshFrequency == .manual,
            lowPowerModeEnabled: lowPower),
            !Task.isCancelled else { return }
        let fast = self.settings.refreshFrequency == .fiveMinutes
        let visibleClaude = fast && self.selection == .claude ? self.selectedClaude?.id : nil
        if self.store.isEnabled(.claude) {
            self.profiles.refresh(ifDueAt: now, visibleAccount: visibleClaude)
        }
        guard fast, !self.store.isRefreshing else { return }
        for provider in [UsageProvider.claude, .codex, self.geminiSource] {
            guard self.usageChecks[provider] == nil, self.store.isEnabled(provider),
                  !self.store.refreshingProviders.contains(provider.instanceID),
                  self.store.error(for: provider) == nil,
                  let snapshot = self.store.presentationSnapshot(for: provider) else { continue }
            if provider == .claude, let email = snapshot.accountEmail(for: .claude)?.lowercased(),
               self.profiles.isManaged(email) { continue }
            let interval = MiniUsageSchedule.interval(
                for: MiniQuota(snapshot, geminiOnly: provider == .antigravity),
                visible: MiniUsageSchedule.isVisible(
                    provider,
                    selected: self.provider,
                    selectedClaude: visibleClaude,
                    accountEmail: snapshot.accountEmail(for: provider)),
                hasCredits: provider == .codex && self.liveCredits != nil)
            guard interval < 300, MiniUsageSchedule.due(
                now: now,
                lastAttempt: self.lastCheck[provider],
                snapshot: snapshot.updatedAt,
                interval: interval) else { continue }
            self.startUsageCheck(provider, now: now)
        }
    }

    private func startUsageCheck(_ provider: UsageProvider, now: Date) {
        self.lastCheck[provider] = now
        self.usageChecks[provider] = Task { [weak self, store] in
            defer { self?.usageChecks[provider] = nil }
            guard !Task.isCancelled else { return }
            await ProviderInteractionContext.$current.withValue(.background) {
                await store.refreshProvider(provider, coalesceIfRefreshing: true)
                if provider == .codex, !Task.isCancelled, store.error(for: provider) == nil {
                    await store.refreshCreditsNow(minimumSnapshotUpdatedAt: now)
                }
            }
        }
    }
}

#if DEBUG
extension MiniBarController {
    /// Time-limited diagnostic for the installed app. Never persist identities, credentials, or balances.
    func recordRefreshTimesIfRequested(_ now: Date) {
        let defaults = self.settings.userDefaults
        guard defaults.double(forKey: "miniCheckRefreshUntil") > now.timeIntervalSince1970 else { return }
        var times: [String: Double] = [:]
        for provider in [UsageProvider.codex, self.geminiSource, .openrouter, .deepseek, .claudeplatform] {
            let snapshot = self.store.presentationSnapshot(for: provider)
            times[provider.rawValue] = self.store.error(for: provider) == nil
                ? snapshot?.updatedAt.timeIntervalSince1970 ?? 0 : -1
        }
        for (index, row) in self.claudeRows.enumerated() {
            times["claude-\(index)"] = row.stale ? -1 : row.snapshot?.updatedAt.timeIntervalSince1970 ?? 0
        }
        times["credits"] = self.store.lastCreditsError == nil
            ? self.store.credits?.updatedAt.timeIntervalSince1970 ?? 0 : -1
        defaults.set(times, forKey: "miniRefreshTimes")
    }
}
#endif
