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

    /// One of the two keyboards: how the link to it is, and what it last said about itself.
    struct KeyboardState: Equatable {
        var status = Status.searching
        /// What it last reported, also from an earlier day while it isn't connected; empty if it never has.
        var keymap: [[UInt16]] = []
        var cols = Sample.cols
        /// Which version of its keymap folder the firmware was built from; 0 if it doesn't say.
        var build: UInt32 = 0
        /// The same for the Toucan2's right half, and whether that is another than goes with the left one's.
        var rightBuild: UInt32 = 0, otherRightHalf = false
        /// What its firmware has: the clipboard picker and the search in it, the talk key, Enter + G and leaving a
        /// picture's paste in a terminal to this app, and carrying totals between Macs.
        var hasPicker = false, hasSearch = false, hasTalk = false, hasPictures = false, sharesTotals = false
        var batteries: Batteries?
        /// Whether its trackpad can be set from here.
        var takesTrackpadSettings = false
        /// Whether it counts shortcut uses, and presses followed by Backspace; false for older firmware.
        var countsRoutes: Bool?, countsMistakes: Bool?

        var isReady: Bool { if case .ready = status { true } else { false } }
    }

    @Published private(set) var states: [Keyboard: KeyboardState] = [:]
    subscript(board: Keyboard) -> KeyboardState { states[board] ?? KeyboardState() }
    /// The keyboard that was used last, which the menu, the popup and the keymap page are about.
    @Published private(set) var inUse = Keyboard.piantor
    @Published private(set) var topLayer = 0
    /// Every layer switched on right now, one bit per layer (the top one is `topLayer`).
    @Published private(set) var layersOn: UInt32 = 0
    @Published private(set) var capsWord = false
    /// The keyboard is recording keys for its Replay key.
    @Published private(set) var recording = false
    /// A layer that has stayed on (toggled rather than held), shown in the menu bar.
    @Published private(set) var stickyLayer: Int?
    /// The section the app's window shows.
    @Published var section = AppSection.keymap
    @Published private(set) var lastApp: AppRef?
    @Published private(set) var lastCollected: Date?
    @Published private(set) var totalsVersion = 0
    /// The quicker way you are getting used to.
    @Published private(set) var habits = HabitPlan() { didSet { if habits != oldValue { saveHabits() } } }

    @Published var showLayouts: Bool { didSet { defaults.set(showLayouts, forKey: "showLayouts"); refreshOverlay() } }
    @Published var showBadge: Bool { didSet { defaults.set(showBadge, forKey: "showBadge"); refreshOverlay() } }
    @Published private(set) var numberApps: [AppRef] { didSet { saveNumberApps() } }
    @Published var trackpadLikeMac: Bool {
        didSet {
            defaults.set(trackpadLikeMac, forKey: "trackpadLikeMac")
            if !trackpadLikeMac { tellTrackpad(fine: false) }  // first, or the pointer would race for a moment
            trackpad?.isOn = trackpadLikeMac
            matchTrackpad()
        }
    }
    @Published var trackpadDials: TrackpadDials {
        didSet {
            guard trackpadDials != oldValue else { return }
            defaults.set(trackpadDials.kept, forKey: "trackpadDials")
            trackpad?.scrollSpeed = trackpadDials[.scrolling]
            matchTrackpad()
            setTrackpad(again: false)
        }
    }
    @Published var breakReminders: Bool { didSet { defaults.set(breakReminders, forKey: "breakReminders") } }
    @Published var breakAfterMinutes: Int { didSet { defaults.set(breakAfterMinutes, forKey: "breakAfterMinutes") } }
    /// The QMK userspace folder the firmware is built from.
    @Published var userspacePath: String { didSet { defaults.set(userspacePath, forKey: "userspacePath") } }
    @Published private(set) var note: String?
    /// Whether macOS starts this app when you log in (a login item, listed in System Settings).
    @Published private(set) var opensAtLogin = false
    @Published private(set) var loginNote: String?

    /// Each keyboard's totals, in a file of its own, and the two added up.
    let stores: [Keyboard: CountsStore]
    let bothTotals: CountsStore
    /// The totals of one keyboard, or of both.
    func totals(_ board: Keyboard?) -> CountsStore { board.flatMap { stores[$0] } ?? bothTotals }
    let clipboard: ClipboardModel
    let dictation: DictationModel
    let demo: Bool
    /// The Claude conversations that wait for you.
    let waiting = WaitingClaude()
    /// The same things from the Mac's own keyboard.
    let macKeys: MacKeys
    /// Whether what is going on was started there: then no keyboard waits to press Cmd + V.
    private var fromMac = false
    /// What they ask, answered from a popup.
    let questions: ClaudeQuestions
    private let defaults = UserDefaults.standard
    private let links: [Keyboard: HIDLink] = [.piantor: HIDLink(), .toucan: HIDLink.toucan()]
    private var keyboards: Keyboards!
    private var notebooks: [Notebook] = []
    /// How the Toucan2's trackpad feels; none with sample data.
    private var trackpad: TrackpadFeel?
    private var toldTrackpad: TrackpadDials?
    private var triedTrackpad = ""
    var trackpadIsPossible: Bool { trackpad?.isPossible ?? demo }
    private let overlay = OverlayController()
    private var timers: [Timer] = []
    private var peekTask: Task<Void, Never>?
    private(set) var layoutLayer: Int?
    private var typingSince: Date?
    private var lastTyping: Date?
    private var remindedThisStretch = false
    private var noteTask: Task<Void, Never>?
    /// Kept, so that it isn't said again each time the app starts.
    private var knownHistory: (version: Int, history: BatteryHistory)?
    private var batteryWarning = BatteryWarning() {
        didSet { if batteryWarning != oldValue, let data = try? JSONEncoder().encode(batteryWarning) { defaults.set(data, forKey: "batteryWarning") } }
    }
    private var noteColor = Theme.warning
    /// How long a layer must be held before its layout appears, so quick chords don't flash it.
    let peekDelay = 0.6

    init(demo: Bool = false) {
        self.demo = demo
        showLayouts = defaults.object(forKey: "showLayouts") as? Bool ?? true
        showBadge = defaults.object(forKey: "showBadge") as? Bool ?? true
        trackpadLikeMac = defaults.object(forKey: "trackpadLikeMac") as? Bool ?? true
        trackpadDials = TrackpadDials(kept: demo ? nil : defaults.dictionary(forKey: "trackpadDials"))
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
        if !demo, let data = defaults.data(forKey: "habits"), let plan = try? JSONDecoder().decode(HabitPlan.self, from: data) { habits = plan }
        if !demo, let data = defaults.data(forKey: "batteryWarning"), let kept = try? JSONDecoder().decode(BatteryWarning.self, from: data) { batteryWarning = kept }
        questions = ClaudeQuestions(demo: demo)
        macKeys = MacKeys(on: demo ? true : nil)
        if demo {
            stores = [.piantor: CountsStore(url: nil), .toucan: CountsStore(url: nil)]
            bothTotals = CountsStore(together: Keyboard.allCases.compactMap { [stores] in stores[$0] })
            habits = Sample.fill(piantor: stores[.piantor]!, toucan: stores[.toucan]!)
            clipboard = ClipboardModel.sample()
            dictation = DictationModel(on: true, fixes: [WordFix(heard: "get push", write: "git push"), WordFix(heard: "key map", write: "keymap")].compactMap { $0 }, demo: true)
            for (board, name) in [(Keyboard.piantor, "Piantor Pro (sample)"), (.toucan, "Toucan (sample)")] {
                states[board] = KeyboardState(status: .ready(name), keymap: board == .toucan ? Sample.toucanKeymap : Sample.fullKeymap, hasPicker: true, hasSearch: true, hasTalk: true, hasPictures: true,
                                              sharesTotals: true, batteries: board == .toucan ? Batteries(left: 82, right: 94) : nil, takesTrackpadSettings: board == .toucan, countsRoutes: true, countsMistakes: true)
            }
            return
        }
        // The app was called Piantor Companion at first, and its data stayed where it was.
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PiantorCompanion")
        let totals = CountsStore(url: folder.appendingPathComponent("totals.json"))
        if let name = SCDynamicStoreCopyComputerName(nil, nil) { totals.computerName = name as String }
        stores = [.piantor: totals, .toucan: CountsStore(url: folder.appendingPathComponent("totals-toucan2.json"), twin: totals)]
        bothTotals = CountsStore(together: Keyboard.allCases.compactMap { [stores] in stores[$0] })
        clipboard = ClipboardModel(store: ClipboardStore(folder: folder.appendingPathComponent("Clipboard"), oldPins: folder.appendingPathComponent("pins.json")) {
            try ClipboardKey.fetch()
        }, downloads: .real)
        dictation = DictationModel()
        for board in Keyboard.allCases {
            let last = stores[board]?.keymap
            states[board] = KeyboardState(keymap: last?.layers ?? [], cols: last?.cols ?? Sample.cols)
        }
        keyboards = Keyboards(piantor: KeyboardSession(send: { [link = links[.piantor]!] in link.send($0) }), toucan: KeyboardSession(send: { [link = links[.toucan]!] in link.send($0) }))
        for board in Keyboard.allCases {
            let session = keyboards[board], store = self.totals(board)
            session.collected = { [weak self] collected in
                guard let self else { return }
                store.add(collected)
                sync()
                lastCollected = Date()
                totalsVersion += 1
                lookAtHabits()
                trackTyping(presses: collected.presses.joined().reduce(0) { $0 + Int($1) })
            }
            session.awayCollected = { [weak self] batch, presses, holds in
                defer { self?.totalsVersion += 1 }
                return store.addAway(batch: batch, presses: presses, holds: holds)
            }
            session.awayAlreadySaved = { store.wasSaved(awayBatch: $0, total: $1) }
            let notebook = Notebook(session: session, store: store)
            notebook.changed = { [weak self] in self?.totalsVersion += 1 }
            notebooks.append(notebook)
        }
        for keyboard in keyboards.all {
            keyboard.changed = { [weak self] in self?.sync() }
            keyboard.pickerChanged = { [weak self] in self?.fromMac = false; self?.clipboard.pickerChanged(open: $0, plain: $1, yours: $2) }
            keyboard.pickerKey = { [weak self, unowned keyboard] in self?.clipboard.pickerKey(position: $0, cols: keyboard.cols) }
            keyboard.searchAsked = { [weak self] in self?.fromMac = false; self?.clipboard.openSearch() }
            keyboard.pasted = { [weak self] ok in if !ok { self?.pasteYourself() } }
            keyboard.talkChanged = { [weak self] in self?.fromMac = false; self?.dictation.talk($0) }
        }
        clipboard.pressPaste = { [weak self] in
            guard let self else { return }
            if !fromMac { keyboards.paste() } else if !macKeys.paste() { pasteYourself() }
        }
        clipboard.forgetPaste = { [weak self] in self?.forgetPaste(.search) }
        clipboard.takesPasteChanged = { [weak self] in
            self?.offer()
            self?.keyboards.tellOffers()
        }
        clipboard.pictures.news = { [weak self] in self?.show($0) }
        let opener = Opener(pictures: clipboard.pictures)
        opener.news = { [weak self] in self?.show($0) }
        Doorbell.listen { opener.open($0, from: $1) }
        Task { [weak self] in await self?.lookForBuilder() }  // so that the Firmware page knows from the start
        let windowShot = WindowShot()
        windowShot.news = { [weak self] news in
            if case .taken = news { self?.showNote(news.text, for: 2, color: Theme.good) } else { self?.showNote(news.text, for: 8) }
        }
        Shortcut.answer(to: .window) { windowShot.shoot() }
        waiting.news = { [weak self] in self?.showNote($0.text, for: 2, color: Theme.good) }
        waiting.show = { [questions] in questions.show($0) }
        waiting.shown = { [questions] in questions.leave() }
        waiting.looked = { [questions] in questions.check() }
        questions.news = { [weak self] in self?.showNote($0.text, for: 2, color: Theme.good) }
        waiting.watch()
        Shortcut.answer(to: .waiting) { [waiting, questions] in
            questions.opens = "D + K"
            waiting.openNext()
        }
        macKeys.act = { [weak self] in self?.act($0, down: $1, windowShot) }
        macKeys.start()
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                opener.closeTunnels()
                self?.keyboards.toucan.leaveTrackpad()
                self?.trackpad?.giveBack()
                self?.questions.stop()
            }
        }
        dictation.began = { [weak self] in self?.clipboard.rememberBefore() }
        dictation.paste = { [weak self] in self?.clipboard.pasteDictated($0) }
        dictation.forgetPaste = { [weak self] in self?.forgetPaste(.talk) }
        dictation.redrawn = { [weak self] in self?.refreshOverlay() }
        clipboard.pickerRedrawn = { [weak self] in self?.refreshOverlay() }
        trackpad = TrackpadFeel(isOn: trackpadLikeMac)
        trackpad?.scrollSpeed = trackpadDials[.scrolling]
        for board in Keyboard.allCases {
            let keyboard = keyboards[board]
            guard let link = links[board] else { continue }
            link.received = { [unowned keyboard] in keyboard.receive($0) }
            link.connected = { [weak self, unowned keyboard] _ in
                self?.offer()
                keyboard.connected()
                if board == .toucan { self?.trackpad?.connected() }
            }
            link.disconnected = { [weak self, unowned keyboard] in
                keyboard.disconnected()
                if board == .toucan {
                    self?.trackpad?.disconnected()
                    self?.toldTrackpad = nil
                }
                guard let self, keyboards.asker === keyboard, !fromMac else { return }
                clipboard.pickerChanged(open: false, plain: false)  // V can't be let go of any more
                dictation.talk(false)  // nor the talk key
            }
            link.start()
        }
        timers.append(Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.offer()
                self?.keyboards.heartbeat()
                self?.lookAtBatteries()
                self?.trackpad?.look()
                self?.matchTrackpad()
                self?.setTrackpad(again: false)
                self?.notebooks.forEach { $0.tick() }
            }
        })
        timers.append(Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.keyboards.collectCounts()
                self?.setTrackpad(again: true)
            }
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
        lookAtHabits()  // the totals so far may do, also before a keyboard is connected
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

    /// The copy is on the clipboard all the same, so say how to get it out.
    private func pasteYourself() {
        clipboard.refused = true
        showNote("Copied: press Cmd + V to paste", for: 4)
    }

    private func forgetPaste(_ what: Wire.Unpasted) { if !fromMac { keyboards.forgetPaste(what) } }

    /// One of the shortcuts on the Mac's own keyboard.
    private func act(_ act: MacKeys.Act, down: Bool, _ windowShot: WindowShot) {
        guard down else {
            if act == .talk, fromMac { dictation.talk(false) }
            return
        }
        switch act {
        case .waiting:
            questions.opens = "\(MacKeys.held) K"
            waiting.openNext()
        case .window: windowShot.shoot()
        case .clipboard, .download:
            guard clipboard.isWorking else { return showNote("The clipboard history is off: the Clipboard page has the switch", for: 4) }
            fromMac = true
            if act == .clipboard { return clipboard.openSearch() }
            guard clipboard.downloads.isOn else { return showNote("The newest download is off: the Clipboard page has the switch", for: 4) }
            clipboard.pasteNewestDownload { [weak self] in self?.showNote("There is no download to paste", for: 4) }
        case .talk:
            guard dictation.takesKey else { return showNote("Dictation is off or not ready: see Settings", for: 4) }
            fromMac = true
            dictation.talk(true)
        }
    }

    /// Whether a keyboard is connected and answers.
    var isReady: Bool { states.values.contains(where: \.isReady) }
    /// Whether one that is connected waits for new firmware to have this.
    func lacks(_ feature: KeyPath<KeyboardState, Bool>) -> Bool { states.values.contains { $0.isReady && !$0[keyPath: feature] } }

    /// What this app does for the keyboards, told to them with every hello.
    private func offer() {
        keyboards.offer(picker: clipboard.isWorking, talk: dictation.takesKey, pastes: clipboard.takesPaste, swipes: SwipeShortcuts.ofThisMac())
    }

    /// Hands macOS what the Toucan2 says about its trackpad, and once it goes by that, has the keyboard send fine steps.
    private func matchTrackpad() {
        guard let trackpad else { return }
        let toucan = keyboards.toucan
        trackpad.numbers = trackpad.takesFineSteps ? toucan.trackpad ?? .coarse : .coarse
        tellTrackpad(fine: toucan.state == .ready && toucan.trackpad != nil && trackpad.isSet)
    }

    private func tellTrackpad(fine: Bool) {
        guard keyboards.toucan.fineTrackpad != fine else { return }
        keyboards.toucan.fineTrackpad = fine
        keyboards.toucan.tellOffers()
    }

    /// Has the keyboard's trackpad do as you set it. `again`, once a minute: a half that restarted has forgotten it.
    private func setTrackpad(again: Bool) {
        guard let keyboards, keyboards.toucan.state == .ready, keyboards.toucan.trackpad != nil else { return }
        for setting in again ? trackpadDials.unusualSettings : trackpadDials.settings(since: toldTrackpad) {
            keyboards.toucan.tryTrackpad(setting.which, setting.value)
        }
        toldTrackpad = trackpadDials
        // Others to try, as "number:value" with commas between them (trackpad_try.c in the firmware has the numbers):
        // `defaults write` puts them there.
        let wanted = defaults.string(forKey: "trackpadTries") ?? ""
        guard again || wanted != triedTrackpad else { return }
        triedTrackpad = wanted
        for setting in wanted.split(separator: ",").map({ $0.split(separator: ":").compactMap { Int($0) } }) where setting.count == 2 {
            keyboards.toucan.tryTrackpad(setting[0], setting[1])
        }
    }

    private static func status(of keyboard: KeyboardSession, on link: HIDLink) -> Status {
        switch keyboard.state {
        case .disconnected: .searching
        case .connecting: .waiting(link.productName ?? "keyboard")
        case .ready: .ready(link.productName ?? "keyboard")
        case let .outdated(version): .outdated(version)
        }
    }

    /// Only what differs is changed: this runs at every heartbeat, and each change redraws the window.
    private func sync() {
        for board in Keyboard.allCases {
            guard let link = links[board] else { continue }
            let session = keyboards[board], was = self[board]
            var now = was
            now.status = Self.status(of: session, on: link)
            now.build = session.build
            (now.rightBuild, now.otherRightHalf) = (session.rightBuild, session.otherRightHalf)
            (now.hasPicker, now.hasSearch, now.hasTalk, now.hasPictures, now.sharesTotals) = (session.hasPicker, session.hasSearch, session.hasTalk, session.hasPictures, session.hasNotebook)
            now.batteries = session.batteries
            now.takesTrackpadSettings = session.trackpad != nil
            // Still known from before while it is asked again.
            now.countsRoutes = session.countsRoutes ?? was.countsRoutes
            now.countsMistakes = session.countsMistakes ?? was.countsMistakes
            if now.isReady, !was.isReady {
                // The whole keymap has arrived. It stays when the keyboard goes, and is kept with the totals.
                totals(board).note(keymap: session.keymap, cols: session.cols)
                (now.keymap, now.cols) = (session.keymap, session.cols)
                totalsVersion += 1
            }
            if now != was { states[board] = now }
        }
        let inUse = keyboards.current, board: Keyboard = inUse === keyboards.toucan ? .toucan : .piantor
        if self.inUse != board { self.inUse = board }
        if capsWord != inUse.capsWord {
            capsWord = inUse.capsWord
            refreshOverlay()
        }
        if recording != inUse.recording {
            recording = inUse.recording
            refreshOverlay()
        }
        if layersOn != inUse.layerState { layersOn = inUse.layerState }
        if topLayer != inUse.topLayer {
            topLayer = inUse.topLayer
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
            if keyboards?.numbersAreForApp == true && layer == Layout.numberLayer {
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

    /// For the pictures of the screens: acts as if this one was used last.
    func pretendInUse(_ board: Keyboard) { if demo { inUse = board } }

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

    /// Says that a half of the Toucan2 needs charging, a few seconds after you stop typing: while you type nobody
    /// reads it, and long after that nobody is there.
    private func lookAtBatteries() {
        guard let batteries = self[.toucan].batteries else { return }
        if totals(.toucan).note(batteries, build: self[.toucan].build) { totalsVersion += 1 }
        let isFree = note == nil && clipboard.picker == nil && !dictation.isVisible
        let quiet = isFree && (3..<60).contains(Self.secondsSinceInput(pointer: false))
        guard let warning = batteryWarning.look(batteries, quiet: quiet, runsOut: { batteryHistory.runsOut($0) }) else { return }
        showNote(warning, for: 20)
    }

    /// What the Toucan2's batteries did. Worked out again when there is more to go by, and now and then as time passes.
    var batteryHistory: BatteryHistory {
        if let known = knownHistory, known.version == totalsVersion, Date().timeIntervalSince(known.history.asOf) < 600 { return known.history }
        let store = totals(.toucan)
        let history = BatteryHistory(store.batteryReadings()) { store.activeMinutes(from: $0, to: $1) }
        knownHistory = (totalsVersion, history)
        return history
    }

    private func showBreakNote(_ text: String) { showNote(text, for: 20) }

    /// Where a picture or file went or came from, or why it didn't.
    private func show(_ news: Pictures.News) {
        switch news {
        case .sending, .opening: showNote(news.text, for: 60, color: Theme.good)
        case .sent, .opened: showNote(news.text, for: 2, color: Theme.good)
        case .failed, .refused, .notOpened: showNote(news.text, for: 8)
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
            overlay.showLayout(PickerOverlay(picker: picker, base: shownKeymap.first ?? [], cols: shownCols, canSearch: self[inUse].hasSearch))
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
        if showBadge {
            if recording { parts.append("Recording") }
            if let stickyLayer { parts.append("\(Keycodes.layerName(stickyLayer)) on") }
            if capsWord { parts.append("Caps Word") }
        }
        let color = parts.isEmpty ? noteColor : recording ? Color.red : stickyLayer.map(Theme.layer) ?? Theme.good
        if let note { parts.append(note) }  // a warning or a reminder, whatever the badge is set to
        if !parts.isEmpty {
            overlay.showBadge(Badge(text: parts.joined(separator: " · "), color: color))
        } else {
            overlay.hide()
        }
    }

    // MARK: Numbers on in chosen apps

    private func frontAppChanged(_ app: NSRunningApplication?) {
        clipboard.frontAppChanged()
        guard let app, let id = app.bundleIdentifier, id != Bundle.main.bundleIdentifier else { return }
        lastApp = AppRef(bundleID: id, name: app.localizedName ?? id)
        applyNumbersForFrontApp()
    }

    private func applyNumbersForFrontApp() {
        guard let lastApp else { return }
        keyboards?.setNumbers(numberApps.contains(lastApp))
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

    func collectNow() { keyboards?.collectCounts() }

    /// Fetches what the keyboard has counted so far. Restarting it wipes those counts.
    func collectBeforeRestart(_ board: Keyboard) async {
        guard self[board].isReady else { return }
        let session = keyboards[board]
        for _ in 0..<2 {  // one that was already under way may have passed some keys before they were pressed
            let underWay = session.isCollecting
            session.collectCounts()
            let end = Date().addingTimeInterval(5)
            while session.isCollecting, Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
            if !underWay { return }
        }
    }

    /// Restarts the keyboard into its flashing drive, or its half without the cable; false if it isn't connected over the link.
    func restartIntoFlashing(_ board: Keyboard, otherHalf: Bool = false) -> Bool { keyboards?[board].restartIntoFlashing(otherHalf: otherHalf) ?? false }
    /// Whether it is connected with the cable rather than over Bluetooth.
    func isWired(_ board: Keyboard) -> Bool { links[board]?.isWired ?? false }

    var keymapFolder: URL {
        URL(fileURLWithPath: userspacePath).appendingPathComponent(Firmware.keymapPath)
    }
    /// The Toucan2's folder, next to the Piantor's; nil where there is none.
    var toucanFolder: URL? { ToucanFirmware.folder(userspace: userspacePath) }
    /// The Docker that builds the Toucan2's firmware, by its name; nil where only GitHub does.
    @Published private(set) var toucanBuilder: String?

    func lookForBuilder() async {
        guard !demo else { return }
        let found = if let toucanFolder { await ToucanFirmware.builder(toucanFolder) } else { String?.none }
        if found != toucanBuilder { toucanBuilder = found }
    }
    /// For the pictures of the screens.
    func pretendBuilder(_ name: String?) { if demo { toucanBuilder = name } }

    private let timingCache = FileCache<[Int: Int]>()
    private let shortcutCache = FileCache<(combos: [KeymapGuide.Shortcut], overrides: [KeymapGuide.Shortcut])>()
    private let buildCache = FileCache<UInt32?>()
    private let toucanTimingCache = FileCache<[Int: Int]>()
    private let toucanBuildCache = FileCache<UInt32?>()

    /// Where the per-key tapping terms are saved; nil on a Mac without the folder.
    private func timingFile(_ board: Keyboard) -> URL? {
        board == .piantor ? keymapFolder.appendingPathComponent("timing.h") : toucanFolder?.appendingPathComponent(ToucanFirmware.timing)
    }

    /// Per-key tapping terms saved in timing.h (not necessarily flashed yet).
    func savedTimings(_ board: Keyboard) -> [Int: Int] {
        guard let file = timingFile(board) else { return [:] }
        let text = { (try? String(contentsOf: file, encoding: .utf8)) ?? "" }
        return board == .piantor ? timingCache.value(for: [file]) { TimingFile.parse(text(), cols: self[.piantor].cols) }
            : toucanTimingCache.value(for: [file]) { ToucanTimingFile.parse(text()) }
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
    enum FirmwareMatch {
        case notConnected, noFolder, doesNotSay, same, different
        /// The left half does, and the right half has other firmware.
        case rightDiffers
    }

    func firmwareMatch(_ board: Keyboard) -> FirmwareMatch {
        var folder: UInt32?
        if board == .piantor {
            folder = buildCache.value(for: Firmware.sources.map { keymapFolder.appendingPathComponent($0) }) { Firmware.fingerprint(keymapFolder: keymapFolder) }
        } else if let toucan = toucanFolder {
            folder = toucanBuildCache.value(for: ToucanFirmware.sources(toucan).map { toucan.appendingPathComponent($0) }) { ToucanFirmware.fingerprint(toucan) }
        }
        guard let folder else { return .noFolder }
        guard self[board].isReady else { return .notConnected }
        guard self[board].build == folder else { return self[board].build == 0 ? .doesNotSay : .different }
        return self[board].otherRightHalf ? .rightDiffers : .same
    }

    /// Writes timing.h with these per-key terms added to the ones already there.
    func saveTimings(_ changes: [Int: Int], of board: Keyboard) throws {
        guard let file = timingFile(board) else { return }
        var text: String
        if board == .piantor {
            let terms = savedTimings(board).merging(changes) { $1 }, base = keymap(of: board).first ?? []
            let names = Dictionary(uniqueKeysWithValues: terms.keys.map { at in (at, at < base.count ? Keycodes.label(base[at]).main : "key \(at)") })
            text = TimingFile.render(terms, cols: self[board].cols, names: names)
        } else {
            text = ToucanTimingFile.changed(try String(contentsOf: file, encoding: .utf8), changes)
        }
        try text.write(to: file, atomically: true, encoding: .utf8)
        totalsVersion += 1
    }

    // MARK: Habits

    private func saveHabits() {
        if !demo, let data = try? JSONEncoder().encode(habits) { defaults.set(data, forKey: "habits") }
    }

    func startHabit(_ habit: Habit) { habits.start(habit, on: CountsStore.dayKey(Date())) }

    /// Picks the first habit once there is enough typing to go by, and notes when one has stuck.
    private func lookAtHabits() {
        habits.look(today: CountsStore.dayKey(Date())) { bothTotals.keys(of: $0)?.isOffered == true ? bothTotals.days(of: $0) : nil }
    }

    func eraseTotals() {
        stores.values.forEach { $0.eraseAll() }
        notebooks.forEach { $0.hurry() }
        totalsVersion += 1
    }

    /// The name of this Mac on your other Macs; the computer's own when it is empty.
    var macName: String { totals(.piantor).name }
    var computerName: String { totals(.piantor).computerName }
    func renameMac(_ name: String) {
        totals(.piantor).name = name
        notebooks.forEach { $0.hurry() }
    }

    /// For the popup test: whether anything has been on the screen yet.
    var hasShownPopup: Bool { overlay.testState != nil }

    /// For the preview pictures: a made-up history of the batteries, which can end with how they are now.
    func pretendBatteries(days: Int, now: Batteries? = nil) {
        let last = now.map { BatteryReading(at: Date(), $0, build: 2) }
        knownHistory = (totalsVersion, BatteryHistory(Sample.batteries(days: days) + [last].compactMap { $0 }) { [store = totals(.toucan)] in store.activeMinutes(from: $0, to: $1) })
    }

    /// For the preview pictures: the Toucan2 runs what is in the folder, and its right half something else.
    func pretendOtherRightHalf() {
        states[.toucan]?.build = toucanFolder.flatMap(ToucanFirmware.fingerprint) ?? 0
        states[.toucan]?.otherRightHalf = true
    }

    /// For the popup test: acts as if new totals arrived.
    func pretendTotals() { totalsVersion += 1 }

    /// The keymap of a keyboard as it last reported it. Until it ever has, the other's, which is meant to be the
    /// same, or else the built-in sample. The Toucan2 reports its keys in the Piantor's places.
    func keymap(of board: Keyboard) -> [[UInt16]] {
        [self[board].keymap, self[.piantor].keymap, self[.toucan].keymap].first { !$0.isEmpty } ?? Sample.fullKeymap
    }
    /// Whether a keyboard ever reported one.
    var knowsKeymap: Bool { states.values.contains { !$0.keymap.isEmpty } }
    /// That of the keyboard in use, to draw.
    var shownKeymap: [[UInt16]] { keymap(of: inUse) }
    var shownCols: Int { self[inUse].cols }
    /// 36 keys when the keymap never uses the outer pinky column, else all 42.
    var shownKeys: [PhysicalKey] { Layout.keys(for: shownKeymap, cols: shownCols) }
}
