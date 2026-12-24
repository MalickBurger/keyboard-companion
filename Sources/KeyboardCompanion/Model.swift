import AppKit
import CompanionCore
import ServiceManagement
import SwiftUI
import SystemConfiguration

struct AppRef: Codable, Hashable, Identifiable {
    let bundleID: String
    let name: String
    var id: String { bundleID }
}

/// Something worked out from files, kept until one of them changes. The window redraws at every
/// layer change, which is far too often to read and search keymap.c again.
final class FileCache<Value> {
    private var stamps: [String] = []
    private var value: Value?

    func value(for files: [URL], _ make: () -> Value) -> Value {
        let now = files.map { file in
            let facts = try? FileManager.default.attributesOfItem(atPath: file.path)
            return "\(file.path) \((facts?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) \(facts?[.size] as? Int ?? -1)"
        }
        if let value, now == stamps { return value }
        let made = make()
        stamps = now
        value = made
        return made
    }
}

@MainActor
final class CompanionModel: ObservableObject {
    enum Status: Equatable {
        case searching
        case waiting(String)
        case ready(String)
        case outdated(Int)
    }

    @Published private(set) var status = Status.searching
    @Published private(set) var topLayer = 0
    /// Every layer switched on right now, one bit per layer (the top one is `topLayer`).
    @Published private(set) var layersOn: UInt32 = 0
    @Published private(set) var capsWord = false
    /// The keyboard is recording keys for its Replay key.
    @Published private(set) var recording = false
    /// What the keyboard last reported, also from an earlier day while it isn't connected; empty
    /// if it never has.
    @Published private(set) var keymap: [[UInt16]] = []
    @Published private(set) var cols = Sample.cols
    /// A layer that has stayed on (toggled rather than held), shown in the menu bar.
    @Published private(set) var stickyLayer: Int?
    /// The section the app's window shows.
    @Published var section = AppSection.keymap
    @Published private(set) var lastApp: AppRef?
    @Published private(set) var lastCollected: Date?
    @Published private(set) var totalsVersion = 0
    /// Whether the keyboard counts shortcut uses and same-finger presses; false for older firmware.
    @Published private(set) var countsRoutes: Bool?
    /// Whether the keyboard counts presses followed by Backspace; false for older firmware.
    @Published private(set) var countsMistakes: Bool?
    /// Which version of the keymap folder the connected keyboard's firmware was built from; 0 if
    /// it doesn't say.
    @Published private(set) var keyboardBuild: UInt32 = 0

    @Published var showLayouts: Bool { didSet { defaults.set(showLayouts, forKey: "showLayouts"); refreshOverlay() } }
    @Published var showBadge: Bool { didSet { defaults.set(showBadge, forKey: "showBadge"); refreshOverlay() } }
    @Published private(set) var numberApps: [AppRef] { didSet { saveNumberApps() } }
    @Published var breakReminders: Bool { didSet { defaults.set(breakReminders, forKey: "breakReminders") } }
    @Published var breakAfterMinutes: Int { didSet { defaults.set(breakAfterMinutes, forKey: "breakAfterMinutes") } }
    /// The QMK userspace folder the firmware is built from.
    @Published var userspacePath: String { didSet { defaults.set(userspacePath, forKey: "userspacePath") } }
    @Published private(set) var note: String?
    /// Whether macOS starts this app when you log in (a login item, listed in System Settings).
    @Published private(set) var opensAtLogin = false
    @Published private(set) var loginNote: String?

    /// Whether the connected keyboard's firmware has the clipboard picker.
    @Published private(set) var hasPicker = false
    @Published private(set) var hasSearch = false
    @Published private(set) var hasTalk = false
    /// Whether it has Enter + G, and leaves a picture's paste in a terminal to this app.
    @Published private(set) var hasPictures = false
    /// Whether the connected keyboard's firmware carries totals between Macs.
    @Published private(set) var sharesTotals = false

    let store: CountsStore
    let clipboard: ClipboardModel
    let dictation: DictationModel
    let demo: Bool
    private let defaults = UserDefaults.standard
    private let link = HIDLink()
    private var session: KeyboardSession!
    private var notebook: Notebook!
    private let overlay = OverlayController()
    private var timers: [Timer] = []
    private var peekTask: Task<Void, Never>?
    private(set) var layoutLayer: Int?
    private var numbersByApp = false
    private var typingSince: Date?
    private var lastTyping: Date?
    private var remindedThisStretch = false
    private var noteTask: Task<Void, Never>?
    private var noteColor = Theme.warning
    /// How long a layer must be held before its layout appears, so quick chords don't flash it.
    let peekDelay = 0.6

    init(demo: Bool = false) {
        self.demo = demo
        showLayouts = defaults.object(forKey: "showLayouts") as? Bool ?? true
        showBadge = defaults.object(forKey: "showBadge") as? Bool ?? true
        breakReminders = defaults.object(forKey: "breakReminders") as? Bool ?? false
        breakAfterMinutes = defaults.object(forKey: "breakAfterMinutes") as? Int ?? 50
        // Until another is chosen: the repository this app was built in (four folders up from this file).
        let builtIn = (0..<4).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        userspacePath = Firmware.userspace(at: defaults.string(forKey: "userspacePath") ?? builtIn.path)
        if let data = defaults.data(forKey: "numberApps"), let apps = try? JSONDecoder().decode([AppRef].self, from: data) {
            numberApps = apps
        } else {
            numberApps = []
        }
        if demo {
            store = CountsStore(url: nil)
            clipboard = ClipboardModel.sample()
            dictation = DictationModel(on: true, fixes: [WordFix(heard: "get push", write: "git push"), WordFix(heard: "key map", write: "keymap")].compactMap { $0 }, demo: true)
            hasPicker = true
            hasSearch = true
            hasTalk = true
            hasPictures = true
            // Two symbols that swapped places, so the heatmap's note about changed keys shows.
            var before = Sample.fullKeymap
            before[Layout.symbolLayer].swapAt(13, 14)
            store.note(keymap: before, cols: Sample.cols)
            store.note(keymap: Sample.fullKeymap, cols: Sample.cols)
            let counts = Sample.presses[0] ?? []
            // Smaller totals on the Nav and Sym layers, so the layer picker has something to show.
            let layers = (0..<6).map { layer in counts.map { UInt16(layer == 0 ? $0 : layer == 2 ? $0 / 9 : layer == 4 ? $0 / 6 : 0) } }
            var typed = CollectedTotals(layers: 0, positions: 0)
            typed.presses = layers
            typed.holds = layers.map { $0.map { _ in 0 } }
            typed.thenBackspace = layers.map(Sample.mistakes)
            typed.countsMistakes = true
            store.add(typed)
            countsMistakes = true
            Sample.addTypingDay(to: store)
            var extras = CollectedTotals(layers: 0, positions: 0)
            extras.routes = Sample.routes
            extras.sameFinger = Sample.sameFinger
            store.add(extras)
            countsRoutes = true
            store.addAway(batch: 1, presses: [counts.map { UInt32($0 / 4) }], holds: [counts.map { _ in 0 }])
            store.computerName = "MacBook Pro"
            Sample.addOtherMac(to: store)
            sharesTotals = true
            keymap = Sample.fullKeymap
            status = .ready("Piantor Pro (sample)")
            return
        }
        // The app was called Piantor Companion at first, and its data stayed where it was.
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PiantorCompanion")
        store = CountsStore(url: folder.appendingPathComponent("totals.json"))
        if let name = SCDynamicStoreCopyComputerName(nil, nil) { store.computerName = name as String }
        clipboard = ClipboardModel(store: ClipboardStore(folder: folder.appendingPathComponent("Clipboard"), oldPins: folder.appendingPathComponent("pins.json")) {
            try ClipboardKey.fetch()
        })
        dictation = DictationModel()
        if let last = store.keymap {
            keymap = last.layers
            cols = last.cols
        }
        session = KeyboardSession(send: { [link] in link.send($0) })
        session.changed = { [weak self] in self?.sync() }
        session.collected = { [weak self] collected in
            guard let self else { return }
            store.add(collected)
            if countsRoutes != session.countsRoutes { countsRoutes = session.countsRoutes }
            if countsMistakes != session.countsMistakes { countsMistakes = session.countsMistakes }
            lastCollected = Date()
            totalsVersion += 1
            trackTyping(presses: collected.presses.joined().reduce(0) { $0 + Int($1) })
        }
        session.awayCollected = { [weak self] batch, presses, holds in
            guard let self else { return false }
            defer { totalsVersion += 1 }
            return store.addAway(batch: batch, presses: presses, holds: holds)
        }
        session.awayAlreadySaved = { [weak self] batch in self?.store.wasSaved(awayBatch: batch) ?? false }
        notebook = Notebook(session: session, store: store)
        notebook.changed = { [weak self] in self?.totalsVersion += 1 }
        session.pickerChanged = { [weak self] in self?.clipboard.pickerChanged(open: $0, plain: $1, yours: $2) }
        session.pickerKey = { [weak self] position in
            guard let self else { return }
            clipboard.pickerKey(position: position, cols: session.cols)
        }
        session.searchAsked = { [weak self] in self?.clipboard.openSearch() }
        session.pasted = { [weak self] ok in
            // The copy is on the clipboard all the same, so say how to get it out.
            if !ok { self?.clipboard.refused = true }
            if !ok { self?.showNote("Copied: press Cmd + V to paste", for: 4) }
        }
        clipboard.pressPaste = { [weak self] in self?.session.paste() }
        clipboard.forgetPaste = { [weak self] in self?.session.forgetPaste(.search) }
        clipboard.takesPasteChanged = { [weak self] in
            self?.offer()
            self?.session.tellOffers()
        }
        clipboard.pictures.news = { [weak self] in self?.show($0) }
        session.talkChanged = { [weak self] in self?.dictation.talk($0) }
        dictation.began = { [weak self] in self?.clipboard.rememberBefore() }
        dictation.paste = { [weak self] in self?.clipboard.pasteDictated($0) }
        dictation.forgetPaste = { [weak self] in self?.session.forgetPaste(.talk) }
        dictation.redrawn = { [weak self] in self?.refreshOverlay() }
        clipboard.pickerRedrawn = { [weak self] in self?.refreshOverlay() }
        link.received = { [weak self] in self?.session.receive($0) }
        link.connected = { [weak self] name in
            self?.status = .waiting(name)
            self?.offer()
            self?.session.connected()
        }
        link.disconnected = { [weak self] in
            self?.session.disconnected()
            self?.status = .searching
            self?.clipboard.pickerChanged(open: false, plain: false)  // V can't be let go of any more
            self?.dictation.talk(false)  // nor the talk key
        }
        link.start()
        timers.append(Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.offer()
                self?.session.heartbeat()
                self?.notebook.tick()
            }
        })
        timers.append(Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.session.collectCounts() }
        })
        // Common modes: they also run while a menu is open or a view is scrolling.
        for timer in timers { RunLoop.main.add(timer, forMode: .common) }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.frontAppChanged(app) }
        }
        frontAppChanged(NSWorkspace.shared.frontmostApplication)
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }

    /// Adds or removes this app as a login item.
    func setOpensAtLogin(_ on: Bool) {
        guard !demo else { return }
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginNote = nil
        } catch {
            loginNote = "Couldn't change this: \(error.localizedDescription)"
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }

    var isReady: Bool { if case .ready = status { true } else { false } }

    /// What this app does for the keyboard, told to it with every hello.
    private func offer() {
        session.offersPicker = clipboard.isWorking
        session.takesTalk = dictation.isWorking
        session.takesPaste = clipboard.takesPaste
    }

    private func sync() {
        let wasReady = isReady
        let now: Status = switch session.state {
        case .disconnected: .searching
        case .connecting: .waiting(link.productName ?? "keyboard")
        case .ready: .ready(link.productName ?? "keyboard")
        case let .outdated(version): .outdated(version)
        }
        // Only when it differs: this runs at every heartbeat, and each change redraws the window.
        if status != now { status = now }
        if keyboardBuild != session.build { keyboardBuild = session.build }
        if hasPicker != session.hasPicker { hasPicker = session.hasPicker }
        if hasSearch != session.hasSearch { hasSearch = session.hasSearch }
        if hasTalk != session.hasTalk { hasTalk = session.hasTalk }
        if hasPictures != session.hasPictures { hasPictures = session.hasPictures }
        if sharesTotals != session.hasNotebook { sharesTotals = session.hasNotebook }
        if isReady, !wasReady {
            // The whole keymap has arrived. It stays when the keyboard goes, and is kept with the totals.
            store.note(keymap: session.keymap, cols: session.cols)
            if keymap != session.keymap { keymap = session.keymap }
            if cols != session.cols { cols = session.cols }
            totalsVersion += 1
            // Say it again either way: the keyboard may have restarted on its base layer, or kept
            // the number layer on through a pause in the connection.
            let wereOn = numbersByApp
            numbersByApp = false
            applyNumbersForFrontApp()
            if wereOn, !numbersByApp { session.setLayer(Layout.numberLayer, on: false) }
        }
        if capsWord != session.capsWord {
            capsWord = session.capsWord
            refreshOverlay()
        }
        if recording != session.recording {
            recording = session.recording
            refreshOverlay()
        }
        if layersOn != session.layerState { layersOn = session.layerState }
        if topLayer != session.topLayer {
            topLayer = session.topLayer
            layerChanged()
        }
    }

    // MARK: Overlay

    private func layerChanged() {
        peekTask?.cancel()
        peekTask = nil
        stickyLayer = nil
        layoutLayer = nil
        let layer = topLayer
        if layer != 0 {
            if numbersByApp && layer == Layout.numberLayer {
                stickyLayer = layer  // switched on for this app: just the badge
            } else {
                let began = Date()
                let isHeld = KeymapGuide.isHeld(layer: layer, base: shownKeymap.first ?? [])
                peekTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    try? await Task.sleep(for: .seconds(peekDelay))
                    // The popup is for when you hesitate. Pressing a key on the layer, before the
                    // popup or while it shows, means you found it: no popup for this hold.
                    while !Task.isCancelled, topLayer == layer {
                        let on = Date().timeIntervalSince(began)
                        let used = !demo && KeymapGuide.layerUsed(secondsSinceLayerOn: on, secondsSinceInput: Self.secondsSinceInput(pointer: layer == Layout.mouseLayer))
                        let show = KeymapGuide.layerPopup(after: on - peekDelay, used: used, held: isHeld)
                        if show == .badge {
                            layoutLayer = nil
                            stickyLayer = layer
                            refreshOverlay()
                            return
                        }
                        if (show == .keys) != (layoutLayer != nil) {
                            layoutLayer = show == .keys ? layer : nil
                            refreshOverlay()
                        }
                        try? await Task.sleep(for: .milliseconds(80))
                    }
                }
            }
        }
        refreshOverlay()
    }

    /// How long ago the Mac last saw a key press or modifier change from any keyboard (and, for the
    /// mouse layer, a click, scroll or pointer move). Only the time is read, never which key.
    static func secondsSinceInput(pointer: Bool) -> Double {
        // keyDown, flagsChanged, system keys (volume, play); then clicks, moves, drags and scrolling.
        let kinds: [UInt32] = [10, 12, 14] + (pointer ? [1, 3, 25, 5, 6, 7, 27, 22] : [])
        return kinds.compactMap { CGEventType(rawValue: $0) }
            .map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }
            .min() ?? .infinity
    }

    /// For the popup test: acts as if the keyboard reported this layer, with the sample keymap.
    func pretendLayer(_ layer: Int) {
        guard demo else { return }
        topLayer = layer
        layerChanged()
    }

    /// Follows stretches of steady typing, a minute at a time; after `breakAfterMinutes` without a
    /// 5-minute pause, suggests a break once (if break reminders are on).
    func trackTyping(presses: Int, now: Date = Date()) {
        guard presses >= CountsStore.activeMinutePresses else { return }
        if let lastTyping, now.timeIntervalSince(lastTyping) < 5 * 60, let typingSince {
            self.lastTyping = now
            let minutes = Int(now.timeIntervalSince(typingSince) / 60)
            if breakReminders, !remindedThisStretch, minutes >= breakAfterMinutes {
                remindedThisStretch = true
                showBreakNote("\(minutes) min of typing · time for a short break?")
            }
        } else {
            typingSince = now
            lastTyping = now
            remindedThisStretch = false
        }
    }

    private func showBreakNote(_ text: String) { showNote(text, for: 20) }

    /// Where a picture went: it names the machine, in case that is not the one you meant.
    private func show(_ news: Pictures.News) {
        switch news {
        case let .sending(machine): showNote("Sending the picture to \(machine)", for: 60, color: Theme.good)
        case let .sent(machine): showNote("The picture is on \(machine)", for: 2, color: Theme.good)
        case let .failed(machine, why): showNote("The picture didn't reach \(machine): \(why)", for: 8)
        }
    }

    private func showNote(_ text: String, for seconds: Double, color: Color = Theme.warning) {
        note = text
        noteColor = color
        refreshOverlay()
        noteTask?.cancel()
        noteTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.note = nil
            self?.refreshOverlay()
        }
    }

    /// The app's own keymap page is in front. It lights up the layer itself, so no popup over it.
    private var keymapOnScreen: Bool {
        NSApp.isActive && section == .keymap && NSApp.windows.contains { $0.isVisible && $0.identifier?.rawValue.hasPrefix("main") == true }
    }

    /// Shows the clipboard picker while V is held, what you say while you talk, else the layout being peeked at, else a badge (recording, a layer left on, Caps Word), else nothing.
    private func refreshOverlay() {
        if let picker = clipboard.picker, picker.visible {
            overlay.showLayout(PickerOverlay(picker: picker, base: shownKeymap.first ?? [], cols: shownCols, canSearch: hasSearch))
            return
        }
        if dictation.isVisible {
            overlay.showLayout(TalkOverlay(dictation: dictation))
            return
        }
        if let layoutLayer, showLayouts, !keymapOnScreen {
            overlay.showLayout(LayerOverlay(layer: layoutLayer, model: self))
            return
        }
        var parts: [String] = []
        if recording { parts.append("Recording") }
        if let stickyLayer { parts.append("\(Keycodes.layerName(stickyLayer)) on") }
        if capsWord { parts.append("Caps Word") }
        if let note { parts.append(note) }
        if showBadge, !parts.isEmpty {
            let color = recording ? Color.red : stickyLayer.map(Theme.layer) ?? (capsWord ? Theme.good : noteColor)
            overlay.showBadge(Badge(text: parts.joined(separator: " · "), color: color))
        } else {
            overlay.hide()
        }
    }

    // MARK: Numbers on in chosen apps

    private func frontAppChanged(_ app: NSRunningApplication?) {
        guard let app, let id = app.bundleIdentifier, id != Bundle.main.bundleIdentifier else { return }
        lastApp = AppRef(bundleID: id, name: app.localizedName ?? id)
        applyNumbersForFrontApp()
        clipboard.frontAppChanged()
    }

    private func applyNumbersForFrontApp() {
        guard let lastApp, session?.state == .ready else { return }
        let wanted = numberApps.contains(lastApp)
        if wanted && !numbersByApp {
            numbersByApp = true
            session.setLayer(Layout.numberLayer, on: true)
        } else if !wanted && numbersByApp {
            numbersByApp = false
            session.setLayer(Layout.numberLayer, on: false)
        }
    }

    func addNumberApp(_ app: AppRef) {
        guard !numberApps.contains(app) else { return }
        numberApps.append(app)
        applyNumbersForFrontApp()
    }

    func removeNumberApp(_ app: AppRef) {
        numberApps.removeAll { $0 == app }
        applyNumbersForFrontApp()
    }

    private func saveNumberApps() {
        if let data = try? JSONEncoder().encode(numberApps) { defaults.set(data, forKey: "numberApps") }
    }

    // MARK: Totals

    func collectNow() { session?.collectCounts() }

    /// Fetches what the keyboard has counted so far. Restarting it wipes those counts.
    func collectBeforeRestart() async {
        guard isReady else { return }
        for _ in 0..<2 {  // one that was already under way may have passed some keys before they were pressed
            let underWay = session.isCollecting
            session.collectCounts()
            let end = Date().addingTimeInterval(5)
            while session.isCollecting, Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
            if !underWay { return }
        }
    }

    /// Restarts the keyboard into its flashing drive; false if it isn't connected over the link.
    func restartKeyboardIntoFlashing() -> Bool { session?.restartIntoFlashing() ?? false }

    var keymapFolder: URL {
        URL(fileURLWithPath: userspacePath).appendingPathComponent(Firmware.keymapPath)
    }

    private let timingCache = FileCache<[Int: Int]>()
    private let shortcutCache = FileCache<(combos: [KeymapGuide.Shortcut], overrides: [KeymapGuide.Shortcut])>()
    private let buildCache = FileCache<UInt32?>()

    /// Per-key tapping terms saved in timing.h (not necessarily flashed yet).
    var savedTimings: [Int: Int] {
        let file = keymapFolder.appendingPathComponent("timing.h")
        return timingCache.value(for: [file]) {
            TimingFile.parse((try? String(contentsOf: file, encoding: .utf8)) ?? "", cols: shownCols)
        }
    }

    /// The combos and modifier shortcuts written in keymap.c. A Mac without the keymap folder reads
    /// the copy inside the app.
    var shortcuts: (combos: [KeymapGuide.Shortcut], overrides: [KeymapGuide.Shortcut]) {
        let here = keymapFolder.appendingPathComponent("keymap.c")
        let packed = Bundle.main.url(forResource: "keymap", withExtension: "c")
        let file = FileManager.default.fileExists(atPath: here.path) ? here : packed ?? here
        return shortcutCache.value(for: [file]) {
            KeymapGuide.shortcuts(inKeymapSource: (try? String(contentsOf: file, encoding: .utf8)) ?? "")
        }
    }

    /// Whether the keyboard runs what is in the keymap folder.
    enum FirmwareMatch { case notConnected, noFolder, doesNotSay, same, different }

    var firmwareMatch: FirmwareMatch {
        let folder = buildCache.value(for: Firmware.sources.map { keymapFolder.appendingPathComponent($0) }) {
            Firmware.fingerprint(keymapFolder: keymapFolder)
        }
        guard let folder else { return .noFolder }
        guard isReady else { return .notConnected }
        return keyboardBuild == 0 ? .doesNotSay : keyboardBuild == folder ? .same : .different
    }

    /// Writes timing.h with these per-key terms added to the ones already there.
    func saveTimings(_ changes: [Int: Int]) throws {
        var terms = savedTimings
        for (position, ms) in changes { terms[position] = ms }
        let base = shownKeymap.first ?? []
        let names = Dictionary(uniqueKeysWithValues: terms.keys.map { at in
            (at, at < base.count ? Keycodes.label(base[at]).main : "key \(at)")
        })
        let text = TimingFile.render(terms, cols: shownCols, names: names)
        try text.write(to: keymapFolder.appendingPathComponent("timing.h"), atomically: true, encoding: .utf8)
        totalsVersion += 1
    }

    func eraseTotals() {
        store.eraseAll()
        notebook?.hurry()
        totalsVersion += 1
    }

    /// Gives this Mac another name on your other Macs; the computer's own when it is empty.
    func renameMac(_ name: String) {
        store.name = name
        notebook?.hurry()
    }

    /// For the popup test: acts as if new totals arrived.
    func pretendTotals() { totalsVersion += 1 }

    /// The keymap to draw: the keyboard's, or the built-in sample if it has never connected.
    var shownKeymap: [[UInt16]] { keymap.isEmpty ? Sample.fullKeymap : keymap }
    var shownCols: Int { keymap.isEmpty ? Sample.cols : cols }
    /// 36 keys when the keymap never uses the outer pinky column, else all 42.
    var shownKeys: [PhysicalKey] { Layout.keys(for: shownKeymap, cols: shownCols) }
}
