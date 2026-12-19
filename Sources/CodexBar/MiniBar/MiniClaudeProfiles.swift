import CodexBarCore
import Foundation
import Observation

/// Each additional sign-in uses its own Claude Code home. The user's normal CLI session is untouched.
@MainActor
@Observable
final class MiniClaudeProfiles {
    private let defaults: UserDefaults
    private var homes: [String: String]
    private(set) var addresses: [String]
    private(set) var readings: [String: UsageSnapshot] = [:]
    private(set) var pending: Set<String> = []
    private(set) var failures: [String: String] = [:]
    private var attempts: [String: Date] = [:]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        self.homes = defaults.dictionary(forKey: "miniClaudeHomes") as? [String: String] ?? [:]
        self.addresses = defaults.stringArray(forKey: "miniClaudeAccounts") ?? []
    }

    func isManaged(_ email: String) -> Bool {
        self.homes[email] != nil && self.addresses.contains(email)
    }

    func refresh(ifDueAt now: Date? = nil, visibleAccount: String? = nil) {
        for address in self.addresses where self.homes[address] != nil {
            if let now, let attempt = self.attempts[address] {
                let interval = self.failures[address] == nil
                    ? MiniUsageSchedule.interval(
                        for: MiniQuota(self.readings[address]),
                        visible: address == visibleAccount)
                    : 300
                guard now.timeIntervalSince(attempt) >= interval else { continue }
            }
            self.fetch(address, login: false)
        }
    }

    func connect(_ address: String) {
        let email = address.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard email.contains("@"), !email.contains(" ") else { return }
        if !self.addresses.contains(email) {
            self.addresses.append(email)
            self.defaults.set(self.addresses, forKey: "miniClaudeAccounts")
        }
        self.fetch(email, login: true)
    }

    private func fetch(_ email: String, login: Bool) {
        guard self.pending.insert(email).inserted else { return }
        self.attempts[email] = Date()
        Task {
            defer { self.pending.remove(email) }
            do {
                let slot = self.homes[email].flatMap(UUID.init(uuidString:)) ?? UUID()
                let home = URL.applicationSupportDirectory
                    .appending(path: "CodexBar/ClaudeProfiles/\(slot.uuidString)", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(
                    at: home,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700])
                var env = ProcessInfo.processInfo.environment
                env["CLAUDE_CONFIG_DIR"] = home.path
                env["ANTHROPIC_API_KEY"] = nil
                env["ANTHROPIC_AUTH_TOKEN"] = nil
                env["CLAUDE_CODE_OAUTH_TOKEN"] = nil
                if login {
                    let result = await ClaudeLoginRunner.run(environment: env) { _ in }
                    guard case .success = result.outcome else {
                        self.failures[email] = "Retry sign-in"
                        return
                    }
                }
                let fetcher = ClaudeUsageFetcher(
                    browserDetection: BrowserDetection(cacheTTL: BrowserDetection.defaultCacheTTL),
                    environment: env,
                    dataSource: .cli,
                    includeAccountIdentity: true,
                    keepCLISessionsAlive: true)
                let usage = try await fetcher.loadLatestUsage(model: "sonnet")
                guard usage.accountEmail?.lowercased() == email else {
                    self.readings[email] = nil
                    self.failures[email] = "Check sign-in"
                    return
                }
                let snapshot = UsageSnapshot(
                    primary: usage.primary,
                    secondary: usage.secondary,
                    extraRateWindows: usage.extraRateWindows,
                    updatedAt: usage.updatedAt,
                    identity: ProviderIdentitySnapshot(
                        providerID: .claude,
                        accountEmail: email,
                        accountOrganization: usage.accountOrganization,
                        loginMethod: usage.loginMethod,
                        widgetAccountOwnerID: usage.accountID))
                self.readings[email] = usage.subscriptionMetadata?.applying(to: snapshot) ?? snapshot
                // Keep a failed reading stale until its replacement passes the account check.
                self.failures.removeValue(forKey: email)
                if login, self.homes[email] != slot.uuidString {
                    self.homes[email] = slot.uuidString
                    self.defaults.set(self.homes, forKey: "miniClaudeHomes")
                }
            } catch {
                self.failures[email] = "Retry"
            }
        }
    }
}
