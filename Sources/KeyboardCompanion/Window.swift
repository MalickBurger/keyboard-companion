import CompanionCore
import SwiftUI

/// The parts of the app's one window.
enum AppSection: String, CaseIterable, Identifiable {
    case keymap = "Keymap", practice = "Practice", clipboard = "Clipboard"
    case heatmap = "Heatmap", fingers = "Fingers", timing = "Timing", rhythm = "Rhythm", duplicates = "Duplicates", habits = "Habits", trackpad = "Trackpad"
    case battery = "Battery", update = "Firmware", settings = "Settings"
    var id: String { rawValue }

    var icon: String {
        switch self {
        case .keymap: "keyboard"
        case .practice: "target"
        case .clipboard: "doc.on.clipboard"
        case .heatmap: "flame"
        case .fingers: "hand.raised"
        case .timing: "timer"
        case .rhythm: "chart.bar"
        case .duplicates: "arrow.triangle.branch"
        case .habits: "checkmark.seal"
        case .trackpad: "cursorarrow.motionlines"
        case .battery: "battery.75percent"
        case .update: "cpu"
        case .settings: "gearshape"
        }
    }

    /// Whether it shows totals from the keyboard, which are worth fetching when it opens.
    var showsTotals: Bool { [.heatmap, .fingers, .timing, .rhythm, .duplicates, .habits, .trackpad].contains(self) }

    static let groups: [(title: String?, sections: [AppSection])] = [
        (nil, [.keymap, .practice, .clipboard]),
        ("Your typing", [.heatmap, .fingers, .timing, .rhythm, .duplicates, .habits, .trackpad]),
        ("Setup", [.battery, .update, .settings]),
    ]
}

/// The app's window: the sections at the left, with the keyboard's state under them, and the
/// chosen section beside. The window keeps its size when the section changes.
struct MainView: View {
    @EnvironmentObject private var model: CompanionModel
    /// One period, source and keyboard for all the stats pages, so they stay put as you move between them.
    @State var period = CountsStore.Period.week
    @State var source = CountsStore.Source.all
    /// Nil for both keyboards together.
    @State var board: Keyboard?
    /// Where the pages start, for the preview pictures.
    var mode = HeatmapMode.presses
    var layer = 0

    var body: some View {
        HStack(spacing: 0) {
            Sidebar().frame(width: Theme.sidebarWidth)
            Rectangle().fill(Color.primary.opacity(0.09)).frame(width: 1)
            section.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: Theme.sidebarWidth + Theme.contentWidth + 49, minHeight: 620)
        .background(Theme.page)
        .ignoresSafeArea()
        .onAppear { refresh() }
        .onChange(of: model.section) { refresh() }
    }

    /// Fetches the latest totals, so a stats page never opens on ones from a minute ago.
    private func refresh() {
        if model.section.showsTotals { model.collectNow() }
    }

    @ViewBuilder private var section: some View {
        switch model.section {
        case .keymap: KeymapView()
        case .practice: PracticeView()
        case .clipboard: ClipboardView(clipboard: model.clipboard, downloads: model.clipboard.downloads)
        case .heatmap: HeatmapView(period: $period, source: $source, board: $board, mode: mode, layer: layer)
        case .fingers: FingersView(period: $period, source: $source, board: $board)
        case .timing: TimingView(period: $period, source: $source, board: $board)
        case .rhythm: RhythmView(period: $period, source: $source, board: $board)
        case .duplicates: DuplicatesView(period: $period, source: $source, board: $board)
        case .habits: HabitsView()
        case .trackpad: TrackpadView(period: $period, source: $source)
        case .battery: BatteryView()
        case .update: UpdateView()
        case .settings: SettingsView()
        }
    }
}

struct Sidebar: View {
    @EnvironmentObject private var model: CompanionModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: 48)  // the window's close, minimise and zoom buttons
            ForEach(AppSection.groups, id: \.sections) { group in
                if let title = group.title {
                    Text(title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 18)
                        .padding(.top, 18)
                        .padding(.bottom, 5)
                }
                ForEach(group.sections) { SidebarRow(section: $0, chosen: $0 == model.section, marked: $0 == .update && model.needsFirmware) }
            }
            Spacer(minLength: 12)
            status
        }
        .frame(maxHeight: .infinity)
        .background(Theme.sidebar)
    }

    /// The keyboard's state, in the same three lines whatever it is.
    private var status: some View {
        HStack(alignment: .top, spacing: 9) {
            Circle().fill(model.statusColor).frame(width: 8, height: 8).padding(.top, 5)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.statusTitle).font(.callout.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                Text(model.statusLine).font(.caption).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .overlay(alignment: .top) { Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1) }
    }
}

private struct SidebarRow: View {
    @EnvironmentObject private var model: CompanionModel
    let section: AppSection
    let chosen: Bool
    /// A dot at the end: something here is waiting for you.
    let marked: Bool
    @State private var hovered = false

    var body: some View {
        Button { model.section = section } label: {
            HStack(spacing: 9) {
                Image(systemName: section.icon)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(chosen ? Color.primary : Color.secondary)
                    .frame(width: 20)
                Text(section.rawValue).font(.system(size: 13, weight: .medium))
                Spacer(minLength: 0)
                Circle().fill(Theme.warning).frame(width: 7, height: 7).opacity(marked ? 1 : 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(chosen ? 0.13 : hovered ? 0.06 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .padding(.vertical, 1)
        .onHover { hovered = $0 }
        .help(marked ? "The keymap folder has changes that aren't on the keyboard yet" : "")
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// The filters the stats pages share, always in the same place at the right of the header.
struct PeriodPicker: View {
    @Binding var period: CountsStore.Period
    var body: some View { Segmented(selection: $period).frame(width: 258) }
}

/// Which typing the page shows: on which keyboard, and at which Mac. `watched`: the page needs counts that only an
/// app collects, so what the keyboard counted by itself isn't a choice there. `oneBoard`: it is about one keyboard.
/// `fixedBoard`: and only one of them has it.
struct SourcePicker: View {
    @EnvironmentObject private var model: CompanionModel
    @Binding var source: CountsStore.Source
    @Binding var board: Keyboard?
    var watched = false
    var oneBoard = false
    var fixedBoard = false

    var body: some View {
        let _ = model.totalsVersion
        let shownBoard = oneBoard ? board ?? .piantor : board
        let choices = model.sources(of: shownBoard, watched: watched)
        let shown = model.source(source, of: shownBoard, watched: watched)
        Menu {
            if !fixedBoard {
                Picker("Keyboard", selection: Binding(get: { shownBoard }, set: { board = $0 })) {
                    if !oneBoard { Text("Both keyboards").tag(Keyboard?.none) }
                    ForEach(Keyboard.allCases) { Text($0.rawValue).tag(Keyboard?.some($0)) }
                }
            }
            Picker("Whose typing", selection: Binding(get: { shown }, set: { source = $0 })) {
                ForEach(choices, id: \.source) { Text($0.title).tag($0.source) }
            }
        } label: {
            HStack(spacing: 6) {
                Text("\(shownBoard?.rawValue ?? "Both keyboards") · \(choices.first { $0.source == shown }?.title ?? "")").lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
            }
            .font(.system(size: 12.5))
            .padding(.horizontal, 11)
            .frame(width: 212, height: 28)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.well))
            .contentShape(Rectangle())
        }
        .pickerStyle(.inline)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Which keyboard, and whose typing to show. Your Macs' totals travel with each keyboard, so a Mac is up to date as of when that keyboard was last used there.")
        .accessibilityLabel("Keyboard and whose typing")
    }
}

extension CompanionModel {
    /// Everything together, this Mac, the others by name, and what the keyboard counted by itself.
    func sources(of board: Keyboard?, watched: Bool) -> [(source: CountsStore.Source, title: String)] {
        var sources: [(source: CountsStore.Source, title: String)] = [(.all, "All Macs"), (.here, "This Mac")]
        for mac in totals(board).macs { sources.append((.mac(mac.id), mac.name)) }
        if !watched && totals(board).hasAway { sources.append((.away, "Without the app")) }
        return sources
    }

    /// The chosen source where the page has it, else everything.
    func source(_ chosen: CountsStore.Source, of board: Keyboard?, watched: Bool = false) -> CountsStore.Source {
        sources(of: board, watched: watched).contains { $0.source == chosen } ? chosen : .all
    }
}

/// The keyboard's state in words, for the sidebar and the menu.
extension CompanionModel {
    var statusColor: Color {
        switch self[inUse].status {
        case .ready: Theme.good
        case .waiting, .outdated: Theme.warning
        case .searching: .secondary
        }
    }

    var statusTitle: String {
        switch self[inUse].status {
        case let .ready(name): name
        case let .waiting(name): "Found \(name)"
        case .searching: "No keyboard found"
        case .outdated: "Firmware out of date"
        }
    }

    var statusLine: String {
        switch self[inUse].status {
        case .ready:
            stateLine
        case .waiting: inUse == .toucan ? "It answers once you type on this Mac with it." : "Waiting for it to answer. If this stays, update its firmware."
        case .searching: "Plug in the Piantor, or connect the Toucan2."
        case .outdated: "Typing works. The popup and totals wait for the update."
        }
    }

    /// What is on right now, and below it how full the batteries are.
    private var stateLine: String {
        var on = ["\(Keycodes.layerName(topLayer)) layer"]
        if capsWord { on.append("Caps Word") }
        if recording { on.append("Recording") }
        let line = on.joined(separator: " · ")
        guard let batteries = self[inUse].batteries?.line else { return line }
        return line + "\n" + batteries
    }

    /// Something for the keyboard is ready in the keymap folder, or its firmware is too old.
    var needsFirmware: Bool { Keyboard.allCases.contains(where: needsFirmware) }
    func needsFirmware(_ board: Keyboard) -> Bool {
        if case .outdated = self[board].status { return true }
        return [.different, .rightDiffers].contains(firmwareMatch(board))
    }
}
