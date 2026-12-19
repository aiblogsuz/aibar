import CodexBarCore
import Foundation

struct MiniBrowserBilling: Decodable, Sendable {
    struct Summary: Decodable, Sendable {
        struct Identity: Decodable, Sendable {
            let accountEmail: String
        }

        let accountEmail: String
        let identity: Identity
        let subscriptionRenewsAt: Date?
        let subscriptionExpiresAt: Date?
    }

    let provider: String
    let source: String
    let usage: Summary

    static func fetch() async -> Self? {
        guard let data = await self.webData(for: .claude) else { return nil }
        return self.parse(data)
    }

    static func webData(for provider: UsageProvider) async -> Data? {
        let binary = Bundle.main.bundleURL.appending(path: "Contents/Helpers/CodexBarCLI")
        guard let result = try? await SubprocessRunner.run(
            binary: binary.path,
            arguments: ["usage", "--provider", provider.rawValue, "--source", "web", "--web-timeout", "15", "--json"],
            environment: ProcessInfo.processInfo.environment,
            timeout: 25,
            maxOutputBytes: 1024 * 1024,
            label: "\(provider.rawValue)-billing") else { return nil }
        return Data(result.stdout.utf8)
    }

    static func parse(_ data: Data) -> Self? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let rows = try? decoder.decode([Self].self, from: data), rows.count == 1 else { return nil }
        return rows.first
    }

    func event(for account: MiniBillingAccount) -> MiniBillingEvent? {
        guard self.provider == "claude", self.source == "web", account.service == .claude,
              self.usage.accountEmail.lowercased() == account.email,
              self.usage.identity.accountEmail.lowercased() == account.email else { return nil }
        if let date = self.usage.subscriptionExpiresAt { return .expiration(date) }
        return self.usage.subscriptionRenewsAt.map(MiniBillingEvent.renewal)
    }
}

enum MiniPlatformBalance {
    private struct Row: Decodable {
        let provider: String
        let source: String
        let usage: UsageSnapshot
    }

    static func parse(_ data: Data, since start: Date) -> UsageSnapshot? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let rows = try? decoder.decode([Row].self, from: data), rows.count == 1,
              let row = rows.first, row.provider == "claudeplatform", row.source == "web",
              row.usage.identity(for: .claudeplatform) != nil,
              row.usage.providerCost?.balance != nil,
              row.usage.updatedAt >= start.addingTimeInterval(-1) else { return nil }
        return row.usage
    }

    /// Try the independently authorized CLI before the UI process can request browser access.
    /// Manual and disabled connections always use the provider's own settings.
    static func fetch(
        cookieSource: ProviderCookieSource?,
        bundleID: String?,
        readBalance: @Sendable () async -> Data?,
        fallback: @Sendable () async -> ProviderFetchOutcome) async -> ProviderFetchOutcome
    {
        guard cookieSource == .auto, bundleID == "local.minibar.CodexBar" else { return await fallback() }
        guard !Task.isCancelled
        else { return ProviderFetchOutcome(result: .failure(CancellationError()), attempts: []) }
        let start = Date()
        let data = await readBalance()
        guard !Task.isCancelled
        else { return ProviderFetchOutcome(result: .failure(CancellationError()), attempts: []) }
        guard let data, let usage = self.parse(data, since: start) else { return await fallback() }
        let result = ProviderFetchResult(
            usage: usage,
            credits: nil,
            dashboard: nil,
            sourceLabel: "web",
            strategyID: "claudeplatform-web-helper",
            strategyKind: .web)
        let attempt = ProviderFetchAttempt(
            strategyID: result.strategyID, kind: .web, wasAvailable: true, errorDescription: nil)
        return ProviderFetchOutcome(result: .success(result), attempts: [attempt])
    }
}
