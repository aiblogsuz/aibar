import AppKit
import CodexBarCore
import SwiftUI

enum MiniPalette {
    static let fiveHourLight = NSColor(srgbRed: 0x0A / 255.0, green: 0x6E / 255.0, blue: 0xD1 / 255.0, alpha: 1)
    static let fiveHourDark = NSColor(srgbRed: 0x63 / 255.0, green: 0xCF / 255.0, blue: 0xFF / 255.0, alpha: 1)
    static let weeklyLight = NSColor(srgbRed: 0x1B / 255.0, green: 0x7F / 255.0, blue: 0x46 / 255.0, alpha: 1)
    static let weeklyDark = NSColor(srgbRed: 0x38 / 255.0, green: 0xD4 / 255.0, blue: 0x7D / 255.0, alpha: 1)
    static let fableLight = NSColor(srgbRed: 0xCF / 255.0, green: 0x8D / 255.0, blue: 0x73 / 255.0, alpha: 1)
    static let fableDark = NSColor(srgbRed: 0xCF / 255.0, green: 0x8D / 255.0, blue: 0x73 / 255.0, alpha: 1)
    static let exhaustedTextLight = NSColor(srgbRed: 0xCF / 255.0, green: 0x8D / 255.0, blue: 0x73 / 255.0, alpha: 1)
    static let exhaustedTextDark = NSColor(srgbRed: 0xCF / 255.0, green: 0x8D / 255.0, blue: 0x73 / 255.0, alpha: 1)
    static let exhaustedTrack = Color(red: 0x46 / 255.0, green: 0x47 / 255.0, blue: 0x4C / 255.0)

    static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }

    static let fiveHour = Self.adaptive(light: Self.fiveHourLight, dark: Self.fiveHourDark)
    static let weekly = Self.adaptive(light: Self.weeklyLight, dark: Self.weeklyDark)
    static let fable = Self.adaptive(light: Self.fableLight, dark: Self.fableDark)
    static let exhaustedText = Self.adaptive(light: Self.exhaustedTextLight, dark: Self.exhaustedTextDark)
}

struct MiniQuota: Equatable {
    let hourly: Double?
    let weekly: Double?

    init(hourly: Double?, weekly: Double?) {
        self.hourly = Self.clamp(hourly)
        self.weekly = Self.clamp(weekly)
    }

    init(_ snapshot: UsageSnapshot?, geminiOnly: Bool = false) {
        if geminiOnly {
            let windows = snapshot?.extraRateWindows ?? []
            func remaining(_ key: String) -> Double? {
                windows.first {
                    $0.id == "antigravity-quota-summary-gemini-\(key)" && $0.usageKnown
                }?.window.measured?.remainingPercent
            }
            self.init(hourly: remaining("5h"), weekly: remaining("weekly"))
        } else {
            let windows = [snapshot?.primary?.measured, snapshot?.secondary?.measured, snapshot?.tertiary?.measured]
            let hour = windows.compactMap(\.self).first { $0.windowMinutes == 300 }
                ?? (windows[0]?.windowMinutes == nil ? windows[0] : nil)
            let week = windows.compactMap(\.self).first { $0.windowMinutes == 10080 }
                ?? (windows[1]?.windowMinutes == nil ? windows[1] : nil)
            self.init(hourly: hour?.remainingPercent, weekly: week?.remainingPercent)
        }
    }

    private static func clamp(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return min(100, max(0, value))
    }

    var remaining: Double? {
        [self.hourly, self.weekly].compactMap(\.self).min()
    }

    var hasWeeklyCapacity: Bool {
        (self.weekly ?? 0) > 0 && self.hourly != 0
    }

    func value(for period: MiniPeriod) -> Double? {
        if period == .weekly { return self.weekly }
        if self.weekly == 0 { return 0 }
        return self.hourly
    }

    /// Keep the normal five-minute sweep. Only healthy, active subscriptions
    /// get intermediate checks. Monetary balances never enter this calculation.
    var pollInterval: TimeInterval {
        guard let remaining, remaining > 0, remaining < 100 else { return 300 }
        return remaining >= 50 ? 120 : 180
    }
}

enum MiniPeriod: String, CaseIterable {
    case hourly, weekly

    var label: String {
        self == .hourly ? "5h" : "Week"
    }

    var color: Color {
        self == .hourly ? MiniPalette.fiveHour : MiniPalette.weekly
    }
}

enum MiniDisplay: Equatable {
    case meter(MiniPeriod, Double)
    case iconOnly
    case credits(Double)
    case balance(String)
    case fable(Double)

    static func money(_ value: String?) -> Self {
        guard let value, !value.isEmpty else { return .iconOnly }
        return .balance(value.hasSuffix(".00") ? String(value.dropLast(3)) : value)
    }

    static func manualClaude(_ row: MiniReading?, period: MiniPeriod) -> Self {
        if let row, row.provider == .claudeplatform {
            return row.stale ? .iconOnly : .money(row.values.first)
        }
        if let blocked = row?.exhaustedPeriod { return .meter(blocked, 0) }
        return self.claude(row, period: period)
    }

    static func claude(_ row: MiniReading?, period: MiniPeriod) -> Self {
        guard let row, let quota = row.quota, !row.stale, quota.hasWeeklyCapacity else { return .iconOnly }
        if period == .hourly, quota.hourly == nil {
            return .resolve(quota, period: .weekly)
        }
        return .resolve(quota, period: period)
    }

    var ring: (color: Color, amount: Double)? {
        switch self {
        case let .meter(period, amount): (period.color, amount)
        case .fable, .iconOnly, .credits, .balance: nil
        }
    }

    static func codex(_ quota: MiniQuota, period: MiniPeriod, usableCredits: Double?) -> Self {
        if let hourly = quota.hourly, hourly > 0, let weekly = quota.weekly, weekly > 0 {
            return .resolve(quota, period: period)
        }
        if let usableCredits { return .credits(usableCredits) }
        if quota.weekly == 0 { return .meter(.weekly, 0) }
        if quota.hourly == 0 { return .meter(.hourly, 0) }
        return .resolve(quota, period: period)
    }

    static func usableCredits(_ snapshot: CreditsSnapshot?) -> Double? {
        guard let snapshot, snapshot.creditsAvailable != false,
              let amount = snapshot.displayRemaining, amount.isFinite, amount > 0 else { return nil }
        if let cap = snapshot.codexCreditLimit?.remaining {
            guard cap.isFinite, cap > 0 else { return nil }
            return min(cap, amount)
        }
        return amount
    }

    static func resolve(_ quota: MiniQuota, period: MiniPeriod) -> Self {
        guard let value = quota.value(for: period) else { return .iconOnly }
        return .meter(period, value)
    }

    var caption: String {
        switch self {
        case .iconOnly: return ""
        case let .balance(amount): return amount
        case let .credits(count):
            if count > 0, count < 1 { return "<1" }
            return count.rounded(.down).formatted(.number.grouping(.never).precision(.fractionLength(0)))
        case let .meter(_, value), let .fable(value):
            if value > 0, value < 1 { return "<1%" }
            return "\(Int(value.rounded()))%"
        }
    }
}

private struct MiniValueLabel: View {
    let caption: String
    var isExhausted = false

    var body: some View {
        Text(verbatim: self.caption)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(self.isExhausted ? MiniPalette.exhaustedText : Color.primary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .offset(y: -0.5)
    }
}

private struct MiniRingView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let ring: (color: Color, amount: Double)
    let isHolding: Bool

    private var strokeWidth: CGFloat {
        self.contrast == .increased ? 2.5 : 2.0
    }

    private var isExhausted: Bool {
        self.ring.amount <= 0
    }

    private var trackColor: Color {
        if self.isExhausted {
            return Color.primary.opacity(self.contrast == .increased ? 0.45 : 0.30)
        }
        if self.contrast == .increased {
            return Color.primary.opacity(0.35)
        }
        return Color.primary.opacity(self.colorScheme == .dark ? 0.24 : 0.18)
    }

    private var progress: CGFloat {
        min(1, max(0, self.ring.amount / 100))
    }

    var body: some View {
        ZStack {
            Circle()
                .inset(by: 1.0)
                .stroke(self.trackColor, lineWidth: self.strokeWidth)
            if self.ring.amount > 0 {
                Circle()
                    .inset(by: 1.0)
                    .trim(from: 0, to: self.progress)
                    .stroke(
                        self.ring.color,
                        style: StrokeStyle(lineWidth: self.strokeWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }
        .opacity(self.isHolding ? 0.55 : 1.0)
        .animation(
            self.reduceMotion
                ? .easeOut(duration: 0.09)
                : .spring(response: 0.36, dampingFraction: 1.0),
            value: self.ring.amount)
        .animation(
            self.reduceMotion
                ? .easeOut(duration: 0.09)
                : .easeInOut(duration: 0.24),
            value: self.ring.color)
        .animation(.easeOut(duration: 0.12), value: self.isHolding)
    }
}

private struct MiniProviderGlyph: View {
    let tab: MiniTab
    let hasRing: Bool

    private var iconSize: CGSize {
        if self.hasRing {
            return CGSize(width: 10, height: 10)
        }
        switch self.tab {
        case .deepSeek:
            return CGSize(width: 17, height: 12.5)
        case .openRouter:
            return CGSize(width: 14, height: 14)
        case .claude, .codex, .gemini:
            return CGSize(width: 15, height: 15)
        }
    }

    var body: some View {
        Image(nsImage: ProviderBrandIcon.image(for: self.tab.icon) ?? NSImage())
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .foregroundStyle(Color.primary)
            .frame(width: self.iconSize.width, height: self.iconSize.height)
    }
}

struct MiniMeter: View {
    let tab: MiniTab
    let value: MiniDisplay
    var isHolding = false

    private var isExhausted: Bool {
        if case let .meter(_, amount) = self.value {
            return amount <= 0
        }
        return false
    }

    var body: some View {
        HStack(spacing: 4) {
            ZStack {
                if let ring = self.value.ring {
                    MiniRingView(ring: ring, isHolding: self.isHolding)
                }
                MiniProviderGlyph(tab: self.tab, hasRing: self.value.ring != nil)
            }
            .frame(width: 18, height: 18)
            if self.value != .iconOnly {
                MiniValueLabel(caption: self.value.caption, isExhausted: self.isExhausted)
            }
        }
        .frame(height: 21)
        .fixedSize()
        .padding(.horizontal, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(self.tab.title)
        .accessibilityValue(self.accessibleReading)
    }

    private var accessibleReading: String {
        if case let .meter(period, _) = self.value { return "\(period.label) · \(self.value.caption) remaining" }
        if case .fable = self.value { return "Fable · " + self.value.caption + " remaining" }
        if case .credits = self.value { return self.value.caption + " credits" }
        return self.value.caption
    }
}

struct MiniStripWidth {
    private(set) var measured: CGFloat = 0
    var holding = false

    mutating func fit(_ width: CGFloat, current: CGFloat) -> CGFloat {
        guard width.isFinite, width > 0 else { return current }
        self.measured = ceil(width)
        // Keep the button under the pointer as a long credit count gives way to a short percentage.
        return self.holding ? max(current, self.measured) : self.measured
    }
}

@MainActor
@Observable
final class MiniStripMotion {
    private static let table = NSMapTable<MiniBarController, MiniStripMotion>.weakToStrongObjects()

    static func state(for controller: MiniBarController) -> MiniStripMotion {
        if let existing = self.table.object(forKey: controller) {
            return existing
        }
        let created = MiniStripMotion()
        self.table.setObject(created, forKey: controller)
        return created
    }

    var isHolding = false
    var dragOffset: CGFloat = 0
    var isDragging = false

    func updateDrag(_ delta: CGFloat) {
        self.isDragging = true
        self.dragOffset = max(-6, min(6, delta))
    }

    func endDrag() {
        self.isDragging = false
        self.dragOffset = 0
    }
}

struct MiniStrip: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let controller: MiniBarController

    private var motion: MiniStripMotion {
        MiniStripMotion.state(for: self.controller)
    }

    private var transition: AnyTransition {
        if self.reduceMotion {
            return .opacity.animation(.easeOut(duration: 0.09))
        }
        let travel: CGFloat = self.controller.slideUp ? 5 : -5
        return .asymmetric(
            insertion: .offset(y: travel)
                .combined(with: .scale(scale: 0.96))
                .combined(with: .opacity)
                .animation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.20)),
            removal: .offset(y: -travel)
                .combined(with: .scale(scale: 0.96))
                .combined(with: .opacity)
                .animation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.12)))
    }

    private var isExhausted: Bool {
        if case let .meter(_, amount) = self.controller.display {
            return amount <= 0
        }
        return false
    }

    private var accessibleReading: String {
        let value = self.controller.display
        if case let .meter(period, _) = value { return "\(period.label) · \(value.caption) remaining" }
        if case .fable = value { return "Fable · " + value.caption + " remaining" }
        if case .credits = value { return value.caption + " credits" }
        return value.caption
    }

    var body: some View {
        let value = self.controller.display
        let ring = value.ring
        let isHolding = self.motion.isHolding
        let dragOffset = self.reduceMotion ? 0 : self.motion.dragOffset
        HStack(spacing: 4) {
            ZStack {
                if let ring {
                    MiniRingView(ring: ring, isHolding: isHolding)
                }
                MiniProviderGlyph(tab: self.controller.selection, hasRing: ring != nil)
                    .id(self.controller.slideID)
                    .transition(self.transition)
            }
            .frame(width: 18, height: 18)
            if value != .iconOnly {
                MiniValueLabel(caption: value.caption, isExhausted: self.isExhausted)
                    .id(self.controller.slideID)
                    .transition(self.transition)
            }
        }
        .frame(height: 21)
        .fixedSize()
        .padding(.horizontal, 2)
        .offset(x: dragOffset)
        .animation(
            self.reduceMotion || self.motion.isDragging
                ? nil
                : .spring(response: 0.28, dampingFraction: 0.86),
            value: dragOffset)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            self.controller.fitStatusItem(to: width)
        }
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(self.controller.selection.title)
        .accessibilityValue(self.accessibleReading)
    }
}

final class MiniStripHost: NSHostingView<MiniStrip> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
