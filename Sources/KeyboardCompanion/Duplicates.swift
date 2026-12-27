import CompanionCore
import SwiftUI

/// Symbols that can be typed more than one way, with how often each way was used, so the way
/// that isn't used can be taken out of the keymap. Layer keys come from the per-key totals,
/// modifier shortcuts and combos from the keyboard's own count of them.
struct DuplicatesView: View {
    @EnvironmentObject private var model: CompanionModel
    @Binding var period: CountsStore.Period
    @Binding var source: CountsStore.Source
    @Binding var board: Keyboard?

    var body: some View {
        let _ = model.totalsVersion
        let store = model.totals(board)
        let source = model.source(source, of: board, watched: true)
        let since = store.countedSince(source)
        let found = symbols(source, since: since)
        let oneSided = found.duplicates.filter { symbol in symbol.favourite.map { $0.way.count == symbol.total } ?? false }.count
        Page(title: "Duplicates", note: since.map { "Symbols you can type in more than one way · compared since \(Words.shortDay($0))" } ?? "Symbols you can type in more than one way") {
            SourcePicker(source: $source, board: $board, watched: true)
            PeriodPicker(period: $period)
        } content: {
            if model[board ?? .piantor].countsRoutes == false {
                Notice(tone: .info, text: "Shortcuts are counted once the keyboard's firmware is updated. Until then their bars stay at 0.",
                       button: "Open Firmware") { model.section = .update }
            } else if store.routeList.isEmpty {
                Notice(tone: .info, text: "Shortcut counts appear a minute after the keyboard is connected.")
            }
            HStack(spacing: Theme.gap) {
                StatTile(title: "More than one way", value: "\(found.duplicates.count) symbols", detail: "each has a spare route")
                StatTile(title: "You only ever use one", value: "\(oneSided) of them", detail: "the other could leave the keymap")
                StatTile(title: "Shortcuts with no twin", value: "\(found.single.count)", detail: "nothing to tidy up")
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: Theme.gap, alignment: .top), GridItem(.flexible(), alignment: .top)], spacing: Theme.gap) {
                ForEach(found.duplicates) { symbol in card(symbol) }
            }
            if !found.single.isEmpty {
                Card(title: "Shortcuts with no twin", info: "Counted while the app is open. A tap/hold key counts its taps. Where a symbol is on a key and on a shortcut that starts from that key, the shortcut's uses are taken off the key's count. After a key moves, its symbol is compared from that day.") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                        ForEach(found.single) { symbol in
                            HStack(spacing: 6) {
                                Text(symbol.symbol).fontWeight(.semibold)
                                Text(symbol.ways[0].how).foregroundStyle(.secondary)
                                Spacer(minLength: 4)
                                Text(symbol.total.formatted()).monospacedDigit().foregroundStyle(.secondary)
                            }
                            .font(.callout)
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.well))
                            .help("\(symbol.ways[0].how) gives \(symbol.symbol): used \(symbol.total.formatted()) times")
                        }
                    }
                }
            }
        }
    }

    /// Every symbol with its ways. One whose key was moved is compared from that day, for all its
    /// ways; the others from the day shortcuts were first counted.
    private func symbols(_ source: CountsStore.Source, since: String?) -> (duplicates: [Routes.Symbol], single: [Routes.Symbol]) {
        let store = model.totals(board)
        let map = model.keymap(of: board ?? .piantor), cols = model[board ?? .piantor].cols
        let changed = Dictionary(uniqueKeysWithValues: map.indices.map { ($0, store.restarted(layer: $0, .all)) })
        let starts = Routes.starts(keymap: map, changed: changed).mapValues { max($0, since ?? "") }
        let combos = model.shortcuts.combos
        var found: [String: (duplicates: [Routes.Symbol], single: [Routes.Symbol])] = [:]
        for day in Set(starts.values).union([since ?? ""]) {
            let uses = store.routeUses(period, source: source, since: day)
            found[day] = Routes.symbols(
                shortcuts: Routes.named(store.routeList, uses: uses, combos: combos),
                triggers: Routes.triggers(store.routeList, uses: uses),
                keymap: map, keys: Layout.keys(for: map, cols: cols), cols: cols,
                presses: store.totals(period, holds: false, source: source, since: day, alongside: .shortcuts, byLabel: true),
                holds: store.totals(period, holds: true, source: source, since: day, alongside: .shortcuts, byLabel: true))
        }
        // The same symbols in the same order each time; only the counts differ.
        guard let usual = found[since ?? ""] else { return ([], []) }
        let pick = { (symbol: Routes.Symbol) -> Routes.Symbol in
            guard let day = starts[symbol.symbol], let other = found[day] else { return symbol }
            return (other.duplicates + other.single).first { $0.symbol == symbol.symbol } ?? symbol
        }
        return (usual.duplicates.map(pick), usual.single.map(pick))
    }

    /// What the counts say, in a few words.
    static func verdict(_ symbol: Routes.Symbol) -> String {
        guard symbol.total > 0 else { return "Not typed in this period" }
        guard let favourite = symbol.favourite else { return "Too few to say yet" }
        let how = favourite.way.how.hasSuffix(" key") ? "the \(favourite.way.how)" : favourite.way.how
        if favourite.way.count == symbol.total { return "Always with \(how)" }
        return "\(Int((100 * favourite.share).rounded()))% with \(how)"
    }

    private func card(_ symbol: Routes.Symbol) -> some View {
        let peak = max(1, symbol.ways.map(\.count).max() ?? 1)
        return HStack(alignment: .top, spacing: 14) {
            LayerCap(legend: Legend(text: symbol.symbol, name: symbol.symbol, kind: .symbol), size: 22).frame(width: 50, height: 48)
            VStack(alignment: .leading, spacing: 5) {
                Text(Self.verdict(symbol)).font(.callout.weight(.semibold)).lineLimit(1)
                ForEach(symbol.ways) { way in
                    BarRow(name: way.how, share: Double(way.count) / Double(peak), value: way.count.formatted(), nameWidth: 108,
                           help: "\(way.how): \(way.count.formatted()) times")
                        .opacity(way.count == 0 ? 0.65 : 1)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }
}
