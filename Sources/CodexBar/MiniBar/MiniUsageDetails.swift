import CodexBarCore
import SwiftUI

/// Accessible Light/Dark Aqua color pairs shared by MiniBar quota bars, pills, and captions.
enum MiniBarPalette {
    static func fable(_ scheme: ColorScheme) -> Color {
        Color(red: 0xCF / 255, green: 0x8D / 255, blue: 0x73 / 255)
    }

    static func fableText(_ scheme: ColorScheme) -> Color {
        Color(red: 0xCF / 255, green: 0x8D / 255, blue: 0x73 / 255)
    }

    static func hourly(_ scheme: ColorScheme) -> Color {
        Color(red: 0x64 / 255, green: 0xA4 / 255, blue: 0xA1 / 255)
    }

    static func weekly(_ scheme: ColorScheme) -> Color {
        Color(red: 0x64 / 255, green: 0xA4 / 255, blue: 0xA1 / 255)
    }

    static func exhaustedTrack(_ scheme: ColorScheme) -> Color {
        Color(red: 0x46 / 255, green: 0x47 / 255, blue: 0x4C / 255)
    }

    static func exhaustedText(_ scheme: ColorScheme) -> Color {
        Color(red: 0xCF / 255, green: 0x8D / 255, blue: 0x73 / 255)
    }

    static func warning(_ scheme: ColorScheme) -> Color {
        Color(red: 0xCF / 255, green: 0x8D / 255, blue: 0x73 / 255)
    }

    static func track(_ scheme: ColorScheme) -> Color {
        Color(red: 0x46 / 255, green: 0x47 / 255, blue: 0x4C / 255)
    }

    static func parseAmount(_ text: String?) -> Double? {
        guard let text else { return nil }
        let filtered = text.filter { $0.isNumber || $0 == "." || $0 == "-" }
        guard !filtered.isEmpty, let value = Double(filtered), value.isFinite else { return nil }
        return value
    }

    static func percentCaption(_ percent: Double?) -> String {
        guard let percent, percent.isFinite else { return "—" }
        let clamped = min(100, max(0, percent))
        if clamped == 0 { return "0%" }
        if clamped < 1 { return "<1%" }
        return "\(Int(clamped.rounded()))%"
    }
}

/// GPU-scaled single capsule bar (no SwiftUI `.compositingGroup()` / `.blendMode()`).
private struct MiniAnimatedBar: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let fraction: Double?
    let tint: Color
    var width: CGFloat = 38
    var height: CGFloat = 4
    var isStale = false

    @State private var hasMounted = false

    private var clampedFraction: CGFloat {
        guard let fraction, fraction.isFinite else { return 0 }
        return CGFloat(min(1, max(0, fraction)))
    }

    private var isExhausted: Bool {
        guard let fraction, fraction.isFinite else { return false }
        return fraction <= 0
    }

    var body: some View {
        let trackColor = self.isExhausted
            ? MiniBarPalette.exhaustedTrack(self.scheme)
            : MiniBarPalette.track(self.scheme)
        ZStack(alignment: .leading) {
            Capsule(style: .continuous)
                .fill(trackColor)
            if let fraction, fraction.isFinite, fraction > 0 {
                Capsule(style: .continuous)
                    .fill(self.tint.opacity(self.isStale ? 0.60 : 1))
                    .scaleEffect(x: self.clampedFraction, y: 1, anchor: .leading)
                    .animation(
                        self.hasMounted && !self.reduceMotion ? .easeOut(duration: 0.18) : nil,
                        value: self.clampedFraction)
            }
        }
        .frame(width: self.width, height: self.height)
        .onAppear {
            self.hasMounted = true
        }
    }
}

/// Option A compact 3-bar cluster (`3×38pt` bars + `2×6pt` gaps: `[Week] [5h] [Fable]`).
struct MiniOptionABarCluster: View {
    @Environment(\.colorScheme) private var scheme
    let row: MiniReading

    var body: some View {
        HStack(spacing: 6) {
            self.slot(
                percent: self.row.quota?.weekly,
                barColor: MiniBarPalette.weekly(self.scheme),
                textColor: self.row.quota?.weekly == 0
                    ? MiniBarPalette.exhaustedText(self.scheme) : Color.primary,
                accessibilityLabel: "Weekly remaining")
            self.slot(
                percent: self.row.quota?.hourly,
                barColor: MiniBarPalette.hourly(self.scheme),
                textColor: self.row.quota?.hourly == 0
                    ? MiniBarPalette.exhaustedText(self.scheme) : Color.primary,
                accessibilityLabel: "5-hour remaining")
            self.slot(
                percent: self.row.reportedFable,
                barColor: MiniBarPalette.fable(self.scheme),
                textColor: self.row.reportedFable == 0
                    ? MiniBarPalette.exhaustedText(self.scheme)
                    : MiniBarPalette.fableText(self.scheme),
                accessibilityLabel: "Fable remaining")
        }
    }

    private func slot(
        percent: Double?,
        barColor: Color,
        textColor: Color,
        accessibilityLabel: String) -> some View
    {
        VStack(alignment: .trailing, spacing: 2) {
            Text(verbatim: MiniBarPalette.percentCaption(percent))
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(percent == nil || self.row.stale ? Color.secondary : textColor)
                .lineLimit(1)
            MiniAnimatedBar(
                fraction: percent.map { $0 / 100 },
                tint: barColor,
                width: 38,
                height: 4,
                isStale: self.row.stale)
        }
        .frame(width: 38, alignment: .trailing)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(MiniBarPalette.percentCaption(percent))
    }
}

/// Crisp double-rim `$` coin glyph matching the user's credits icon.
private struct MiniCoinIcon: View {
    var body: some View {
        ZStack {
            Circle()
                .strokeBorder(Color.secondary.opacity(0.65), lineWidth: 1.0)
                .frame(width: 10.5, height: 10.5)
                .offset(x: 1.5)
            Circle()
                .fill(Color(red: 0x34 / 255, green: 0x36 / 255, blue: 0x3C / 255))
                .frame(width: 10.5, height: 10.5)
            Circle()
                .strokeBorder(Color.secondary.opacity(0.95), lineWidth: 1.0)
                .frame(width: 10.5, height: 10.5)
            Text(verbatim: "$")
                .font(.system(size: 7.2, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.primary.opacity(0.85))
                .offset(y: -0.2)
        }
        .frame(width: 13, height: 11)
        .accessibilityHidden(true)
    }
}

/// Quiet Codex credits pill (`18930`, compact `100k` for ≥100,000, clock glyph when credits read failed).
struct MiniCreditsPill: View {
    @Environment(\.colorScheme) private var scheme
    let amount: Double?
    var isStale = false

    private var caption: String {
        guard let amount else { return "— cr" }
        return MiniReading.formatCompactCredits(amount)
    }

    private var isZero: Bool {
        self.amount == 0
    }

    var body: some View {
        HStack(spacing: 4) {
            if self.isStale {
                Image(systemName: "clock")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.secondary)
            } else {
                MiniCoinIcon()
            }
            Text(verbatim: self.caption)
                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(self.isZero || self.amount == nil ? Color.secondary.opacity(0.65) : Color.primary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 7)
        .frame(minWidth: 58, maxWidth: 80)
        .frame(height: 20)
        .background(
            Color.primary.opacity(self.scheme == .dark ? 0.10 : 0.08),
            in: Capsule(style: .continuous))
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5))
        .help(self.helpText)
        .accessibilityLabel(String(localized: "Credits remaining", table: "MiniBar"))
        .accessibilityValue(self.helpText)
    }

    private var helpText: String {
        if self.isStale, self.amount == nil { return "Credits unavailable · Retry on refresh" }
        guard let amount else { return "Credits unavailable" }
        let formatted = Int(max(0, amount).rounded()).formatted()
        return self.isStale
            ? "\(formatted) credits remaining · Last known"
            : "\(formatted) credits remaining"
    }
}

/// API-only last-payment bar (`38×4pt`, green `>30%`, amber `10–30%`, coral `<10%`, empty `$0`).
struct MiniLastPaymentBar: View {
    @Environment(\.colorScheme) private var scheme
    let remaining: Double?
    let lastPayment: Double?

    private var ratio: Double? {
        guard let remaining, remaining.isFinite, let lastPayment, lastPayment.isFinite, lastPayment > 0 else {
            return nil
        }
        return min(1, max(0, remaining / lastPayment))
    }

    private var tint: Color {
        guard let ratio else { return .clear }
        if ratio > 0.30 { return MiniBarPalette.weekly(self.scheme) }
        if ratio >= 0.10 { return MiniBarPalette.warning(self.scheme) }
        return MiniBarPalette.exhaustedText(self.scheme)
    }

    var body: some View {
        MiniAnimatedBar(
            fraction: self.ratio,
            tint: self.tint,
            width: 38,
            height: 4)
            .accessibilityLabel(String(localized: "Remaining balance ratio", table: "MiniBar"))
            .accessibilityValue(self.ratio.map { MiniBarPalette.percentCaption($0 * 100) } ?? "Unavailable")
    }
}

/// Separate OpenRouter API key spending-cap chip (`10pt`, amber `<$0.10`, coral `$0`, never dims wallet).
struct MiniKeyCapChip: View {
    @Environment(\.colorScheme) private var scheme
    let capText: String

    private var amount: Double? {
        MiniBarPalette.parseAmount(self.capText)
    }

    private var chipTint: Color {
        guard let amount else { return Color.primary.opacity(0.06) }
        if amount <= 0 { return MiniBarPalette.exhaustedText(self.scheme).opacity(0.14) }
        if amount < 0.10 { return MiniBarPalette.warning(self.scheme).opacity(0.14) }
        return Color.primary.opacity(0.06)
    }

    private var textColor: Color {
        guard let amount else { return .secondary }
        if amount <= 0 { return MiniBarPalette.exhaustedText(self.scheme) }
        if amount < 0.10 { return MiniBarPalette.warning(self.scheme) }
        return .secondary
    }

    var body: some View {
        Text(verbatim: "Key " + self.capText)
            .font(.system(size: 10, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(self.textColor)
            .lineLimit(1)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(self.chipTint, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .help(String(localized: "API key cap remaining — spending cap, not wallet balance", table: "MiniBar"))
            .accessibilityLabel(String(localized: "API key cap remaining", table: "MiniBar"))
            .accessibilityValue(self.capText)
    }
}

struct MiniUsageDetails: View {
    let row: MiniReading
    let snapshot: UsageSnapshot
    let period: MiniPeriod

    private var detailPeriod: MiniPeriod {
        if self.row.provider == .claude, self.row.quota?.hourly == nil, self.row.quota?.weekly != nil {
            return .weekly
        }
        return self.period
    }

    static func keyLabel(savedSuffix: String) -> String {
        guard savedSuffix.count == 4 else { return "Keys ↗" }
        return "••••" + savedSuffix + " ↗"
    }

    private var window: RateWindow? {
        if self.row.provider == .antigravity {
            let id = "antigravity-quota-summary-gemini-" + (self.period == .hourly ? "5h" : "weekly")
            return self.snapshot.extraRateWindows?.first { $0.id == id && $0.usageKnown }?.window.measured
        }
        guard [.claude, .codex, .gemini].contains(self.row.provider) else { return nil }
        let candidate = self.detailPeriod == .hourly ? self.snapshot.primary : self.snapshot.secondary
        return [self.snapshot.primary, self.snapshot.secondary, self.snapshot.tertiary]
            .compactMap { $0?.measured }.first { $0.windowMinutes == (self.detailPeriod == .hourly ? 300 : 10080) }
            ?? (candidate?.windowMinutes == nil ? candidate?.measured : nil)
    }

    private var detail: String? {
        if self.row.quota?.weekly == 0, self.detailPeriod == .hourly {
            return "Weekly quota exhausted"
        }
        if let window = self.window, window.usedPercent.isFinite {
            let used = window.usedPercent.formatted(.number.precision(.fractionLength(0...1)))
            let reset = window.resetsAt.map { $0.formatted(.dateTime.month(.abbreviated).day().hour().minute()) }
            return self.detailPeriod.label + " · " + used + "% used" + (reset.map { " · Resets " + $0 } ?? "")
        }
        if self.row.provider == .openrouter,
           let credits = self.snapshot.details.first(where: { $0.title == "Credits" }),
           let used = credits.rows.first(where: { $0.label == "Used" })?.value,
           let added = credits.rows.first(where: { $0.label == "Total added" })?.value
        {
            return used + " used · " + added + " added"
        }
        if let spend = self.snapshot.details.flatMap(\.rows).first(where: {
            ["This month (UTC)", "Monthly spend", "Total usage", "Total spent"].contains($0.label)
        }) {
            return spend.label + " · " + spend.value
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let plan = self.row.plan, plan != "Free" { Text(plan).fontWeight(.medium) }
            if let detail { Text(detail) }
            if let tokens = self.snapshot.costUsage?.sessionTokens {
                Text(tokens.formatted() + " tokens this session")
            }
            let time = self.snapshot.updatedAt.formatted(date: .omitted, time: .standard)
            Text(String(localized: "Updated \(time)", table: "MiniBar"))
        }
        .font(.caption)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 9).padding(.vertical, 6)
        .background(.primary.opacity(0.04), in: .rect(cornerRadius: 7))
    }
}

struct MiniQuotaLine: View {
    @Environment(\.colorScheme) private var scheme
    let row: MiniReading

    private var weeklyColor: Color {
        guard !self.row.stale, let weekly = self.row.quota?.weekly else { return .secondary }
        return weekly == 0
            ? MiniBarPalette.exhaustedText(self.scheme)
            : MiniBarPalette.weekly(self.scheme)
    }

    var body: some View {
        HStack(spacing: 4) {
            if self.row.provider == .claude, self.row.quota != nil {
                MiniOptionABarCluster(row: self.row)
            } else if self.row.provider == .codex, self.row.id == "codex", !self.row.external {
                self.codexCluster
            } else if self.row.provider == .gemini || self.row.provider == .antigravity, self.row.quota != nil {
                self.dualQuotaCluster
            } else if self.row.provider == .openrouter || self.row.provider == .deepseek {
                self.apiCluster
            } else {
                Text(verbatim: self.row.dropdownText)
                    .help(self.row.external ? "Manually recorded weekly app limit" : "Remaining")
            }
        }
        .font(.system(size: 11, weight: .semibold))
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var dualQuotaCluster: some View {
        HStack(spacing: 8) {
            self.metricBar(
                percent: self.row.quota?.hourly,
                tint: MiniBarPalette.hourly(self.scheme),
                accessibilityLabel: "5-hour remaining")
            self.metricBar(
                percent: self.row.quota?.weekly,
                tint: MiniBarPalette.weekly(self.scheme),
                accessibilityLabel: "Weekly remaining")
        }
    }

    private var codexCluster: some View {
        HStack(spacing: 8) {
            if self.row.creditsRemaining != nil || self.row.creditsStale {
                MiniCreditsPill(amount: self.row.creditsRemaining, isStale: self.row.creditsStale)
                    .padding(.trailing, 14)
            }
            self.metricBar(
                percent: self.row.quota?.hourly,
                tint: MiniBarPalette.hourly(self.scheme),
                accessibilityLabel: "5-hour remaining")
            self.metricBar(
                percent: self.row.quota?.weekly,
                tint: MiniBarPalette.weekly(self.scheme),
                accessibilityLabel: "Weekly remaining")
        }
    }

    private var apiCluster: some View {
        HStack(spacing: 6) {
            if let balance = self.row.values.first {
                Text(verbatim: balance)
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(self.row.stale ? Color.secondary : Color.primary)
            }
            if let cap = self.row.apiKeyCapText {
                MiniKeyCapChip(capText: cap)
            }
        }
    }

    private func metricBar(percent: Double?, tint: Color, accessibilityLabel: String) -> some View {
        let isExhausted = percent == 0
        return VStack(alignment: .trailing, spacing: 2) {
            Text(verbatim: MiniBarPalette.percentCaption(percent))
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(
                    isExhausted
                        ? MiniBarPalette.exhaustedText(self.scheme)
                        : (percent == nil || self.row.stale ? Color.secondary : Color.primary))
                .lineLimit(1)
            MiniAnimatedBar(
                fraction: percent.map { $0 / 100 },
                tint: tint,
                width: 38,
                height: 4,
                isStale: self.row.stale)
        }
        .frame(width: 38, alignment: .trailing)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(MiniBarPalette.percentCaption(percent))
    }
}
