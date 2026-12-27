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
        try? FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: true)
        let file = shelf.appendingPathComponent("a report.txt")
        try? Data("draft".utf8).write(to: file)
        let byNumber = CFURLCreateFileReferenceURL(nil, file as CFURL, nil).map { CFURLGetString($0.takeRetainedValue()) as String } ?? "-"
        board.clearContents()
        let fromFinder = NSPasteboardItem()
        fromFinder.setString(byNumber, forType: .fileURL)  // Finder names a file by its number on the disk
        board.writeObjects([fromFinder])
        model.look()
        try? FileManager.default.removeItem(at: file)
        try? Data("final".utf8).write(to: file)  // as most apps save: a new file in its place
        check(byNumber.hasPrefix("file:///.file/id=") && model.history.recent.first?.fileNames == ["a report.txt"], "a file from Finder is still known by its name after it was saved again")

        var front = "Browser"
        model.frontApp = { front }
        model.frontAppChanged()
        board.clearContents()
        board.setString("copied on the way out", forType: .string)
        front = "Terminal"
        model.frontAppChanged()
        check(model.history.recent.first?.app == "Browser", "a copy from just before you switch to another app is named after the one it came from")
        copy("copied there")
        check(model.history.recent.first?.app == "Terminal", "and the next one after the other")

        // Copies that come at a bad moment, between two looks at the clipboard.
        board.clearContents()
        model.look()
        board.setString("written late", forType: .string)
        model.look()
        check(words().first == "written late", "a copy is kept when it is written a moment after the clipboard was emptied")
        board.declareTypes([.string], owner: nil)
        model.look()
        board.setString("named first", forType: .string)
        model.look()
        check(words().first == "named first", "or after its types were named")
        pasted = []
        model.pickerChanged(open: true, plain: false)
        board.clearContents()
        board.setString("copied while V is down", forType: .string)
        model.pickerKey(position: at(.recent(1)), cols: cols)
        spin(0.3)
        model.pickerChanged(open: false, plain: false)
        check(pasted.count == 1 && words().contains("copied while V is down"), "and so is one from just before you pick another")
        copy(String(repeating: "iVBORw0KGgoAAAANSUhEUgAAB9AAAAZKCAYAAAD0", count: 200_000))
        let began = Date()
        for _ in 0..<5 { model.look() }
        let each = Date().timeIntervalSince(began) / 5
        check(each < 0.05, String(format: "8 MB without a space takes %.0f ms to look at", each * 1000))
        model.remove(model.history.recent[0])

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
        check(news == [.sending(.picture, to: "box"), .sent(.picture, to: "box")] && inFolder() == written, "you see where it goes, and nothing of it stays here")
        sent.trouble = "it wants a password"
        spin(0.6)
        enterV()
        spin(0.2)
        check(news.last == .failed(.picture, to: "box", why: "it wants a password") && inFolder() == written, "or that it didn't get there")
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
        show.pickerChanged(open: true, plain: false)
        board.clearContents()
        board.setString("copied while V is down", forType: .string)
        show.pickerKey(position: at(.recent(1)), cols: cols)
        spin(0.8)
        show.pickerChanged(open: false, plain: false)
        check(show.history.recent.contains { $0.text == "copied while V is down" }, "and what was copied just before that is kept")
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
        // Files copied in Finder. The test's own, in a folder of its own.
        let desk = shelf.appendingPathComponent("desk")
        try? FileManager.default.createDirectory(at: desk.appendingPathComponent("Holiday photos"), withIntermediateDirectories: true)
        let report = desk.appendingPathComponent("Résumé (it's final).pdf"), table = desk.appendingPathComponent("table.csv"), nothing = desk.appendingPathComponent("empty.txt"), huge = desk.appendingPathComponent("huge.mov")
        try? Data(repeating: 1, count: 300).write(to: report)
        try? Data(repeating: 2, count: 20).write(to: table)
        try? Data().write(to: nothing)
        FileManager.default.createFile(atPath: huge.path, contents: nil)
        try? FileHandle(forWritingTo: huge).truncate(atOffset: UInt64(Pictures.most) + 1)  // takes no room on the disk
        func pick(_ files: URL...) {
            board.clearContents()
            board.writeObjects(files.map { $0 as NSURL })
            show.look()
            pasted = []
            sent.all = []
            news = []
        }
        terminal = false
        place = .thisMac
        pick(table)
        check(!show.takesPaste, "outside a terminal a file is pasted by the keyboard, as ever")
        terminal = true
        show.frontAppChanged()
        check(show.takesPaste, "in a terminal the paste of a file is the app's")
        enterV()
        spin(0.8)
        check(pasted == [table.path + " "] && sent.all.isEmpty && inFolder() == written, "on this Mac a file's own path is pasted, and nothing is copied")
        check(board.string(forType: .fileURL).map { URL(string: $0)?.path } == table.path && show.history.recent.first?.kind == .files, "afterwards the file is on the clipboard again")
        pick(report, table, desk.appendingPathComponent("Holiday photos"))
        enterV()
        spin(0.8)
        let here = desk.path
        check(pasted == ["'\(here)/Résumé (it'\\''s final).pdf' \(here)/table.csv '\(here)/Holiday photos' "], "several are pasted next to each other, folders too, quoted where the shell needs it: \(pasted)")
        check(pictures.paste(for: Clip(items: [[Clip.file: URL(fileURLWithPath: "/tmp/a\nrm b").dataRepresentation]])!) == .asItIs, "a name with a line break in it is left alone")
        place = .machine(Terminals.Login(host: "me@box"))
        pick(table)
        enterV()
        spin(0.8)
        check(pasted.count == 1 && pasted[0].wholeMatch(of: #/\/tmp\/keyboard-companion-[0-9a-f]{8}-table\.csv /#) != nil, "on another machine it is the path there, which ends in the file's own name: \(pasted)")
        check(sent.all.count == 1 && sent.all[0].bytes == 20 && sent.all[0].path + " " == pasted.first && news == [.sending(.file("table.csv"), to: "box"), .sent(.file("table.csv"), to: "box")], "the file is sent to that very path, and you see where it goes")
        check(FileManager.default.fileExists(atPath: table.path) && inFolder() == written, "yours stays where it is")
        pick(report, nothing)
        enterV()
        spin(0.8)
        check(sent.all.map(\.bytes) == [300, 0] && sent.all.map(\.path).joined(separator: " ") + " " == pasted.first && sent.all.first?.path.hasSuffix("-Resume_it_s_final_.pdf") == true, "several all go, in plain letters: \(sent.all.map(\.path))")
        check(news == [.sending(.files(2), to: "box"), .sent(.files(2), to: "box")] && news.last?.text == "2 files are on box", "with one note for all of them")
        sent.trouble = "no answer"
        pick(report, table)
        enterV()
        spin(0.8)
        check(sent.all.count == 1 && news.last?.text == "The 2 files didn't all reach box: no answer", "one that doesn't get there stops the rest")
        sent.trouble = nil
        for (files, why) in [([table, desk.appendingPathComponent("Holiday photos")], "Nothing was sent: Holiday photos is a folder"), ([huge], "Nothing was sent: huge.mov is over 100 MB"),
                             ([desk.appendingPathComponent("gone.txt")], "Nothing was sent: gone.txt isn't there any more"), (Array(repeating: table, count: 21), "Nothing was sent: 20 files at a time is the most")] {
            board.clearContents()
            board.writeObjects(files.map { $0 as NSURL })
            show.look()
            pasted = []
            sent.all = []
            news = []
            enterV()
            spin(0.8)
            check(pasted.isEmpty && sent.all.isEmpty && news.map(\.text) == [why], "\(why): \(news.map(\.text)), \(pasted)")
        }
        check(board.pasteboardItems?.count == 21, "and the copy stays on the clipboard")
        check(Pictures.isOurs("keyboard-companion-0123abcd-table.csv") && !Pictures.isOurs("keyboard-companion-0123abcd-a b.csv") && !Pictures.isOurs("keyboard-companion-table.csv"), "a sent file is known by its name")
        let long = Pictures.name(for: String(repeating: "long", count: 60) + ".tar.gz")
        check(long.count < 110 && long.hasSuffix(".gz") && Pictures.isOurs(long) && Pictures.isOurs(Pictures.name(for: "'; rm -rf ~ #.sh")) && Pictures.isOurs(Pictures.name(for: "")), "whatever a file is called, its name there is short and plain")
        place = .thisMac
        grab()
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
        let brief = parcels.appendingPathComponent("keyboard-companion-89abcdef.png")
        try? Data([1]).write(to: brief)
        let restarted = Pictures(folder: parcels.path, kept: 1, on: true)
        spin(1.5)
        check(!FileManager.default.fileExists(atPath: brief.path) && restarted.isOn && FileManager.default.fileExists(atPath: foreign.path), "one from before a restart goes when its day is over")

        // What another machine is asked to do, done here in a folder of the test's own.
        // A link, as /tmp is on a Mac.
        try? FileManager.default.createSymbolicLink(atPath: shelf.appendingPathComponent("there").path, withDestinationPath: "behind")
        try? FileManager.default.createDirectory(at: shelf.appendingPathComponent("behind"), withIntermediateDirectories: true)
        let there = shelf.appendingPathComponent("there"), whole = Data(repeating: 7, count: 200_000)
        func receive(_ name: String, _ arrives: Data, of bytes: Int = 200_000) -> Bool {
            let shell = Process(), input = Pipe()
            shell.executableURL = URL(fileURLWithPath: "/bin/sh")
            shell.arguments = ["-c", Pictures.command(for: there.appendingPathComponent(name).path, bytes: bytes, at: Terminals.Login(host: "box")).last!]
            shell.standardInput = input
            shell.standardError = FileHandle.nullDevice
            try? shell.run()
            try? input.fileHandleForWriting.write(contentsOf: arrives)
            try? input.fileHandleForWriting.close()
            shell.waitUntilExit()
            return shell.terminationStatus == 0
        }
        for name in ["keyboard-companion-holidays.png", "keyboard-companion-0123abcd.jpg", "keyboard-companion-0123abce.png.part", "keyboard-companion-0123abcf-notes.txt", "keyboard-companion-0123abd0-notes.txt.part"] {
            let file = there.appendingPathComponent(name)
            try? Data([1]).write(to: file)
            try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-2 * Pictures.kept)], ofItemAtPath: file.path)
        }
        let cut = receive("keyboard-companion-00000001.png", whole.prefix(60_000)), left = ((try? FileManager.default.contentsOfDirectory(atPath: there.path)) ?? []).count
        check(!cut && left == 5, "on another machine a picture that is cut off leaves nothing behind")
        check(receive("keyboard-companion-00000002.png", whole) && (try? FileManager.default.contentsOfDirectory(atPath: there.path).sorted()) == ["keyboard-companion-00000002.png", "keyboard-companion-holidays.png"]
              && (try? Data(contentsOf: there.appendingPathComponent("keyboard-companion-00000002.png"))) == whole, "a whole one arrives, and takes away ours from the day before, and only those")
        check(receive("keyboard-companion-00000003-empty.txt", Data(), of: 0) && FileManager.default.fileExists(atPath: there.appendingPathComponent("keyboard-companion-00000003-empty.txt").path), "an empty file arrives too")
        let asked = Pictures.command(for: "/tmp/x.png", bytes: 1, at: Terminals.Login(options: ["-o", "RemoteCommand=tmux"], host: "box")), trial = Process(), complaint = Pipe()
        trial.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        trial.arguments = ["-F", "none", "-o", "ProxyCommand=/usr/bin/false"] + asked  // connects to nothing
        trial.standardInput = FileHandle.nullDevice
        trial.standardError = complaint
        try? trial.run()
        check(!String(decoding: complaint.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).contains("Cannot execute"), "a command the terminal's own ssh was told to run isn't in the way")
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
        model.openSearch(shown: false)
        let first = model.searchPanel
        model.openSearch(shown: false)
        first?.resignKey()  // as macOS tells the old window when it goes
        check(first !== model.searchPanel && model.searchPanel != nil && forgotten == 1, "opened again while it is open, the keyboard still waits for the paste")
        key(esc)

        // The newest download, on the last of the recent keys. In a folder of the test's own.
        let folder = shelf.appendingPathComponent("Downloads")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func arrives(_ name: String, _ content: String = "x") {
            try? Data(content.utf8).write(to: folder.appendingPathComponent(name))
            spin(0.02)
        }
        let download = NewestDownload(folder: folder, on: false)
        let loader = ClipboardModel(pasteboard: board, downloads: download, on: true)
        var landed: [String?] = []
        var unpressed = 0
        func onBoard() -> String? { (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first?.lastPathComponent }
        loader.pressPaste = { landed.append(onBoard()) }
        loader.forgetPaste = { unpressed += 1 }
        func tapLast(after wait: Double = 0.35) {
            loader.pickerChanged(open: true, plain: false)
            spin(wait)
            loader.pickerKey(position: at(ClipboardKeys.download), cols: cols)
            spin(0.3)
        }
        func letGo() { loader.pickerChanged(open: false, plain: false) }
        arrives("old.pdf")
        tapLast()
        check(loader.picker?.download == nil && landed.isEmpty && unpressed == 0, "the last key is the tenth copy's while the newest download is switched off")
        letGo()
        download.setOn(true)
        arrives("report.pdf"); arrives(".hidden"); arrives("film.mp4.crdownload"); arrives("held.zip", "")
        tapLast()
        if case let .file(newest)? = loader.picker?.download { check(newest.clip.fileNames == ["report.pdf"] && abs(newest.addedAt.timeIntervalSinceNow) < 5, "the popup shows the newest download; hidden, unfinished and empty files are passed over") } else { check(false, "the popup shows the newest download") }
        check(landed == ["report.pdf"] && board.string(forType: .string) == "report.pdf", "a tap pastes it as Finder would have copied it")
        check(loader.picker?.tapped == [ClipboardKeys.download], "and it counts as a choice")
        letGo()
        check(loader.history.recent.first?.fileNames == ["report.pdf"], "it is the newest copy after that")
        arrives("photo.jpg")
        tapLast(after: 0)
        letGo()
        check(landed == ["report.pdf", "photo.jpg"], "tapped before the popup shows, it is the one that has just arrived")
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
        tapLast()
        check(loader.picker?.download == .nothing && landed.count == 2, "an empty folder says so, and nothing is pasted")
        letGo()
        try? FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.path)
        tapLast()
        check(loader.picker?.download == .denied && download.isDenied && landed.count == 2, "a folder the app may not look in says so")
        letGo()
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        arrives("later.txt")
        tapLast()
        check(!download.isDenied && landed.last == "later.txt", "and works once it may")
        letGo()
        var missing = 0
        let pastes = landed.count
        arrives("straight.txt")
        loader.pasteNewestDownload { missing += 1 }
        spin(0.4)
        check(landed.count == pastes + 1 && landed.last == "straight.txt" && missing == 0, "the Mac's own keyboard pastes it without the popup")
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
        loader.pasteNewestDownload { missing += 1 }
        spin(0.4)
        check(landed.count == pastes + 1 && missing == 1, "and says so when there is none")
        loader.quitForTest()

        // On disk: copies deleted while macOS is still asking for the key.
        for (name, delete) in [("cleared", { $0.clear() }), ("switched", { $0.setOnForTest(false); $0.setOnForTest(true) })] as [(String, (ClipboardModel) -> Void)] {
            let earlier = start(name)
            for text in ["old one", "old two"] {
                board.clearContents()
                board.setString(text, forType: .string)
                earlier.look()
            }
            earlier.pin(earlier.history.recent[0])
            earlier.quitForTest()
            let gate = DispatchSemaphore(value: 0)
            let asking = start(name) { gate.wait(); gate.signal(); return true }
            delete(asking)
            gate.signal()
            spin(0.3)
            asking.finishSaving()
            check(asking.history.recent.isEmpty && saved(name) == 0 && asking.history.pinned[0]?.text == "old two", "copies \(name == "cleared" ? "cleared" : "switched off") while macOS asks for the key stay deleted")
            asking.quitForTest()
        }

        // A refused key, clearing and switching off.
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
        OpenerTest.run(in: shelf, check: check, spin: spin)
        print(failed == 0 ? "clipboard test: all passed" : "clipboard test: \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
