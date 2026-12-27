import CompanionCore
import SwiftUI

/// How long the tap/hold keys are held for a tap, and what their limits should be: the changes
/// worth making first, then the keys that are fine.
struct TimingView: View {
    @EnvironmentObject private var model: CompanionModel
    @Binding var period: CountsStore.Period
    @Binding var source: CountsStore.Source
    @Binding var board: Keyboard?
    /// Each keyboard has limits of its own, so this page is about one of them.
    private var one: Keyboard { board ?? .piantor }
    /// Suggestions left out when saving; all are in unless you untick them.
    @State private var skipped: Set<Int> = []
    @State private var problem: String?

    private struct Item: Identifiable {
        let advice: TimingAdvice
        let legend: Legend
        let bands: [Int]
        /// Saved in timing.h, but not what the keyboard uses yet.
        let pending: Int?
        var id: Int { advice.position }
        /// A new limit worth saving.
        var suggested: Int? { if pending == nil, case let .change(to: ms) = advice.verdict { ms } else { nil } }
    }

    /// Tap/hold keys on the base layer, left hand pinky to index, then right, then thumbs.
    private var positions: [Int] {
        let map = model.keymap(of: one), base = map.first ?? []
        let cols = model[one].cols
        return Layout.keys(for: map, cols: cols)
            .filter { key in
                let at = Layout.position(key, cols: cols)
                return at < base.count && Keycodes.isDualRole(base[at])
            }
            .sorted { a, b in
                if a.isThumb != b.isThumb { return !a.isThumb }
                if a.isLeft != b.isLeft { return a.isLeft }
                return a.x < b.x
            }
            .map { Layout.position($0, cols: cols) }
    }

    private var items: [Item] {
        let source = model.source(source, of: one, watched: true), store = model.totals(one)
        let terms = store.terms
        let saved = model.savedTimings(one)
        let base = model.keymap(of: one).first ?? []
        return positions.map { at in
            let key = store.timing(period, source: source, position: at)
            let term = terms[at] ?? saved[at] ?? 150
            return Item(advice: TimingAdvice(position: at, bands: key.bands, term: term, holds: key.holds,
                                             heldThenBackspace: key.heldThenBackspace, heldAlone: key.heldAlone),
                        legend: Legend(Keycodes.label(base[at])), bands: key.bands, pending: saved[at].flatMap { $0 != term ? $0 : nil })
        }
    }

    var body: some View {
        let _ = model.totalsVersion
        let items = items
        let suggested = items.filter { $0.suggested != nil }
        let others = items.filter { $0.suggested == nil }
        let pending = items.filter { $0.pending != nil }.count
        let chosen = suggested.filter { !skipped.contains($0.id) }
        Page(title: "Timing", note: "How long you hold each key for a tap, against the limit where it becomes a hold") {
            SourcePicker(source: $source, board: $board, watched: true, oneBoard: true)
            PeriodPicker(period: $period)
        } content: {
            if let problem {
                Notice(tone: .warning, text: problem)
            } else if !suggested.isEmpty, model.firmwareMatch(one) == .noFolder {
                Notice(tone: .info, text: "New limits can only be saved on the Mac that has your keymap folder.")
            } else if pending > 0 {
                Notice(tone: .info, text: "\(pending) new limit\(pending == 1 ? " is" : "s are") saved. The \(one.rawValue) uses \(pending == 1 ? "it" : "them") after \(one == .toucan ? "you commit and push the change and update its firmware" : "the next firmware update").",
                       button: "Open Firmware") { model.section = .update }
            } else if suggested.isEmpty, items.contains(where: { $0.advice.verdict == .fine }) {
                Notice(tone: .good, text: "Your limits suit how you type. Nothing to change.")
            }
            if !suggested.isEmpty {
                Card(title: "Worth changing", info: "A limit that is too short turns slow taps into holds, so the letter is lost. One that is too long makes you wait for a modifier. Saving writes timing.h in the \(one.rawValue)'s keymap folder; the keyboard changes at the next firmware update.") {
                    Button("Save \(chosen.count) change\(chosen.count == 1 ? "" : "s")") { save(chosen) }
                        .buttonStyle(.borderedProminent)
                        .disabled(chosen.isEmpty || model.firmwareMatch(one) == .noFolder)
                } content: {
                    VStack(spacing: 0) {
                        ForEach(suggested) { item in
                            if item.id != suggested.first?.id { Divider().opacity(0.6) }
                            suggestion(item)
                        }
                    }
                    key
                }
            }
            if !others.isEmpty {
                Card(title: suggested.isEmpty ? "Your keys" : "The other keys", info: "Advice needs \(TimingAdvice.minimumTaps) taps of a key, and starts again when its limit changes. Only typing while the app was open counts.") {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 32), GridItem(.flexible())], spacing: 12) {
                        ForEach(others) { other($0) }
                    }
                    if suggested.isEmpty { key }
                }
            }
        }
    }

    private func suggestion(_ item: Item) -> some View {
        let on = !skipped.contains(item.id)
        let new = item.suggested ?? item.advice.term
        return HStack(spacing: 14) {
            Toggle("Change \(item.legend.name)", isOn: Binding(get: { on }, set: { if $0 { skipped.remove(item.id) } else { skipped.insert(item.id) } }))
                .labelsHidden()
                .toggleStyle(.checkbox)
            LayerCap(legend: item.legend, size: 16).frame(width: 46, height: 42)
            TapChart(bands: item.bands, term: item.advice.term, suggested: new)
                .frame(width: 300, height: 40)
                .help(chartHelp(item))
            HStack(spacing: 7) {
                Text("\(item.advice.term)").foregroundStyle(.secondary)
                Image(systemName: "arrow.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text("\(new) ms").fontWeight(.semibold)
            }
            .font(.system(size: 15))
            .monospacedDigit()
            .frame(width: 118, alignment: .leading)
            Text(item.advice.summary).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            Spacer(minLength: 0)
        }
        .frame(height: 58)
        .opacity(on ? 1 : 0.5)
        .help(item.advice.reason)
    }

    private func other(_ item: Item) -> some View {
        HStack(spacing: 12) {
            LayerCap(legend: item.legend, size: 15).frame(width: 42, height: 38)
            TapChart(bands: item.bands, term: item.advice.term, suggested: item.pending)
                .frame(width: 170, height: 34)
                .help(chartHelp(item))
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text("\(item.advice.term) ms").fontWeight(.medium).monospacedDigit()
                    if let pending = item.pending {
                        Text("→ \(pending) saved").foregroundStyle(.secondary)
                    } else {
                        switch item.advice.verdict {
                        case .fine: Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.good).accessibilityLabel("Fine as it is")
                        case .note: Image(systemName: "info.circle.fill").foregroundStyle(.secondary).accessibilityLabel("Worth knowing")
                        default: EmptyView()
                        }
                    }
                }
                .font(.callout)
                Text(item.advice.summary).font(.caption).foregroundStyle(.secondary).lineLimit(2).minimumScaleFactor(0.9)
            }
            Spacer(minLength: 0)
        }
        .frame(height: 40)
        .help(item.advice.reason)
    }

    /// How to read the small charts.
    private var key: some View {
        HStack(spacing: 16) {
            mark("Taps, by how long: 0 to 300 ms") { RoundedRectangle(cornerRadius: 2).fill(Color.secondary.opacity(0.65)).frame(width: 9, height: 9) }
            mark("Taps past the limit") { RoundedRectangle(cornerRadius: 2).fill(Theme.data).frame(width: 9, height: 9) }
            mark("Limit now") { Rectangle().fill(Color.primary).frame(width: 2, height: 12) }
            mark("New limit") {
                VStack(spacing: 2) { ForEach(0..<3, id: \.self) { _ in Rectangle().fill(Color.secondary).frame(width: 2, height: 3) } }
            }
            Spacer()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func mark(_ text: String, @ViewBuilder sign: () -> some View) -> some View {
        HStack(spacing: 6) { sign(); Text(text) }
    }

    private func chartHelp(_ item: Item) -> String {
        guard let slow = item.advice.slowTap else { return "Not enough taps yet to chart." }
        var text = "\(item.advice.taps.formatted()) taps; 98% end within \(slow) ms. The limit is \(item.advice.term) ms."
        if item.advice.heldAlone > 0 { text += " Held past it on its own \(item.advice.heldAlone.formatted()) times." }
        if item.advice.heldThenBackspace > 0 { text += " Undone with Backspace \(item.advice.heldThenBackspace.formatted()) times." }
        return text
    }

    private func save(_ items: [Item]) {
        do {
            try model.saveTimings(Dictionary(uniqueKeysWithValues: items.compactMap { item in item.suggested.map { (item.id, $0) } }), of: one)
            skipped = []
            problem = nil
        } catch {
            problem = "Couldn't write timing.h: \(error.localizedDescription)"
        }
    }
}

/// A small bar chart of how long one key's taps last, in 25 ms steps, with its time limit
/// drawn as a line. Taps longer than the limit stand out.
struct TapChart: View {
    let bands: [Int]
    let term: Int
    /// A new limit that is advised, or saved but not on the keyboard yet.
    var suggested: Int?

    var body: some View {
        Canvas { context, size in
            let count = max(bands.count, Wire.timingBands)
            let span = Double(count * Wire.bandMs)
            let step = size.width / CGFloat(count)
            let floor = size.height - 1
            let peak = max(bands.max() ?? 0, 1)
            context.fill(Path(CGRect(x: 0, y: floor, width: size.width, height: 1)), with: .color(.primary.opacity(0.15)))
            for (i, n) in bands.enumerated() where n > 0 {
                let height = max(2, CGFloat(n) / CGFloat(peak) * (floor - 3))
                let bar = CGRect(x: CGFloat(i) * step + 1, y: floor - height, width: step - 2, height: height)
                let past = i * Wire.bandMs >= term
                let shape = UnevenRoundedRectangle(topLeadingRadius: 2.5, topTrailingRadius: 2.5).path(in: bar)
                context.fill(shape, with: .color(past ? Theme.data : .secondary.opacity(0.65)))
            }
            let x = { (ms: Int) in CGFloat(Double(ms) / span) * size.width }
            if let suggested, suggested != term {
                var line = Path()
                line.move(to: CGPoint(x: x(suggested), y: 0))
                line.addLine(to: CGPoint(x: x(suggested), y: floor))
                context.stroke(line, with: .color(.secondary), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            }
            context.fill(Path(CGRect(x: x(term) - 0.75, y: 0, width: 1.5, height: floor)), with: .color(.primary))
        }
    }
}
