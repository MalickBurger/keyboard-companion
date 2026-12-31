import Charts
import CompanionCore
import SwiftUI

/// How full the Toucan2's two batteries are, how long they will last, and how long each charge did.
struct BatteryView: View {
    typealias Span = BatteryHistory.Span

    @EnvironmentObject private var model: CompanionModel
    @AppStorage("batterySpan") private var chosen = Span.week
    /// Set for the preview pictures.
    var showing: Span?
    private var span: Span { showing ?? chosen }
    /// Where the pointer is; set from the start for the preview pictures.
    @State var hovered: Date?

    private static let left = Theme.data
    private static let right = Theme.dynamic(light: 0x1B64BE, dark: 0x3987E5)
    private static func color(_ half: Batteries.Half) -> Color { half == .left ? left : right }

    var body: some View {
        let _ = model.totalsVersion
        let history = model.batteryHistory
        Page(title: "Battery", note: "How long the two halves of the Toucan2 last · all your Macs together") {
            Segmented(selection: showing.map { .constant($0) } ?? $chosen).frame(width: 390)
        } content: {
            HStack(spacing: Theme.gap) {
                ForEach(Batteries.Half.allCases, id: \.self) { half in
                    level(half, history)
                    lasts(half, history)
                }
            }
            chart(history).frame(height: 330)
            table(history)
        }
    }

    // MARK: Now

    private func level(_ half: Batteries.Half, _ history: BatteryHistory) -> StatTile {
        let title = "\(half.rawValue) half"
        switch history.cable(half) {
        case .plugged: return StatTile(title: title, value: "On the cable", detail: "its level shows once that is out")
        case .charging: return StatTile(title: title, value: "Charging", detail: "its level shows once the cable is out")
        case .full: return StatTile(title: title, value: "Full", detail: "you can take the cable out")
        case .out: break
        }
        guard let last = history.current(half)?.to else { return StatTile(title: title, value: "–", detail: "after you typed on it") }
        return StatTile(title: title, value: "\(last.level)%", detail: "as of \(Self.moment(last.at))")
    }

    private func lasts(_ half: Batteries.Half, _ history: BatteryHistory) -> StatTile {
        let title = "\(half.rawValue) runs out in"
        if history.cable(half) != .out { return StatTile(title: title, value: "–", detail: "while the cable is in") }
        guard let end = history.runsOut(half), let days = history.daysLeft(half) else {
            return StatTile(title: title, value: "–", detail: "after a few days of typing")
        }
        if days < 1 { return StatTile(title: title, value: "Today", detail: "charge it now") }
        return StatTile(title: title, value: "About \(BatteryHistory.roughly(days))", detail: "around \(end.formatted(.dateTime.weekday(.wide).day().month(.wide)))")
    }

    private static func moment(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .shortened) : date.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }

    // MARK: Over time

    private func chart(_ history: BatteryHistory) -> some View {
        let from = history.start(of: span)
        let shown = history.charges.filter { $0.to.at >= from }
        return Card(title: "How full they are",
                    info: "The numbers come from the voltage, so take them as give or take 10%. A new line starts where a half was charged. On the cable a half reads too high, so that isn't drawn. When nothing said that there was a cable, a rise of ten or more counts as a charge. A half only charges with its power switch on.") {
            HStack(spacing: 14) {
                ForEach(Batteries.Half.allCases, id: \.self) { half in
                    key("\(half.rawValue) half") { RoundedRectangle(cornerRadius: 1).fill(Self.color(half)).frame(width: 14, height: 3) }
                }
                key("New firmware") { Rectangle().fill(Color.secondary).frame(width: 1, height: 12) }
            }
        } content: {
            Chart {
                ForEach(history.updates.filter { $0 >= from }, id: \.self) { date in
                    RuleMark(x: .value("New firmware", date)).foregroundStyle(Color.secondary.opacity(0.5)).lineStyle(StrokeStyle(lineWidth: 1))
                }
                ForEach(shown) { charge in
                    ForEach(Self.drawn(charge, from: from), id: \.at) { point in
                        LineMark(x: .value("Time", point.at), y: .value("Percent", point.level), series: .value("Charge", charge.id))
                            .foregroundStyle(Self.color(charge.half))
                            .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    }
                    if let end = charge.isCurrent ? charge.to : nil {
                        PointMark(x: .value("Time", end.at), y: .value("Percent", end.level))
                            .foregroundStyle(Self.color(charge.half))
                            .symbolSize(56)
                    }
                }
                if let hovered, !shown.isEmpty {
                    RuleMark(x: .value("Time", hovered))
                        .foregroundStyle(Color.secondary)
                        .lineStyle(StrokeStyle(lineWidth: 1))
                        .annotation(position: .top, overflowResolution: .init(x: .fit, y: .fit)) { tip(at: hovered, history, from: from) }
                }
            }
            .chartXSelection(value: $hovered)
            .chartXScale(domain: from...history.asOf)
            .chartYScale(domain: 0...100)
            .chartXAxis {
                if let hours = history.hours(of: span) {
                    AxisMarks(values: hours) { value in
                        AxisValueLabel(anchor: .top) { Text((value.as(Date.self) ?? from).formatted(.dateTime.hour().minute())) }
                    }
                } else {
                    AxisMarks(values: span == .week ? .stride(by: .day) : .automatic(desiredCount: 7)) { value in
                        AxisValueLabel { Text((value.as(Date.self) ?? from).formatted(.dateTime.day().month(.abbreviated))) }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(values: [0, 25, 50, 75, 100]) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(Color.primary.opacity(0.08))
                    AxisValueLabel { Text("\(value.as(Int.self) ?? 0)%") }
                }
            }
            .overlay {
                if history.charges.isEmpty {
                    Text("The lines start once you type on the Toucan2 with this app open.").foregroundStyle(.secondary)
                } else if shown.isEmpty {
                    Text("Nothing in the last \(span.rawValue). The levels come in while the Toucan2 is on and this app is open.").foregroundStyle(.secondary)
                }
            }
        }
    }

    private func key<Mark: View>(_ name: String, @ViewBuilder mark: () -> Mark) -> some View {
        HStack(spacing: 6) {
            mark()
            Text(name).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func tip(at date: Date, _ history: BatteryHistory, from: Date) -> ChartTip {
        var lines: [String] = []
        for half in Batteries.Half.allCases {
            if let level = history.level(half, at: date) { lines.append("\(half.rawValue) \(level)%") }
        }
        if let update = history.update(at: date, since: from) {
            lines.append("New firmware at \(update.formatted(date: .omitted, time: .shortened))")
        }
        return ChartTip(title: date.formatted(.dateTime.weekday(.wide).day().month(.wide).hour().minute()), lines: lines)
    }

    /// The part of a charge that shows, with no more points than can be told apart.
    private static func drawn(_ charge: BatteryHistory.Charge, from: Date) -> [BatteryHistory.Point] {
        let points = BatteryHistory.line(of: charge, from: from), step = max(1, points.count / 80)
        return points.enumerated().filter { $0.offset % step == 0 || $0.offset == points.count - 1 }.map(\.element)
    }

    // MARK: Each charge

    private static let widths: [CGFloat] = [110, 170, 130, 150, 150]

    private func table(_ history: BatteryHistory) -> some View {
        Card(title: "Each charge", info: "What a full one would last goes by how much of it you used, once that is a fifth. If it gets shorter over the months, the battery is wearing out. Only typing while the app was open is timed.") {
            VStack(spacing: 0) {
                row(["Half", "Charged", "Used", "Lasted", "Typing in it"], last: "A full one would last", dot: nil).foregroundStyle(.secondary)
                ForEach(history.charges.suffix(20).reversed()) { charge in
                    Divider().opacity(0.6)
                    row([charge.half.rawValue, charged(charge, history), "\(charge.from.level)% to \(charge.to.level)%",
                         charge.isCurrent ? "\(length(charge.days)) so far" : length(charge.days), charge.typed > 0 ? Words.duration(charge.typed) : "–"],
                        last: charge.wholeDays.map { "About \(BatteryHistory.roughly($0))" } ?? "–", dot: Self.color(charge.half))
                }
                if history.charges.isEmpty {
                    Divider().opacity(0.6)
                    Text("Nothing yet").foregroundStyle(.secondary).frame(height: 34).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    /// When a charge began. The first one of a half began before there was anything to go by.
    private func charged(_ charge: BatteryHistory.Charge, _ history: BatteryHistory) -> String {
        let day = charge.from.at.formatted(.dateTime.day().month(.abbreviated).year())
        return history.charges.first { $0.half == charge.half } == charge ? "Before \(day)" : day
    }

    private func length(_ days: Double) -> String { days < 1 ? "Under a day" : BatteryHistory.roughly(days) }

    private func row(_ texts: [String], last: String, dot: Color?) -> some View {
        HStack(spacing: 12) {
            ForEach(texts.indices, id: \.self) { index in
                HStack(spacing: 7) {
                    if index == 0 { Circle().fill(dot ?? .clear).frame(width: 8, height: 8) }
                    Text(texts[index]).lineLimit(1)
                }
                .frame(width: Self.widths[index], alignment: .leading)
            }
            Text(last).lineLimit(1)
            Spacer(minLength: 0)
        }
        .font(.callout)
        .monospacedDigit()
        .frame(height: 34)
        .accessibilityElement(children: .combine)
    }
}
