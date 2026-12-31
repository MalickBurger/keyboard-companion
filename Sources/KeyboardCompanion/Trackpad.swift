import Charts
import CompanionCore
import SwiftUI

/// How well the Toucan2's pointer gets where you want it, how that changes over the weeks, and what your hand does on
/// the pad.
struct TrackpadView: View {
    @EnvironmentObject private var model: CompanionModel
    @Binding var period: CountsStore.Period
    @Binding var source: CountsStore.Source
    /// Other totals, for the preview pictures.
    var pretend: CountsStore?

    /// What the parts say that only newer firmware counts.
    static let notYet = "Nothing yet. This fills up as you use the trackpad\nwith the newest firmware on both halves."
    /// Too short, next to the orange that is too far.
    static let short = Theme.dynamic(light: 0x1B64BE, dark: 0x3987E5)

    var body: some View {
        let _ = model.totalsVersion
        let source = model.source(source, of: .toucan, watched: true), store = pretend ?? model.totals(.toucan)
        let totals = store.trackpad(period, source: source), history = store.trackpadHistory(source: source)
        // Older firmware counts only how often it went too far.
        let first: TrackpadMeasure = totals.value(.firstTime) == nil && totals.value(.tooFar) != nil ? .tooFar : .firstTime
        Page(title: "Trackpad", note: "How the Toucan2's pointer gets where you want it") {
            SourcePicker(source: $source, board: .constant(.toucan), watched: true, fixedBoard: true)
            PeriodPicker(period: $period)
        } content: {
            HStack(spacing: Theme.gap) {
                TrendCard(measure: first, totals: totals, history: history)
                TrendCard(measure: .corrections, totals: totals, history: history)
                TrendCard(measure: .settling, totals: totals, history: history)
            }
            .frame(height: 232)
            MissesCard(misses: totals.misses).frame(height: 242)
            HStack(spacing: Theme.gap) {
                TouchCard(map: totals.touches).frame(width: 440)
                TripsCard(totals: totals, scrollKeys: KeymapGuide.pageKeys(keymap: model[.toucan].keymap, cols: model[.toucan].cols))
            }
            .frame(height: 404)
            UseCard(totals: totals, history: history)
        }
    }

    static func percent(_ share: Double) -> String { String(format: "%.0f%%", 100 * share) }
}

// MARK: Over time

private extension TrackpadMeasure {
    var title: String {
        switch self {
        case .firstTime: "There first time"
        case .tooFar: "Went too far first"
        case .corrections: "Small corrections"
        case .settling: "Time to settle"
        case .taps: "Taps"
        case .thumbClicks: "Clicks with the thumb"
        case .drags: "Drags"
        case .scrolls: "Scrolls"
        case .swipes: "Swipes"
        case .caught: "Glides that a finger stopped"
        case .turnedBack: "Scrolls that soon turned back"
        }
    }

    func words(_ value: Double) -> String {
        switch self {
        case .firstTime, .tooFar, .caught, .turnedBack: TrackpadView.percent(value)
        case .corrections: String(format: "%.2f", value)
        case .settling: String(format: "%.2f s", value)
        case .taps, .thumbClicks, .drags, .scrolls, .swipes: value < 10 ? value.formatted(.number.precision(.fractionLength(0...1))) : Int(value.rounded()).formatted()
        }
    }

    func axis(_ value: Double) -> String {
        switch self {
        case .corrections: String(format: "%.1f", value)
        case .settling: String(format: "%.1f s", value)
        default: words(value)
        }
    }

    /// The least that the height of its chart stands for, so that a small wobble doesn't look like much.
    var leastRange: Double {
        switch self {
        case .corrections: 0.4
        case .settling: 0.2
        default: 0.1
        }
    }
}

/// One measure: what it is in the chosen period, and how it went over the weeks.
private struct TrendCard: View {
    let measure: TrackpadMeasure
    let totals: TrackpadTotals
    let history: TrackpadHistory
    @State private var hovered: Int?

    private var about: (detail: String, info: String) {
        switch measure {
        case .firstTime: ("of \(totals.misses.count().formatted()) clicks that you moved for", "How often one move of the finger was enough. Counted for clicks after a move of 3 mm or more. \(when)")
        case .tooFar: ("of \(totals[.aims].formatted()) clicks that you moved for", "How often the pointer went past what you click and had to come back. Newer firmware counts how often it is there first time. \(when)")
        case .corrections: ("for each click, less is better", "The small moves between the big one and the click. \(when)")
        default: ("from the big move to the click, less is better", "How long it takes from the end of the big move until you click, with the time you take to decide. \(when)")
        }
    }
    private var when: String { history.byWeek ? "Each point of the line is a week." : "Each point of the line is a day, and later on a week." }

    var body: some View {
        let value = totals.value(measure)
        Card(title: measure.title, info: about.info) {
            VStack(alignment: .leading, spacing: 2) {
                Text(value.map(measure.words) ?? "–").font(.system(size: 24, weight: .semibold))
                Text(value == nil ? "after a few more clicks" : about.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            chart
        }
    }

    private var chart: some View {
        let points = history.points, values = points.map { $0.totals.value(measure) }, last = max(points.count - 1, 0)
        let known = values.compactMap { $0 }
        let lowest: Double = known.min() ?? 0, highest: Double = known.max() ?? 0
        let middle = (lowest + highest) / 2, range = max(highest - lowest, measure.leastRange)
        let bottom = max(0, middle - 0.7 * range)
        return Chart {
            ForEach(points.indices, id: \.self) { at in
                if let value = values[at] {
                    LineMark(x: .value("Week", at), y: .value("Value", value), series: .value("Part", Self.part(at, of: values)))
                        .foregroundStyle(Theme.data)
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    // The last one, the one under the pointer, and any that no line goes to.
                    if at == hovered || at == values.lastIndex(where: { $0 != nil }) || Self.isAlone(at, in: values) {
                        PointMark(x: .value("Week", at), y: .value("Value", value)).foregroundStyle(Theme.data).symbolSize(50)
                    }
                }
            }
            if let hovered, points.indices.contains(hovered) {
                RuleMark(x: .value("Week", hovered))
                    .foregroundStyle(Color.secondary.opacity(0.6))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .annotation(position: .top, overflowResolution: .init(x: .fit, y: .fit)) {
                        ChartTip(title: history.name(hovered), lines: [values[hovered].map(measure.words) ?? "Too little to say"])
                    }
            }
        }
        .chartXSelection(value: $hovered)
        // A week or so at least, so that the first days don't fill the whole width.
        .chartXScale(domain: (Double(last - max(last, 7)) - 0.2)...(Double(last) + 0.2))
        .chartYScale(domain: bottom...(bottom + 1.4 * range))
        .chartXAxis {
            AxisMarks(values: points.count > 5 ? [0, last] : [last]) { mark in
                AxisValueLabel(anchor: mark.as(Int.self) == last ? .topTrailing : .topLeading) { Text(history.shortName(mark.as(Int.self) ?? 0)) }
            }
        }
        .chartYAxis {
            AxisMarks(values: .automatic(desiredCount: 3)) { mark in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(Color.primary.opacity(0.08))
                AxisValueLabel { Text(measure.axis(mark.as(Double.self) ?? 0)) }
            }
        }
    }

    /// Which unbroken piece of the line a point is on: a week without the trackpad leaves a gap.
    static func part(_ at: Int, of values: [Double?]) -> Int { values[...at].lastIndex(where: { $0 == nil }) ?? -1 }
    static func isAlone(_ at: Int, in values: [Double?]) -> Bool {
        (at == 0 || values[at - 1] == nil) && (at == values.count - 1 || values[at + 1] == nil)
    }
}

private extension TrackpadHistory {
    /// "Week of 14 Dec", or a day.
    func name(_ at: Int) -> String {
        guard points.indices.contains(at) else { return "" }
        if at == points.count - 1 { return shortName(at) }
        return byWeek ? "Week of \(Words.shortDay(points[at].day))" : Words.day(points[at].day)
    }
    func shortName(_ at: Int) -> String {
        guard points.indices.contains(at) else { return "" }
        return at == points.count - 1 ? (byWeek ? "This week" : "Today") : Words.shortDay(points[at].day)
    }
}

// MARK: How you miss

private struct MissesCard: View {
    let misses: TrackpadMisses

    /// One scale for both, so that they compare. In small steps, for Swift 6.2.
    private var widest: Double {
        let ways: [TrackpadMisses.Way?] = [nil] + TrackpadMisses.Way.allCases
        var widest = 0.3
        for length in TrackpadMisses.Length.allCases {
            for way in ways {
                widest = max(widest, misses.share(.short, length, way) ?? 0)
                widest = max(widest, misses.share(.far, length, way) ?? 0)
            }
        }
        return widest
    }

    var body: some View {
        Card(title: "Where the first move ends",
             info: "The first small move after the big one tells. If it goes back, the pointer had gone too far, and if it goes on in the same direction, not far enough. What is left over needed a move to the side. Long moves are mostly the quick ones, so they show the fast part of the pointer's speed, and short moves the slow part.") {
            HStack(spacing: 14) {
                legend("Too short", TrackpadView.short)
                legend("Too far", Theme.data)
            }
        } content: {
            HStack(alignment: .top, spacing: 40) {
                panel(.short, "Short moves", "under \(TrackpadMisses.longFrom) mm", widest)
                panel(.long, "Long moves", "\(TrackpadMisses.longFrom) mm of finger or more", widest)
            }
            .opacity(misses.count() > 0 ? 1 : 0)
            .overlay { if misses.count() == 0 { Text(TrackpadView.notYet).foregroundStyle(.secondary).multilineTextAlignment(.center) } }
        }
    }

    private func legend(_ name: String, _ color: Color) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 10, height: 10)
            Text(name).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func panel(_ length: TrackpadMisses.Length, _ title: String, _ detail: String, _ widest: Double) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title).font(.callout.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text("First time").font(.caption).foregroundStyle(.secondary)
            }
            row("All", "arrow.up.and.down.and.arrow.left.and.right", length, nil, widest)
            row("Right", "arrow.right", length, .right, widest)
            row("Left", "arrow.left", length, .left, widest)
            row("Up", "arrow.up", length, .up, widest)
            row("Down", "arrow.down", length, .down, widest)
            Text(advice(length)).font(.callout).lineLimit(1).minimumScaleFactor(0.85).padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
    }

    private func row(_ name: String, _ icon: String, _ length: TrackpadMisses.Length, _ way: TrackpadMisses.Way?, _ widest: Double) -> some View {
        let short = misses.share(.short, length, way), far = misses.share(.far, length, way), there = misses.share(.there, length, way)
        let text = { (share: Double?) in share.map(TrackpadView.percent) ?? "–" }
        return HStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).frame(width: 14)
            Text(name).font(.callout).frame(width: 38, alignment: .leading)
            Text(text(short)).font(.callout).monospacedDigit().frame(width: 36, alignment: .trailing)
            HStack(spacing: 2) {
                MissBar(share: (short ?? 0) / widest, color: TrackpadView.short, toLeft: true)
                MissBar(share: (far ?? 0) / widest, color: Theme.data, toLeft: false)
            }
            Text(text(far)).font(.callout).monospacedDigit().frame(width: 36, alignment: .leading)
            Text(text(there)).font(.callout).monospacedDigit().foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
        }
        .frame(height: 22)
        .contentShape(Rectangle())
        .help(there == nil ? "Too few clicks to say" : "Of \(misses.count(length, way).formatted()) clicks: \(text(there)) there first time, \(text(short)) too short, \(text(far)) too far, \(text(misses.share(.aside, length, way))) off to the side")
        .accessibilityElement(children: .combine)
    }

    private func advice(_ length: TrackpadMisses.Length) -> String {
        switch misses.verdict(length) {
        case .tooLittle: "Too few clicks to say yet"
        case .even: "Too far about as often as too short"
        case .far: "More often too far, so a slower pointer may help here"
        case .short: "More often too short, so a faster pointer may help here"
        }
    }
}

/// A bar that starts in the middle.
private struct MissBar: View {
    let share: Double
    let color: Color
    let toLeft: Bool

    var body: some View {
        GeometryReader { area in
            ZStack(alignment: toLeft ? .trailing : .leading) {
                Rectangle().fill(Theme.well)
                UnevenRoundedRectangle(topLeadingRadius: toLeft ? 4 : 0, bottomLeadingRadius: toLeft ? 4 : 0, bottomTrailingRadius: toLeft ? 0 : 4, topTrailingRadius: toLeft ? 0 : 4)
                    .fill(color)
                    .frame(width: share <= 0 ? 0 : max(2, area.size.width * min(share, 1)))
            }
        }
        .frame(height: 10)
    }
}

// MARK: Where on the pad

private struct TouchCard: View {
    @Environment(\.colorScheme) private var scheme
    let map: TouchMap
    @State private var hovered: Int?

    /// The pad is 43 by 40 mm.
    private static let size = CGSize(width: 292, height: 272)

    var body: some View {
        Card(title: "Where you touch it",
             info: "The pad in \(TouchMap.columns * TouchMap.rows) parts, and in how many touches a finger came through each. With two fingers on it, both count. At the sides is how often a finger ran off that edge: it was within 3 mm of it, and still on its way out. Only how often, never when or in what order.") {
            HeatScale(low: "0%", high: TrackpadView.percent(map.share(map.peak))).opacity(map.touches > 0 ? 1 : 0)
        } content: {
            VStack(spacing: 8) {
                edge(.top, "arrow.up")
                HStack(spacing: 8) {
                    edge(.left, "arrow.left").frame(width: 48)
                    pad
                    edge(.right, "arrow.right").frame(width: 48)
                }
                edge(.bottom, "arrow.down")
                Text(line).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var line: String {
        if map.touches == 0 { return " " }
        if let hovered { return "A finger was here in \(TrackpadView.percent(map.share(map[hovered % TouchMap.columns, hovered / TouchMap.columns]))) of the touches" }
        return "\(map.touches.formatted()) touches · at the arrows, how many ran off that edge"
    }

    private func edge(_ edge: TouchMap.Edge, _ icon: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon).font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
            Text(map.touches == 0 ? "–" : String(format: "%.1f%%", 100 * map.share(map[edge]))).font(.caption).monospacedDigit()
        }
        .frame(height: 14)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Ran off the \(String(describing: edge)) edge")
        .accessibilityValue(TrackpadView.percent(map.share(map[edge])))
    }

    private var pad: some View {
        let peak = Double(max(map.peak, 1)), dark = scheme == .dark
        return VStack(spacing: 2) {
            ForEach(0..<TouchMap.rows, id: \.self) { row in
                HStack(spacing: 2) {
                    ForEach(0..<TouchMap.columns, id: \.self) { column in
                        let n = map[column, row], at = row * TouchMap.columns + column
                        Rectangle()
                            .fill(n > 0 ? Heat.colors(Double(n) / peak, dark: dark).fill : Theme.well)
                            .overlay { Rectangle().strokeBorder(Color.primary.opacity(hovered == at ? 0.8 : 0), lineWidth: 1.5) }
                            .contentShape(Rectangle())
                            .onHover { inside in hovered = inside ? at : hovered == at ? nil : hovered }
                            .accessibilityLabel("Row \(row + 1), column \(column + 1)")
                            .accessibilityValue(TrackpadView.percent(map.share(n)))
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .frame(width: Self.size.width, height: Self.size.height)
        .overlay { if map.touches == 0 { Text(TrackpadView.notYet).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center) } }
    }
}

// MARK: From the keys and back

private struct TripsCard: View {
    let totals: TrackpadTotals
    /// How to scroll a page from the keys, if the keymap has it.
    let scrollKeys: String?

    private static let names: [TrackpadTrips.Reason: String] = [.clicked: "To click", .scrolled: "Only to scroll", .swiped: "Only to swipe", .moved: "Only to move the pointer"]

    var body: some View {
        let trips = totals.trips, days = Double(max(totals.tripDays, 1))
        Card(title: "From the keys to the trackpad and back",
             info: "A trip is when the right hand types, is on the trackpad within 2 seconds, and types again within 2 seconds of leaving it. Longer than that is a pause, not a trip, and so is more than half a minute on the pad. The time is from the last key to the pad and from the pad to the next key, so there is some thinking in it. Only keys under the right hand's fingers count, as the left hand can type while the right one is on the pad.") {
            HStack(alignment: .top, spacing: 12) {
                number(trips.count == 0 ? "–" : Int((Double(trips.count) / days).rounded()).formatted(), "trips a day")
                number(trips.way.map { String(format: "%.1f s", $0) } ?? "–", "there and back")
                number(trips.stay.map { String(format: "%.1f s", $0) } ?? "–", "on the trackpad")
                number(trips.count == 0 ? "–" : String(format: "%.1f min", trips.minutes / days), "a day on the way")
            }
            Text("What for").font(.caption).foregroundStyle(.secondary).padding(.top, 4)
            VStack(spacing: 12) {
                ForEach(TrackpadTrips.Reason.allCases, id: \.self) { reason in
                    let share = trips.count > 0 ? Double(trips[reason]) / Double(trips.count) : 0
                    BarRow(name: Self.names[reason] ?? "", share: share, value: trips.count == 0 ? "–" : TrackpadView.percent(share), nameWidth: 164,
                           help: "\(trips[reason].formatted()) of \(trips.count.formatted()) trips")
                }
            }
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 8) {
                if let scrollKeys { hint("Only to scroll", "\(scrollKeys). That moves what you type in, so not what is beside it.") }
                hint("Only to swipe", "A swipe presses a shortcut of the Mac for you, Ctrl and an arrow unless you changed it. You can press that yourself.")
            }
        }
    }

    private func number(_ value: String, _ what: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.system(size: 20, weight: .semibold)).lineLimit(1)
            Text(what).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func hint(_ what: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "keyboard").font(.caption).foregroundStyle(.secondary)
            Text("\(Text(what).fontWeight(.semibold)): \(text)").font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: What you do on it

private struct UseCard: View {
    let totals: TrackpadTotals
    let history: TrackpadHistory

    var body: some View {
        Card(title: "What you do on it", info: "An average of the days you used the trackpad. The lines go \(history.byWeek ? "by week" : "by day"), from the first one counted to \(history.byWeek ? "this week" : "today"), each on its own scale from zero.") {
            VStack(spacing: 0) {
                ForEach([TrackpadMeasure.thumbClicks, .taps, .drags, .scrolls, .turnedBack, .caught, .swipes], id: \.self) { measure in
                    if measure != .thumbClicks { Divider().opacity(0.6) }
                    UseRow(measure: measure, totals: totals, history: history)
                }
            }
        }
    }
}

private struct UseRow: View {
    let measure: TrackpadMeasure
    let totals: TrackpadTotals
    let history: TrackpadHistory
    @State private var hovered: Int?

    var body: some View {
        let value = totals.value(measure), values = history.points.map { $0.totals.value(measure) }
        HStack(spacing: 14) {
            Text(measure.title).frame(width: 206, alignment: .leading)
            Text(value.map(measure.words) ?? "–").fontWeight(.semibold).monospacedDigit().frame(width: 52, alignment: .trailing)
            Text(unit).foregroundStyle(.secondary).frame(width: 74, alignment: .leading)
            Spark(values: values, hovered: $hovered)
            Text(line(values)).font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).frame(width: 168, alignment: .trailing)
        }
        .font(.callout)
        .frame(height: 36)
        .accessibilityElement(children: .combine)
    }

    private var unit: String {
        switch measure {
        case .caught: "of glides"
        case .turnedBack: "of scrolls"
        default: "a day"
        }
    }

    /// All of them, or what the point under the pointer says.
    private func line(_ values: [Double?]) -> String {
        if let hovered, values.indices.contains(hovered) { return "\(history.name(hovered)): \(values[hovered].map(measure.words) ?? "–")" }
        let all: Int = switch measure {
        case .taps: totals[.taps]
        case .thumbClicks: totals[.thumbClicks]
        case .drags: totals[.drags]
        case .scrolls: totals[.scrolls]
        case .swipes: totals[.swipes]
        case .caught: totals[.caught]
        default: totals[.turnedBack]
        }
        return "\(all.formatted()) in all"
    }
}

/// A line without axes, from zero. What is under the pointer is said beside it.
private struct Spark: View {
    let values: [Double?]
    @Binding var hovered: Int?

    var body: some View {
        GeometryReader { area in
            let steps = max(values.count - 1, 7), empty = steps - (values.count - 1)
            let top = max(values.compactMap { $0 }.max() ?? 0, 0.001)
            let width: CGFloat = area.size.width - 10, height: CGFloat = area.size.height - 10
            let place = { (at: Int, value: Double) -> CGPoint in
                let across: CGFloat = width * CGFloat(at + empty) / CGFloat(steps)
                let down: CGFloat = height * CGFloat(1 - value / top)
                return CGPoint(x: 5 + across, y: 5 + down)
            }
            let shown = hovered ?? values.lastIndex { $0 != nil }
            Path { path in
                for (at, value) in values.enumerated() {
                    guard let value else { continue }
                    if at > 0, values[at - 1] != nil { path.addLine(to: place(at, value)) } else { path.move(to: place(at, value)) }
                }
            }
            .stroke(Theme.data, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            if let shown, values.indices.contains(shown), let value = values[shown] {
                Circle().fill(Theme.data).frame(width: 7, height: 7).position(place(shown, value))
            }
            Color.clear.contentShape(Rectangle()).onContinuousHover { phase in
                switch phase {
                case let .active(point):
                    let across: CGFloat = (point.x - 5) / max(width, 1)
                    let at = Int((across * CGFloat(steps)).rounded()) - empty
                    hovered = values.indices.contains(at) ? at : nil
                case .ended: hovered = nil
                }
            }
        }
        .frame(height: 28)
    }
}
