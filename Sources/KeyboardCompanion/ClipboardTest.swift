import AppKit
import CompanionCore
import CryptoKit

/// Plays the clipboard picker through with a clipboard of its own, so the real one is neither
/// read nor changed: copies arrive, V is held, keys are tapped, and the "keyboard" notes what an
/// app would find on the clipboard at each Cmd + V.
@MainActor
enum ClipboardTest {
    static func run() {
        var failed = 0
        func check(_ ok: Bool, _ what: String) {
            print("  \(ok ? "PASS" : "FAIL")  \(what)")
            if !ok { failed += 1 }
        }
        func spin(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let shelf = FileManager.default.temporaryDirectory.appendingPathComponent("clipboard-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: shelf) }
        let secret = SymmetricKey(size: .bits256)
        struct Refused: Error {}
        /// The app as it is after a start; `allowed`: whether macOS hands over the key.
        func start(_ name: String = "copies", allowed: @escaping @Sendable () -> Bool = { true }) -> ClipboardModel {
            let model = ClipboardModel(pasteboard: board, store: ClipboardStore(folder: shelf.appendingPathComponent(name)) { if allowed() { return secret } else { throw Refused() } }, on: true)
            spin(0.2)  // it reads what was saved in the background
            return model
        }
        func saved(_ name: String = "copies") -> Int { ((try? FileManager.default.contentsOfDirectory(atPath: shelf.appendingPathComponent(name).path)) ?? []).filter { $0.hasSuffix(".copy") }.count }
        let model = start()
        var pasted: [String] = []
        var rich: [Bool] = []
        var redrawn = 0
        model.pressPaste = {
            pasted.append(board.string(forType: .string) ?? "-")
            rich.append(board.data(forType: .rtf) != nil)
        }
        model.pickerRedrawn = { redrawn += 1 }
        func copy(_ text: String, rtf: Bool = false, mark: String? = nil) {
            board.clearContents()
            let item = NSPasteboardItem()
            item.setString(text, forType: .string)
            if rtf { item.setData(Data("{\\rtf1 \(text)}".utf8), forType: .rtf) }
            if let mark { item.setData(Data(), forType: NSPasteboard.PasteboardType(mark)) }
            board.writeObjects([item])
            model.look()
        }
        let cols = Sample.cols
        func at(_ slot: ClipboardKeys.Slot) -> Int { Layout.position(ClipboardKeys.key(for: slot)!, cols: cols) }
        let space = 3 * cols + 5
        func words() -> [String] { model.history.recent.map { $0.text ?? "?" } }

        check(model.isWorking, "works with a clipboard this app may read")
        copy("one"); copy("two", rtf: true); copy("three"); copy("two", rtf: true)
        check(words() == ["two", "three", "one"], "copies are kept newest first, and a repeat moves to the front")
        copy("hunter2", mark: "org.nspasteboard.ConcealedType")
        check(words() == ["two", "three", "one"], "a copy marked private is not kept")
        model.pickerChanged(open: true, plain: false)
        check(model.picker?.newestIsFirst == false, "and the popup doesn't claim that letting go pastes the one before it")
        model.pickerChanged(open: false, plain: true)
        spin(0.3)
        check(pasted == ["hunter2"] && board.types?.contains(NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")) == true, "pasted plain, it keeps its private mark")
        copy("four")

        pasted = []; rich = []
        model.pickerChanged(open: true, plain: false)
        spin(0.1)
        model.pickerChanged(open: false, plain: false)
        spin(0.5)
        check(redrawn == 0 && pasted.isEmpty, "a short hold shows no popup, and leaves the paste to the keyboard")

        model.pickerChanged(open: true, plain: false)
        spin(0.45)
        check(redrawn == 1 && model.picker?.visible == true, "holding on shows the popup")
        model.pickerKey(position: at(.recent(1)), cols: cols)
        model.pickerKey(position: at(.recent(3)), cols: cols)
        spin(0.05)
        check(pasted == ["two"] && rich == [true], "a tapped copy is pasted, with its formatting")
        spin(0.3)
        check(pasted == ["two", "one"], "a second one waits until the first has been read")
        check(words() == ["four", "two", "three", "one"], "nothing changes place while V is held")
        model.pickerKey(position: at(.recent(8)), cols: cols)
        model.pickerKey(position: at(.pinned(0)), cols: cols)
        spin(0.3)
        check(pasted.count == 2, "a key with nothing on it pastes nothing")
        model.pickerChanged(open: false, plain: false)
        check(words() == ["one", "two", "four", "three"], "afterwards the last one pasted is the newest")
        check(model.picker == nil, "and the popup is gone")

        pasted = []; rich = []; redrawn = 0
        model.pickerChanged(open: true, plain: false)
        model.pickerKey(position: at(.recent(2)), cols: cols)
        model.pickerChanged(open: false, plain: false)
        spin(0.4)
        check(pasted == ["four"] && redrawn == 0 && words().first == "four", "a key tapped before the popup shows is pasted all the same")
        copy("two")
        copy("one")

        pasted = []; rich = []
        model.pickerChanged(open: true, plain: false)
        model.pickerKey(position: space, cols: cols)
        model.pickerKey(position: at(.recent(1)), cols: cols)
        spin(0.3)
        check(pasted == ["two"] && rich == [false], "after Space, only the words are pasted")
        model.pickerChanged(open: false, plain: false)
        copy("five", rtf: true)
        model.pickerChanged(open: true, plain: false)
        model.pickerKey(position: space, cols: cols)
        model.pickerChanged(open: false, plain: true)
        spin(0.3)
        check(pasted == ["two", "five"] && rich == [false, false], "Space and letting go pastes the newest as plain text")
        model.look()
        check(words().filter { $0 == "five" }.count == 1, "what the app puts back is not taken for a new copy")

        model.pin(model.history.recent[1])
        model.finishSaving()
        let again = start()
        check(again.history.pinned[0]?.text == "two" && again.history.recent == model.history.recent && !again.history.recent.isEmpty, "after a restart the copies and the pin are still there")
        pasted = []
        again.pressPaste = { pasted.append(board.string(forType: .string) ?? "-") }
        again.pickerChanged(open: true, plain: false)
        again.pickerKey(position: at(.pinned(0)), cols: cols)
        spin(0.3)
        again.pickerChanged(open: false, plain: false)
        check(pasted == ["two"], "a pinned copy is pasted from the bottom row")

        let picture = NSImage(size: NSSize(width: 20, height: 10), flipped: false) { NSColor.red.setFill(); $0.fill(); return true }
        board.clearContents()
        board.writeObjects([picture])
        model.look()
        check(model.history.recent.first?.kind == .image && Thumbnails.image(for: model.history.recent[0]) != nil, "a picture is kept and drawn small")
        board.clearContents()
        board.writeObjects([URL(fileURLWithPath: "/tmp/a b.txt") as NSURL, URL(fileURLWithPath: "/tmp/c.txt") as NSURL])
        model.look()
        check(model.history.recent.first?.fileNames == ["a b.txt", "c.txt"], "copied files are kept as files")
        let files = model.history.recent[0]
        copy("six")
        model.put(files)
        let back = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        check(back?.map(\.path) == ["/tmp/a b.txt", "/tmp/c.txt"], "and come back as files another app can paste")

        // Pictures and terminals. The files go to a folder of the test's own, and nothing to a machine.
        let parcels = shelf.appendingPathComponent("pictures")
        try? FileManager.default.createDirectory(at: parcels, withIntermediateDirectories: true)
        final class Sent: @unchecked Sendable { var all: [(bytes: Int, path: String, host: String)] = []; var trouble: String? }
        let sent = Sent()
        let pictures = Pictures(folder: parcels.path, on: true, demo: true)
        var terminal = false
        var place: Terminals.Place? = .thisMac
        pictures.terminalInFront = { terminal }
        pictures.place = { place }
        pictures.send = { file, path, login in
            sent.all.append(((try? Data(contentsOf: file))?.count ?? 0, path, login.host))
            return sent.trouble
        }
        var news: [Pictures.News] = []
        pictures.news = { news.append($0) }
        func inFolder() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: parcels.path)) ?? []).sorted() }
        let show = ClipboardModel(pasteboard: board, pictures: pictures, on: true)
        var told: [Bool] = []
        show.takesPasteChanged = { [unowned show] in told.append(show.takesPaste) }
        pasted = []
        show.pressPaste = { pasted.append(board.string(forType: .string) ?? (board.data(forType: .png) ?? board.data(forType: .tiff) == nil ? "nothing" : "picture")) }
        let pixels = NSBitmapImageRep(data: picture.tiffRepresentation!)!.representation(using: .png, properties: [:])!
        func grab() {
            board.clearContents()
            board.setData(pixels, forType: .png)
            show.look()
        }
        /// V held and let go of, the way the keyboard tells of it.
        func enterV() {
            let yours = show.takesPaste
            show.pickerChanged(open: true, plain: false)
            show.pickerChanged(open: false, plain: false, yours: yours)
            if !yours { pasted.append("keyboard") }
        }
        grab()
        check(!show.takesPaste, "outside a terminal a picture is pasted by the keyboard, as ever")
        terminal = true
        show.frontAppChanged()
        check(show.takesPaste && told == [true], "in a terminal the paste is the app's, and the keyboard is told before V is pressed")
        enterV()
        spin(0.2)
        let written = inFolder()
        check(written.count == 1 && Pictures.isOurs(written[0]) && pasted == [parcels.path + "/" + written[0] + " "], "on this Mac, the path of a new file is pasted")
        let made = parcels.appendingPathComponent(written.first ?? "none")
        check((try? Data(contentsOf: made)) == pixels && (try? FileManager.default.attributesOfItem(atPath: made.path)[.posixPermissions] as? Int) == 0o600, "it is the picture, and only you can read it")
        spin(0.7)
        check(board.data(forType: .png) == pixels && show.takesPaste && show.history.recent.count == 1, "afterwards the picture is on the clipboard again, and the path isn't kept as a copy")
        place = .machine(Terminals.Login(host: "me@box"))
        pasted = []
        enterV()
        spin(0.2)
        check(pasted.count == 1 && pasted[0].hasPrefix("/tmp/keyboard-companion-") && pasted[0].hasSuffix(".png "), "on another machine, the path there is pasted at once")
        check(sent.all.count == 1 && sent.all[0].bytes == pixels.count && sent.all[0].path + " " == pasted[0] && sent.all[0].host == "me@box", "and the picture is sent to that very path")
        check(news == [.sending("box"), .sent("box")] && inFolder() == written, "you see where it goes, and nothing of it stays here")
        sent.trouble = "it wants a password"
        spin(0.6)
        enterV()
        spin(0.2)
        check(news.last == .failed("box", why: "it wants a password") && inFolder() == written, "or that it didn't get there")
        sent.trouble = nil
        spin(0.6)
        // An older picture from the keys; words are left as they are.
        board.clearContents()
        board.setString("words", forType: .string)
        show.look()
        check(!show.takesPaste, "words in a terminal are pasted by the keyboard")
        pasted = []
        show.pickerChanged(open: true, plain: false)
        show.pickerKey(position: at(.recent(1)), cols: cols)
        spin(0.8)
        show.pickerKey(position: at(.recent(0)), cols: cols)
        spin(0.3)
        show.pickerChanged(open: false, plain: false)
        check(pasted.count == 2 && pasted[0].hasPrefix("/tmp/keyboard-companion-") && pasted[1] == "words", "an earlier picture picked with its key goes the same way")
        // The keyboard was told of a picture, and then something else was copied.
        grab()
        board.clearContents()
        board.setString("newer", forType: .string)
        pasted = []
        enterV()
        spin(0.3)
        check(pasted == ["newer"], "words copied a moment ago are pasted as they are")
        grab()
        place = nil
        pasted = []
        enterV()
        spin(0.3)
        check(pasted == ["picture"], "with nothing known about the window, it is an ordinary paste")
        place = .thisMac
        pictures.setOn(false)
        check(!show.takesPaste, "switched off, the keyboard pastes")
        pictures.setOn(true)
        terminal = false
        show.frontAppChanged()
        check(!show.takesPaste, "and so in any other app")
        let foreign = parcels.appendingPathComponent("keyboard-companion-notes.png"), old = parcels.appendingPathComponent("keyboard-companion-0123abcd.png")
        for file in [foreign, old] {
            try? Data([1]).write(to: file)
            try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-2 * Pictures.kept)], ofItemAtPath: file.path)
        }
        pictures.tidy()
        check(inFolder() == (written + [foreign.lastPathComponent]).sorted(), "yesterday's pictures are deleted, and nobody else's files")
        let words31 = { (key: Int, modifiers: Int, on: Bool) in ["31": ["enabled": on, "value": ["parameters": [52, key, modifiers]]]] as [String: Any] }
        check(ScreenshotShortcut.isSet(in: nil) && ScreenshotShortcut.isSet(in: ["30": [:]]) && ScreenshotShortcut.isSet(in: words31(21, 1441792, true)), "the Mac's own screenshot shortcut is recognised")
        check(!ScreenshotShortcut.isSet(in: words31(34, 1572864, true)) && !ScreenshotShortcut.isSet(in: words31(21, 1441792, false)), "and so is one that was changed or switched off")
        check(Pictures.reason("Warning: x\nme@box: Permission denied (publickey,password).\n") == "it wants a password" && Pictures.reason("") == "ssh gave up" && Pictures.reason("a\nodd thing\n") == "odd thing", "ssh's complaints are put in a few words")
        show.setOnForTest(false)

        // The search window: typed into directly, never shown, so it doesn't take the keyboard.
        func key(_ code: UInt16, _ text: String = "", shift: Bool = false) {
            guard let panel = model.searchPanel, let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: shift ? .shift : [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code) else { return }
            panel.sendEvent(event)
            spin(0.03)
        }
        func type(_ text: String) { for letter in text { key(0, String(letter)) } }
        let (down, up, enter, esc): (UInt16, UInt16, UInt16, UInt16) = (125, 126, 36, 53)
        var forgotten = 0
        model.forgetPaste = { forgotten += 1 }
        for text in ["red apple", "green apple", "apple pie"] { copy(text, rtf: true) }
        pasted = []; rich = []
        redrawn = 0
        model.pickerChanged(open: true, plain: false)
        spin(0.4)
        model.openSearch(shown: false)
        check(model.picker == nil && redrawn == 2, "S takes the popup away")
        model.searchPanel?.focusField()  // as the real one does the moment it opens
        model.pickerChanged(open: false, plain: false)
        check(model.searchPanel?.firstResponder is NSTextView, "the search field has the cursor")
        type("apple")
        check(model.searchPanel?.search.query == "apple" && model.searchPanel?.search.found.compactMap(\.text) == ["apple pie", "green apple", "red apple"], "typing narrows the list")
        key(up)
        key(down); key(down); key(down); key(down)
        check(model.searchPanel?.search.choice?.text == "red apple", "the arrows stop at the ends")
        key(up)
        key(enter, "\r")
        check(model.searchPanel == nil && pasted.isEmpty, "Enter closes the window first")
        spin(0.4)
        check(pasted == ["green apple"] && rich == [true] && forgotten == 0, "then the chosen copy is pasted")
        check(model.history.recent.first?.text == "green apple", "and is the newest now")
        model.openSearch(shown: false)
        model.searchPanel?.focusField()
        type("pie")
        key(enter, "\r", shift: true)
        spin(0.4)
        check(pasted == ["green apple", "apple pie"] && rich == [true, false], "Shift + Enter pastes only the words")
        model.openSearch(shown: false)
        model.searchPanel?.focusField()
        type("zebra")
        key(enter, "\r")
        check(model.searchPanel != nil && model.searchPanel?.search.found.isEmpty == true, "Enter with nothing found does nothing")
        key(esc)
        spin(0.4)
        check(model.searchPanel == nil && pasted.count == 2 && forgotten == 1, "Esc closes it, pastes nothing and tells the keyboard")

        // On disk: a refused key, clearing and switching off.
        let count = 3
        let seed = start("locked")
        for n in 1...count {
            board.clearContents()
            board.setString("before \(n)", forType: .string)
            seed.look()
        }
        seed.quitForTest()
        final class Answer: @unchecked Sendable { var yes = false }
        let answer = Answer()
        let locked = start("locked") { answer.yes }
        check(locked.isLocked && locked.history.recent.isEmpty, "without the key the saved copies stay locked")
        board.clearContents()
        board.setString("copied while locked", forType: .string)
        locked.look()
        locked.finishSaving()
        check(locked.history.recent.count == 1 && saved("locked") == count, "a new copy is kept, and nothing saved is touched")
        answer.yes = true
        locked.load()
        spin(0.2)
        locked.finishSaving()
        check(!locked.isLocked && locked.history.recent.count == count + 1 && locked.history.recent.first?.text == "copied while locked" && saved("locked") == count + 1, "Try again brings the others back behind it")
        locked.quitForTest()
        answer.yes = false
        let shut = start("locked") { answer.yes }
        shut.clear()
        shut.finishSaving()
        check(shut.isLocked && saved("locked") == 0, "Clear works on locked copies too")
        shut.quitForTest()
        again.quitForTest()

        model.clear()
        check(model.history.recent.isEmpty && model.history.pinned[0] != nil, "Clear leaves the pins")
        copy("seven")
        model.finishSaving()
        check(saved() == 1, "and what is copied next is saved again")
        model.quitForTest()
        let off = start()
        off.setOnForTest(false)
        off.finishSaving()
        check(saved() == 0 && off.history.recent.isEmpty, "switching the history off deletes the copies")
        off.setOnForTest(true)
        spin(0.2)
        check(off.history.pinned.compactMap { $0?.text } == ["two"], "and the pin is there when it is on again")
        print(failed == 0 ? "clipboard test: all passed" : "clipboard test: \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
