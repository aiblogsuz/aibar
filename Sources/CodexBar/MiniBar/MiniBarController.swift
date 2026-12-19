import AppKit
import CodexBarCore
import SwiftUI

enum MiniTab: Int, CaseIterable, Identifiable {
    case claude, codex, gemini, openRouter, deepSeek

    var id: Int {
        self.rawValue
    }

    var icon: UsageProvider {
        switch self {
        case .claude: .claude
        case .codex: .codex
        case .gemini: .gemini
        case .openRouter: .openrouter
        case .deepSeek: .deepseek
        }
    }

    var title: String {
        switch self {
        case .claude: "Claude"
        case .codex: "ChatGPT"
        case .gemini: "Gemini"
        case .openRouter: "OpenRouter"
        case .deepSeek: "DeepSeek"
        }
    }
}

@MainActor
@Observable
final class MiniBarController: NSObject, NSPopoverDelegate {
    let billing: MiniBillingSync
    let profiles: MiniClaudeProfiles
    let store: UsageStore
    let settings: SettingsStore
    private let item: NSStatusItem
    private let openSettings: @MainActor (SettingsPane?) -> Void
    private let popover = NSPopover()
    @ObservationIgnored private var popoverHost: NSHostingController<MiniBarView>?
    @ObservationIgnored private nonisolated(unsafe) var polling: Task<Void, Never>?
    @ObservationIgnored var lastCheck: [UsageProvider: Date] = [:]
    @ObservationIgnored var usageChecks: [UsageProvider: Task<Void, Never>] = [:]
    @ObservationIgnored private nonisolated(unsafe) var rotation: Task<Void, Never>?
    private static let minimumLockedStripLength: CGFloat = 52
    #if DEBUG
    @ObservationIgnored private var automaticTicks = 0
    @ObservationIgnored private var selectionChanges = 0
    #endif
    private var schedule = MiniRotation()
    private let hoverInput = MiniHoverInput()
    private var hoverTargets: [MiniTarget] = []
    private var hold = MiniRotationHold()
    @ObservationIgnored private var stripWidth = MiniStripWidth()
    private(set) var slideID = 0
    private(set) var slideUp = true
    private(set) var selectedClaudeID: String?
    var showAllClaude: Bool {
        didSet { self.settings.userDefaults.set(self.showAllClaude, forKey: "miniShowAllClaude") }
    }

    var canHover: Bool {
        self.item.isVisible && !self.popover.isShown
    }

    private(set) var menuOrder = MiniTab.allCases
    private(set) var selection = MiniTab.claude
    var period: MiniPeriod {
        didSet { self.settings.userDefaults.set(self.period.rawValue, forKey: "miniQuotaPeriod") }
    }

    var paused = false {
        didSet { self.restartRotation() }
    }

    var expanded = false

    init(
        item: NSStatusItem,
        store: UsageStore,
        settings: SettingsStore,
        openSettings: @escaping @MainActor (SettingsPane?) -> Void)
    {
        self.period = MiniPeriod(rawValue: settings.userDefaults.string(forKey: "miniQuotaPeriod") ?? "") ?? .hourly
        self.showAllClaude = settings.userDefaults.bool(forKey: "miniShowAllClaude")
        self.billing = MiniBillingSync(settings: settings)
        self.profiles = MiniClaudeProfiles(defaults: settings.userDefaults)
        self.item = item
        self.store = store
        self.settings = settings
        self.openSettings = openSettings
        super.init()
        self.item.length = Self.minimumLockedStripLength
        self.item.isVisible = true
        self.item.button?.target = self
        self.item.button?.action = #selector(self.clicked(_:))
        self.item.button?.sendAction(on: [.leftMouseDown])
        self.item.button?.imagePosition = .imageOnly
        self.item.button?.setAccessibilityLabel("Usage and credits")
        self.popover.behavior = .transient
        self.popover.animates = false
        self.popover.delegate = self
        self.popoverHost = self.makePopoverHost()
        if let button = self.item.button {
            let strip = MiniStripHost(rootView: MiniStrip(controller: self))
            strip.translatesAutoresizingMaskIntoConstraints = false
            button.addSubview(strip)
            self.hoverInput.attach(to: button, controller: self)
            NSLayoutConstraint.activate([
                strip.centerXAnchor.constraint(equalTo: button.centerXAnchor),
                strip.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            ])
        }
        if store.isEnabled(.claude) { self.profiles.refresh() }
        self.polling = Task { [weak self] in
            var nextBillingCheck = Date().addingTimeInterval(300)
            while !Task.isCancelled {
                do { try await Task.sleep(for: MiniUsageSchedule.tick) } catch { return }
                guard let self else { return }
                let now = Date()
                #if DEBUG
                self.recordRefreshTimesIfRequested(now)
                if self.settings.userDefaults.double(forKey: "miniCheckSwipeUntil") > now.timeIntervalSince1970 {
                    var counts = self.hoverInput.diagnosticCounts
                    counts["switches"] = self.slideID
                    counts["timer"] = self.rotation == nil ? 0 : 1
                    counts["autoTicks"] = self.automaticTicks
                    counts["changes"] = self.selectionChanges
                    counts["targets"] = self.manualTargets.count
                    self.settings.userDefaults.set(counts, forKey: "miniSwipeCounts")
                }
                #endif
                self.pollIfNeeded(now: now)
                if now >= nextBillingCheck {
                    self.refreshBilling()
                    nextBillingCheck = now.addingTimeInterval(300)
                }
            }
        }
        self.select(MiniRotation.order(self.activities)[0])
        self.refreshBilling()
        if !settings.userDefaults.bool(forKey: "miniHasOpened") {
            settings.userDefaults.set(true, forKey: "miniHasOpened")
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(550))
                self?.toggle()
            }
        }
    }

    deinit {
        self.polling?.cancel()
        self.rotation?.cancel()
    }

    private var shouldLockStripFloor: Bool {
        self.popover.isShown || self.rotation != nil || self.hold.onButton
    }

    private func makePopoverHost() -> NSHostingController<MiniBarView> {
        let host = NSHostingController(rootView: MiniBarView(controller: self))
        host.sizingOptions = [.preferredContentSize]
        return host
    }

    func fitStatusItem(to width: CGFloat) {
        let fitted = self.stripWidth.fit(width, current: self.item.length)
        let length = self.shouldLockStripFloor ? max(Self.minimumLockedStripLength, fitted) : fitted
        if self.item.length != length { self.item.length = length }
    }

    func select(_ tab: MiniTab, account: String? = nil) {
        #if DEBUG
        if self.selectedClaudeID != account || self.selection != tab { self.selectionChanges += 1 }
        #endif
        self.selectedClaudeID = account
        self.selection = tab
        let label = tab == .claude ? self.selectedClaude?.label ?? tab.title : tab.title
        self.item.button?.setAccessibilityValue(label)
        self.item.button?.toolTip = label + " · ↑ ↓ / A / ↔"
        self.restartRotation()
    }

    func setHover(_ next: MiniRotationHold) {
        let wasHolding = self.hold.isHolding
        self.hold = next
        if !next.onButton, self.stripWidth.holding {
            self.stripWidth.holding = false
            self.fitStatusItem(to: self.stripWidth.measured)
        }
        guard next.isHolding != wasHolding else { return }
        self.hoverTargets = next.isHolding ? self.subscriptionTargets : []
        self.restartRotation()
    }

    func advance() { self.step(1) }

    private var manualTargets: [MiniTarget] {
        let available = self.subscriptionTargets
        let subscriptions = self.hold.isHolding
            ? self.hoverTargets.filter(available.contains) + available.filter { !self.hoverTargets.contains($0) }
            : available
        return subscriptions + MiniTarget.manualExtras(claude: self.claudeRows) { self.store.isEnabled($0) }
    }

    func step(_ direction: Int, verticalSwipe: Bool = false) {
        if verticalSwipe, !self.canHover { return }
        if self.popover.isShown {
            let index = self.menuOrder.firstIndex(of: self.selection) ?? 0
            let count = self.menuOrder.count
            self.select(self.menuOrder[(index + direction + count) % count])
            return
        }
        let current = MiniTarget(
            tab: self.selection,
            account: self.selection == .claude ? self.selectedClaude?.id : nil)
        let next = MiniTarget.step(direction, from: current, in: self.manualTargets)
        guard next != current else { return }
        if verticalSwipe {
            self.stripWidth.holding = self.hold.onButton
            self.slideUp = direction > 0
            self.slideID &+= 1
        }
        self.select(next.tab, account: next.account)
    }

    private func restartRotation() {
        self.rotation?.cancel()
        self.rotation = nil
        guard self.hold.allowsRotation(paused: self.paused, menuOpen: self.popover.isShown) else { return }
        self.rotation = Task { [weak self] in
            do { try await Task.sleep(for: MiniRotation.interval) } catch { return }
            guard let self, !Task.isCancelled,
                  self.hold.allowsRotation(paused: self.paused, menuOpen: self.popover.isShown) else { return }
            #if DEBUG
            self.automaticTicks += 1
            #endif
            let readings = self.activities
            let next = self.schedule.tick(current: self.selection, readings: readings)
            self.select(next)
        }
    }

    @objc private func clicked(_: NSStatusBarButton) {
        self.toggle()
    }

    func toggle() {
        guard let button = self.item.button else { return }
        if self.popover.isShown {
            self.popover.performClose(nil)
            return
        }
        self.hoverInput.suspendButton()
        self.rotation?.cancel()
        self.menuOrder = MiniRotation.order(self.activities)
        self.refreshBilling()
        let host = self.popoverHost ?? self.makePopoverHost()
        self.popoverHost = host
        if self.popover.contentViewController !== host {
            self.popover.contentViewController = host
        }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        host.view.wantsLayer = true
        host.view.layer?.removeAllAnimations()
        let liveAlpha = host.view.layer?.presentation()?.opacity ?? 0
        host.view.alphaValue = self.popover.isShown ? CGFloat(liveAlpha) : 0
        self.popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = reduceMotion ? 0.10 : 0.16
            context.timingFunction = reduceMotion
                ? CAMediaTimingFunction(name: .easeOut)
                : CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
            host.view.animator().alphaValue = 1
        }
        self.restartRotation()
    }

    func popoverDidClose(_ notification: Notification) {
        self.expanded = false
        self.rotation?.cancel()
        self.rotation = nil
        self.restartRotation()
    }

    func configure(_ provider: UsageProvider) {
        self.popover.performClose(nil)
        self.openSettings(.provider(provider.instanceID))
    }

    func refresh() {
        self.profiles.refresh()
        self.refreshBilling(force: true)
        Task {
            await BrowserCookieAccessGate.withExplicitRetry {
                await ProviderInteractionContext.$current.withValue(.userInitiated) {
                    await self.store.refresh(enrichmentMode: .forcedForeground)
                }
            }
        }
    }

    func stop() {
        self.hoverInput.detach()
        self.billing.stop()
        self.polling?.cancel()
        for check in self.usageChecks.values {
            check.cancel()
        }
        self.usageChecks.removeAll()
        self.item.button?.subviews.compactMap { $0 as? MiniStripHost }.forEach { $0.removeFromSuperview() }
        self.popover.close()
        self.popover.contentViewController = nil
        self.popoverHost = nil
        self.rotation?.cancel()
        self.rotation = nil
    }
}
