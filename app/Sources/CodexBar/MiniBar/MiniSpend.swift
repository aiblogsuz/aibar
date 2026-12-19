import Charts
import CodexBarCore
import SwiftUI

struct MiniMonth {
    let start: Date
    let days: Int
    var values: [Int: Double] = [:]

    init(date: Date, calendar: Calendar = .current) {
        self.start = calendar.dateInterval(of: .month, for: date)?.start ?? date
        self.days = calendar.range(of: .day, in: .month, for: date)?.count ?? 31
    }

    mutating func add(_ amount: Double, date: Date, calendar: Calendar = .current) {
        guard amount.isFinite, calendar.isDate(date, equalTo: self.start, toGranularity: .month) else { return }
        self.values[calendar.component(.day, from: date), default: 0] += amount
    }

    var total: Double {
        self.values.values.reduce(0, +)
    }
}

struct MiniSpend: View {
    let controller: MiniBarController
    @State private var offset = 0
    @State private var selectedDay: Int?
    @State private var api = false

    private var source: UsageProvider {
        self.api && self.controller.selection == .claude ? .claudeplatform : self.controller.provider
    }

    private var month: MiniMonth {
        let date = Calendar.current.date(byAdding: .month, value: self.offset, to: Date()) ?? Date()
        return MiniMonth(date: date)
    }

    private var report: CostUsageTokenSnapshot? {
        self.controller.store.presentationSnapshot(for: self.source)?.costUsage
            ?? self.controller.store.tokenSnapshot(for: self.source)
    }

    private var series: MiniMonth {
        var month = self.month
        if self.source == .codex {
            for event in self.controller.store.credits?.events ?? [] {
                month.add(event.creditsUsed, date: event.date)
            }
            if !month.values.isEmpty { return month }
        }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy-MM-dd"
        for entry in self.report?.daily ?? [] {
            guard let date = parser.date(from: entry.date), let cost = entry.costUSD else { continue }
            month.add(cost, date: date)
        }
        return month
    }

    private var platformTotal: String? {
        guard self.source == .claudeplatform, self.offset == 0 else { return nil }
        return self.controller.store.presentationSnapshot(for: .claudeplatform)?
            .details.flatMap(\.rows).first { $0.label == "This month (UTC)" }?.value
    }

    var body: some View {
        let month = self.series
        let credits = self.source == .codex && self.controller.store.credits?.events.contains {
            Calendar.current.isDate($0.date, equalTo: month.start, toGranularity: .month)
        } == true
        VStack(spacing: 10) {
            if self.controller.selection == .claude {
                Picker("Source", selection: self.$api) {
                    Text(String(localized: "Claude", table: "MiniBar")).tag(false)
                    Text(String(localized: "API", table: "MiniBar")).tag(true)
                }.labelsHidden().pickerStyle(.segmented)
            }
            HStack {
                Button { self.offset -= 1 } label: { Image(systemName: "chevron.left") }
                    .accessibilityLabel(String(localized: "Previous month", table: "MiniBar"))
                Text(month.start.formatted(.dateTime.month(.wide).year())).fontWeight(.medium)
                Button { self.offset += 1 } label: { Image(systemName: "chevron.right") }
                    .disabled(self.offset == 0).accessibilityLabel(String(localized: "Next month", table: "MiniBar"))
                Spacer()
                if let total = self.platformTotal {
                    Text(total)
                        .monospacedDigit()
                        .fontWeight(.semibold)
                } else if !month.values.isEmpty {
                    let number = self.selectedDay.flatMap { month.values[$0] } ?? month.total
                    Text(credits ? "\(MiniDisplay.credits(number).caption) credits" :
                        number.formatted(.currency(code: self.report?.currencyCode ?? "USD")))
                        .monospacedDigit().fontWeight(.semibold)
                }
            }
            if !month.values.isEmpty {
                Chart(month.values.keys.sorted(), id: \.self) { day in
                    BarMark(x: .value("Day", day), y: .value("Spend", month.values[day] ?? 0), width: .ratio(0.77))
                        .cornerRadius(2)
                        .foregroundStyle(Color.accentColor.opacity(self.selectedDay == nil || self.selectedDay == day
                                ? 0.95 : 0.36))
                }
                .chartXScale(domain: 0.5...(Double(month.days) + 0.5))
                .chartXAxis {
                    AxisMarks(values: [1, 8, 15, 22, month.days]) {
                        AxisValueLabel()
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) {
                        AxisGridLine()
                            .foregroundStyle(Color.primary.opacity(0.10))
                        AxisValueLabel()
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .chartXSelection(value: self.$selectedDay)
                .frame(height: 105)
                Text(credits ? "Recorded credits by day" :
                    (self.source == .claude || self.source == .antigravity || self.source == .codex
                        ? "Local cost estimates · recorded days only" : "Reported spend · recorded days only"))
                    .foregroundStyle(.secondary)
            } else if let total = self.platformTotal,
                      let amount = Double(total.filter { $0.isNumber || $0 == "." })
            {
                Chart {
                    BarMark(x: .value("Spend", amount), y: .value("Month", "UTC")).cornerRadius(3)
                }.chartYAxis(.hidden).frame(height: 44)
            } else {
                Text(self.controller.store.tokenRefreshInFlight.contains(self.source.instanceID)
                    ? "Loading spending history…" : "No spending data for this month")
                    .foregroundStyle(.secondary).padding(.vertical, 12)
            }
        }
        .font(.caption)
        .buttonStyle(.plain)
        .onChange(of: self.offset) { self.selectedDay = nil }
        .task(id: self.source) {
            guard [.claude, .codex, .antigravity, .gemini].contains(self.source) else { return }
            if !self.controller.settings.costUsageEnabled { self.controller.settings.costUsageEnabled = true }
            await self.controller.store.refreshTokenUsageNow(for: self.source, force: false)
        }
    }
}
