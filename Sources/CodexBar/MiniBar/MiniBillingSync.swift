import CodexBarCore
import Foundation
import Observation

@MainActor
@Observable
final class MiniBillingSync {
    private let settings: SettingsStore
    private var slots: [String: String]
    private var events: [String: MiniBillingEvent] = [:]
    private var attempts: [MiniBillingAccount: Date] = [:]
    private var active: [MiniBillingAccount: MiniBillingWeb] = [:]
    private var pending: Set<String> = []
    private var stopped = false
    private var lastBrowserCheck: Date?
    private var browserCheckRunning = false

    init(settings: SettingsStore) {
        self.settings = settings
        let defaults = settings.userDefaults
        self.slots = defaults.dictionary(forKey: "miniBillingSessions") as? [String: String] ?? [:]
        if let data = defaults.data(forKey: "miniBillingEvents") {
            self.events = (try? JSONDecoder().decode([String: MiniBillingEvent].self, from: data)) ?? [:]
        }
    }

    func event(for account: MiniBillingAccount?) -> MiniBillingEvent? {
        guard let account, self.canConnect(account) else { return nil }
        guard let event = self.events[account.key] else { return nil }
        if case let .renewal(date) = event, date < Calendar.current.startOfDay(for: Date()) { return nil }
        return event
    }

    private func record(_ event: MiniBillingEvent, for account: MiniBillingAccount) {
        guard !self.stopped, self.canConnect(account) else { return }
        self.events[account.key] = event
        let defaults = self.settings.userDefaults
        defaults.set(try? JSONEncoder().encode(self.events), forKey: "miniBillingEvents")
        defaults.set(Date(), forKey: "miniBillingChecked." + account.key)
    }

    /// The signed helper owns the browser session. Only the verified email and date
    /// cross back into the UI, and only for accounts that opted in to browser billing.
    func refreshBrowserBilling(_ rows: [MiniReading], force: Bool) {
        let optedIn = self.settings.userDefaults.stringArray(forKey: "miniClaudeBrowserBilling") ?? []
        let accounts = rows.compactMap(\.billingAccount).filter { optedIn.contains($0.key) }
        guard !accounts.isEmpty, !self.stopped, !self.browserCheckRunning,
              self.settings.claudeCookieSource == .auto, !self.settings.claudeDesktopCookiesEnabled else { return }
        if !force, let lastBrowserCheck, Date().timeIntervalSince(lastBrowserCheck) < 21600 { return }
        self.lastBrowserCheck = Date()
        self.browserCheckRunning = true
        Task {
            defer { self.browserCheckRunning = false }
            guard let message = await MiniBrowserBilling.fetch() else { return }
            for account in accounts {
                if let event = message.event(for: account) { self.record(event, for: account) }
            }
        }
    }

    func canConnect(_ account: MiniBillingAccount) -> Bool {
        switch account.service {
        case .claude: self.settings.claudeCookieSource != .off
        case .google: true
        case .chatGPT: self.settings.openAIWebAccessEnabled && self.settings.codexCookieSource.isEnabled
        }
    }

    func stop() {
        self.stopped = true
        for reader in self.active.values {
            reader.stop()
        }
    }

    func refresh(_ rows: [MiniReading], force: Bool = false) {
        for row in rows where row.reported == nil {
            guard let account = row.billingAccount, self.canConnect(account),
                  (self.slots[account.key] != nil && self.events[account.key] != nil) ||
                  (account.service == .claude && row.quota?.remaining != nil)
            else { continue }
            if !force, let last = self.attempts[account] {
                let interval: TimeInterval = self.event(for: account) == nil ? 3600 : 21600
                guard Date().timeIntervalSince(last) >= interval else { continue }
            }
            self.start(account, interactive: false)
        }
    }

    func start(_ account: MiniBillingAccount, interactive: Bool) {
        guard !self.stopped, self.canConnect(account), self.pending.insert(account.key).inserted else { return }
        self.attempts[account] = Date()
        Task {
            defer {
                self.pending.remove(account.key)
                self.active[account] = nil
            }
            if !interactive, account.service == .claude, let header = self.existingClaudeSession() {
                let result: ClaudeSubscriptionFetchResult = if let owner = account.owner {
                    await ClaudeSubscriptionMetadataFetcher.fetch(cookieHeader: header, expectedOwnerID: owner)
                } else {
                    await ClaudeSubscriptionMetadataFetcher.fetchPersonal(
                        cookieHeader: header, expectedEmail: account.email)
                }
                if case let .available(metadata) = result, let event = MiniBillingEvent.claude(metadata) {
                    self.record(event, for: account)
                    return
                }
            }
            guard !self.stopped, self.canConnect(account) else { return }
            let saved = self.slots[account.key].flatMap(UUID.init(uuidString:))
            guard interactive || (saved != nil && self.events[account.key] != nil) else { return }
            let slot = saved ?? UUID()
            if saved == nil {
                self.slots[account.key] = slot.uuidString
                self.settings.userDefaults.set(self.slots, forKey: "miniBillingSessions")
            }
            let reader = MiniBillingWeb(account: account, slot: slot)
            self.active[account] = reader
            let result = await reader.read(interactive: interactive)
            guard !self.stopped, self.canConnect(account) else { return }
            if let result { self.record(result, for: account) }
        }
    }

    private func existingClaudeSession() -> String? {
        let source = self.settings.claudeSettingsSnapshot(tokenOverride: nil)
        switch source.cookieSource {
        case .off: return nil
        case .auto:
            guard !source.desktopCookiesEnabled else { return nil }
            return CookieHeaderCache.load(provider: .claude)?.cookieHeader
        case .manual: return source.manualCookieHeader
        }
    }
}

extension MiniBarController {
    func refreshBilling(force: Bool = false) {
        if !force, self.settings.refreshFrequency == .manual || self.settings.backgroundWorkLowPowerModeEnabled {
            return
        }
        if self.store.isEnabled(.codex), let account = self.chatGPTBillingAccount {
            let snapshot = self.store.presentationSnapshot(for: .codex)
            self.billing.refresh([MiniReading(
                id: "codex",
                label: "Codex",
                provider: .codex,
                reported: MiniBillingEvent.reported(snapshot),
                billingAccount: account)], force: force)
        }
        if self.store.isEnabled(.claude) {
            let rows = self.claudeRows
            self.billing.refreshBrowserBilling(rows, force: force)
            self.billing.refresh(rows, force: force)
        }
        if self.store.isEnabled(self.geminiSource) { self.billing.refresh([self.geminiRow], force: force) }
    }

    func connectBilling(_ row: MiniReading) {
        guard let account = row.billingAccount, self.billing.canConnect(account) else {
            self.configure(row.provider)
            return
        }
        self.billing.start(account, interactive: true)
    }
}
