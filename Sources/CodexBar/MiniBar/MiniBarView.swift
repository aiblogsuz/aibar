import CodexBarCore
import SwiftUI

/// Tactile press feedback (`scale(0.97)` on active, strong ease-out `0.14s`; RM opacity-only).
private struct MiniPressButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(!self.reduceMotion && configuration.isPressed ? 0.97 : 1.0)
            .opacity(configuration.isPressed ? 0.86 : 1.0)
            .animation(
                self.reduceMotion ? nil : .timingCurve(0.23, 1, 0.32, 1, duration: 0.14),
                value: configuration.isPressed)
    }
}

private enum MiniSurface {
    static let background = Color(red: 0x25 / 255, green: 0x27 / 255, blue: 0x2D / 255)
    static let activePill = Color(red: 0x3A / 255, green: 0x3B / 255, blue: 0x41 / 255)
    static let divider = Color(red: 0x37 / 255, green: 0x3A / 255, blue: 0x40 / 255)
    static let track = Color(red: 0x46 / 255, green: 0x47 / 255, blue: 0x4C / 255)
    static let coral = Color(red: 0xCF / 255, green: 0x8D / 255, blue: 0x73 / 255)
    static let teal = Color(red: 0x64 / 255, green: 0xA4 / 255, blue: 0xA1 / 255)
}

struct MiniBarView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Namespace private var tabNamespace
    @FocusState private var focusedTab: MiniTab?
    @Bindable var controller: MiniBarController
    @State private var editing: MiniReading?
    @State private var detailID: String?
    @State private var adding = false
    @State private var email = ""
    @State private var date = Date()
    @State private var cycle = MiniBillingCycle.once
    @AppStorage("miniClaudePlatformSavedSuffix") private var platformSuffix = ""
    @AppStorage("miniBillingCycles") private var cycleData = Data()

    private var prefersCalmMotion: Bool {
        self.reduceMotion || ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    private var tabPillAnimation: Animation? {
        if self.reduceMotion { return .easeOut(duration: 0.09) }
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return .easeOut(duration: 0.14) }
        return .spring(response: 0.28, dampingFraction: 0.88)
    }

    private var chevronAnimation: Animation? {
        self.prefersCalmMotion ? nil : .spring(response: 0.26, dampingFraction: 0.90)
    }

    private var cycles: [String: MiniBillingCycle] {
        let raw = (try? JSONDecoder().decode([String: String].self, from: self.cycleData)) ?? [:]
        return raw.compactMapValues(MiniBillingCycle.init(rawValue:))
    }

    @State private var cap = ""
    @State private var consumption = ""
    @State private var appName = ""
    @AppStorage("miniPaymentDates") private var dates = Data()
    @AppStorage("miniAppLimits") private var limits = Data()

    private var payments: [String: Date] {
        (try? JSONDecoder().decode([String: Date].self, from: self.dates)) ?? [:]
    }

    private var appLimits: [MiniAppLimit] {
        (try? JSONDecoder().decode([MiniAppLimit].self, from: self.limits)) ?? []
    }

    private var readings: [MiniReading] {
        self.controller.rows.flatMap { row -> [MiniReading] in
            guard row.external, !self.appLimits.isEmpty else { return [row] }
            return self.appLimits.map {
                MiniReading(id: $0.id, label: $0.name, provider: .codex, values: [$0.summary], external: true)
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            self.tabs
            Rectangle().fill(MiniSurface.divider).frame(height: 1)
            VStack(spacing: 0) {
                MiniAccountList(
                    rows: self.readings,
                    editingID: self.editing?.id,
                    dateFor: self.billingDate,
                    edit: self.beginEditing,
                    content: { row in
                        VStack(spacing: 0) {
                            self.account(row)
                            if self.detailID == row.id, let snapshot = row.snapshot {
                                MiniUsageDetails(row: row, snapshot: snapshot, period: self.controller.period)
                                    .padding(.bottom, 8)
                            }
                        }
                    },
                    editor: { row in
                        self.editor(row)
                    })
                if self.adding {
                    HStack {
                        TextField(String(localized: "Claude account email", table: "MiniBar"), text: self.$email)
                            .textFieldStyle(.roundedBorder)
                        Button(String(localized: "Cancel", table: "MiniBar")) { self.finishEditing() }
                        Button(String(localized: "Sign in", table: "MiniBar")) {
                            self.controller.profiles.connect(self.email)
                            self.finishEditing()
                        }.disabled(!self.email.contains("@"))
                    }.padding(.vertical, 6)
                }
            }
            if self.controller.expanded {
                Rectangle().fill(MiniSurface.divider).frame(height: 1)
                MiniSpend(controller: self.controller).id(self.controller.selection).padding(.vertical, 12)
            }
            Rectangle().fill(MiniSurface.divider).frame(height: 1)
            self.footer
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 4)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
        .background(MiniSurface.background.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .buttonStyle(.plain)
        .onKeyPress(.leftArrow) {
            guard self.editing == nil, !self.adding else { return .ignored }
            self.stepTab(-1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            guard self.editing == nil, !self.adding else { return .ignored }
            self.stepTab(1)
            return .handled
        }
        .onChange(of: self.controller.selection) {
            self.detailID = nil
            self.finishEditing()
        }
        .onExitCommand { self.handleEscape() }
    }

    private func handleEscape() {
        if self.editing != nil || self.adding {
            self.finishEditing()
        } else if self.detailID != nil {
            self.detailID = nil
        } else {
            self.controller.toggle()
        }
    }

    private func stepTab(_ direction: Int) {
        let order = self.controller.menuOrder
        guard !order.isEmpty else { return }
        let current = order.firstIndex(of: self.controller.selection) ?? 0
        let next = order[(current + direction + order.count) % order.count]
        // Keyboard-initiated actions never animate (Raycast / Emil restraint rule).
        self.controller.select(next)
        if self.focusedTab != nil {
            self.focusedTab = next
        }
    }

    private var tabs: some View {
        let pillFill = MiniSurface.activePill
        let pillBorder = MiniSurface.divider
        return HStack(spacing: 4) {
            ForEach(Array(self.controller.menuOrder.enumerated()), id: \.element.id) { index, tab in
                let active = self.controller.selection == tab
                let iconSize = Self.tabIconSize(for: tab)
                Button {
                    withAnimation(self.tabPillAnimation) {
                        self.controller.select(tab)
                    }
                } label: {
                    Group {
                        if let image = ProviderBrandIcon.image(for: tab.icon, style: .brand) {
                            if tab == .deepSeek {
                                Image(nsImage: image)
                                    .renderingMode(.template)
                                    .resizable()
                                    .scaledToFit()
                                    .foregroundStyle(Color.primary)
                            } else {
                                Image(nsImage: image)
                                    .resizable()
                                    .scaledToFit()
                            }
                        } else {
                            Image(systemName: "circle")
                        }
                    }
                    .frame(width: iconSize.width, height: iconSize.height)
                    .frame(maxWidth: .infinity, minHeight: 34, maxHeight: 34)
                    .background {
                        if active {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(pillFill)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .strokeBorder(pillBorder, lineWidth: 0.5))
                                .matchedGeometryEffect(id: "miniTabPill", in: self.tabNamespace, properties: .frame)
                        }
                    }
                    .opacity(active ? 1 : 0.68)
                    .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(MiniPressButtonStyle())
                .focusEffectDisabled()
                .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(active ? .isSelected : [])
                .help(tab.title)
            }
        }
        .frame(height: 56)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "Providers", table: "MiniBar"))
    }

    private static func tabIconSize(for tab: MiniTab) -> CGSize {
        switch tab {
        case .claude, .codex, .gemini:
            CGSize(width: 18, height: 18)
        case .openRouter:
            CGSize(width: 17, height: 17)
        case .deepSeek:
            CGSize(width: 22, height: 16.2)
        }
    }

    private func billingDate(_ row: MiniReading) -> MiniCalendarDate {
        MiniCalendarDate(
            event: row.reported ?? self.controller.billing.event(for: row.billingAccount),
            anchor: self.payments[row.paymentKey],
            cycle: self.cycles[row.paymentKey] ?? .once,
            now: Date())
    }

    private func toggleDetail(for row: MiniReading) {
        guard row.snapshot != nil else { return }
        let next: String? = self.detailID == row.id ? nil : row.id
        withAnimation(self.chevronAnimation) {
            self.detailID = next
        }
    }

    private static func apiURL(for provider: UsageProvider) -> URL? {
        switch provider {
        case .claudeplatform:
            URL(string: "https://platform.claude.com/spending/billing")
        case .openrouter:
            URL(string: "https://openrouter.ai/settings/credits")
        case .deepseek:
            URL(string: "https://platform.deepseek.com/top_up")
        default:
            nil
        }
    }

    @ViewBuilder
    private func account(_ row: MiniReading) -> some View {
        if row.provider == .openrouter || row.provider == .deepseek, !row.values.isEmpty {
            self.apiCardRow(row)
        } else {
            self.standardAccountRow(row)
        }
    }

    private func apiCardRow(_ row: MiniReading) -> some View {
        let isOpenRouter = row.provider == .openrouter
        let accent = isOpenRouter ? MiniSurface.coral : MiniSurface.teal
        let balanceText = row.values.first ?? "$—"
        let subtitle: String = {
            if isOpenRouter, let cap = row.apiKeyCapText { return "Key cap " + cap }
            return "Last payment"
        }()
        let percentValue: Double = {
            if isOpenRouter,
               let remaining = MiniBarPalette.parseAmount(balanceText),
               let addedText = row.snapshot?.details.first(where: { $0.title == "Credits" })?
                   .rows.first(where: { $0.label == "Total added" })?.value,
                   let added = MiniBarPalette.parseAmount(addedText),
                   added > 0
            {
                return min(100, max(0, (remaining / added) * 100))
            }
            return isOpenRouter ? 40 : 100
        }()
        let ratio = CGFloat(min(1, max(0, percentValue / 100)))
        let apiURL = Self.apiURL(for: row.provider)
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                if let image = ProviderBrandIcon.image(for: row.provider, style: .brand) {
                    Image(nsImage: image)
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .foregroundStyle(Color.white)
                        .frame(width: isOpenRouter ? 16 : 19, height: isOpenRouter ? 16 : 15)
                }
                if let apiURL {
                    Link(row.label, destination: apiURL)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.white)
                } else {
                    Text(row.label)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.white)
                }
                Spacer(minLength: 8)
                Text(verbatim: balanceText)
                    .font(.system(size: 14, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Color.white)
            }
            HStack(spacing: 8) {
                Text(verbatim: subtitle)
                    .font(.system(size: 11, weight: .regular))
                    .monospacedDigit()
                    .foregroundStyle(Color.white.opacity(0.45))
                Spacer(minLength: 8)
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(MiniSurface.track)
                    Capsule(style: .continuous)
                        .fill(accent)
                        .scaleEffect(x: ratio, y: 1, anchor: .leading)
                }
                .frame(width: 80, height: 4)
                Text(verbatim: "\(Int(percentValue.rounded()))%")
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(accent)
                    .frame(minWidth: 30, alignment: .trailing)
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 2)
        .contentShape(Rectangle())
        .onTapGesture {
            if row.snapshot != nil {
                self.toggleDetail(for: row)
            }
        }
    }

    private func standardAccountRow(_ row: MiniReading) -> some View {
        HStack(spacing: 5) {
            if row.provider == .claudeplatform {
                Link(row.label, destination: URL(string: "https://platform.claude.com/spending/billing")!)
                    .fontWeight(.medium)
                Link(
                    MiniUsageDetails.keyLabel(savedSuffix: self.platformSuffix),
                    destination: URL(string: "https://platform.claude.com/keys/api-keys")!)
                    .font(.caption).foregroundStyle(.secondary)
                    .help(String(localized: "Manage Claude API keys", table: "MiniBar"))
            } else if let apiURL = Self.apiURL(for: row.provider) {
                Link(row.label, destination: apiURL)
                    .fontWeight(.medium)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(row.label)
            } else {
                Button {
                    if row.snapshot != nil {
                        self.toggleDetail(for: row)
                    } else if row.external {
                        self.beginEditing(row)
                    } else {
                        self.controller.configure(row.provider)
                    }
                } label: {
                    Text(row.label).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                }
                .help(row.label)
                if let plan = row.plan, plan == "Free" {
                    Text(plan).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 1)
            if row.values.isEmpty {
                Button(self.actionLabel(row)) {
                    if row.external {
                        self.beginEditing(row)
                    } else if row.provider == .claude, row.id.contains("@") {
                        self.controller.profiles.connect(row.id)
                    } else {
                        self.controller.configure(row.provider)
                    }
                }.foregroundStyle(Color.accentColor)
            } else {
                if row.stale {
                    Image(systemName: "clock").foregroundStyle(.secondary).help(String(
                        localized: "Last known reading",
                        table: "MiniBar"))
                }
                MiniQuotaLine(row: row)
                if row.external {
                    Button { self.beginEditing(MiniReading(
                        id: "apps",
                        label: "Other apps",
                        provider: .codex,
                        external: true)) } label: {
                        Image(systemName: "plus")
                            .frame(width: 24, height: 34)
                            .contentShape(Rectangle())
                    }.accessibilityLabel(String(localized: "Add app limit", table: "MiniBar"))
                }
            }
        }
        .font(.system(size: 12))
        .frame(height: 44)
        .contentShape(Rectangle())
        .onTapGesture {
            if row.snapshot != nil {
                self.toggleDetail(for: row)
            }
        }
        .contextMenu {
            if !row.external {
                Button(String(localized: "Switch in menu bar", table: "MiniBar")) {
                    let accountID: String? = row.provider == .claude ? row.id : nil
                    self.controller.select(self.controller.selection, account: accountID)
                }
                Button(String(localized: "Account settings…", table: "MiniBar")) {
                    self.controller.configure(row.provider)
                }
            } else {
                Button(String(localized: "Edit app limit", table: "MiniBar")) {
                    self.beginEditing(row)
                }
            }
        }
    }

    private func actionLabel(_ row: MiniReading) -> String {
        if row.external { return "Set limit" }
        if row.provider == .claude {
            if self.controller.profiles.pending.contains(row.id) { return "Signing in…" }
            if let failure = self.controller.profiles.failures[row.id] { return failure }
        }
        if self.controller.store.refreshingProviders.contains(row.provider.instanceID) { return "Updating…" }
        return "Connect"
    }

    private var footer: some View {
        HStack(spacing: 6) {
            if self.controller.selection != .openRouter, self.controller.selection != .deepSeek {
                Picker(String(localized: "Menu bar percentage", table: "MiniBar"), selection: self.$controller.period) {
                    ForEach(MiniPeriod.allCases, id: \.self) { period in
                        Text(period.label).tag(period)
                    }
                }
                .labelsHidden().pickerStyle(.segmented).controlSize(.small).frame(width: 94)
            }
            Button { self.controller.expanded.toggle() } label: {
                Label(String(localized: "Monthly spend", table: "MiniBar"), systemImage: "chart.bar")
                    .padding(.horizontal, 5).frame(height: 28).contentShape(Rectangle())
            }.foregroundStyle(self.controller.expanded ? Color.accentColor : Color.secondary)
            Spacer()
            Button { self.controller.paused.toggle() } label: {
                Image(systemName: self.controller.paused ? "play.fill" : "pause.fill")
                    .frame(width: 24, height: 28).contentShape(Rectangle())
            }.help(self.controller.paused ? "Resume rotation" : "Pause rotation")
            Button { self.controller.refresh() } label: {
                Image(systemName: "arrow.clockwise").frame(width: 24, height: 28).contentShape(Rectangle())
            }.disabled(self.controller.store.isRefreshing).help(String(
                localized: "Refresh all accounts",
                table: "MiniBar"))
            Menu {
                Button(String(localized: "Account settings…", table: "MiniBar")) {
                    self.controller.configure(self.controller.provider)
                }
                if self.controller.selection == .claude {
                    Toggle(
                        String(localized: "Show all Claude accounts", table: "MiniBar"),
                        isOn: self.$controller.showAllClaude)
                    Button(String(localized: "Add Claude account…", table: "MiniBar")) {
                        self.email = ""
                        self.editing = nil
                        self.adding = true
                    }
                    Button(String(localized: "Claude API settings…", table: "MiniBar")) {
                        self.controller.configure(.claudeplatform)
                    }
                }
                Divider()
                Button(String(localized: "Quit aibar", table: "MiniBar")) { NSApp.terminate(nil) }
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help(String(
                    localized: "Settings and quit",
                    table: "MiniBar"))
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.secondary)
        .frame(height: 44)
    }

    private func beginEditing(_ row: MiniReading) {
        self.detailID = nil
        let saved = self.appLimits.first { $0.id == row.id }
        let previous = self.cycles[row.paymentKey]
        self.cycle = previous ?? (row.provider == .claudeplatform ? .once : .monthly)
        let reported = row.reported ?? self.controller.billing.event(for: row.billingAccount)
        let anchor = self.payments[row.paymentKey]
        self.date = saved?.reset ?? reported?.date ?? anchor ?? Date()
        self.appName = saved?.name ?? ""
        self.cap = saved.map { String($0.cap) } ?? ""
        self.consumption = saved.map { String($0.used) } ?? ""
        self.adding = false
        self.editing = row
    }

    private func finishEditing() {
        self.adding = false
        self.editing = nil
    }

    private var newLimit: MiniAppLimit? {
        MiniAppLimit(name: self.appName, cap: self.cap, used: self.consumption, reset: self.date)
    }

    private func editor(_ row: MiniReading) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Divider()
            if !row.external {
                Text(row.label + " · " + self.billingDate(row).description).font(.caption).foregroundStyle(.secondary)
            }
            if row.external {
                Text(String(localized: "ChatGPT → Settings → Usage → App limits", table: "MiniBar")).font(.caption)
                HStack {
                    TextField(String(localized: "App name", table: "MiniBar"), text: self.$appName)
                    TextField(String(localized: "Cap %", table: "MiniBar"), text: self.$cap).frame(width: 65)
                    TextField(String(localized: "Used %", table: "MiniBar"), text: self.$consumption).frame(width: 70)
                }.textFieldStyle(.roundedBorder)
                Text(String(
                    localized: "Cap is the share of your plan. Used is the share of that cap.",
                    table: "MiniBar"))
                    .foregroundStyle(.secondary).font(.caption)
            }
            if !row.external, row.provider != .claudeplatform {
                HStack {
                    Button(String(localized: "Connect billing", table: "MiniBar")) {
                        self.finishEditing()
                        self.controller.connectBilling(row)
                    }.foregroundStyle(Color.accentColor)
                    Spacer()
                    Text(String(localized: "Manual fallback", table: "MiniBar")).foregroundStyle(.secondary)
                }
                Picker(String(localized: "Repeat", table: "MiniBar"), selection: self.$cycle) {
                    ForEach(MiniBillingCycle.allCases) { cycle in
                        Text(cycle.rawValue.capitalized).tag(cycle)
                    }
                }.pickerStyle(.segmented)
            }
            DatePicker(
                row.external ? "Limit resets" : "Billing date",
                selection: self.$date,
                displayedComponents: row.external ? [.date, .hourAndMinute] : [.date])
            HStack {
                Button(String(localized: "Clear", table: "MiniBar")) { self.save(row, clear: true) }
                Spacer()
                Button(String(localized: "Cancel", table: "MiniBar")) { self.finishEditing() }
                Button(String(localized: "Save", table: "MiniBar")) { self.save(row, clear: false) }
                    .disabled(row.external && self.newLimit == nil)
                    .buttonStyle(.borderedProminent).controlSize(.small)
            }
        }.padding(.vertical, 6).font(.callout)
    }

    private func save(_ row: MiniReading, clear: Bool) {
        if row.external {
            var values = self.appLimits.filter { $0.id != row.id }
            if !clear, let limit = self.newLimit {
                values.removeAll { $0.id == limit.id }
                values.append(limit)
            }
            self.limits = (try? JSONEncoder().encode(values)) ?? self.limits
        } else {
            var cycles = self.cycles.mapValues(\.rawValue)
            cycles[row.id] = nil
            cycles[row.paymentKey] = clear ? nil : self.cycle.rawValue
            self.cycleData = (try? JSONEncoder().encode(cycles)) ?? self.cycleData
            var payments = self.payments
            payments[row.id] = nil
            payments[row.paymentKey] = clear ? nil : self.date
            self.dates = (try? JSONEncoder().encode(payments)) ?? self.dates
        }
        self.finishEditing()
    }
}

struct MiniAppLimit: Codable, Identifiable {
    let name: String
    let cap: Int
    let used: Int
    let reset: Date
    var id: String {
        "external-" + self.name.lowercased()
    }

    var summary: String {
        self.reset > Date() ? "\(100 - self.used)% left of \(self.cap)% · manual" : "Update limit"
    }

    init?(name: String, cap: String, used: String, reset: Date) {
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, let cap = Int(cap), (1...100).contains(cap),
              let used = Int(used), (0...100).contains(used), reset > Date() else { return nil }
        self.name = label
        self.cap = cap
        self.used = used
        self.reset = reset
    }
}
