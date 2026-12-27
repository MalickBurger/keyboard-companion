import AppKit
import CompanionCore
import SwiftUI

/// Keeps the last copies, and hands one back when its key is tapped while V is held. Only while
/// it is switched on; copies and pins are saved encrypted (ClipboardStore).
@MainActor
final class ClipboardModel: ObservableObject {
    /// Whether macOS lets this app read what other apps copy. It asks once, and after that a
    /// history needs "Always Allow", or macOS would ask again at every copy.
    enum Access { case notAsked, asks, denied, allowed }

    /// The picker while V is held: the copies as they were when it opened, so none moves to
    /// another key while you choose.
    struct Picker {
        var recent: [Clip]
        var pinned: [Clip?]
        /// Whether letting go pastes the first of `recent`: not if the last copy wasn't kept.
        var newestIsFirst: Bool
        var plain = false
        var tapped: [ClipboardKeys.Slot] = []
        /// On the last key of the recent ones; nil while it isn't switched on.
        var download: NewestDownload.Found?
        /// An ordinary paste is over before the popup shows.
        var visible = false

        func clip(_ slot: ClipboardKeys.Slot) -> Clip? {
            if slot == ClipboardKeys.download, let download { return download.newest?.clip }
            return switch slot {
            case let .recent(at): recent.indices.contains(at) ? recent[at] : nil
            case let .pinned(at): pinned.indices.contains(at) ? pinned[at] : nil
            }
        }
    }

    @Published private(set) var history = ClipboardHistory() { didSet { save() } }
    /// macOS wasn't allowed to hand over the key, so what was saved before stays shut.
    @Published private(set) var isLocked = false
    /// Why new copies aren't being saved.
    @Published private(set) var saveProblem: String?
    @Published private(set) var access = Access.allowed
    @Published private(set) var isOn: Bool
    private(set) var picker: Picker?

    /// The popup has to be drawn again, or taken away.
    var pickerRedrawn: () -> Void = {}
    /// Has the keyboard press Cmd + V.
    var pressPaste: () -> Void = {}
    /// Tells the keyboard that the search was closed without a choice.
    var forgetPaste: () -> Void = {}
    /// Gets a picture into a terminal, as the path of a file.
    let pictures: Pictures
    let downloads: NewestDownload
    /// Whether the next ordinary paste is this app's to do: a picture, going to a terminal. The
    /// keyboard is told ahead, because it pastes the moment you let go of V.
    private(set) var takesPaste = false
    var takesPasteChanged: () -> Void = {}

    private let pasteboard: NSPasteboard
    private let store: ClipboardStore?
    /// What was saved has been read, so from now on the disk follows what is kept here. Never
    /// before that: it would be taken for deleted.
    private var restored = false
    private var loading = false
    /// The copies were deleted while they were still being read.
    private var dropped = false
    private let demo: Bool
    private var seen: Int
    /// The count at which there were types but nothing in them.
    private var unread: Int?
    /// The kept copy that is on the clipboard now; nil if what is there wasn't kept.
    private var current: UUID?
    /// The name of the app in front, and the one copies are named after: until the first look after
    /// a switch, that is the app you left.
    var frontApp: () -> String? = { NSWorkspace.shared.frontmostApplication?.localizedName }
    private lazy var copiedIn = frontApp()
    private var timer: Timer?
    private var showTask: Task<Void, Never>?
    private var pasting: Task<Void, Never>?
    /// The keyboard counts on this too: PICKER_MS in keymap.c.
    static let showDelay = 0.25
    /// An app reads the clipboard a moment after Cmd + V, so the next copy waits that long.
    nonisolated static let pasteGap = 0.2
    /// The app you were in takes the keyboard back when the search window goes.
    static let focusGap = 0.12
    private(set) var searchPanel: SearchPanel?

    init(pasteboard: NSPasteboard = .general, store: ClipboardStore? = nil, pictures: Pictures? = nil, downloads: NewestDownload? = nil,
         on: Bool? = nil, demo: Bool = false) {
        self.pasteboard = pasteboard
        self.pictures = pictures ?? Pictures(on: demo ? true : nil, demo: demo)
        self.downloads = downloads ?? NewestDownload()
        self.store = store
        self.demo = demo
        seen = pasteboard.changeCount
        isOn = on ?? UserDefaults.standard.bool(forKey: "clipboardHistory")
        if !demo { checkAccess() }
        store?.trouble = { [weak self] problem in Task { @MainActor in self?.saveProblem = problem } }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in store?.finish() }
        self.pictures.changed = { [weak self] in self?.reconsider() }
        self.downloads.changed = { [weak self] in
            guard let self, picker?.download != nil else { return }
            picker?.download = self.downloads.found
            if picker?.visible == true { pickerRedrawn() }
        }
        if isOn {
            watch()
            load()
        }
    }

    // MARK: On disk

    /// Reads what was saved, away from the app's own thread: macOS may ask you about the key first.
    func load() {
        guard let store, isOn, !restored, !loading else { return }
        loading = true
        Task.detached(priority: .userInitiated) { [weak self] in
            let before = (try? store.load()).map { ClipboardHistory(pinned: $0.pinned, recent: $0.recent) }
            await self?.loaded(before)
        }
    }

    private func loaded(_ before: ClipboardHistory?) {
        loading = false
        defer { dropped = false }
        guard isOn else { return }  // switched off meanwhile
        isLocked = before == nil
        guard var before else { return }
        if dropped { before.clear() }
        restored = true
        history.restore(before)
    }

    private func save() {
        guard isOn, restored else { return }
        store?.save(recent: history.recent, pinned: history.pinned)
    }

    /// For the tests: waits for the disk.
    func finishSaving() { store?.finish() }

    /// For the tests: the app quits. Two at once on one folder would undo each other's changes.
    func quitForTest() {
        store?.finish()
        restored = false
        timer?.invalidate()
    }

    /// Whether the keyboard should offer the picker.
    var isWorking: Bool { isOn && access == .allowed }

    func setOn(_ on: Bool) {
        if !demo { UserDefaults.standard.set(on, forKey: "clipboardHistory") }
        change(to: on)
    }

    /// The same without remembering it: the tests mustn't change the real setting.
    func setOnForTest(_ on: Bool) { change(to: on) }

    private func change(to on: Bool) {
        isOn = on
        if on {
            // The first read is what makes macOS ask, and list this app in System Settings.
            if access == .notAsked { _ = pasteboard.string(forType: .string) }
            seen = pasteboard.changeCount
            checkAccess()
            watch()
            load()
        } else {
            timer?.invalidate()
            timer = nil
            dropped = loading
            // Off means nothing is kept: the copies go from the disk as well. The pins stay there.
            store?.save(recent: [], pinned: restored ? history.pinned : nil)
            restored = false
            isLocked = false
            saveProblem = nil
            history.clear()
            current = nil
        }
        reconsider()
    }

    func checkAccess() {
        let now: Access
        if #available(macOS 15.4, *) {
            now = switch pasteboard.accessBehavior {
            case .default: .notAsked
            case .ask: .asks
            case .alwaysDeny: .denied
            default: .allowed
            }
        } else {
            now = .allowed
        }
        if access != now { access = now }
    }

    static func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Pasteboard") { NSWorkspace.shared.open(url) }
    }

    // MARK: Keeping copies

    /// macOS doesn't say when something is copied, only how many times something was: that count is
    /// looked at twice a second, and the clipboard itself is read only when it has changed.
    /// In a terminal it is looked at more often: a screenshot may be pasted straight after it was taken.
    private func watch() {
        guard !demo, isOn else { return }
        let pace = pictures.isOn && pictures.terminalInFront() ? 0.2 : 0.5
        guard timer?.timeInterval != pace else { return }
        timer?.invalidate()
        let timer = Timer(timeInterval: pace, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
        timer.tolerance = pace / 5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func look() {
        guard isOn else { return }
        defer { reconsider() }
        checkAccess()
        let count = pasteboard.changeCount
        guard count != seen else { return }
        current = nil
        // Emptied, with nothing written yet: writing doesn't change the count, so look again.
        guard pasteboard.types?.isEmpty == false else { return }
        let clip = access == .allowed ? read() : nil
        // Some apps name the types first and write the contents after, which doesn't change the count either: one more look.
        if clip == nil, unread != count {
            unread = count
            return
        }
        seen = count
        if let clip { current = history.add(clip) }
    }

    /// Another app came to the front.
    func frontAppChanged() {
        defer { copiedIn = frontApp() }
        guard isOn else { return }
        watch()
        look()
    }

    private func reconsider() {
        let now = isWorking && pictures.isOn && currentParcel != nil && pictures.terminalInFront()
        guard now != takesPaste else { return }
        takesPaste = now
        takesPasteChanged()
    }

    /// The picture or files on the clipboard now, if that copy was kept.
    private var currentParcel: Clip? {
        guard let current, let clip = history.recent.first(where: { $0.id == current }) ?? history.pinned.lazy.compactMap({ $0 }).first(where: { $0.id == current }) else { return nil }
        return clip.needsPath ? clip : nil
    }

    private func read() -> Clip? {
        let offered = (pasteboard.types ?? []).map(\.rawValue)
        guard !Clip.isPrivate(types: offered) else { return nil }
        let items = (pasteboard.pasteboardItems ?? []).map { item in
            let types = Clip.worthKeeping(of: item.types.map(\.rawValue))
            return Dictionary(uniqueKeysWithValues: types.compactMap { type in
                item.data(forType: NSPasteboard.PasteboardType(type)).map { (type, type == Clip.file ? Clip.byPath($0) : $0) }
            })
        }
        return Clip(items: items, app: copiedIn)
    }

    /// Puts a copy on the clipboard, whole or only its words.
    func put(_ clip: Clip, plain: Bool = false) {
        look()  // what was copied a moment ago would be lost
        let items: [[String: Data]] = if plain, let text = clip.text, clip.kind != .files { [[Clip.plain: Data(text.utf8)]] } else { clip.items }
        pasteboard.clearContents()
        pasteboard.writeObjects(items.map { types in
            let item = NSPasteboardItem()
            for (type, data) in types { item.setData(data, forType: NSPasteboard.PasteboardType(type)) }
            return item
        })
        seen = pasteboard.changeCount  // ours, so not a new copy
        current = clip.id
    }

    // MARK: The picker

    /// `yours`: V was let go of, and the keyboard left the paste to this app.
    func pickerChanged(open: Bool, plain: Bool, yours: Bool = false) {
        showTask?.cancel()
        if open {
            look()  // something copied less than half a second ago
            downloads.refresh()
            picker = Picker(recent: Array(history.recent.prefix(ClipboardHistory.recentOnKeys)), pinned: history.pinned,
                            newestIsFirst: current != nil && current == history.recent.first?.id, download: downloads.isOn ? downloads.found : nil)
            showTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(Self.showDelay))
                guard !Task.isCancelled, let self, picker != nil else { return }
                picker?.visible = true
                pickerRedrawn()
            }
            return
        }
        if picker != nil, plain || yours { pasteNewest(plain: plain) }
        closePicker()
    }

    private func closePicker() {
        guard let closed = picker else { return }
        picker = nil
        // Now that nothing is on screen: what was pasted counts as the newest.
        for slot in closed.tapped { if let clip = closed.clip(slot) { history.used(clip.id) } }
        if closed.visible { pickerRedrawn() }
    }

    func pickerKey(position: Int, cols: Int) {
        guard let open = picker else { return }
        if let slot = ClipboardKeys.slot(position: position, cols: cols) {
            if slot == ClipboardKeys.download, let download = open.download { return pasteDownload(download) }
            guard let clip = open.clip(slot) else { return }  // nothing on that key
            picker?.tapped.append(slot)
            let plain = open.plain
            paste { [weak self] in self?.offer(clip, plain: plain) }
        } else {
            picker?.plain.toggle()  // the only other key the keyboard passes on is Space
        }
        if open.visible { pickerRedrawn() }
    }

    private func pasteDownload(_ download: NewestDownload.Found) {
        guard download.newest != nil || download == .looking else { return }  // the key may come before the folder has been read
        picker?.tapped.append(ClipboardKeys.download)
        pasteDownload()
        if picker?.visible == true { pickerRedrawn() }
    }

    /// `missing`: there was nothing to paste.
    private func pasteDownload(missing: @escaping () -> Void = {}) {
        paste { [weak self] in
            guard let self, let newest = await downloads.newest() else {
                missing()
                return Afterwards(gap: 0, presses: false) {}
            }
            history.add(newest.clip)  // a copy like any other from here on
            return offer(newest.clip)
        }
    }

    /// The newest download without the popup, for the Mac's own keyboard.
    func pasteNewestDownload(missing: @escaping () -> Void) {
        look()
        downloads.refresh()
        pasteDownload(missing: missing)
    }

    /// Num while V is held: a window to find any copy by its words. `shown: false` is for the tests,
    /// which mustn't take the keyboard from you.
    func openSearch(shown: Bool = true) {
        showTask?.cancel()
        closePicker()
        look()
        searchPanel?.makeRoom()
        let panel = SearchPanel(search: ClipboardSearch(history: history)) { [weak self] choice, plain in
            self?.searchPanel = nil
            guard let self else { return }
            guard let choice else { return forgetPaste() }
            history.used(choice.id)
            paste(after: Self.focusGap) { [weak self] in self?.offer(choice, plain: plain) }
        }
        searchPanel = panel
        if shown { panel.open() }
    }

    /// What is on the clipboard now: a picture or files as the window in front can take it, anything else as
    /// it is or without its formatting. Something marked private is pasted as it is: putting it back
    /// as ordinary text would take the mark off.
    private func pasteNewest(plain: Bool) {
        paste { [weak self] in
            guard let self else { return nil }
            look()  // the keyboard may have gone by what was there a moment ago
            if let parcel = currentParcel { return offer(parcel) }
            guard plain, !Clip.isPrivate(types: (pasteboard.types ?? []).map(\.rawValue)), let clip = read() else { return nil }
            let kept = current
            put(clip, plain: true)
            current = kept
            return nil
        }
    }

    /// Puts a copy on the clipboard for the window in front. For a picture or files and a terminal that
    /// is a path, and the copy itself follows once that has been pasted.
    private func offer(_ clip: Clip, plain: Bool = false) -> Afterwards? {
        look()  // what was copied a moment ago would be lost
        let path: String
        switch pictures.paste(for: clip) {
        case let .text(text): path = text
        case .asItIs:
            put(clip, plain: plain)
            return nil
        case .nothing:
            if clip.id != current { put(clip) }
            return Afterwards(gap: 0, presses: false) {}
        }
        let mine = putPassing(path)
        return Afterwards(gap: Self.dictatedGap) { [weak self] in
            guard let self, !refused, pasteboard.changeCount == mine else { return }
            put(clip)
            reconsider()
        }
    }

    /// Text that is only there to be pasted once: it isn't kept as a copy, by this or by other
    /// clipboard apps, and doesn't go to your other devices. Gives the clipboard's count after it.
    private func putPassing(_ text: String) -> Int {
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        pasteboard.writeObjects([item])
        seen = pasteboard.changeCount
        current = nil
        return seen
    }

    /// What is left to do once a paste has been read, and how long that may take.
    private struct Afterwards {
        var gap: Double
        /// False when there is nothing to paste after all.
        var presses = true
        var then: @MainActor () -> Void
    }

    /// One paste at a time: the clipboard is changed, the keyboard presses Cmd + V, and the app in
    /// front gets a moment to read it.
    private func paste(after delay: Double = 0, _ prepare: @escaping @MainActor () async -> Afterwards?) {
        let before = pasting
        pasting = Task { @MainActor [weak self] in
            await before?.value
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            let after = await prepare()
            self?.refused = false
            guard after?.presses != false else { return self?.forgetPaste() ?? () }
            self?.pressPaste()
            try? await Task.sleep(for: .seconds(after?.gap ?? Self.pasteGap))
            after?.then()
        }
    }

    // MARK: Dictated words

    /// What was on the clipboard, whole, to put back after a dictation. Only kept in memory.
    private struct Before {
        var count: Int
        var items: [[NSPasteboard.PasteboardType: Data]]
        var kept: UUID?
    }
    private var before: Before?
    /// The keyboard didn't press Cmd + V, so what was to be pasted has to stay on the clipboard.
    var refused = false
    /// Longer than `pasteGap`: whoever is late here would paste what was there before.
    static let dictatedGap = 0.6

    /// Called as you start to talk, when a slow clipboard holds nobody up.
    func rememberBefore() {
        look()  // something copied less than half a second ago
        if let now = snapshot() { before = now }  // not if the words from a moment ago are still there
    }

    /// nil if it can't come back: this app may not read it, or it is marked private. A password
    /// manager clears its own copy after a while, and wouldn't know it if this app put it back.
    private func snapshot() -> Before? {
        checkAccess()
        let types = (pasteboard.types ?? []).map(\.rawValue)
        guard access == .allowed, !Clip.isPrivate(types: types) else { return nil }
        let items = (pasteboard.pasteboardItems ?? []).map { item in
            Dictionary(item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }, uniquingKeysWith: { first, _ in first })
        }
        return Before(count: pasteboard.changeCount, items: items, kept: current)
    }

    /// Pastes what was said. It isn't kept as a copy, and what was on the clipboard comes back.
    func pasteDictated(_ text: String) {
        paste { [weak self] in
            guard let self else { return nil }
            look()  // what was copied a moment ago belongs in the history
            if before?.count != pasteboard.changeCount { before = snapshot() }
            let mine = putPassing(text)
            return Afterwards(gap: Self.dictatedGap) { [weak self] in
                guard let self, !refused, let before, pasteboard.changeCount == mine else { return }
                putBack(before)
            }
        }
    }

    private func putBack(_ before: Before) {
        pasteboard.clearContents()
        pasteboard.writeObjects(before.items.filter { !$0.isEmpty }.map { types in
            let item = NSPasteboardItem()
            for (type, data) in types { item.setData(data, forType: type) }
            return item
        })
        seen = pasteboard.changeCount
        current = before.kept
        self.before?.count = seen  // a dictation straight after finds it as it was
        reconsider()
    }

    // MARK: The page

    func pin(_ clip: Clip) { history.pin(clip.id) }
    func unpin(slot: Int) { history.unpin(slot: slot) }
    func remove(_ clip: Clip) { history.remove(clip.id) }
    func clear() {
        dropped = loading
        if !restored { store?.save(recent: [], pinned: nil) }  // locked: they can still be deleted
        history.clear()
    }
    func copy(_ clip: Clip) {
        put(clip)
        history.used(clip.id)
    }

    // MARK: Sample

    static func sample() -> ClipboardModel {
        let now = Date()
        let latest = Downloads.clip(of: URL(fileURLWithPath: "/Users/sam/Downloads/Quarterly report.pdf")).map { Downloads.Newest(clip: $0, addedAt: now.addingTimeInterval(-2 * 60)) }
        let model = ClipboardModel(pasteboard: .withUniqueName(), downloads: NewestDownload(on: true, found: latest.map { .file($0) } ?? .nothing), on: true, demo: true)
        func add(_ text: String, _ app: String, _ minutes: Double) {
            if let clip = Clip(text: text, copiedAt: now.addingTimeInterval(-minutes * 60), app: app) { model.history.add(clip) }
        }
        add("Kind regards,\nSam", "Mail", 190)
        add("0x7E40", "Terminal", 175)
        for _ in 0..<2 { if let clip = model.history.recent.first { model.pin(clip); model.remove(clip) } }
        add("rsync -av --dry-run ~/Pictures/ backup:/pictures/", "Terminal", 160)
        add("SELECT day, sum(presses) FROM totals GROUP BY day ORDER BY day DESC LIMIT 14;", "TablePlus", 120)
        add("The meeting moved to Thursday at 10:30, same room as last time.", "Mail", 95)
        add("#E07B22", "Figma", 71)
        add("https://github.com/qmk/qmk_firmware/pulls", "Safari", 44)
        if let picture = samplePicture, let clip = Clip(items: [["public.png": picture]], copiedAt: now.addingTimeInterval(-31 * 60), app: "Preview") { model.history.add(clip) }
        add("func pickerChanged(open: Bool, plain: Bool) {\n    showTask?.cancel()\n}", "Xcode", 22)
        add("14 Harbour Street", "Maps", 12)
        if let clip = Clip(items: [["public.file-url": Data("file:///Users/sam/Documents/Invoice%20March.pdf".utf8)]], copiedAt: now.addingTimeInterval(-6 * 60), app: "Finder") { model.history.add(clip) }
        add("Thanks, that works for me. I'll send the notes over this afternoon.", "Messages", 3)
        add("chore: tidy the keymap", "Terminal", 1)
        model.current = model.history.recent.first?.id
        return model
    }

    private static var samplePicture: Data? {
        let image = NSImage(size: NSSize(width: 160, height: 100), flipped: false) { area in
            NSGradient(starting: .systemTeal, ending: .systemIndigo)?.draw(in: area, angle: 60)
            NSColor.white.withAlphaComponent(0.85).setFill()
            NSBezierPath(ovalIn: NSRect(x: 100, y: 52, width: 28, height: 28)).fill()
            return true
        }
        return image.tiffRepresentation.flatMap(NSBitmapImageRep.init)?.representation(using: .png, properties: [:])
    }

    func pretendSearch(_ query: String) -> ClipboardSearch {
        let search = ClipboardSearch(history: history)
        search.query = query
        return search
    }

    /// For the preview pictures: V held long enough for the popup.
    func pretendPicker(plain: Bool = false, tapped: [ClipboardKeys.Slot] = []) -> Picker {
        Picker(recent: Array(history.recent.prefix(ClipboardHistory.recentOnKeys)), pinned: history.pinned, newestIsFirst: true, plain: plain, tapped: tapped, download: downloads.isOn ? downloads.found : nil, visible: true)
    }
}

// MARK: Popup

/// The copies on the right hand's keys, where they sit on the desk. A snapshot, like the layer popup.
struct PickerOverlay: View {
    let picker: ClipboardModel.Picker
    let base: [UInt16]
    let cols: Int
    /// Whether the keyboard's firmware opens the search.
    let canSearch: Bool
    private let cell = CGSize(width: 142, height: 74)

    private var keys: [PhysicalKey] { Layout.keys.filter { ClipboardKeys.slot(for: $0) != nil } }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "doc.on.clipboard").font(.system(size: 13, weight: .semibold))
                Text("Clipboard").font(.system(size: 16, weight: .bold))
                Spacer()
                KeyHint(key: "Let go", what: picker.tapped.isEmpty ? (picker.plain ? "newest, plain" : "newest") : "done")
                if canSearch { KeyHint(key: "Num", what: "search all") }
                KeyHint(key: "Space", what: "plain text", on: picker.plain)
                KeyHint(key: "⌫", what: "close")
            }
            let left = keys.map(\.x).min() ?? 0
            ZStack(alignment: .topLeading) {
                ForEach(keys, id: \.self) { key in
                    if let slot = ClipboardKeys.slot(for: key) {
                        PickerCell(clip: picker.clip(slot), letter: letter(key), pinned: isPin(slot),
                                   newest: slot == .recent(0) && picker.newestIsFirst && picker.tapped.isEmpty, tapped: picker.tapped.contains(slot),
                                   download: slot == ClipboardKeys.download ? picker.download : nil)
                            .frame(width: cell.width - 6, height: cell.height - 6)
                            .offset(x: (key.x - left) * cell.width, y: key.y * cell.height)
                    }
                }
            }
            .frame(width: cell.width * 5 - 6, height: cell.height * 3.25 - 6, alignment: .topLeading)
        }
        .padding(18)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(white: 0.09).opacity(0.95)))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
        .environment(\.colorScheme, .dark)
    }

    private func isPin(_ slot: ClipboardKeys.Slot) -> Bool { if case .pinned = slot { true } else { false } }

    private func letter(_ key: PhysicalKey) -> String {
        let at = Layout.position(key, cols: cols)
        return at < base.count ? Keycodes.label(base[at]).main : ""
    }

}

/// A key and what it does, at the edge of a popup.
struct KeyHint: View {
    let key: String
    let what: String
    var on = false

    var body: some View {
        HStack(spacing: 5) {
            Text(key).font(.system(size: 11, weight: .semibold)).padding(.horizontal, 6).frame(height: 18)
                .background(RoundedRectangle(cornerRadius: 5).fill(on ? Theme.good : Color.white.opacity(0.14)))
                .foregroundStyle(on ? Theme.onColor : Color.primary)
            Text(what).font(.system(size: 11.5)).foregroundStyle(on ? Color.primary : Color.secondary)
        }
        .padding(.leading, 6)
    }
}

/// What kind of copy it is: a sign, or the picture itself, small.
struct ClipIcon: View {
    let clip: Clip

    var body: some View {
        if clip.kind == .image, let small = Thumbnails.image(for: clip) {
            Image(nsImage: small).resizable().aspectRatio(contentMode: .fill).frame(width: 22, height: 22).clipShape(RoundedRectangle(cornerRadius: 4))
        } else {
            Image(systemName: clip.kind == .link ? "link" : clip.kind == .files ? "doc" : clip.kind == .image ? "photo" : "text.alignleft")
                .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
        }
    }
}

extension Clip {
    /// Where and when it was copied; the day too, unless that was today.
    var origin: String {
        let time = copiedAt.formatted(date: .omitted, time: .shortened)
        let day = Calendar.current.isDateInToday(copiedAt) ? "" : copiedAt.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) + ", "
        return [app, day + time].compactMap { $0 }.joined(separator: " · ")
    }
}

private struct PickerCell: View {
    let clip: Clip?
    let letter: String
    let pinned: Bool
    let newest: Bool
    let tapped: Bool
    let download: NewestDownload.Found?

    var body: some View {
        ZStack(alignment: .topLeading) {
            KeyFace(edge: tapped ? Theme.good : newest ? Color.white.opacity(0.75) : Theme.keyEdge, radius: 10, empty: clip == nil)
            if let download {
                DownloadFace(found: download).padding(.leading, 28).padding(.trailing, 8).padding(.vertical, 7)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if let clip {
                ClipFace(clip: clip).padding(.leading, 28).padding(.trailing, 8).padding(.vertical, 7)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            VStack(spacing: 5) {
                Text(letter).font(.system(size: 12, weight: .bold, design: .rounded)).foregroundStyle(Color.primary.opacity(clip == nil ? 0.3 : 0.9))
                if tapped {
                    Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.good)
                } else if pinned, clip != nil {
                    Image(systemName: "pin.fill").font(.system(size: 8.5)).foregroundStyle(.secondary)
                }
            }
            .frame(width: 16)
            .padding(.leading, 7)
            .padding(.top, 7)
        }
    }
}

/// The newest download: its name, and when it came.
private struct DownloadFace: View {
    let found: NewestDownload.Found

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: "arrow.down.circle").font(.system(size: 11, weight: .medium))
                if let newest = found.newest { Text(newest.addedAt.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated))).font(.system(size: 10)).lineLimit(1) }
            }
            .foregroundStyle(.secondary)
            switch found {
            case let .file(newest): Text(newest.clip.preview()).font(.system(size: 11)).lineLimit(2).truncationMode(.middle)
            case .looking: EmptyView()
            case .nothing: Text("No downloads").font(.system(size: 11)).foregroundStyle(.secondary)
            case .denied: Text("macOS doesn't allow it").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }
}

/// What a copy looks like in a small space: its first words, a small picture, or a file's name.
private struct ClipFace: View {
    let clip: Clip

    var body: some View {
        switch clip.kind {
        case .image:
            if let thumbnail = Thumbnails.image(for: clip) {
                Image(nsImage: thumbnail).resizable().aspectRatio(contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 4))
            } else {
                line("photo", "Picture")
            }
        case .files: line(clip.fileNames.count > 1 ? "doc.on.doc" : "doc", clip.preview())
        case .link: line("link", clip.preview())
        case .text: Text(clip.preview()).font(.system(size: 11)).lineLimit(4).multilineTextAlignment(.leading)
        }
    }

    private func line(_ icon: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Image(systemName: icon).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            Text(text).font(.system(size: 11)).lineLimit(2).truncationMode(.middle)
        }
    }
}

/// Small versions of copied pictures, made once: the pictures themselves can be huge.
@MainActor
enum Thumbnails {
    private static let cache = NSCache<NSString, NSImage>()

    /// `largest`: its longer side, in pixels.
    static func image(for clip: Clip, largest: Int = 260) -> NSImage? {
        let key = "\(clip.id) \(largest)" as NSString
        if let made = cache.object(forKey: key) { return made }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: largest, kCGImageSourceCreateThumbnailWithTransform: true]
        guard let data = clip.picture, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let small = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = NSImage(cgImage: small, size: NSSize(width: small.width / 2, height: small.height / 2))
        cache.setObject(image, forKey: key)
        return image
    }
}

// MARK: Page

struct ClipboardView: View {
    @EnvironmentObject private var model: CompanionModel
    @ObservedObject var clipboard: ClipboardModel
    @ObservedObject var downloads: NewestDownload
    @State private var query = ""
    /// Both of these delete copies for good, so they ask first.
    private enum Question { case off, clear }
    @State private var asking: Question?
    @State private var shortcutIsSet = true
    private var hold: String { KeymapGuide.pickerKeys(base: model.shownKeymap.first ?? [], keys: model.shownKeys, cols: model.shownCols) }
    /// The whole history would make a very long page; the search finds the rest.
    private static let listed = 40

    var body: some View {
        Page(title: "Clipboard", note: "Hold \(hold), then tap a right-hand key to paste an earlier copy, or Num to search them all") {
            HStack(spacing: 8) {
                Text("Keep a history").font(.callout)
                Toggle("Keep a history", isOn: Binding(get: { clipboard.isOn }, set: { on in
                    if on || clipboard.history.recent.isEmpty && !clipboard.isLocked { clipboard.setOn(on) } else { asking = .off }
                }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
        } content: {
            if clipboard.isOn, clipboard.access != .allowed {
                Notice(tone: .warning, text: "macOS has to allow this once. Under “Paste from Other Apps”, choose Allow for Keyboard Companion. Nothing is kept until then.",
                       button: "Open System Settings") { ClipboardModel.openPrivacySettings() }
            } else if clipboard.isLocked {
                Notice(tone: .warning, text: "Your saved copies are still locked, because macOS didn't give this app the key that opens them. New ones are kept only until the app quits.",
                       button: "Try again") { clipboard.load() }
            } else if let problem = clipboard.saveProblem {
                Notice(tone: .warning, text: "New copies can't be saved, so they are kept only until the app quits: \(problem)")
            } else if clipboard.isOn, downloads.isOn, downloads.isDenied {
                Notice(tone: .warning, text: "macOS doesn't let this app look in your Downloads folder. Under “Files & Folders”, switch Downloads on for Keyboard Companion.",
                       button: "Open System Settings") { NewestDownload.openPrivacySettings() }
            } else if clipboard.isOn, model.lacks(\.hasPicker) {
                Notice(tone: .info, text: "Copies are being kept. The keyboard needs its new firmware before it can show them.", button: "Firmware") { model.section = .update }
            } else if clipboard.isOn, model.lacks(\.hasSearch) {
                Notice(tone: .info, text: "The keyboard needs its new firmware before Num can open the search.", button: "Firmware") { model.section = .update }
            } else if clipboard.isOn, model.lacks(\.hasPictures) {
                Notice(tone: .info, text: "The keyboard needs its new firmware for \(grab ?? "screenshots") and for pasting pictures and files into a terminal.", button: "Firmware") { model.section = .update }
            } else if let grab, model.isReady, !model.lacks(\.hasPictures), !shortcutIsSet {
                Notice(tone: .warning, text: "\(grab) presses ⌃⇧⌘4, which takes no screenshot on this Mac. Under Keyboard Shortcuts, Screenshots, set “Copy picture of selected area to the clipboard” to ⌃⇧⌘4.",
                       button: "Open System Settings") { ScreenshotShortcut.openSettings() }
            }
            HStack(alignment: .top, spacing: Theme.gap) {
                recent.frame(width: 612)
                VStack(spacing: Theme.gap) {
                    pinned.fixedSize(horizontal: false, vertical: true)
                    PicturesCard(pictures: clipboard.pictures, hold: hold, isOn: clipboard.isOn).fixedSize(horizontal: false, vertical: true)
                    DownloadCard(download: downloads, key: letter(ClipboardKeys.download), isOn: clipboard.isOn).fixedSize(horizontal: false, vertical: true)
                    Card(title: "What is kept") {
                        Text("Your last \(ClipboardHistory.limit.formatted()) copies and your pins, encrypted on this Mac. The key is in your keychain, so no other app can read them without macOS asking you. Time Machine leaves them out.\n\nPasswords aren't kept at all when the app you copy them from marks them as private, as most password managers do.\n\nSwitching the history off deletes the copies. Pins stay.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onAppear {
            clipboard.checkAccess()
            downloads.refresh()
            checkShortcut()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            downloads.refresh()
            checkShortcut()
        }
        .confirmationDialog(asking == .off ? "Switch the history off and delete your copies?" : "Delete all your copies?",
                            isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking) { question in
            Button(question == .off ? "Switch off and delete" : "Delete", role: .destructive) {
                if question == .off { clipboard.setOn(false) } else { clipboard.clear() }
            }
        } message: { _ in Text("Pinned copies stay. This can't be undone.") }
    }

    private var grab: String? { KeymapGuide.screenshotKeys(base: model.shownKeymap.first ?? [], keys: model.shownKeys, cols: model.shownCols) }
    private func checkShortcut() { shortcutIsSet = model.demo || ScreenshotShortcut.isSet }

    private var recent: some View {
        Card(title: "Recent") {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(.secondary)
                HintedField(hint: "Search", text: $query).font(.callout)
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(.secondary) }
                    .buttonStyle(.plain).opacity(query.isEmpty ? 0 : 1).disabled(query.isEmpty).accessibilityLabel("Clear the search")
            }
            .padding(.horizontal, 8)
            .frame(width: 210, height: 24)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.well))
            Button("Clear") { asking = .clear }.controlSize(.small).disabled(clipboard.history.recent.isEmpty && !clipboard.isLocked)
        } content: {
            if clipboard.history.recent.isEmpty {
                Text(clipboard.isOn ? "Nothing copied yet." : "Switch the history on to keep your last copies. Without it, holding \(hold) opens Spotlight's own clipboard history.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            let words = ClipSearch.words(query)
            let shown = words.isEmpty ? Array(clipboard.history.recent.prefix(Self.listed)) : clipboard.history.search(query, pins: false, limit: Self.listed)
            if shown.isEmpty, !clipboard.history.recent.isEmpty {
                Text("No copy has all of these words.").font(.callout).foregroundStyle(.secondary)
            }
            let onKeys = clipboard.history.recent.prefix(ClipboardHistory.recentOnKeys - (downloads.isOn ? 1 : 0)).map(\.id)
            VStack(spacing: 2) {
                ForEach(shown) { clip in
                    ClipRow(letter: onKeys.firstIndex(of: clip.id).map { letter(.recent($0)) } ?? "", clip: clip, words: words, detail: clip.origin) {
                        IconButton("doc.on.doc", "Copy it again") { clipboard.copy(clip) }
                        let isPinned = clipboard.history.isPinned(clip)
                        IconButton(isPinned ? "pin.fill" : "pin", isPinned ? "Pinned" : clipboard.history.hasRoomForPin ? "Pin it to a key" : "All five pins are in use") { clipboard.pin(clip) }
                            .disabled(isPinned || !clipboard.history.hasRoomForPin)
                        IconButton("xmark", "Remove") { clipboard.remove(clip) }
                    }
                }
            }
            let older = clipboard.history.recent.count - Self.listed
            if words.isEmpty, older > 0 {
                Text("\(older.formatted()) older \(older == 1 ? "copy is" : "copies are") kept too. Search to find them.").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var pinned: some View {
        Card(title: "Pinned", info: "Pinned copies stay on the bottom row of the right hand, always on the same key. Pin one from the list of recent copies.") {
            if !clipboard.isOn {
                Text("Your pins are back when you switch the history on.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 2) {
                    ForEach(0..<ClipboardHistory.pinSlots, id: \.self) { slot in
                        ClipRow(letter: letter(.pinned(slot)), clip: clipboard.history.pinned[slot], detail: nil) {
                            if clipboard.history.pinned[slot] != nil {
                                IconButton("xmark", "Unpin") { clipboard.unpin(slot: slot) }
                            }
                        }
                    }
                }
            }
        }
    }

    private func letter(_ slot: ClipboardKeys.Slot) -> String {
        guard let key = ClipboardKeys.key(for: slot), let base = model.shownKeymap.first else { return "" }
        let at = Layout.position(key, cols: model.shownCols)
        return at < base.count ? Keycodes.label(base[at]).main : ""
    }
}

/// One copy in a list: the key it is on, how it starts, where it came from, and its buttons.
private struct ClipRow<Buttons: View>: View {
    let letter: String
    let clip: Clip?
    var words: [String] = []
    let detail: String?
    @ViewBuilder let buttons: Buttons

    var body: some View {
        HStack(spacing: 10) {
            Text(letter)
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .frame(width: 24, height: 24)
                .background(KeyFace(radius: 6).opacity(letter.isEmpty ? 0 : clip == nil ? 0.5 : 1))
                .foregroundStyle(Color.primary.opacity(clip == nil ? 0.4 : 1))
            if let clip {
                ClipIcon(clip: clip).frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(clip.excerpt(for: words, inSight: 60)).font(.callout).lineLimit(1).truncationMode(.tail)
                    if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
            } else {
                Text("Empty").font(.callout).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 8)
            HStack(spacing: 2) { buttons }
        }
        .frame(height: detail == nil ? 34 : 42)
        .help(clip.map { String(($0.text ?? $0.preview()).prefix(600)) } ?? "")
    }
}

private struct IconButton: View {
    let icon: String
    let name: String
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    init(_ icon: String, _ name: String, action: @escaping () -> Void) {
        self.icon = icon
        self.name = name
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.primary.opacity(!enabled ? 0.3 : hovered ? 1 : 0.6))
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(hovered && enabled ? 0.1 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(name)
        .accessibilityLabel(name)
    }
}
