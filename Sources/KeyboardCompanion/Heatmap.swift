import CompanionCore
import SwiftUI

/// What the heatmap counts.
enum HeatmapMode: Hashable {
    case presses, holds
    /// Presses followed straight away by Backspace, shown as a share of each key's presses.
    case mistakes
}

/// The heatmap's colours: one hue, from close to the keys' own colour (few presses) to standing
/// well clear of it (many), with text that stays readable on each step.
enum Heat {
    static func colors(_ share: Double, dark: Bool) -> (fill: Color, ink: Color) {
        let low = dark ? (74.0, 55.0, 42.0) : (253.0, 232.0, 213.0)
        let high = dark ? (240.0, 138.0, 44.0) : (217.0, 102.0, 10.0)
        let t = min(max(share, 0), 1)
        func between(_ from: Double, _ to: Double) -> Double { from + (to - from) * t }
        let c: (Double, Double, Double) = (between(low.0, high.0), between(low.1, high.1), between(low.2, high.2))
        func linear(_ v: Double) -> Double {
            let s = v / 255
            return s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        let red: Double = 0.2126 * linear(c.0), green: Double = 0.7152 * linear(c.1), blue: Double = 0.0722 * linear(c.2)
        let luminance: Double = red + green + blue
        // Black text reads better than white from this brightness up.
        return (Color(red: c.0 / 255, green: c.1 / 255, blue: c.2 / 255), luminance > 0.2 ? Color.black : .white)
    }
}

/// What the lightest and the strongest of these colours stand for.
struct HeatScale: View {
    @Environment(\.colorScheme) private var scheme
    let low: String
    let high: String

    var body: some View {
        let dark = scheme == .dark
        HStack(spacing: 7) {
            Text(low)
            LinearGradient(colors: [Heat.colors(0, dark: dark).fill, Heat.colors(1, dark: dark).fill], startPoint: .leading, endPoint: .trailing)
                .frame(width: 110, height: 8)
                .clipShape(Capsule())
            Text(high).frame(width: 44, alignment: .leading)
        }
        .font(.caption)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Colour scale from \(low) to \(high)")
    }
}

struct HeatmapView: View {
    @EnvironmentObject private var model: CompanionModel
    @Environment(\.colorScheme) private var scheme
    @Binding var period: CountsStore.Period
    @Binding var source: CountsStore.Source
    @Binding var board: Keyboard?
    @State var mode = HeatmapMode.presses
    @State var layer = 0
    /// A key needs this many presses before its share of mistakes means anything.
    private static let enoughPresses = 25
    private static let ranked = 6

    /// One key of the shown layer with its numbers.
    private struct Entry: Identifiable {
        let key: PhysicalKey
        let legend: Legend
        let place: String
        let count: Int
        let pressed: Int
        var id: PhysicalKey { key }
        /// The share of a key's presses that were mistakes, once it has enough presses to say.
        var rate: Double? { pressed >= HeatmapView.enoughPresses ? Double(count) / Double(pressed) : nil }
    }

    var body: some View {
        let _ = model.totalsVersion
        let content = KeymapContent(model: model, board: board ?? .piantor), store = model.totals(board)
        let mistakes = mode == .mistakes
        let source = model.source(source, of: board, watched: mistakes)
        let totals = mistakes ? store.mistakes(period, source: source, byLabel: true)
            : store.totals(period, holds: mode == .holds, source: source, byLabel: true)
        // Mistakes are measured against the presses since the keyboard began counting them.
        let pressed = mistakes ? store.totals(period, holds: false, source: source, alongside: .mistakes, byLabel: true)[layer] ?? [] : []
        let counts = totals[layer] ?? []
        let entries = content.keys.map { key -> Entry in
            let at = content.position(key)
            return Entry(key: key, legend: content.legend(key, on: layer), place: content.place(key),
                         count: at < counts.count ? counts[at] : 0, pressed: at < pressed.count ? pressed[at] : 0)
        }
        let total = counts.reduce(0, +)
        let typed = pressed.reduce(0, +)
        let peak = mistakes ? max(entries.compactMap(\.rate).max() ?? 0, 0.001) : Double(max(entries.map(\.count).max() ?? 0, 1))
        let level = { (entry: Entry) -> Double in mistakes ? (entry.rate ?? 0) / peak : Double(entry.count) / peak }
        let dark = scheme == .dark
        Page(title: "Heatmap", note: note(content)) {
            SourcePicker(source: $source, board: $board, watched: mistakes)
            PeriodPicker(period: $period)
        } content: {
            LayerPicker(layers: content.layers.map { $0 }, selection: Binding(get: { layer }, set: { layer = $0 ?? 0 })) { layer in
                let n = layer.flatMap { totals[$0]?.reduce(0, +) } ?? 0
                return n > 0 ? n.formatted(.number.notation(.compactName)) : nil
            }
            Card {
                VStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Segmented(options: [(HeatmapMode.presses, "Presses"), (.holds, "Holds"), (.mistakes, "Mistakes")], selection: $mode)
                            .frame(width: 270)
                        InfoButton(text: about)
                        Spacer()
                        HeatScale(low: mistakes ? "0%" : "1", high: mistakes ? percent(peak) : Int(peak).formatted(.number.notation(.compactName)))
                            .opacity(total > 0 ? 1 : 0)
                    }
                    Board(keys: content.keys, unit: 68) { key in
                        let entry = entries.first { $0.key == key }!
                        let color = entry.count > 0 ? Heat.colors(level(entry), dark: dark) : nil
                        LayerCap(legend: entry.legend, fill: color?.fill ?? Theme.key.opacity(0.55), edge: color == nil ? Theme.keyEdge : .clear,
                                 ink: color?.ink ?? Color.primary.opacity(0.55), size: 20, footer: footer(entry, total: total))
                            .help(help(entry, total: total))
                    }
                }
            }
            HStack(alignment: .top, spacing: Theme.gap) {
                summary(content, counts: counts, total: total, typed: typed, all: totals.values.flatMap { $0 }.reduce(0, +))
                    .frame(width: 250)
                ranking(entries, total: total, level: level)
                unused(entries, content)
                    .frame(width: 300)
            }
            .frame(height: 226)
        }
    }

    // MARK: Under the keyboard

    private func summary(_ content: KeymapContent, counts: [Int], total: Int, typed: Int, all: Int) -> some View {
        var left = 0, thumbs = 0
        for key in content.keys {
            let at = content.position(key)
            guard at < counts.count else { continue }
            if key.isLeft { left += counts[at] }
            if key.isThumb { thumbs += counts[at] }
        }
        let share = { (part: Int) in total > 0 ? Double(part) / Double(total) : 0 }
        let title = switch mode {
        case .presses: "Presses on this layer"
        case .holds: "Holds on this layer"
        case .mistakes: "Mistakes on this layer"
        }
        return Card(title: title) {
            VStack(alignment: .leading, spacing: 2) {
                Text(total == 0 ? "–" : mode == .mistakes && typed > 0 ? percent(share2(total, typed)) : total.formatted())
                    .font(.system(size: 30, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                Text(mode == .mistakes ? (total > 0 ? "\(total.formatted()) of \(typed.formatted()) presses" : " ")
                     : total > 0 ? "\(percent(share2(total, all))) of all layers" : " ")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            VStack(spacing: 6) {
                BarRow(name: "Left hand", share: share(left), value: total > 0 ? whole(share(left)) : "–", nameWidth: 72, valueWidth: 40)
                BarRow(name: "Right hand", share: share(total - left), value: total > 0 ? whole(share(total - left)) : "–", nameWidth: 72, valueWidth: 40)
                BarRow(name: "Thumbs", share: share(thumbs), value: total > 0 ? whole(share(thumbs)) : "–", nameWidth: 72, valueWidth: 40)
            }
        }
    }

    private func ranking(_ entries: [Entry], total: Int, level: @escaping (Entry) -> Double) -> some View {
        let mistakes = mode == .mistakes
        let top = entries.filter { $0.count > 0 && (!mistakes || $0.rate != nil) }.sorted { level($0) > level($1) }.prefix(Self.ranked)
        return Card(title: mistakes ? "Most often mistyped" : mode == .holds ? "Held most" : "Pressed most") {
            if top.isEmpty {
                empty(mistakes ? "No key has enough presses to say yet." : "Nothing here yet.")
            } else {
                VStack(spacing: 7) {
                    ForEach(top) { entry in
                        HStack(spacing: 10) {
                            LegendMark(legend: entry.legend, size: 15).frame(width: 44)
                            Bar(share: level(entry))
                            Text(mistakes ? percent(entry.rate ?? 0) : percent(share2(entry.count, total)))
                                .font(.callout).monospacedDigit().frame(width: 48, alignment: .trailing)
                        }
                        .lineLimit(1)
                        .frame(height: 20)
                        .help(help(entry, total: total))
                    }
                }
            }
        }
    }

    /// Keys that do something on this layer but weren't used: room for something better.
    private func unused(_ entries: [Entry], _ content: KeymapContent) -> some View {
        let candidates = entries.filter { entry in
            guard !entry.legend.isBlank, !content.isHeld(entry.key, on: layer), entry.legend.caption != "hold too" else { return false }
            switch mode {
            case .presses: return entry.count == 0
            case .holds:
                let base = content.keymap.first ?? []
                let at = content.position(entry.key)
                return layer == 0 && at < base.count && Keycodes.isDualRole(base[at]) && entry.count == 0
            case .mistakes: return entry.count == 0 && entry.pressed >= Self.enoughPresses
            }
        }
        let title = mode == .mistakes ? "Never mistyped" : mode == .holds ? "Never held" : "Not used"
        let room = 20
        return Card(title: title, info: mode == .presses ? "Keys on this layer with no presses in this period. If one stays here for weeks, its place could go to something you use." : nil) {
            if candidates.isEmpty {
                empty(mode == .mistakes ? "None yet." : mode == .holds && layer != 0 ? "Only the base layer has keys to hold." : "Every key here gets used.")
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(48), spacing: 6), count: 5), alignment: .leading, spacing: 6) {
                    ForEach(candidates.prefix(candidates.count > room ? room - 1 : room)) { entry in
                        LayerCap(legend: Legend(text: entry.legend.text, icon: entry.legend.icon, name: entry.legend.name, kind: .symbol), size: 15)
                            .frame(width: 48, height: 32)
                            .help("\(entry.legend.name), on \(entry.place)")
                    }
                    if candidates.count > room {
                        Text("+\(candidates.count - room + 1)").font(.callout).foregroundStyle(.secondary).frame(width: 48, height: 32)
                    }
                }
            }
        }
    }

    private func empty(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Words

    /// The line under the title: what needs saying, or how fresh the totals are.
    private func note(_ content: KeymapContent) -> String {
        if let problem = model.totals(board).problem { return problem }
        if mode == .mistakes, model[board ?? .piantor].countsMistakes == false { return "The keyboard counts mistakes once its firmware is updated" }
        if let restartNote { return restartNote }
        if let at = model.lastCollected { return "Which keys you press · updated \(at.formatted(date: .omitted, time: .shortened))" }
        return model.isReady || model.demo ? "Which keys you press, and how much" : "Totals up to when the keyboard was last connected"
    }

    /// Says so when some keys on this layer count from partway through the period.
    private var restartNote: String? {
        let restarted = model.totals(board).restarted(layer: layer, period)
        guard let latest = restarted.values.max() else { return nil }
        let day = Words.day(latest)
        if restarted.count == 1 { return "1 key changed on \(day) and counts from then" }
        return Set(restarted.values).count == 1 ? "\(restarted.count) keys changed on \(day) and count from then"
            : "\(restarted.count) keys changed, the last on \(day), and count from then"
    }

    private var about: String {
        switch mode {
        case .presses: "Every press of each key on the chosen layer. The keyboard counts them and hands the totals over once a minute. Only totals per key are kept, never what you typed."
        case .holds: "How often a home-row or thumb key was held to act as a modifier or to open a layer, rather than tapped."
        case .mistakes: "A press counts as a mistake when Backspace comes straight after something you typed, within a second and a half. It is counted against that key, which is usually but not always the wrong one. A key shows a share after \(Self.enoughPresses) presses."
        }
    }

    private func footer(_ entry: Entry, total: Int) -> String {
        guard entry.count > 0, total > 0 else { return " " }
        if mode == .mistakes { return entry.rate.map(percent) ?? "\(entry.count)×" }
        return percent(share2(entry.count, total))
    }

    private func help(_ entry: Entry, total: Int) -> String {
        let name = entry.legend.name
        guard entry.count > 0, total > 0 else { return name.isEmpty ? "" : "\(name): none" }
        switch mode {
        case .mistakes:
            let share = entry.rate.map { " (\(percent($0)))" } ?? ", too few for a share yet"
            return "\(name): \(entry.count.formatted()) of \(entry.pressed.formatted()) presses were followed by Backspace\(share)"
        case .holds: return "\(name): \(entry.count.formatted()) holds, \(percent(share2(entry.count, total))) of this layer"
        case .presses: return "\(name): \(entry.count.formatted()) presses, \(percent(share2(entry.count, total))) of this layer"
        }
    }

    private func share2(_ part: Int, _ whole: Int) -> Double { whole > 0 ? Double(part) / Double(whole) : 0 }
    private func percent(_ share: Double) -> String { String(format: "%.1f%%", 100 * share) }
    private func whole(_ share: Double) -> String { String(format: "%.0f%%", 100 * share) }
}

/// Days and durations in words.
enum Words {
    static func duration(_ minutes: Int) -> String {
        minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
    }

    private static func date(_ key: String) -> Date? {
        let parser = DateFormatter()
        parser.dateFormat = "yyyy-MM-dd"
        return parser.date(from: key)
    }

    /// "Monday 21 December", from a day's key.
    static func day(_ key: String) -> String { date(key)?.formatted(.dateTime.weekday(.wide).day().month(.wide)) ?? key }
    /// "21 Dec".
    static func shortDay(_ key: String) -> String { date(key)?.formatted(.dateTime.day().month(.abbreviated)) ?? key }
    /// "Mon", for the axis of a chart.
    static func weekday(_ key: String) -> String { date(key)?.formatted(.dateTime.weekday(.abbreviated)) ?? key }
}
