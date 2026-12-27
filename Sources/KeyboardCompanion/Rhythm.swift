import Charts
import CompanionCore
import SwiftUI

/// When you type: by hour of the day, and how long each day.
struct RhythmView: View {
    @EnvironmentObject private var model: CompanionModel
    @Binding var period: CountsStore.Period
    @Binding var source: CountsStore.Source
    @Binding var board: Keyboard?
    @State private var hoveredHour: String?
    @State private var hoveredDay: String?

    private static let hours = (0..<24).map { String(format: "%02d", $0) }

    var body: some View {
        let _ = model.totalsVersion
        let source = model.source(source, of: board, watched: true), store = model.totals(board)
        let hourly = store.hourly(period, source: source)
        let perDay = hourly.presses.map { hourly.days > 0 ? $0 / hourly.days : 0 }
        let days = store.daily(last: 14, source: source)
        let today = days.last
        let typed = days.dropLast().filter { $0.activeMinutes > 0 }.map(\.activeMinutes)
        Page(title: "Rhythm", note: "When you type, and for how long") {
            SourcePicker(source: $source, board: $board, watched: true)
            PeriodPicker(period: $period)
        } content: {
            HStack(spacing: Theme.gap) {
                StatTile(title: "Typing today", value: Words.duration(today?.activeMinutes ?? 0), detail: "\((today?.presses ?? 0).formatted()) presses")
                StatTile(title: "A usual day", value: typed.isEmpty ? "–" : Words.duration(typed.reduce(0, +) / typed.count),
                         detail: typed.isEmpty ? "after your first full day" : "average of the days you typed")
                StatTile(title: "Busiest hours", value: busiest(perDay) ?? "–", detail: period == .today ? "today" : period == .week ? "in the last 7 days" : "of all time")
            }
            Card(title: hourly.days > 1 ? "Presses by hour, average day" : "Presses by hour") {
                Chart {
                    ForEach(0..<24, id: \.self) { hour in
                        BarMark(x: .value("Hour", Self.hours[hour]), y: .value("Presses", perDay[hour]), width: .fixed(22))
                            .foregroundStyle(Theme.data.opacity(hoveredHour == nil || hoveredHour == Self.hours[hour] ? 1 : 0.4))
                            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4))
                    }
                    if let hoveredHour, let hour = Self.hours.firstIndex(of: hoveredHour) {
                        RuleMark(x: .value("Hour", hoveredHour))
                            .foregroundStyle(.clear)
                            .annotation(position: .top, overflowResolution: .init(x: .fit, y: .fit)) {
                                ChartTip(title: "\(hoveredHour):00 to \(hoveredHour):59", lines: ["\(perDay[hour].formatted()) presses"])
                            }
                    }
                }
                .chartXSelection(value: $hoveredHour)
                .chartXAxis {
                    AxisMarks(values: stride(from: 0, to: 24, by: 3).map { Self.hours[$0] }) { value in
                        AxisValueLabel { Text("\(value.as(String.self) ?? ""):00") }
                    }
                }
                .chartYAxis { quietAxis() }
            }
            .frame(height: 250)
            Card(title: "Typing time by day, last 14 days",
                 info: "A minute counts as typing when it has \(CountsStore.activeMinutePresses) or more presses. Only typing while the app was open is timed.") {
                Chart {
                    ForEach(days, id: \.day) { day in
                        BarMark(x: .value("Day", day.day), y: .value("Hours", Double(day.activeMinutes) / 60), width: .fixed(24))
                            .foregroundStyle(Theme.data.opacity(hoveredDay == nil || hoveredDay == day.day ? 1 : 0.4))
                            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4))
                    }
                    if let hoveredDay, let day = days.first(where: { $0.day == hoveredDay }) {
                        RuleMark(x: .value("Day", hoveredDay))
                            .foregroundStyle(.clear)
                            .annotation(position: .top, overflowResolution: .init(x: .fit, y: .fit)) {
                                ChartTip(title: Words.day(day.day), lines: [Words.duration(day.activeMinutes), "\(day.presses.formatted()) presses"])
                            }
                    }
                }
                .chartXSelection(value: $hoveredDay)
                .chartXAxis {
                    AxisMarks(values: days.map(\.day)) { value in
                        let key = value.as(String.self) ?? ""
                        AxisValueLabel {
                            Text(key == today?.day ? "Today" : Words.weekday(key))
                        }
                    }
                }
                .chartYAxis { quietAxis { "\($0.formatted(.number.precision(.fractionLength(0...1)))) h" } }
            }
            .frame(height: 230)
        }
    }

    /// The two hours in a row with the most presses, such as "10:00–12:00".
    private func busiest(_ perDay: [Int]) -> String? {
        guard perDay.contains(where: { $0 > 0 }) else { return nil }
        var best = 0
        for h in 0..<23 where perDay[h] + perDay[h + 1] > perDay[best] + perDay[best + 1] { best = h }
        return String(format: "%02d:00–%02d:00", best, best + 2)
    }
}
