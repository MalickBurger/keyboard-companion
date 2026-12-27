import AppKit
import CompanionCore
import SwiftUI
import UniformTypeIdentifiers

/// What the keyboard is doing right now, so the keymap can light up as you hold and tap.
struct LiveState: Equatable {
    /// The layer on top: the one your next press lands on.
    var top = 0
    var capsWord = false
    var recording = false
}

/// The keymap: one big keyboard with every layer on its keys, or one layer at a time, then the
/// shortcuts and the how-tos. Searching marks the keys and says what to press.
struct KeymapView: View {
    @EnvironmentObject private var model: CompanionModel
    @State var query = ""
    /// nil shows all layers together.
    @State var layer: Int?
    @State private var saved: String?
    /// For the preview pictures: pretend the keyboard is doing this.
    var previewLive: LiveState?

    static let unit: CGFloat = 76

    var body: some View {
        let content = KeymapContent(model: model)
        let live = previewLive ?? LiveState(top: model.topLayer, capsWord: model.capsWord, recording: model.recording)
        let wanted = query.trimmingCharacters(in: .whitespaces)
        // With all layers showing, the layer you hold stands out; one without a corner of its own
        // (Fun) takes over the keyboard while it is on.
        let onNow = live.top != 0 && content.layers.contains(live.top) ? live.top : nil
        let hasCorner = KeymapContent.corners.contains { $0.layer == onNow }
        let shown = layer ?? (wanted.isEmpty && !hasCorner ? onNow : nil)
        let focus = shown == nil && wanted.isEmpty ? onNow : nil
        Page(title: "Keymap", note: !model.knowsKeymap ? "A sample until your keyboard is connected" : "Hold a layer key on the keyboard and it lights up here") {
            Text(saved ?? "").font(.callout).foregroundStyle(.secondary).lineLimit(1)
            SearchField(text: $query)
            Button("Save as PDF…") { save(content) }
                .help("A printable copy, for a computer without this app")
        } content: {
            LayerPicker(layers: [nil] + content.layers.map { $0 }, selection: $layer, live: onNow)
            Card {
                ZStack {
                    Board(keys: content.keys, unit: Self.unit) { key in
                        if let shown {
                            layerCap(key, on: shown, content: content, query: wanted, live: live)
                        } else {
                            MergedCap(content: content, key: key, query: wanted, focus: focus)
                        }
                    }
                    middle(content, shown: shown ?? focus)
                        .frame(width: Self.unit * 2 - 16, height: Self.unit * 3.4)
                        .offset(y: -Self.unit * 0.65)
                }
                .frame(maxWidth: .infinity)
            }
            if wanted.isEmpty {
                HStack(alignment: .top, spacing: Theme.gap) {
                    ShortcutsCard(content: content, capsWord: live.capsWord).frame(width: 330)
                    HowToCard(content: content)
                }
                .fixedSize(horizontal: false, vertical: true)
            } else {
                AnswersCard(query: wanted, answers: content.answers(to: wanted))
            }
        }
    }

    private func layerCap(_ key: PhysicalKey, on layer: Int, content: KeymapContent, query: String, live: LiveState) -> some View {
        let legend = content.legend(key, on: layer)
        let held = content.isHeld(key, on: layer)
        let recording = live.recording && legend.text == "record"
        let marked = held || legend.matches(query)
        let opens = layer == 0 ? content.opens(key) : nil
        return LayerCap(legend: legend,
                        fill: recording ? Color.red : marked ? Theme.layer(layer) : Theme.key,
                        edge: recording || marked ? .clear : Theme.keyEdge,
                        ink: recording ? .white : marked ? Theme.onColor : query.isEmpty ? nil : Color.primary.opacity(0.25),
                        captionColor: query.isEmpty && !marked ? opens.map(Theme.layer) : nil,
                        size: 23)
            .help(content.summary(key))
    }

    /// Between the two halves: how to read the keys, or the layer's name and how to get to it.
    @ViewBuilder private func middle(_ content: KeymapContent, shown: Int?) -> some View {
        if let shown {
            VStack(spacing: 8) {
                Text(Keycodes.layerName(shown)).font(.system(size: 24, weight: .bold)).foregroundStyle(Theme.layer(shown))
                Text(KeymapGuide.howToReach(layer: shown, keymap: content.keymap, keys: content.keys, cols: content.cols))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.8)
            }
        } else {
            CornerGuide(content: content)
        }
    }

    private func save(_ content: KeymapContent) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = "\(content.board.rawValue) keymap.pdf"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        saved = SheetExport.writePDF(content, to: url) ? "Saved" : "Couldn't save it"
    }
}

/// How to read a key with all its layers: a sample key with the layers' names in their corners.
struct CornerGuide: View {
    let content: KeymapContent

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                KeyFace(fill: .clear, radius: 11)
                Text("Base").font(.system(size: 13, weight: .semibold))
                ForEach(KeymapContent.corners.filter { content.layers.contains($0.layer) }, id: \.layer) { corner in
                    Text(Keycodes.layerName(corner.layer))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Theme.layer(corner.layer))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: corner.place)
                }
            }
            .frame(width: 112, height: 84)
            Text("Each corner is a layer. Hold the thumb key with its name.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A search box with a magnifier and a clear button that keeps its place.
struct SearchField: View {
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Find a key, such as ~ or undo", text: $text)
                .textFieldStyle(.plain)
                .focused($focused)
                .onExitCommand { text = "" }
            Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                .buttonStyle(.plain)
                .opacity(text.isEmpty ? 0 : 1)
                .disabled(text.isEmpty)
                .accessibilityLabel("Clear")
        }
        .font(.system(size: 13))
        .padding(.horizontal, 9)
        .frame(width: 262, height: 28)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.well))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 1.5).opacity(focused ? 0.8 : 0))
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
    }
}

/// What a search found: each way to type it, in steps.
struct AnswersCard: View {
    let query: String
    let answers: [KeymapContent.Answer]

    var body: some View {
        Card(title: answers.isEmpty ? "Nothing on the keyboard matches “\(query)”" : answers.count == 1 ? "1 way" : "\(answers.count) ways") {
            if answers.isEmpty {
                Text("Try the symbol itself, or a word such as paste, volume or F5.").font(.callout).foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 24, alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 10) {
                    ForEach(answers) { answer in
                        HStack(spacing: 12) {
                            LayerCap(legend: Legend(text: answer.legend.text, icon: answer.legend.icon, name: answer.legend.name, kind: .symbol), size: 17)
                                .frame(width: 40, height: 36)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(answer.steps).font(.callout.weight(.medium))
                                HStack(spacing: 5) {
                                    if let layer = answer.layer { CornerMark(layer: layer).scaleEffect(0.8) }
                                    Text([answer.layer.map { "\(Keycodes.layerName($0)) layer" } ?? "Shortcut", answer.legend.name].joined(separator: " · "))
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                            .lineLimit(1)
                        }
                    }
                }
            }
        }
    }
}

struct ShortcutsCard: View {
    let content: KeymapContent
    var capsWord = false

    var body: some View {
        Card(title: "Shortcuts", info: "Hold the modifier, then press the key: \(content.modifierHomes).") {
            VStack(alignment: .leading, spacing: 12) {
                chips("Modifier and key", content.overrides)
                chips("Pressed together", content.combos)
            }
        }
    }

    @ViewBuilder private func chips(_ title: String, _ items: [KeymapGuide.Shortcut]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 2), spacing: 6) {
                    ForEach(items, id: \.keys) { item in
                        let on = capsWord && item.result == "Caps Word"
                        HStack(spacing: 6) {
                            Text(item.keys).foregroundStyle(on ? Theme.onColor : .secondary)
                            Spacer(minLength: 2)
                            Text(item.result).fontWeight(.semibold).foregroundStyle(on ? Theme.onColor : .primary)
                        }
                        .font(.callout)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .padding(.horizontal, 9)
                        .frame(height: 26)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(on ? Theme.good : Theme.well))
                    }
                }
            }
        }
    }
}

/// The keys that need more than a press, with their steps, in two columns of about equal length.
struct HowToCard: View {
    let content: KeymapContent

    var body: some View {
        let tips = content.howTos
        // Each tip takes its text plus a title line; split where the columns differ least.
        let lengths = tips.map { $0.steps.count + 60 }
        let split = (0...tips.count).min { a, b in uneven(lengths, a) < uneven(lengths, b) } ?? tips.count
        Card(title: "How to") {
            HStack(alignment: .top, spacing: 24) {
                column(Array(tips.prefix(split)))
                column(Array(tips.dropFirst(split)))
            }
        }
    }

    private func uneven(_ lengths: [Int], _ split: Int) -> Int {
        abs(lengths.prefix(split).reduce(0, +) - lengths.dropFirst(split).reduce(0, +))
    }

    private func column(_ tips: [KeymapGuide.HowTo]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(tips, id: \.title) { tip in
                VStack(alignment: .leading, spacing: 2) {
                    Text(tip.title).font(.callout.weight(.semibold))
                    Text(tip.steps).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

// MARK: On paper

/// The keymap on one page, for print: the big keyboard, each layer on its own, and the words.
struct SheetPage: View {
    let content: KeymapContent

    var body: some View {
        let cell: CGFloat = 474
        let layers = content.layers.filter { $0 != 0 }
        let rows = stride(from: 0, to: layers.count, by: 2).map { Array(layers[$0..<min($0 + 2, layers.count)]) }
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(content.board.rawValue) keymap").font(.title2.bold())
                Spacer()
                Text(Date().formatted(date: .abbreviated, time: .omitted)).font(.caption).foregroundStyle(.secondary)
            }
            ZStack {
                Board(keys: content.keys, unit: KeymapView.unit) { MergedCap(content: content, key: $0) }
                CornerGuide(content: content).frame(width: KeymapView.unit * 2 - 16).offset(y: -KeymapView.unit * 0.65)
            }
            .frame(maxWidth: .infinity)
            ForEach(rows, id: \.self) { row in
                HStack(alignment: .top, spacing: 24) {
                    ForEach(row, id: \.self) { layer in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(Keycodes.layerName(layer)).font(.headline).foregroundStyle(Theme.layer(layer))
                            Text(KeymapGuide.howToReach(layer: layer, keymap: content.keymap, keys: content.keys, cols: content.cols))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                            Board(keys: content.keys, unit: cell / 12, gap: 3) { key in
                                let held = content.isHeld(key, on: layer)
                                LayerCap(legend: content.legend(key, on: layer), fill: held ? Theme.layer(layer) : Theme.key,
                                         ink: held ? Theme.onColor : nil, size: 14)
                            }
                        }
                        .frame(width: cell, alignment: .topLeading)
                    }
                    if row.count < 2 { ShortcutsCard(content: content).fixedSize(horizontal: false, vertical: true) }
                }
            }
            if layers.count % 2 == 0 { ShortcutsCard(content: content) }
            HowToCard(content: content)
        }
        .frame(width: Theme.contentWidth, alignment: .leading)
    }
}

@MainActor
enum SheetExport {
    /// Draws the keymap as one PDF page, in Light colours on white.
    @discardableResult
    static func writePDF(_ content: KeymapContent, to url: URL) -> Bool {
        let page = SheetPage(content: content)
            .padding(28)
            .background(Color.white)
            .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: page)
        var done = false
        // Colours are chosen for the appearance in force while drawing: Light, whatever the Mac uses.
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            renderer.render { size, draw in
                var box = CGRect(origin: .zero, size: size)
                guard let pdf = CGContext(url as CFURL, mediaBox: &box, nil) else { return }
                pdf.beginPDFPage(nil)
                draw(pdf)
                pdf.endPDFPage()
                pdf.closePDF()
                done = true
            }
        }
        return done
    }
}
