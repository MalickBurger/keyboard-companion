import CompanionCore
import SwiftUI

/// Practice mode: shows a symbol, you type it on the keyboard, it times you. Only keys typed
/// into this window are seen, and only per-symbol tries, misses and times are kept.
@MainActor
final class PracticeModel: ObservableObject {
    enum Set_: String, CaseIterable, Identifiable {
        case symbols = "Symbols", numbers = "Numbers", both = "Both"
        var id: String { rawValue }
        var layers: [Int] {
            switch self {
            case .symbols: [Layout.symbolLayer]
            case .numbers: [Layout.numberLayer]
            case .both: [Layout.symbolLayer, Layout.numberLayer]
            }
        }
    }

    enum Feedback: Equatable { case none, correct(Int), wrong(String) }

    @Published var choice = Set_.symbols { didSet { restart() } }
    @Published var alwaysShowLayout = false
    @Published private(set) var current: PracticeItem?
    @Published private(set) var typed = ""
    @Published private(set) var feedback = Feedback.none
    @Published private(set) var showHint = false
    @Published private(set) var records: [String: PracticeRecord] = [:]
    @Published private(set) var streak = 0

    private var session: PracticeSession?
    private var keymap: [[UInt16]] = []
    /// Brings the hint or, after a right answer, the next symbol.
    private var hintTask: Task<Void, Never>?
    private let url: URL?

    init(demo: Bool = false) {
        url = demo ? nil : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PiantorCompanion/practice.json")
        if let url, let data = try? Data(contentsOf: url),
           let saved = try? JSONDecoder().decode([String: PracticeRecord].self, from: data) {
            records = saved
        }
    }

    var items: [PracticeItem] { session?.items ?? [] }

    func begin(keymap: [[UInt16]]) {
        guard keymap != self.keymap || session == nil else { return }
        self.keymap = keymap
        restart()
    }

    private func restart() {
        session = PracticeSession(items: PracticeSession.items(keymap: keymap, layers: choice.layers), records: records)
        streak = 0
        advance()
    }

    private func advance() {
        current = session?.next()
        typed = ""
        feedback = .none
        showHint = false
        hintTask?.cancel()
        hintTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self?.showHint = true  // stuck for a while: show where it is
        }
    }

    func type(_ characters: String) {
        guard let session, current != nil, !characters.isEmpty else { return }
        if case .correct = feedback { return }  // this one is done, and the next isn't there yet
        switch session.type(characters) {
        case .partial:
            typed = session.typed
        case let .correct(ms):
            typed = current?.text ?? ""
            feedback = .correct(ms)
            records = session.records
            if !showHint { streak += 1 }
            save()
            hintTask?.cancel()
            hintTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled else { return }
                self?.advance()
            }
        case let .wrong(text):
            typed = ""
            feedback = .wrong(text)
            showHint = true
            streak = 0
        }
    }

    func resetScores() {
        records = [:]
        save()
        restart()
    }

    private func save() {
        guard let url, let data = try? JSONEncoder().encode(records) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    /// For the preview pictures.
    func showForPreview(_ text: String, records: [String: PracticeRecord]) {
        self.records = records
        session = PracticeSession(items: PracticeSession.items(keymap: keymap, layers: choice.layers), records: records)
        current = session?.items.first { $0.text == text }
        showHint = true
        feedback = .wrong("[")
    }
}

struct PracticeView: View {
    @EnvironmentObject private var model: CompanionModel
    @EnvironmentObject private var practice: PracticeModel
    @FocusState private var focused: Bool
    @State private var confirmReset = false

    var body: some View {
        Page(title: "Practice", note: "Type what you see. Only your times and misses are kept") {
            Toggle("Always show the layout", isOn: $practice.alwaysShowLayout)
            Segmented(selection: $practice.choice).frame(width: 258)
        } content: {
            HStack(alignment: .top, spacing: Theme.gap) {
                Card {
                    target
                        .frame(maxWidth: .infinity)
                        .frame(height: 200)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.well.opacity(0.6)))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 1.5).opacity(focused ? 0.7 : 0))
                        .contentShape(Rectangle())
                        .focusable()
                        .focusEffectDisabled()
                        .focused($focused)
                        .onKeyPress(phases: .down) { press in
                            practice.type(press.characters)
                            return .handled
                        }
                        .onTapGesture { focused = true }
                    hint.frame(maxWidth: .infinity).frame(height: 290)
                }
                scores.frame(width: 270)
            }
            .frame(height: 550)
        }
        .onAppear {
            practice.begin(keymap: model.shownKeymap)
            focused = true
        }
        .onChange(of: model.shownKeymap) { practice.begin(keymap: model.shownKeymap) }
        .onChange(of: practice.choice) { focused = true }
        .confirmationDialog("Reset your practice scores?", isPresented: $confirmReset) {
            Button("Reset scores", role: .destructive) { practice.resetScores() }
        } message: {
            Text("All times and misses are cleared. This can't be undone.")
        }
    }

    private var target: some View {
        VStack(spacing: 6) {
            if let item = practice.current {
                Text(item.text).font(.system(size: 84, weight: .semibold, design: .monospaced))
                Group {
                    switch practice.feedback {
                    case .none: Text(focused ? "Type it on the keyboard" : "Click here, then type it").foregroundStyle(.secondary)
                    case let .correct(ms): Label("\(String(format: "%.1f", Double(ms) / 1000)) s", systemImage: "checkmark").foregroundStyle(Theme.good)
                    case let .wrong(text): Text("That was \(text). Try again.").foregroundStyle(Theme.warning)
                    }
                }
                .font(.body.weight(.medium))
                .frame(height: 20)
            } else {
                Text("No symbols found on this layer.").foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topTrailing) {
            Text("\(practice.streak) in a row")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(12)
                .opacity(practice.streak >= 3 ? 1 : 0)
        }
    }

    @ViewBuilder private var hint: some View {
        if let item = practice.current, practice.showHint || practice.alwaysShowLayout {
            let content = KeymapContent(model: model)
            VStack(spacing: 14) {
                Text(KeymapGuide.howToReach(layer: item.layer, keymap: content.keymap, keys: content.keys, cols: content.cols))
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Board(keys: content.keys, unit: 52, gap: 4) { key in
                    let here = content.position(key) == item.position
                    let held = content.isHeld(key, on: item.layer)
                    LayerCap(legend: content.legend(key, on: item.layer), fill: here || held ? Theme.layer(item.layer) : Theme.key,
                             edge: here || held ? .clear : Theme.keyEdge, ink: here || held ? Theme.onColor : Color.primary.opacity(0.45), size: 16)
                }
            }
        } else {
            Text("The layout appears if you take a couple of seconds or type the wrong key.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The slowest symbols, slowest first; a fixed card, so nothing moves as scores come in.
    private var scores: some View {
        let timed: [(text: String, record: PracticeRecord, ms: Int)] = practice.items.compactMap { item in
            guard let record = practice.records[item.text], let ms = record.averageMs else { return nil }
            return (text: item.text, record: record, ms: ms)
        }
        let shown = timed.sorted { $0.ms > $1.ms }
        let slowest = Double(shown.first?.ms ?? 1)
        return Card(title: "Slowest") {
            Button("Reset…") { confirmReset = true }
                .controlSize(.small)
                .disabled(practice.records.isEmpty)
        } content: {
            if shown.isEmpty {
                Text("Your times show here once you've typed a few.").font(.callout).foregroundStyle(.secondary)
            } else {
                VStack(spacing: 9) {
                    ForEach(shown.prefix(16), id: \.text) { item in
                        let ms = Double(item.ms)
                        let missed = item.record.misses
                        HStack(spacing: 10) {
                            Text(item.text).font(.system(size: 15, weight: .semibold, design: .monospaced)).frame(width: 30)
                            Bar(share: ms / slowest)
                            Text(String(format: "%.1f s", ms / 1000)).font(.callout).monospacedDigit().frame(width: 38, alignment: .trailing)
                        }
                        .frame(height: 20)
                        .help("\(item.text): \(String(format: "%.1f", ms / 1000)) s on average, \(missed) missed of \(item.record.tries)")
                    }
                }
            }
        }
    }
}
