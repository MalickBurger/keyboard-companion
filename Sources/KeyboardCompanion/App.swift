import AppKit
import CompanionCore
import SwiftUI

/// A floating, click-through window above everything, used for the layout and the badge.
@MainActor
final class OverlayController {
    private var panel: NSPanel?

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.appearance = NSAppearance(named: .darkAqua)  // dark on any desktop, in Light too
        return panel
    }

    private var screen: NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
    }

    /// Counts shows and hides, so a fade-out that was overtaken by a new show doesn't hide it.
    private var turn = 0

    /// The popup's size is worked out once, here, and SwiftUI is told to leave the window's size
    /// alone (`sizingOptions = []`). Left to negotiate, the two can keep resizing each other until
    /// AppKit raises an exception, which ends the app; that was the December 2026 crash.
    private func show<V: View>(_ view: V, place: (NSRect, NSSize) -> NSPoint) {
        turn += 1
        let panel = self.panel ?? makePanel()
        self.panel = panel
        let content = view.fixedSize()
        let size = NSHostingController(rootView: content).sizeThatFits(in: NSSize(width: 10_000, height: 10_000))
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: size)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        if let area = screen?.visibleFrame {
            panel.setFrame(NSRect(origin: place(area, size), size: size), display: true)
        }
        if !panel.isVisible { panel.alphaValue = 0 }
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 1
        }
    }

    /// For the popup test: the panel's size, the size limits SwiftUI put on it (none, if it was
    /// kept out), and a picture of what it shows.
    var testState: (size: NSSize, minSize: NSSize, picture: Data?)? {
        guard let panel, let view = panel.contentView else { return nil }
        var png: Data?
        if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: bitmap)
            png = bitmap.representation(using: .png, properties: [:])
        }
        return (panel.frame.size, panel.contentMinSize, png)
    }

    func showLayout<V: View>(_ view: V) {
        show(view) { area, size in NSPoint(x: area.midX - size.width / 2, y: area.minY + 70) }
    }

    func showBadge<V: View>(_ view: V) {
        show(view) { area, size in NSPoint(x: area.maxX - size.width - 16, y: area.maxY - size.height - 12) }
    }

    func hide() {
        guard let panel, panel.isVisible else { return }
        turn += 1
        let mine = turn
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.15
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard self?.turn == mine else { return }
                panel.orderOut(nil)
                panel.contentView = NSView()  // nothing of SwiftUI's stays alive in the hidden panel
            }
        })
    }
}

@main
struct KeyboardCompanionApp: App {
    @StateObject private var model: CompanionModel
    @StateObject private var practice = PracticeModel()
    @StateObject private var updater = FirmwareUpdater()

    init() {
        let arguments = CommandLine.arguments
        // From Alacritty, with what was picked on its screen: the app that is running does the rest.
        if arguments.count == 3, arguments[1] == "--open" {
            if Doorbell.ring(arguments[2], folder: FileManager.default.currentDirectoryPath) { exit(0) }
            NSSound.beep()
            Thread.sleep(forTimeInterval: 0.3)
            exit(1)
        }
        // From Claude Code, with what Claude asks: the app that is running shows it and has the answer.
        if arguments.count > 1, arguments[1] == ClaudeHook.flag {
            ClaudeLine.ask(at: arguments.count > 2 ? URL(fileURLWithPath: arguments[2]) : ClaudeLine.place)
            exit(0)
        }
        if let flag = arguments.firstIndex(of: "--render"), flag + 1 < arguments.count {
            Previews.render(to: URL(fileURLWithPath: arguments[flag + 1]), only: flag + 2 < arguments.count ? arguments[flag + 2] : nil,
                            named: flag + 3 < arguments.count ? arguments[flag + 3] : "")
            exit(0)
        }
        if let flag = arguments.firstIndex(of: "--overlay-test") {
            OverlayTest.run(pictures: flag + 1 < arguments.count ? arguments[flag + 1] : nil)
            exit(0)
        }
        if let flag = arguments.firstIndex(of: "--window-test") {
            WindowTest.run(pictures: flag + 1 < arguments.count ? arguments[flag + 1] : nil)
            exit(0)
        }
        if arguments.contains("--clipboard-test") {
            ClipboardTest.run()
            exit(0)
        }
        if arguments.contains("--claude-test") {
            ClaudeTest.run()
            exit(0)
        }
        if let flag = arguments.firstIndex(of: "--picture-test"), flag + 2 < arguments.count {
            PictureTest.run(host: arguments[flag + 1], file: URL(fileURLWithPath: arguments[flag + 2]))
            exit(0)
        }
        if arguments.contains("--dictation-test") {
            DictationTest.run()
            exit(0)
        }
        if let flag = arguments.firstIndex(of: "--build-test"), flag + 1 < arguments.count {
            BuildTest.run(log: URL(fileURLWithPath: arguments[flag + 1]))
            exit(0)
        }
        if let flag = arguments.firstIndex(of: "--icon"), flag + 1 < arguments.count {
            AppIcon.write(iconset: URL(fileURLWithPath: arguments[flag + 1]))
            exit(0)
        }
        // A mistyped or newer flag must not open a second copy of the app next to the real one.
        if let unknown = arguments.dropFirst().first(where: { $0.hasPrefix("--") }) {
            print("Unknown or incomplete flag: \(unknown)")
            exit(2)
        }
        _model = StateObject(wrappedValue: CompanionModel())
    }

    var body: some Scene {
        MenuBarExtra {
            MenuView().environmentObject(model)
        } label: {
            MenuLabel(model: model, waiting: model.waiting)
        }
        .menuBarExtraStyle(.window)

        Window("Keyboard Companion", id: "main") {
            MainView().environmentObject(model).environmentObject(practice).environmentObject(updater)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 820)
        .windowResizability(.contentMinSize)
    }
}

/// Writes pictures of each screen, using the built-in sample keymap and made-up totals, so
/// the screens can be checked without the keyboard. Each is drawn in a real (off-screen)
/// window, in Dark and Light (or `only` one of them), so controls and colours look as they do
/// in the app. `named`: only those whose name begins like that.
@MainActor
enum Previews {
    static func render(to folder: URL, only: String? = nil, named: String = "") {
        NSApplication.shared.setActivationPolicy(.accessory)
        let model = CompanionModel(demo: true)
        for (name, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] where only == nil || only == name {
            let out = folder.appendingPathComponent(name)
            try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            func save<V: View>(_ view: V, _ file: String, window: Bool = true) {
                guard file.hasPrefix(named) else { return }
                let content = view.environmentObject(model)
                    .background(window ? Color(nsColor: .windowBackgroundColor) : Color.clear)
                let host = NSHostingView(rootView: content)
                let frame = NSRect(origin: .zero, size: host.fittingSize)
                let box = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
                box.appearance = NSAppearance(named: appearance)
                box.isOpaque = false
                box.backgroundColor = window ? .windowBackgroundColor : NSColor(white: appearance == .darkAqua ? 0.25 : 0.75, alpha: 1)
                box.contentView = host
                host.frame = frame
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.25))
                guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                    print("could not render \(file)")
                    return
                }
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?
                    .write(to: out.appendingPathComponent("\(file).png"))
                print("wrote \(name)/\(file).png")
            }
            screens(model: model, save: save)
        }
    }

    private static func screens(model: CompanionModel, save: (AnyView, String, Bool) -> Void) {
        func window<V: View>(_ view: V, _ name: String) { save(AnyView(view), name, true) }
        func floating<V: View>(_ view: V, _ name: String) { save(AnyView(view.padding(20)), name, false) }
        floating(LayerOverlay(layer: 5, model: model), "overlay-fun")
        floating(LayerOverlay(layer: 4, model: model), "overlay-sym")
        floating(LayerOverlay(layer: 2, model: model), "overlay-nav")
        floating(LayerOverlay(layer: 5, model: model, board: .toucan), "overlay-fun-toucan2")
        floating(LayerOverlay(layer: 3, model: model, board: .toucan), "overlay-boot-toucan2")
        window(AlacrittyLines(), "alacritty-lines")
        window(HStack(spacing: 12) { ForEach([0, 1, 4, 12], id: \.self) { Image(nsImage: MenuIcon.image(isReady: $0 != 1, waiting: $0)).border(Color.gray.opacity(0.3)) } }.padding(12), "menu-icon")
        func picker(_ state: ClipboardModel.Picker, _ name: String) {
            floating(PickerOverlay(picker: state, base: model.shownKeymap[0], cols: model.shownCols, canSearch: true), name)
        }
        picker(model.clipboard.pretendPicker(), "picker")
        picker(model.clipboard.pretendPicker(plain: true, tapped: [.recent(1)]), "picker-tapped")
        for (query, name) in [("", "search"), ("the no", "search-words"), ("zebra", "search-none")] {
            floating(SearchView(search: model.clipboard.pretendSearch(query)) { _ in }, name)
        }
        let asked = Answering(asks: Sample.asks, title: "Tidy up the photo importer")
        func asking(_ name: String) { floating(AskView(answering: asked).frame(width: AskView.width, height: AskView.height(of: asked.asks, title: asked.title), alignment: .top).background(AskView.back), name) }
        asking("ask")
        asked.choose(0)
        asking("ask-picked")
        _ = asked.next()
        asked.choose(0)
        asked.choose(2)
        asking("ask-several")
        func talk(_ phase: DictationModel.Phase, _ heard: String, _ level: Float, _ name: String) {
            model.dictation.pretend(phase, heard: heard, level: level)
            floating(TalkOverlay(dictation: model.dictation), name)
        }
        talk(.starting, "", 0, "talk-starting")
        talk(.listening, "Rebase the branch onto main", 0.6, "talk")
        talk(.listening, "It's not working. Don't you think we should have checked the logs first? They are on the other machine, in the folder with yesterday's date, next to the one from the week before", 0.9, "talk-long")
        talk(.message("Didn't hear any words"), "", 0, "talk-nothing")
        model.dictation.pretend(.idle, readiness: .microphoneDenied)
        model.dictation.talk(true)
        floating(TalkOverlay(dictation: model.dictation), "talk-not-ready")
        model.dictation.talk(false)
        model.dictation.pretend(.idle)
        floating(Badge(text: "Num on · Caps Word", color: Theme.layer(1)), "badge")
        floating(Badge(text: "Recording · Nav on", color: .red), "badge-recording")
        floating(Badge(text: "The picture didn't reach studio-mini: its host key isn't known on this Mac", color: Theme.warning), "badge-note")
        floating(Badge(text: "Left half is low (18%), charge it tonight", color: Theme.warning), "badge-battery")
        window(MenuView(), "menu")
        model.pretendInUse(.toucan)
        window(MenuView(), "menu-toucan2")
        model.pretendInUse(.piantor)
        SheetExport.writePDF(KeymapContent(model: model), to: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("piantor-sheet-preview.pdf"))
        let practice = PracticeModel(demo: true)
        practice.begin(keymap: model.shownKeymap)
        var record = PracticeRecord()
        record.tries = 4
        record.misses = 1
        record.recentMs = [900, 1400, 1100]
        var quick = record
        quick.misses = 0
        quick.recentMs = [600, 700]
        practice.showForPreview("(", records: ["(": record, "=": quick, "{": record])
        /// The app's window showing one section, at the size it opens with.
        func main(_ section: AppSection, _ name: String, period: CountsStore.Period = .week, source: CountsStore.Source = .all, mode: HeatmapMode = .presses,
                  board: Keyboard? = nil, layer: Int = 0, updater: FirmwareUpdater? = nil, days: Int? = nil, batteries: Batteries? = nil) {
            model.section = section
            if section == .battery { model.pretendBatteries(days: days ?? 45, now: batteries) }
            window(MainView(period: period, source: source, board: board, mode: mode, layer: layer)
                .frame(width: 1280, height: 820)
                .environmentObject(practice)
                .environmentObject(updater ?? FirmwareUpdater()), name)
        }
        /// The keymap page on its own, for the states that depend on typing or on the keyboard.
        func keymap(_ view: KeymapView, _ name: String) {
            window(view.frame(width: 1067, height: 820).background(Theme.page), name)
        }
        main(.keymap, "keymap")
        keymap(KeymapView(query: "("), "keymap-search")
        keymap(KeymapView(layer: 2), "keymap-nav")
        keymap(KeymapView(layer: 0), "keymap-base")
        keymap(KeymapView(previewLive: LiveState(top: 2, capsWord: true, recording: true)), "keymap-live")
        keymap(KeymapView(previewLive: LiveState(top: 5)), "keymap-live-fun")
        main(.clipboard, "clipboard")
        main(.heatmap, "heatmap")
        main(.heatmap, "heatmap-holds", mode: .holds)
        main(.heatmap, "heatmap-mistakes", mode: .mistakes)
        main(.heatmap, "heatmap-mistakes-sym", mode: .mistakes, layer: 4)
        main(.heatmap, "heatmap-nav-today", period: .today, layer: 2)
        if let work = model.bothTotals.macs.first { main(.heatmap, "heatmap-work", source: .mac(work.id)) }
        main(.fingers, "fingers")
        main(.fingers, "fingers-today", period: .today)
        main(.duplicates, "duplicates")
        main(.timing, "timing")
        main(.heatmap, "heatmap-toucan", board: .toucan)
        main(.timing, "timing-toucan", board: .toucan)
        main(.rhythm, "rhythm")
        main(.practice, "practice")
        main(.habits, "habits")
        window(HabitsView().frame(width: 1067, height: 1240), "habits-whole")
        main(.trackpad, "trackpad")
        func trackpad(_ name: String, _ store: CountsStore? = nil) {
            window(TrackpadView(period: .constant(.week), source: .constant(.all), pretend: store).frame(width: 1067, height: 1390), name)
        }
        trackpad("trackpad-whole")
        // Its first days, with firmware that counts less, and nothing yet.
        for (name, weeks, more) in [("trackpad-new", 1, true), ("trackpad-older", 1, false), ("trackpad-none", 0, false)] {
            let store = CountsStore(url: nil)
            Sample.addTrackpad(to: store, weeks: weeks, more: more)
            trackpad(name, store)
        }
        main(.battery, "battery")
        for span in BatteryHistory.Span.allCases { window(BatteryView(showing: span).frame(width: 1067, height: 620), "battery-\(span)") }
        window(BatteryView(showing: .month, hovered: Date().addingTimeInterval(-12.8 * 86400)).frame(width: 1067, height: 820), "battery-pointer")
        main(.battery, "battery-new", days: 1)
        main(.battery, "battery-cables", batteries: Batteries(left: 99, right: 95, leftCable: .full, rightCable: .charging))
        main(.settings, "settings")
        model.dictation.pretend(.idle, readiness: .microphoneDenied)
        main(.settings, "settings-no-microphone")
        model.dictation.pretend(.idle, on: false)
        main(.settings, "settings-dictation-off")
        model.dictation.pretend(.idle)
        main(.update, "update")
        main(.update, "update-by-hand", updater: FirmwareUpdater(preview: .waitingForDrive(byHand: true)))
        model.pretendInUse(.toucan)
        main(.update, "update-toucan-github")
        model.pretendBuilder("my-server")
        main(.update, "update-toucan-docker")
        main(.update, "update-toucan", updater: FirmwareUpdater(preview: .reconnecting, of: .toucan))
        model.pretendInUse(.piantor)
        main(.update, "update-right-half", updater: FirmwareUpdater(preview: .waitingForRight, of: .toucan))
        model.pretendOtherRightHalf()
        main(.update, "update-right-differs")
    }
}

/// Gets the Toucan2's firmware as the Firmware page does, without putting it on. Opened from Finder an app has fewer
/// settings than in a terminal, and may not reach another computer; so this can be tried with `open --args`, too.
enum BuildTest {
    static func run(log: URL) {
        var lines: [String] = []
        let lock = NSLock(), done = DispatchSemaphore(value: 0)
        let write: @Sendable (String) -> Void = { line in
            lock.withLock { lines.append(line) }
            print(line)
        }
        Task.detached {
            let start = Date(), folder = await MainActor.run { CompanionModel(demo: true).toucanFolder }
            if let folder {
                let builder = await ToucanFirmware.builder(folder)
                write("\(folder.path), with \(builder ?? "GitHub")")
                do {
                    let files = try await ToucanFirmware.get(folder, builder: builder, log: write)
                    write("got \(files.left.lastPathComponent) and \(files.right.lastPathComponent) in \(Int(Date().timeIntervalSince(start).rounded())) s")
                } catch { write("failed: \(error)") }
            } else { write("no folder") }
            done.signal()
        }
        while done.wait(timeout: .now()) == .timedOut { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        lock.withLock { try? lines.joined(separator: "\n").write(to: log, atomically: true, encoding: .utf8) }
    }
}

/// Shows and hides the layer popup and badge many times while the model keeps changing, as it
/// does when totals arrive from the keyboard. A crash here is a crash in the app.
@MainActor
enum OverlayTest {
    static func run(rounds: Int = 6, pictures: String? = nil) {
        NSApplication.shared.setActivationPolicy(.accessory)
        UserDefaults.standard.register(defaults: ["showLayouts": true, "showBadge": true])
        let model = CompanionModel(demo: true)
        let overlay = OverlayController()
        func spin(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        var failed = false
        // The real sequence: a layer comes on (popup after 0.6 s; for Num, which stays on after a
        // tap, a badge after 3 more), goes off, and layers are tapped.
        for round in 0..<rounds {
            let layer = [4, 1, 5][round % 3]
            model.pretendLayer(layer)
            spin(1)
            let popup = model.layoutLayer == layer
            spin(3.3)
            let right = popup && (layer == 1 ? model.layoutLayer == nil && model.stickyLayer == 1 : model.layoutLayer == layer && model.stickyLayer == nil)
            print("\(right ? "ok  " : "FAIL") \(Keycodes.layerName(layer)): \(layer == 1 ? "a popup, then a badge" : "the popup stays while it is held")")
            if !right { failed = true }
            model.pretendTotals()
            spin(0.4)
            model.pretendLayer(0)
            spin(0.3)
            for layer in [2, 0, 4, 0, 1, 0] {
                model.pretendLayer(layer)
                spin(layer == 0 ? 0.1 : 0.75)
            }
            model.pretendTotals()
            spin(0.3)
        }
        // And the popup and badge swapped directly, faster than a person would.
        for round in 0..<12 {
            overlay.showLayout(LayerOverlay(layer: round % 2 == 0 ? 4 : 2, model: model))
            spin(0.2)
            overlay.showBadge(Badge(text: round % 2 == 0 ? "Num on" : "Nav on · Caps Word"))
            spin(0.2)
            model.pretendTotals()
            if round % 3 == 0 { overlay.hide() }
            spin(0.1)
            overlay.showLayout(PickerOverlay(picker: model.clipboard.pretendPicker(tapped: round % 2 == 0 ? [] : [.recent(1)]), base: model.shownKeymap[0], cols: model.shownCols, canSearch: true))
            spin(0.1)
            overlay.showLayout(TalkOverlay(dictation: model.dictation))
            for word in 0..<8 {
                model.dictation.pretend(.listening, heard: String(repeating: "more words ", count: word * 4), level: Float(word) / 8)
                spin(0.03)
            }
        }
        // Sizes must be right, and SwiftUI must not have set limits on the window.
        func check(_ name: String, minWidth: CGFloat) {
            guard let state = overlay.testState else { print("FAIL \(name): no panel"); failed = true; return }
            let ok = state.size.width >= minWidth && state.size.height >= 28 && state.minSize == .zero
            print("\(ok ? "ok  " : "FAIL") \(name): \(Int(state.size.width))x\(Int(state.size.height)), window limit \(state.minSize)")
            if !ok { failed = true }
            if let folder = pictures, let png = state.picture {
                try? png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
            }
        }
        overlay.showBadge(Badge(text: "Nav on"))
        spin(0.4)
        check("badge", minWidth: 70)
        overlay.showLayout(LayerOverlay(layer: 2, model: model))
        spin(0.4)
        check("popup", minWidth: 400)
        overlay.showLayout(PickerOverlay(picker: model.clipboard.pretendPicker(), base: model.shownKeymap[0], cols: model.shownCols, canSearch: true))
        spin(0.4)
        check("picker", minWidth: 700)
        overlay.showLayout(TalkOverlay(dictation: model.dictation))
        spin(0.4)
        check("talk", minWidth: 500)
        overlay.hide()
        spin(0.4)
        UserDefaults.standard.register(defaults: ["showLayouts": false, "showBadge": false, "breakReminders": true])
        let quiet = CompanionModel(demo: true), start = Date()
        quiet.pretendLayer(1)
        spin(4.5)
        let silent = quiet.stickyLayer == 1 && !quiet.hasShownPopup
        quiet.pretendLayer(0)
        for minute in 0...quiet.breakAfterMinutes { quiet.trackTyping(presses: 1000, now: start.addingTimeInterval(Double(minute) * 60)) }
        spin(0.4)
        let reminded = quiet.note != nil && quiet.hasShownPopup
        print("\(silent && reminded ? "ok  " : "FAIL") with the badge switched off a reminder still shows")
        if !silent || !reminded { failed = true }
        if failed { exit(1) }
        print("overlay test: survived")
    }
}
