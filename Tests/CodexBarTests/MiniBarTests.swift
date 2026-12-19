import Foundation
import JavaScriptCore
import SwiftUI
import Testing
@testable import CodexBar
@testable import CodexBarCore

struct MiniBarTests {
    private func window(_ used: Double, _ minutes: Int, detail: String? = nil) -> RateWindow {
        RateWindow(usedPercent: used, windowMinutes: minutes, resetsAt: nil, resetDescription: detail)
    }

    @Test
    func `rotation favors active subscriptions and leaves API balances to manual switching`() {
        let quota = MiniQuota(hourly: 80, weekly: 90)
        let readings: [MiniTab: MiniActivity] = [
            .claude: MiniActivity(requests: 10, quota: quota),
            .codex: MiniActivity(requests: 100, quota: quota),
            .gemini: MiniActivity(requests: 50, quota: quota),
        ]
        let order = MiniRotation.order(readings)
        #expect(order == [.codex, .gemini, .claude, .openRouter, .deepSeek])
        var schedule = MiniRotation()
        var current = MiniTab.deepSeek
        var cycle: [MiniTab] = []
        for _ in 0..<24 {
            let next = schedule.tick(current: current, readings: readings)
            #expect(next != current)
            current = next
            cycle.append(next)
        }
        #expect(Array(cycle.prefix(4)) == [.codex, .gemini, .codex, .claude])
        #expect(order.map { tab in cycle.count(where: { $0 == tab }) } == [12, 8, 4, 0, 0])
    }

    @Test
    func `rotation considers token activity and spare quota without using money`() {
        let readings: [MiniTab: MiniActivity] = [
            .gemini: MiniActivity(tokens: 5000, quota: MiniQuota(hourly: 55, weekly: 70)),
            .claude: MiniActivity(tokens: 5000, quota: MiniQuota(hourly: 55, weekly: 20)),
            .codex: MiniActivity(tokens: 9000, quota: MiniQuota(hourly: 100, weekly: 0)),
        ]
        #expect(MiniRotation.order(readings).prefix(3) == [.gemini, .claude, .codex])
    }

    @Test
    @MainActor
    func `DeepSeek uses the wide template artwork on both surfaces`() throws {
        for style in [ProviderBrandIcon.Style.monochrome, .brand] {
            let icon = try #require(ProviderBrandIcon.image(for: .deepseek, style: style))
            #expect(icon.isTemplate)
            #expect(abs(icon.size.width / icon.size.height - 377.1 / 277.86) < 0.001)
        }
    }

    @Test
    func `remaining limits keep distinct cadences and exclude model duplicates`() {
        let snapshot = UsageSnapshot(
            primary: self.window(22, 300),
            secondary: self.window(65, 10080),
            tertiary: self.window(5, 10080),
            extraRateWindows: [NamedRateWindow(id: "day", title: "Daily", window: self.window(16, 1440))],
            updatedAt: Date())
        #expect(MiniReading.limits(snapshot) == ["35% w", "78% hourly", "84% day"])
        #expect(MiniReading.percent(nil) == nil)
        #expect(MiniReading.percent(self.window(150, 300)) == "0%")
    }

    @Test
    func `app limits never borrow Codex model quotas`() {
        let rate = self.window(28, 10080)
        let windows = [
            NamedRateWindow(id: "codex-spark", title: "Spark", window: rate),
            NamedRateWindow(id: "external-app", title: "Other apps", window: rate),
            NamedRateWindow(id: "other-services", title: "Other services", window: rate, usageKnown: false),
        ]
        #expect(MiniReading.otherApps(windows).map(\.id) == ["external-app"])
        let limit = MiniAppLimit(name: "Editor", cap: "20", used: "75", reset: .distantFuture)
        #expect(limit?.summary == "25% left of 20% · manual")
        #expect(MiniAppLimit(name: "Editor", cap: "110", used: "0", reset: .distantFuture) == nil)
    }

    @Test
    func `promotional credit and expiry come from the same grant`() throws {
        let rate = self.window(25, 0, detail: "$30.00 of $40.00 left · Expires Apr 15, 2040 (UTC)")
        let grant = try #require(MiniReading.grant(rate))
        let expiry = try Date("2040-04-15T00:00:00Z", strategy: .iso8601)
        #expect(grant.0 == "$30.00")
        #expect(grant.1 == expiry)
        #expect(MiniReading.grant(nil) == nil)
    }

    @Test
    func `month buckets include leap day and ignore adjacent months`() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let date = try Date("2024-02-29T23:00:00Z", strategy: .iso8601)
        var month = MiniMonth(date: date, calendar: calendar)
        month.add(3, date: date, calendar: calendar)
        month.add(4, date: date, calendar: calendar)
        month.add(99, date: date.addingTimeInterval(3600), calendar: calendar)
        #expect(month.days == 29)
        #expect(month.total == 7)
        #expect(month.values[29] == 7)
        #expect(MiniReading.days(to: date.addingTimeInterval(3600), from: date, calendar: calendar) == "1d")
        #expect(!MiniReading(id: "ds", label: "", provider: .deepseek).hasBillingDate)
        #expect(!MiniReading(id: "or", label: "", provider: .openrouter).hasBillingDate)
    }

    @Test
    func `menu bar reports only the selected percentage and never substitutes money`() {
        let quota = MiniQuota(hourly: 76, weekly: 39)
        #expect(MiniDisplay.resolve(quota, period: .hourly).caption == "76%")
        #expect(MiniDisplay.resolve(quota, period: .weekly).caption == "39%")
        #expect(MiniDisplay.resolve(MiniQuota(hourly: nil, weekly: 86), period: .hourly) == .iconOnly)
        #expect(MiniDisplay.iconOnly.caption.isEmpty)
        #expect(MiniDisplay.meter(.hourly, 0.2).caption == "<1%")
        #expect(MiniDisplay.meter(.hourly, 0).caption == "0%")
        let row = MiniReading(
            id: "codex",
            label: "Codex",
            provider: .codex,
            values: ["500 credits", "39% w", "76% hourly"])
        #expect(row.dropdownText == "500 credits | 39% w | 76% hourly")
    }

    @Test
    @MainActor
    func `Claude free accounts omit payment and the API key is always masked`() {
        let usage = UsageSnapshot(
            primary: self.window(10, 300),
            secondary: nil,
            updatedAt: Date(),
            identity: ProviderIdentitySnapshot(
                providerID: .claude, accountEmail: nil, accountOrganization: nil, loginMethod: "Claude Free"))
        let row = MiniReading(id: "sample", label: "sample", provider: .claude, snapshot: usage)
        #expect(row.plan == "Free")
        #expect(!row.hasBillingDate)
        #expect(MiniUsageDetails.keyLabel(savedSuffix: "9876") == "••••9876 ↗")
        #expect(MiniUsageDetails.keyLabel(savedSuffix: "example-credential-9876") == "Keys ↗")
    }

    @Test
    func `Gemini ignores unrelated Antigravity pools and schedules by usage`() {
        let snapshot = UsageSnapshot(
            primary: self.window(99, 300),
            secondary: self.window(95, 10080),
            extraRateWindows: [
                NamedRateWindow(
                    id: "antigravity-quota-summary-gemini-5h",
                    title: "Gemini",
                    window: self.window(12, 300)),
                NamedRateWindow(
                    id: "antigravity-quota-summary-gemini-weekly",
                    title: "Gemini",
                    window: self.window(35, 10080)),
            ],
            updatedAt: Date())
        let quota = MiniQuota(snapshot, geminiOnly: true)
        #expect(quota == MiniQuota(hourly: 88, weekly: 65))
        #expect(MiniReading.limits(snapshot, geminiOnly: true) == ["65% w", "88% hourly"])
        #expect(quota.pollInterval == 120)
        #expect(MiniQuota(hourly: 15, weekly: 95).pollInterval == 180)
        #expect(MiniQuota(hourly: 100, weekly: 100).pollInterval == 300)
        #expect(MiniQuota(hourly: 0, weekly: 50).pollInterval == 300)
    }

    @Test
    func `recurring schedules keep their original anchor at the end of a month`() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let anchor = try Date("2024-01-31T00:00:00Z", strategy: .iso8601)
        let leap = try Date("2024-02-29T00:00:00Z", strategy: .iso8601)
        let march = try Date("2024-03-31T00:00:00Z", strategy: .iso8601)
        #expect(MiniBillingCycle.monthly.next(after: anchor, today: leap, calendar: calendar) == leap)
        let next = MiniBillingCycle.monthly.next(
            after: anchor,
            today: leap.addingTimeInterval(86400),
            calendar: calendar)
        #expect(next == march)
        #expect(MiniBillingCycle.once.next(after: anchor, today: march, calendar: calendar) == anchor)
        let anniversary = try Date("2025-02-28T00:00:00Z", strategy: .iso8601)
        #expect(MiniBillingCycle.annually.next(after: leap, today: march, calendar: calendar) == anniversary)
    }

    @Test
    @MainActor
    func `a single icon and one colored ring fit in the menu bar`() throws {
        for period in MiniPeriod.allCases {
            let meter = MiniMeter(tab: .claude, value: .meter(period, 65))
            let renderer = ImageRenderer(content: meter)
            renderer.scale = 3
            let bitmap = try NSBitmapImageRep(cgImage: #require(renderer.cgImage))
            #expect((100..<168).contains(bitmap.pixelsWide) && bitmap.pixelsHigh == 63)
            var blue = 0
            var green = 0
            var gray = 0
            for x in 0..<76 {
                for y in 0..<bitmap.pixelsHigh {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                          color.alphaComponent > 0.5 else { continue }
                    if color.blueComponent - color.greenComponent > 0.09 { blue += 1 }
                    if color.greenComponent - color.blueComponent > 0.15 { green += 1 }
                    if abs(color.blueComponent - color.redComponent) < 0.05 { gray += 1 }
                }
            }
            #expect(gray > 35)
            #expect(period == .hourly ? blue > 100 && green == 0 : green > 100 && blue == 0)
        }
    }
}

extension MiniBarTests {
    @Test
    func `billing preserves date only values and ignores quota resets`() throws {
        var west = Calendar(identifier: .gregorian)
        west.timeZone = try #require(TimeZone(secondsFromGMT: -28800))
        let utc = Date(timeIntervalSince1970: 86400)
        let usage = UsageSnapshot(
            primary: RateWindow(usedPercent: 42, windowMinutes: 300, resetsAt: utc, resetDescription: nil),
            secondary: nil,
            updatedAt: Date())
        #expect(MiniBillingEvent.reported(usage) == nil)
        let billed = usage.withSubscriptionMetadata(expiresAt: nil, renewsAt: utc, renewsAtIsDateOnly: true)
        let result = try #require(MiniBillingEvent.reported(billed, calendar: west))
        #expect(west.component(.day, from: result.date) == 2)
        let ended = usage.withSubscriptionMetadata(expiresAt: utc, renewsAt: nil)
        #expect(MiniBillingEvent.reported(ended) == .expiration(utc))
    }

    @Test
    func `Google accepts only explicit unambiguous billing labels`() throws {
        let next = try #require(MiniBillingEvent.google("Next payment: October 11, 2040"))
        #expect(next.label == "Renews")
        #expect(MiniBillingEvent.google("Ends on 11 Oct 2040") == .expiration(next.date))
        #expect(MiniBillingEvent.google("Next payment: XTS 1,234.56 on Oct 11, 2040") == next)
        #expect(MiniBillingEvent.google("Last payment: Oct 11, 2040") == nil)
        #expect(MiniBillingEvent.google("Next payment: Feb 31, 2040") == nil)
        #expect(MiniBillingEvent.google("Renews Oct 11, 2040 Ends Oct 13, 2040") == nil)
    }

    @Test
    @MainActor
    func `Google page matches only the active owner and an AI plan`() throws {
        let context = try #require(JSContext())
        context.evaluateScript("""
        const location = {origin:"https://play.google.com", pathname:"/store/account/subscriptions"};
        const card = {children:[], matches:()=>false, textContent:"Google AI Pro",
                      innerText:"Next charge Nov 12, 2040"};
        const document = {querySelectorAll:q=>q.startsWith("[aria") ?
          [{getAttribute:()=>"Google Account: Person (user@example.org)"}] : [card]};
        function extract(expected) { \(MiniBillingWeb.google) }
        """)
        #expect(context.exception == nil)
        #expect(context.evaluateScript("extract('user@example.org')")?.toString() == "Next charge Nov 12, 2040")
        #expect(context.evaluateScript("extract('other@example.org')")?.isNull == true)
        #expect(context.evaluateScript("card.textContent='Music'; extract('user@example.org')")?.isNull == true)
    }

    @Test
    @MainActor
    func `Claude rejects an account switch during billing and respects scheduled cancellation`() throws {
        let context = try #require(JSContext())
        context.evaluateScript("""
        const location = {origin:"https://claude.ai", pathname:"/new", hash:"#settings/billing"};
        const AbortSignal = {timeout:()=>null};
        let changed = false, count = 0, result;
        let principal = () => "22222222-2222-4222-8222-222222222222";
        const fetch = async path => ({ok:true, json:async () => path === "/api/account" ?
          {uuid: principal(), email_address: changed && ++count === 2 ? "other@example.org" : "user@example.org",
           memberships:[{organization:{uuid:"11111111-1111-4111-8111-111111111111"}}]} :
          {status:"active", next_charge_at:null, next_charge_date:"2040-08-01",
           plan_ending_at:null, plan_ending_before:"2040-07-29"}});
        async function extract(expected) { \(MiniBillingWeb.claude) }
        extract("user@example.org").then(value=>result=value);
        """)
        #expect(context.exception == nil)
        let json = try #require(context.evaluateScript("result")?.toString())
        let metadata = try ClaudeSubscriptionMetadata.parse(Data(json.utf8))
        #expect(MiniBillingEvent.claude(metadata)?.label == "Expires")
        for setup in [
            "changed=true",
            "changed=false; principal=()=>undefined",
            """
            count=0; principal=()=>++count === 1 ?
              "22222222-2222-4222-8222-222222222222" : "33333333-3333-4333-8333-333333333333"
            """,
        ] {
            context.evaluateScript("\(setup); result=undefined; extract('user@example.org').then(value=>result=value);")
            #expect(context.exception == nil)
            #expect(context.evaluateScript("result")?.isNull == true)
        }
    }
}

extension MiniBarTests {
    @Test
    func `CLI billing requires the matching principal and exactly one membership`() {
        let org = #"{"organization":{"uuid":"22222222-2222-4222-8222-222222222222"}}"#
        func owner(_ memberships: String, _ email: String) -> String? {
            let data = Data("""
            {"email_address":"user@example.org","uuid":"11111111-1111-4111-8111-111111111111",
             "memberships":[\(memberships)]}
            """.utf8)
            return ClaudeSubscriptionMetadataFetcher.personalOwner(data, expectedEmail: email)
        }
        #expect(owner(org, "User@example.org") != nil)
        #expect(owner(org, "other@example.org") == nil)
        #expect(owner(org + "," + org, "user@example.org") == nil)
        #expect(owner("", "user@example.org") == nil)
    }
}

extension MiniBarTests {
    private func claudeRow(_ name: String, hourly: Double?, weekly: Double?, fable: Double) -> MiniReading {
        let snapshot = UsageSnapshot(
            primary: hourly.map { self.window(100 - $0, 300) },
            secondary: weekly.map { self.window(100 - $0, 10080) },
            extraRateWindows: [
                NamedRateWindow(
                    id: "claude-weekly-scoped-fable",
                    title: "Fable only",
                    window: self.window(100 - fable, 10080)),
            ],
            updatedAt: Date())
        return MiniReading(
            id: name,
            label: name,
            provider: .claude,
            values: MiniReading.limits(snapshot, omitMissingHourly: true),
            quota: MiniQuota(snapshot),
            snapshot: snapshot)
    }

    @Test
    func `weekly limits gate Fable independently of hourly availability`() {
        let weeklyOnly = self.claudeRow("weeklyOnly", hourly: nil, weekly: 60, fable: 0)
        let blocked = self.claudeRow("blocked", hourly: 100, weekly: 0, fable: 90)
        let missing = self.claudeRow("missing", hourly: 100, weekly: nil, fable: 90)
        let resting = self.claudeRow("resting", hourly: 0, weekly: 85, fable: 70)
        let rows = MiniTarget.eligibleClaude([blocked, missing, resting, weeklyOnly])
        #expect(rows.map(\.id) == ["weeklyOnly"])
        #expect(weeklyOnly.dropdownText == "60% w")
        #expect(weeklyOnly.fableRemaining == 0)
        #expect(MiniDisplay.claude(weeklyOnly, period: .hourly) == .meter(.weekly, 60))
        for row in [blocked, missing, resting] {
            #expect(row.fableRemaining == nil)
            #expect(MiniDisplay.claude(row, period: .hourly) == .iconOnly)
        }
        let usable = self.claudeRow("usable", hourly: 54, weekly: 40, fable: 28)
        #expect(MiniDisplay.claude(usable, period: .hourly) == .meter(.hourly, 54))
        #expect(MiniDisplay.fable(28).ring == nil)
        #expect(MiniDisplay.claude(usable, period: .weekly) == .meter(.weekly, 40))
        #expect(MiniDisplay.resolve(MiniQuota(hourly: 100, weekly: 0), period: .hourly).caption == "0%")
    }

    @Test
    func `Codex shows the subscription percentage ahead of available credits`() {
        let snapshot = UsageSnapshot(
            primary: self.window(24, 300),
            secondary: self.window(91, 10080),
            updatedAt: Date())
        let quota = MiniQuota(snapshot)
        let display = MiniDisplay.codex(quota, period: .hourly, usableCredits: 412)
        #expect(display == .meter(.hourly, 76))
        #expect(display.ring?.amount == 76)
        #expect(MiniDisplay.codex(quota, period: .weekly, usableCredits: 412) == .meter(.weekly, 9))
        let nearLimit = MiniQuota(hourly: 0.2, weekly: 0.1)
        #expect(MiniDisplay.codex(nearLimit, period: .hourly, usableCredits: 412).caption == "<1%")
    }

    @Test
    func `Codex falls back to credits when either window runs out and returns to quota after reset`() {
        let weekly = MiniQuota(hourly: 82, weekly: 0)
        let hourly = MiniQuota(hourly: 0, weekly: 12)
        for quota in [weekly, hourly, MiniQuota(hourly: nil, weekly: 12), MiniQuota(hourly: 82, weekly: nil)] {
            for period in MiniPeriod.allCases {
                #expect(MiniDisplay.codex(quota, period: period, usableCredits: 412) == .credits(412))
            }
        }
        #expect(MiniDisplay.codex(weekly, period: .hourly, usableCredits: nil) == .meter(.weekly, 0))
        #expect(MiniDisplay.codex(hourly, period: .weekly, usableCredits: nil) == .meter(.hourly, 0))
        let reset = MiniQuota(hourly: 100, weekly: 12)
        #expect(MiniDisplay.codex(reset, period: .hourly, usableCredits: 412) == .meter(.hourly, 100))
    }

    @Test
    func `credits survive quota exhaustion but respect the personal cap`() {
        let pool = CreditsSnapshot(remaining: 412, events: [], updatedAt: Date())
        #expect(MiniDisplay.usableCredits(pool) == 412)
        #expect(MiniDisplay.credits(412).caption == "412")
        #expect(MiniDisplay.credits(412.99).caption == "412")
        #expect(MiniDisplay.credits(0).caption == "0")
        #expect(MiniDisplay.credits(412).ring == nil)
        let cap = CodexCreditLimitSnapshot(
            used: 50, limit: 50, remainingPercent: 0, resetsAt: nil, updatedAt: Date())
        let limited = CreditsSnapshot(
            remaining: 412, events: [], updatedAt: Date(), codexCreditLimit: cap, balanceIsWorkspace: true)
        #expect(MiniDisplay.usableCredits(limited) == nil)
        #expect(MiniRotation.interval == .seconds(7))
        var rotation = MiniRotation()
        let exhausted = MiniQuota(hourly: 100, weekly: 0)
        let available = MiniQuota(hourly: nil, weekly: 10)
        var activity: [MiniTab: MiniActivity] = [
            .codex: MiniActivity(quota: exhausted, hasCredits: true),
            .gemini: MiniActivity(quota: exhausted),
            .claude: MiniActivity(quota: available),
        ]
        #expect(rotation.tick(current: .gemini, readings: activity) == .codex)
        activity[.claude] = MiniActivity(requests: 100, quota: exhausted)
        #expect(rotation.tick(current: .codex, readings: activity) == .codex)
        activity[.gemini] = MiniActivity(quota: available)
        #expect(rotation.tick(current: .codex, readings: activity) == .gemini)
    }

    @Test
    func `manual next and previous step through usable accounts without opening a menu`() {
        let targets = [
            MiniTarget(tab: .codex),
            MiniTarget(tab: .claude, account: "first"),
            MiniTarget(tab: .claude, account: "second"),
        ]
        #expect(MiniTarget.step(1, from: targets[1], in: targets) == targets[2])
        #expect(MiniTarget.step(-1, from: targets[0], in: targets) == targets[2])
        #expect(MiniTarget.step(1, from: targets[2], in: targets) == targets[0])
    }

    @Test
    func `one horizontal swipe gives one step and ignores drift and momentum`() {
        var swipe = MiniSwipe()
        func send(_ x: CGFloat, _ phase: NSEvent.Phase, momentum: Bool = false) -> MiniSwipe.Action? {
            swipe.step(
                movement: CGPoint(x: x, y: 5),
                input: .trackpad(inverted: true),
                phase: phase,
                momentum: momentum,
                time: 2)
        }
        #expect(send(3, .began) == nil)
        #expect(send(10, .changed) == nil)
        #expect(send(6, .changed) == .navigate(1))
        #expect(send(30, .changed) == nil)
        #expect(send(40, .ended) == nil)
        #expect(send(50, [], momentum: true) == nil)
        #expect(send(-17, .began) == .navigate(-1))
        #expect(swipe.step(
            movement: CGPoint(x: 0, y: -1),
            input: .wheel,
            phase: [],
            momentum: false,
            time: 4) == .navigate(1))
    }
}

extension MiniBarTests {
    @Test
    func `weekly only Claude beats a full hourly reading on a blocked account`() {
        let weeklyOnly = self.claudeRow("weeklyOnly", hourly: nil, weekly: 8, fable: 0)
        let blocked = self.claudeRow("blocked", hourly: 100, weekly: 0, fable: 75)
        let visible = MiniTarget.eligibleClaude([blocked, weeklyOnly])
        #expect(visible.map(\.id) == ["weeklyOnly"])
        #expect(MiniDisplay.claude(visible.first, period: .hourly) == .meter(.weekly, 8))
        #expect(MiniDisplay.claude(visible.first, period: .weekly) == .meter(.weekly, 8))
        #expect(blocked.dropdownText == "0% w | 100% hourly")
        #expect(blocked.reportedFable == 75)
        #expect(weeklyOnly.reportedFable == 0)
        #expect(weeklyOnly.dropdownText == "8% w")
        #expect(weeklyOnly.fableLabel == "0% F")
        #expect(blocked.fableRemaining == nil)
    }

    @Test
    @MainActor
    func `credit digits keep their full width even when the status item starts small`() throws {
        let count = 1_234_567.89
        func width(_ tab: MiniTab, _ display: MiniDisplay) throws -> Int {
            let content = MiniMeter(tab: tab, value: display)
            let renderer = ImageRenderer(content: content)
            renderer.proposedSize = ProposedViewSize(width: 60, height: 21)
            renderer.scale = 2
            return try #require(renderer.cgImage).width
        }
        let wide = try width(.codex, .credits(count))
        let short = try width(.codex, .credits(12))
        let rotated = try width(.claude, .meter(.weekly, 8))
        let digits = MiniDisplay.credits(count).caption
        #expect(digits == "1234567")
        #expect(wide > short)
        #expect(wide > 120)
        #expect(rotated < 100)
        var strip = MiniStripWidth()
        let creditWidth = strip.fit(CGFloat(wide) / 2, current: 22)
        let meterWidth = CGFloat(rotated) / 2
        strip.holding = true
        #expect(strip.fit(meterWidth, current: creditWidth) == creditWidth)
        #expect(strip.measured == ceil(meterWidth))
        strip.holding = false
        let measured = strip.measured
        #expect(strip.fit(measured, current: creditWidth) == ceil(meterWidth))
        #expect(try width(.deepSeek, .iconOnly) == 44)
        #expect(MiniDisplay.credits(0.5).caption == "<1")
    }
}

extension MiniBarTests {
    @Test
    @MainActor
    func `ChatGPT billing requires the matching login and one explicit date`() throws {
        let context = try #require(JSContext())
        context.evaluateScript("""
        const location = {origin:"https://chatgpt.com", pathname:"/settings/billing"};
        const document = {body:{innerText:"Your plan renews (at $12.34/month) on Oct 11, 2040. " +
          "Billing email user@example.org"}};
        function extract(expected) { \(MiniBillingWeb.chatGPT) }
        """)
        let text = try #require(context.evaluateScript("extract('user@example.org')")?.toString())
        let event = try #require(MiniBillingEvent.chatGPT(text))
        #expect(event == MiniBillingEvent.google("Next payment: Oct 11, 2040"))
        #expect(context.evaluateScript("extract('other@example.org')")?.isNull == true)
        #expect(MiniBillingEvent.chatGPT("Your plan ends on Oct 11, 2040") == .expiration(event.date))
        #expect(MiniBillingEvent.chatGPT(text + " " + text) == nil)
    }

    @Test
    func `verified payment stays exact through the day and only later cycles are estimates`() {
        let date = Date()
        #expect(!MiniBillingCycle.monthly.projects(date, today: date))
        #expect(MiniBillingCycle.monthly.projects(date, today: date.addingTimeInterval(172_800)))
        #expect(!MiniBillingCycle.once.projects(date, today: date.addingTimeInterval(172_800)))
    }
}

extension MiniBarTests {
    @Test
    func `browser billing never follows the wrong Claude login`() throws {
        let raw = """
        [{"provider":"claude","source":"web","usage":{"accountEmail":"primary@example.org",
        "identity":{"accountEmail":"primary@example.org"},"subscriptionRenewsAt":"2040-05-15T12:00:00Z"}}]
        """
        let message = try #require(MiniBrowserBilling.parse(Data(raw.utf8)))
        let primary = try #require(MiniBillingAccount(.claude, email: "primary@example.org"))
        let secondary = try #require(MiniBillingAccount(.claude, email: "secondary@example.org"))
        let other = try #require(MiniBillingAccount(.google, email: primary.email))
        #expect(message.event(for: primary)?.label == "Renews")
        #expect(message.event(for: secondary) == nil)
        #expect(message.event(for: other) == nil)
        let mixed = raw.replacingOccurrences(of: "identity", with: "other")
        #expect(MiniBrowserBilling.parse(Data(mixed.utf8)) == nil)
    }
}

extension MiniBarTests {
    @Test
    func `visible usage checks every five seconds without changing rotation or blocked quotas`() {
        let active = MiniQuota(hourly: nil, weekly: 8)
        let blocked = MiniQuota(hourly: 100, weekly: 0)
        #expect(MiniUsageSchedule.tick == .seconds(5))
        #expect(MiniRotation.interval == .seconds(7))
        #expect(MiniUsageSchedule.interval(for: active, visible: true) == 5)
        #expect(MiniUsageSchedule.interval(for: active, visible: false) == 180)
        #expect(MiniUsageSchedule.interval(for: blocked, visible: true) == 300)
        #expect(MiniUsageSchedule.interval(for: blocked, visible: true, hasCredits: true) == 5)
        #expect(MiniUsageSchedule.interval(for: MiniQuota(nil), visible: true) == 300)
    }

    @Test
    func `slow responses do not double the interval between visible usage checks`() {
        let now = Date()
        let response = now.addingTimeInterval(-1)
        #expect(!MiniUsageSchedule.due(now: now, lastAttempt: nil, snapshot: response, interval: 5))
        #expect(MiniUsageSchedule.due(
            now: now, lastAttempt: now.addingTimeInterval(-5), snapshot: response, interval: 5))
        #expect(!MiniUsageSchedule.due(
            now: now, lastAttempt: now.addingTimeInterval(-120), snapshot: response, interval: 120))
    }
}

extension MiniBarTests {
    @Test
    func `dropdown displays zero limits and preserves a separate Fable allowance`() {
        let row = self.claudeRow("blocked", hourly: 0, weekly: 0, fable: 0)
        #expect(row.dropdownText == "0% w | 0% hourly")
        #expect(row.reportedFable == 0)
        #expect(row.fableLabel == "0% F")
        #expect(MiniReading(id: "missing", label: "Example", provider: .claude).fableLabel == "— F")
        #expect(MiniReading(id: "gemini", label: "Gemini", provider: .gemini).fableLabel == nil)
        #expect(row.fableRemaining == nil)
        let other = self.claudeRow("other", hourly: 25, weekly: 50, fable: 0)
        #expect(other.dropdownText == "50% w | 25% hourly")
        #expect(other.reportedFable == 0)
        #expect(MiniDisplay.claude(other, period: .hourly).caption == "25%")
    }

    @Test
    func `verified expiry is confined to one organization and one grant`() throws {
        let suite = "MiniBarGrant-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let feed = Date(timeIntervalSince1970: 1_900_000_000)
        let verified = feed.addingTimeInterval(-86400)
        defaults.set(["organization": "Example", "feed": feed, "expires": verified], forKey: "miniVerifiedGrant")
        #expect(MiniReading.confirmedExpiry(feed, organization: "Example", defaults: defaults) == verified)
        #expect(MiniReading.confirmedExpiry(feed, organization: "Other", defaults: defaults) == feed)
        let next = feed.addingTimeInterval(2_700_000)
        #expect(MiniReading.confirmedExpiry(next, organization: "Example", defaults: defaults) == next)
    }
}

extension MiniBarTests {
    @Test
    func `Console reuses the authorized helper on each launch before requesting app access`() async throws {
        for _ in 0..<2 {
            let outcome = await MiniPlatformBalance.fetch(
                cookieSource: .auto,
                bundleID: "local.minibar.CodexBar",
                readBalance: {
                    let time = Date().ISO8601Format()
                    return Data("""
                    [{"provider":"claudeplatform","source":"web","usage":{
                    "updatedAt":"\(time)","identity":{"providerID":"claudeplatform","accountOrganization":"Example"},
                    "providerCost":{"updatedAt":"\(time)","balance":0,"used":0,"limit":0,"currencyCode":"USD"}}}]
                    """.utf8)
                },
                fallback: {
                    Issue.record("A fresh helper balance should skip app browser access")
                    return ProviderFetchOutcome(result: .failure(CancellationError()), attempts: [])
                })
            let result = try outcome.result.get()
            #expect(result.usage.providerCost?.balance == 0)
            #expect(result.strategyID == "claudeplatform-web-helper")
        }
    }

    @Test
    func `Console respects cookie settings and falls back if the helper cannot read a balance`() async {
        let mini = "local.minibar.CodexBar"
        let cases: [(ProviderCookieSource?, String)] = [
            (nil, mini), (.off, mini), (.manual, mini), (.auto, "other.app"), (.auto, mini),
        ]
        for (source, bundle) in cases {
            let outcome = await MiniPlatformBalance.fetch(
                cookieSource: source,
                bundleID: bundle,
                readBalance: {
                    #expect(source == .auto && bundle == mini)
                    return Data("[]".utf8)
                },
                fallback: { ProviderFetchOutcome(result: .failure(URLError(.notConnectedToInternet)), attempts: []) })
            guard case let .failure(error) = outcome.result else {
                Issue.record("Missing helper data should preserve the provider's error")
                continue
            }
            #expect((error as? URLError)?.code == .notConnectedToInternet)
        }
    }

    @Test
    func `Console helper only accepts a fresh single Platform web balance`() throws {
        let raw = """
        [{"provider":"claudeplatform","source":"web","usage":{
        "updatedAt":"2040-06-01T12:00:00Z","identity":{"providerID":"claudeplatform","accountOrganization":"Example"},
        "providerCost":{"updatedAt":"2040-06-01T12:00:00Z","balance":42,"used":42,"limit":0,"currencyCode":"USD"}}}]
        """
        let start = try Date("2040-06-01T12:00:00Z", strategy: .iso8601)
        let snapshot = try #require(MiniPlatformBalance.parse(Data(raw.utf8), since: start))
        #expect(snapshot.providerCost?.balance == 42)
        #expect(MiniPlatformBalance.parse(Data(raw.utf8), since: start.addingTimeInterval(10)) == nil)
        for invalid in [
            raw.replacingOccurrences(of: "web", with: "api"),
            raw.replacingOccurrences(of: "claudeplatform", with: "claude"),
            raw.replacingOccurrences(of: "providerID", with: "missing"),
            raw.replacingOccurrences(of: "balance", with: "absent"),
            String(raw.dropLast()) + "," + raw.dropFirst(),
        ] {
            #expect(MiniPlatformBalance.parse(Data(invalid.utf8), since: start) == nil)
        }
    }
}

extension MiniBarTests {
    @Test
    func `calendar separates the day number from time remaining across a year boundary`() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let now = try Date("2039-12-28T22:00:00Z", strategy: .iso8601)
        let renewal = try Date("2040-01-12T08:00:00Z", strategy: .iso8601)
        let grant = try Date("2040-01-03T00:00:00Z", strategy: .iso8601)
        let first = MiniCalendarDate(
            event: .renewal(renewal),
            anchor: grant,
            cycle: .monthly,
            now: now,
            calendar: calendar)
        let second = MiniCalendarDate(
            event: .expiration(grant),
            anchor: nil,
            cycle: .once,
            now: now,
            calendar: calendar)
        #expect(first.day == "12")
        #expect(first.countdown == "15d")
        #expect(second.day == "3")
        #expect(second.countdown == "6d")
        #expect(second.description.contains("Expires"))
    }

    @Test
    func `calendar distinguishes missing manual projected and current dates`() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let now = try Date("2028-02-28T10:00:00Z", strategy: .iso8601)
        let anchor = try Date("2028-01-31T10:00:00Z", strategy: .iso8601)
        func label(_ date: Date?, cycle: MiniBillingCycle = .once) -> MiniCalendarDate {
            MiniCalendarDate(event: nil, anchor: date, cycle: cycle, now: now, calendar: calendar)
        }
        #expect(label(nil).day == "+")
        #expect(label(nil).countdown == "–d")
        #expect(label(now).countdown == "0d")
        #expect(label(now).accessibilityCountdown == "Today")
        #expect(label(anchor).countdown == "Past")
        #expect(label(anchor, cycle: .monthly).day == "29")
        #expect(label(anchor, cycle: .monthly).countdown == "~1d")
    }
}

extension MiniBarTests {
    @Test(arguments: [true, false])
    func `vertical swipes follow the fingers once per gesture with either scrolling setting`(inverted: Bool) {
        var swipe = MiniSwipe()
        func send(_ y: CGFloat, _ phase: NSEvent.Phase, momentum: Bool = false) -> MiniSwipe.Action? {
            swipe.step(
                movement: CGPoint(x: 1, y: inverted ? -y : y),
                input: .trackpad(inverted: inverted),
                phase: phase,
                momentum: momentum,
                time: 1)
        }
        #expect(send(0, .mayBegin) == nil)
        #expect(send(5, .began) == nil)
        #expect(send(2, .changed) == nil)
        #expect(send(4, .changed) == .vertical(1))
        #expect(send(120, .changed) == nil)
        #expect(send(-87, .changed) == nil)
        #expect(send(0, .ended) == nil)
        #expect(send(130, [], momentum: true) == nil)
        #expect(send(-22, .began) == .vertical(-1))
        #expect(send(0, .cancelled) == nil)
        #expect(send(28, .began) == .vertical(1))
    }

    @Test
    func `diagonal jitter waits for an axis and phase free swipes reset after quiet time`() {
        var swipe = MiniSwipe()
        func send(_ x: CGFloat, _ y: CGFloat, _ time: TimeInterval) -> MiniSwipe.Action? {
            swipe.step(
                movement: CGPoint(x: x, y: y),
                input: .trackpad(inverted: true),
                phase: [],
                momentum: false,
                time: time)
        }
        #expect(send(14, -15, 1) == nil)
        #expect(send(1, -8, 1.01) == .vertical(1))
        #expect(send(30, 1, 1.03) == nil)
        #expect(send(1, 18, 1.5) == .vertical(-1))
    }

    @Test
    func `manual switching ends with platform DeepSeek OpenRouter then exhausted Claude`() {
        let first = MiniTarget(tab: .codex)
        let second = MiniTarget(tab: .claude, account: "weeklyOnly")
        let third = MiniTarget(tab: .gemini)
        let active = self.claudeRow("weeklyOnly", hourly: nil, weekly: 8, fable: 0)
        let blocked = self.claudeRow("blocked", hourly: 100, weekly: 0, fable: 75)
        let unknown = self.claudeRow("unknown", hourly: 100, weekly: nil, fable: 0)
        let rows = [blocked, active, unknown]
        let extras = MiniTarget.manualExtras(claude: rows, enabled: { _ in true })
        let last = MiniTarget(tab: .claude, account: "blocked")
        #expect(extras == [.platform, MiniTarget(tab: .deepSeek), MiniTarget(tab: .openRouter), last])
        let all = [first, second, third] + extras
        #expect(MiniTarget.step(1, from: third, in: all) == .platform)
        #expect(MiniTarget.step(-1, from: first, in: all) == last)
        #expect(MiniTarget.step(1, from: last, in: all) == first)
        #expect(MiniTarget.eligibleClaude(rows).map(\.id) == ["weeklyOnly"])
        #expect(MiniTarget.manualExtras(claude: rows, enabled: { $0 == .claude }) == [last])
        #expect(MiniDisplay.manualClaude(blocked, period: .hourly) == .meter(.weekly, 0))
        let resting = self.claudeRow("resting", hourly: 0, weekly: 50, fable: 20)
        #expect(MiniDisplay.manualClaude(resting, period: .weekly) == .meter(.hourly, 0))
    }

    @Test
    func `manual API balances preserve cents and never show a subscription ring`() {
        let row = MiniReading(id: "api", label: "API", provider: .claudeplatform, values: ["$42.00"])
        let value = MiniDisplay.manualClaude(row, period: .weekly)
        #expect(value.caption == "$42")
        #expect(value.ring == nil)
        #expect(MiniDisplay.money("$1.23").caption == "$1.23")
        #expect(MiniDisplay.money("$2.00").caption == "$2")
        #expect(MiniDisplay.money(nil) == .iconOnly)
    }
}

extension MiniBarTests {
    @Test
    func `menu scroll hit testing includes the top edge and excludes adjacent icons and other screens`() {
        let button = CGRect(x: -310, y: 1054, width: 50, height: 24)
        func hit(_ x: CGFloat, _ y: CGFloat) -> Bool {
            MiniHoverRegion.contains(CGPoint(x: x, y: y), button: button, screenTop: 1080)
        }
        #expect(hit(-300, 1063))
        #expect(hit(-300, 1078))
        #expect(hit(-300, 1080))
        #expect(!hit(-300, 1081))
        #expect(!hit(-260, 1075))
        #expect(!hit(-311, 1075))
        #expect(!hit(-302, 1053))
        #expect(!hit(300, 1064))
        #expect(!MiniHoverRegion.contains(CGPoint(x: -280, y: 1100), button: button, screenTop: 1100))
    }

    @Test
    func `a light vertical flick can begin without a local window or a began phase`() {
        var swipe = MiniSwipe()
        func sample(_ y: CGFloat) -> MiniSwipe.Action? {
            swipe.step(
                movement: CGPoint(x: 0, y: y),
                input: .trackpad(inverted: true),
                phase: .changed,
                momentum: false,
                time: 1)
        }
        #expect(sample(-3) == nil)
        #expect(sample(-6) == .vertical(1))
        #expect(sample(-40) == nil)
    }
}

extension MiniBarTests {
    @Test
    func `swipes cover menu titles empty space and other status icons but stop at the app boundary`() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        func hit(_ x: CGFloat, _ y: CGFloat) -> Bool {
            MiniHoverRegion.inMenuBar(CGPoint(x: x, y: y), screen: screen, height: 24)
        }
        #expect(hit(0, 900))
        #expect(hit(70, 882))
        #expect(hit(720, 888))
        #expect(hit(1439, 877))
        #expect(!hit(350, 876))
        #expect(!hit(400, 500))
        #expect(!hit(-1, 899))
        #expect(!hit(130, 901))
    }

    @Test
    func `menu bar gestures respect the height and origin of the display under the pointer`() {
        let secondary = CGRect(x: -1728, y: -210, width: 1728, height: 1117)
        let pointer = CGPoint(x: -600, y: 875)
        #expect(MiniHoverRegion.inMenuBar(pointer, screen: secondary, height: 37))
        #expect(!MiniHoverRegion.inMenuBar(pointer, screen: secondary, height: 24))
        #expect(!MiniHoverRegion.inMenuBar(pointer, screen: secondary, height: 0))
        #expect(!MiniHoverRegion.inMenuBar(CGPoint(x: 30, y: 890), screen: secondary, height: 37))
    }
}

extension MiniBarTests {
    @Test(arguments: [true, false])
    func `swipe holds across the menu bar until the pointer exits`(startOnIcon: Bool) {
        var hold = MiniRotationHold()
        hold = hold.updated(onButton: startOnIcon, inMenuBar: true, swipe: true)
        #expect(hold.swiped)
        for onIcon in [false, true, false, false] {
            hold = hold.updated(onButton: onIcon, inMenuBar: true)
            #expect(hold.onButton == onIcon)
            #expect(!hold.allowsRotation(paused: false, menuOpen: false))
        }
        hold = hold.updated(onButton: false, inMenuBar: true, swipe: true)
        #expect(hold.isHolding)
        hold = hold.updated(onButton: false, inMenuBar: false)
        #expect(hold.allowsRotation(paused: false, menuOpen: false))
        #expect(!hold.allowsRotation(paused: true, menuOpen: false))
        #expect(!hold.allowsRotation(paused: false, menuOpen: true))
        #expect(MiniRotation.interval == .seconds(7))
        #expect(!hold.updated(onButton: false, inMenuBar: true).isHolding)
    }

    @Test
    func `passing over the bar without swiping only holds on the icon`() {
        let bar = MiniRotationHold().updated(onButton: false, inMenuBar: true)
        #expect(!bar.isHolding)
        let icon = bar.updated(onButton: true, inMenuBar: true)
        #expect(icon.isHolding)
        #expect(!icon.swiped)
        #expect(!icon.updated(onButton: false, inMenuBar: true).isHolding)
    }
}

extension MiniBarTests {
    @Test
    func `a swipe hold survives stationary pointer and transient menu bar geometry changes`() {
        var exit = MiniBarExit()
        let start = CGPoint(x: 400, y: 875)
        let alongside = CGPoint(x: 700, y: 878)
        let below = CGPoint(x: 700, y: 812)
        func confirmed(at point: CGPoint, inside: Bool, now: TimeInterval) -> Bool {
            exit.confirmed(at: point, inside: inside, now: now)
        }
        #expect(!confirmed(at: start, inside: true, now: 0))
        #expect(!confirmed(at: start, inside: false, now: 15))
        #expect(!confirmed(at: start, inside: false, now: 35))
        #expect(!confirmed(at: alongside, inside: false, now: 36))
        #expect(!confirmed(at: alongside, inside: true, now: 36.1))
        #expect(!confirmed(at: alongside, inside: true, now: 55))
        #expect(!confirmed(at: below, inside: false, now: 56))
        #expect(confirmed(at: below, inside: false, now: 56.2))
    }
}

extension MiniBarTests {
    @Test
    func `pending and stale Claude rows stay visible without advertising blocked quota`() {
        let pending = MiniReading(id: "pending", label: "Example", provider: .claude)
        var blocked = self.claudeRow("blocked", hourly: 77, weekly: 0, fable: 0)
        #expect(pending.visibleClaudeByDefault)
        #expect(!blocked.visibleClaudeByDefault)
        blocked.stale = true
        #expect(blocked.visibleClaudeByDefault)
        #expect(MiniTarget.eligibleClaude([pending, blocked]).isEmpty)
        #expect(MiniDisplay.manualClaude(blocked, period: .hourly) == .iconOnly)
    }

    @Test
    func `only the selected Claude account gets fast polling`() {
        func visible(_ id: String?) -> Bool {
            MiniUsageSchedule.isVisible(
                .claude, selected: .claude, selectedClaude: id, accountEmail: "Example@example.org")
        }
        #expect(visible("example@example.org"))
        #expect(!visible("other@example.org"))
        #expect(!visible(MiniTarget.platform.account))
        #expect(!visible(nil))
        #expect(MiniUsageSchedule.isVisible(.codex, selected: .codex, selectedClaude: nil, accountEmail: nil))
        #expect(!MiniUsageSchedule.isVisible(.gemini, selected: .codex, selectedClaude: nil, accountEmail: nil))
    }
}
