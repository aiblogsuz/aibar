import CodexBarCore
import SwiftUI

struct MiniCalendarDate {
    enum Urgency: Equatable {
        case unset
        case past
        case urgent
        case normal
    }

    let date: Date?
    let day: String
    let countdown: String
    let accessibilityCountdown: String
    let description: String
    let isEstimated: Bool
    let urgency: Urgency

    init(
        event: MiniBillingEvent?,
        anchor: Date?,
        cycle: MiniBillingCycle,
        now: Date,
        calendar: Calendar = .current)
    {
        let estimated = event == nil && cycle.projects(anchor, today: now, calendar: calendar)
        self.isEstimated = estimated
        self.date = event?.date ?? anchor.map { cycle.next(after: $0, today: now, calendar: calendar) }
        guard let date = self.date else {
            self.day = "+"
            self.countdown = "–d"
            self.accessibilityCountdown = "No payment date set"
            self.description = String(localized: "Set payment date", table: "MiniBar")
            self.urgency = .unset
            return
        }
        self.day = String(calendar.component(.day, from: date))
        let start = calendar.startOfDay(for: now)
        let target = calendar.startOfDay(for: date)
        let delta = calendar.dateComponents([.day], from: start, to: target).day ?? 0
        if delta < 0 {
            self.countdown = "Past"
            self.accessibilityCountdown = "Past due"
            self.urgency = .past
        } else if delta == 0 {
            self.countdown = estimated ? "~0d" : "0d"
            self.accessibilityCountdown = estimated ? "Estimated today" : "Today"
            self.urgency = .urgent
        } else {
            let label = (estimated ? "~" : "") + "\(delta)d"
            self.countdown = label
            self.accessibilityCountdown = estimated ? "Estimated \(delta) days" : "\(delta) days"
            self.urgency = delta <= 3 ? .urgent : .normal
        }
        let action = event?.label ?? (estimated ? "Estimated renewal" : "Payment")
        self.description = action + " " + date.formatted(date: .long, time: .omitted)
    }
}

struct MiniCalendarLabel: View {
    let reading: MiniCalendarDate
    let tint: Color
    var isHovered = false
    var isEditing = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isUnset = self.reading.date == nil

        HStack(spacing: 6) {
            VStack(spacing: 0) {
                Rectangle()
                    .fill(isUnset ? self.tint.opacity(0.28) : self.tint)
                    .frame(height: 5)
                Text(verbatim: self.reading.day)
                    .font(.system(size: isUnset ? 11 : 10, weight: isUnset ? .semibold : .bold, design: .rounded))
                    .foregroundStyle(isUnset ? Color.secondary : Color.primary)
                    .offset(y: isUnset ? -0.5 : 0)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(isUnset ? Color.clear : self.tint.opacity(0.12))
            }
            .frame(width: 20, height: 20)
            .clipShape(.rect(cornerRadius: 4))
            .overlay {
                if isUnset {
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(
                            self.tint.opacity(0.45),
                            style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                } else {
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(self.tint.opacity(0.65), lineWidth: 1)
                }
            }
            .overlay(alignment: .top) {
                HStack(spacing: 8) {
                    ForEach(0..<2, id: \.self) { _ in
                        Capsule()
                            .fill(isUnset ? self.tint.opacity(0.45) : self.tint)
                            .frame(width: 2, height: 4)
                    }
                }
                .offset(y: -2)
            }
            .animation(
                self.reduceMotion ? nil : .timingCurve(0.23, 1, 0.32, 1, duration: 0.12),
                value: self.isHovered)

            Text(verbatim: self.reading.countdown)
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(self.countdownColor)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(width: 28, alignment: .trailing)
        }
        .frame(width: 54, alignment: .trailing)
        .frame(minHeight: 30)
        .contentShape(Rectangle())
    }

    private var countdownColor: Color {
        switch self.reading.urgency {
        case .unset:
            Color.secondary
        case .past, .urgent:
            Color(red: 0xCF / 255, green: 0x8D / 255, blue: 0x73 / 255)
        case .normal:
            Color.primary
        }
    }
}

struct MiniAccountList<Content: View, Editor: View>: View {
    static var billingRailWidth: CGFloat {
        54
    }

    let rows: [MiniReading]
    let editingID: String?
    let dateFor: (MiniReading) -> MiniCalendarDate
    let edit: (MiniReading) -> Void
    @ViewBuilder let content: (MiniReading) -> Content
    @ViewBuilder let editor: (MiniReading) -> Editor

    @State private var hoveredRowID: String?
    @State private var hoveredBillingID: String?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        rows: [MiniReading],
        editingID: String?,
        dateFor: @escaping (MiniReading) -> MiniCalendarDate,
        edit: @escaping (MiniReading) -> Void,
        @ViewBuilder content: @escaping (MiniReading) -> Content,
        @ViewBuilder editor: @escaping (MiniReading) -> Editor)
    {
        self.rows = rows
        self.editingID = editingID
        self.dateFor = dateFor
        self.edit = edit
        self.content = content
        self.editor = editor
    }

    init(
        rows: [MiniReading],
        editingID: String?,
        dateFor: @escaping (MiniReading) -> MiniCalendarDate,
        edit: @escaping (MiniReading) -> Void,
        @ViewBuilder content: @escaping (MiniReading) -> Content) where Editor == EmptyView
    {
        self.init(
            rows: rows,
            editingID: editingID,
            dateFor: dateFor,
            edit: edit,
            content: content,
            editor: { _ in EmptyView() })
    }

    var body: some View {
        let billed = self.rows.filter(\.hasBillingDate)
        VStack(spacing: 0) {
            ForEach(self.rows) { row in
                if row.id != self.rows.first?.id {
                    Rectangle().fill(Color(red: 0x37 / 255, green: 0x3A / 255, blue: 0x40 / 255)).frame(height: 1)
                }
                let tint = self.color(row, in: billed)
                let isEditing = self.editingID == row.id
                VStack(spacing: 0) {
                    HStack(alignment: .center, spacing: 6) {
                        if billed.count > 1, row.hasBillingDate {
                            Circle()
                                .fill(tint)
                                .frame(width: 6, height: 6)
                        }
                        self.content(row)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if row.hasBillingDate {
                            Rectangle()
                                .fill(Color(red: 0x37 / 255, green: 0x3A / 255, blue: 0x40 / 255))
                                .frame(width: 1, height: 14)
                                .accessibilityHidden(true)
                            self.dateButton(row, tint: tint, isEditing: isEditing)
                        } else if row.provider != .openrouter, row.provider != .deepseek {
                            Color.clear
                                .frame(width: Self.billingRailWidth + 7, height: 1)
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .center)
                    .contentShape(Rectangle())
                    .background(self.rowHighlight(row, tint: tint, isEditing: isEditing), in: .rect(cornerRadius: 7))
                    .onHover { self.updateRowHover(row, active: $0) }

                    if isEditing {
                        self.editor(row)
                            .transition(
                                self.reduceMotion
                                    ? .opacity
                                    : .opacity.combined(with: .move(edge: .top)))
                    }
                }
            }
        }
        .animation(
            self.reduceMotion
                ? .easeOut(duration: 0.10)
                : .timingCurve(0.23, 1, 0.32, 1, duration: 0.22),
            value: self.editingID)
    }

    private func dateButton(_ row: MiniReading, tint: Color, isEditing: Bool) -> some View {
        let date = self.dateFor(row)
        let isHovered = self.hoveredBillingID == row.id
        let hint = row.label + " · " + date.description + " (" + date.accessibilityCountdown + ")"
        return Button {
            self.edit(row)
        } label: {
            MiniCalendarLabel(
                reading: date,
                tint: tint,
                isHovered: isHovered,
                isEditing: isEditing)
                .background(
                    self.billingHighlight(tint: tint, isHovered: isHovered, isEditing: isEditing),
                    in: .rect(cornerRadius: 6))
                .overlay {
                    if isEditing {
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(tint.opacity(0.55), lineWidth: 1)
                    }
                }
        }
        .buttonStyle(.plain)
        .frame(width: Self.billingRailWidth)
        .frame(minHeight: 30)
        .onHover { self.updateBillingHover(row, active: $0) }
        .accessibilityLabel(hint)
        .accessibilityValue(date.accessibilityCountdown)
        .help(hint)
    }

    private func color(_ row: MiniReading, in billed: [MiniReading]) -> Color {
        let dark = self.scheme == .dark
        if row.provider == .claudeplatform {
            return dark ? Color(red: 1, green: 0.74, blue: 0.5) : Color(red: 0.77, green: 0.38, blue: 0.1)
        }
        switch billed.firstIndex(where: { $0.id == row.id }) {
        case 1: return dark ? Color(red: 0.76, green: 0.68, blue: 1) : Color(red: 0.51, green: 0.36, blue: 0.82)
        case 2: return .teal
        default: return dark ? Color(red: 0.52, green: 0.78, blue: 1) : .blue
        }
    }

    private func rowHighlight(_ row: MiniReading, tint: Color, isEditing: Bool) -> Color {
        let dark = self.scheme == .dark
        let isHovered = self.hoveredRowID == row.id && self.hoveredBillingID != row.id
        if isEditing {
            return tint.opacity(dark ? 0.08 : 0.05)
        }
        if isHovered {
            return tint.opacity(dark ? 0.10 : 0.08)
        }
        return .clear
    }

    private func billingHighlight(tint: Color, isHovered: Bool, isEditing: Bool) -> Color {
        let dark = self.scheme == .dark
        if isEditing {
            return tint.opacity(dark ? 0.18 : 0.14)
        }
        if isHovered {
            return tint.opacity(dark ? 0.12 : 0.09)
        }
        return .clear
    }

    private func updateRowHover(_ row: MiniReading, active: Bool) {
        if active {
            self.hoveredRowID = row.id
        } else if self.hoveredRowID == row.id {
            self.hoveredRowID = nil
        }
    }

    private func updateBillingHover(_ row: MiniReading, active: Bool) {
        if active {
            self.hoveredBillingID = row.id
            self.hoveredRowID = row.id
        } else if self.hoveredBillingID == row.id {
            self.hoveredBillingID = nil
        }
    }
}
