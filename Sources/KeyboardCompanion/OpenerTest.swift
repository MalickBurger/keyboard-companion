import AppKit
import Carbon.HIToolbox
import CompanionCore

/// Cmd + O in Alacritty, with a stand-in for ssh: a script that does here what the other machine would.
/// Nothing is really opened, and nothing connects to anywhere.
@MainActor
enum OpenerTest {
    static func run(in shelf: URL, check: (Bool, String) -> Void, spin: (Double) -> Void) {
        let files = FileManager.default
        func folder(_ name: String) -> URL {
            let url = shelf.appendingPathComponent(name)
            try? files.createDirectory(at: url, withIntermediateDirectories: true)
            return url.resolvingSymlinksInPath()
        }
        let work = folder("work"), home = folder("far-home"), fetched = folder("fetched")
        let ssh = shelf.appendingPathComponent("ssh"), log = shelf.appendingPathComponent("ssh.log")
        try? Data("""
        #!/bin/sh
        for last; do :; done
        host=; for word; do test "$before" = -- && host=$word; test "$before" = -L && ports=$word; before=$word; done
        echo "$host $ports" >> '\(log.path)'
        case $host in
        shut) echo "me@shut: Permission denied (publickey)." >&2; exit 255 ;;
        cut) printf "\\nkeyboard-companion:500\\n12345"; exit 255 ;;
        chatty) echo "Welcome to this machine"; echo "It is Saturday" ;;
        esac
        if test -z "$ports"; then HOME='\(home.path)' exec /bin/sh -c "$last"; fi
        port=${ports#127.0.0.1:}; port=${port%%:*}
        exec 3<&0
        /usr/bin/nc -lk 127.0.0.1 "$port" </dev/null >/dev/null 2>&1 & page=$!
        trap 'kill $page; exit 0' TERM
        cat <&3 >/dev/null & wait $!
        kill $page
        """.utf8).write(to: ssh)
        try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: ssh.path)

        let opener = Opener(pictures: Pictures(folder: fetched.path, on: true, demo: true), ssh: ssh.path, stays: 1.5)
        var place: Terminals.Place? = .thisMac, shown: [(url: URL, way: Openable.Way)] = [], news: [String] = []
        opener.place = { place }
        opener.show = { shown.append(($0, $1)) }
        opener.news = { news.append($0.text) }
        func pick(_ text: String, until done: () -> Bool = { true }) {
            shown = []
            news = []
            opener.open(text, from: work.path)
            let end = Date().addingTimeInterval(8)
            while !done(), Date() < end { spin(0.05) }
        }
        func isDone() -> Bool { news.count == 2 }
        func write(_ name: String, _ data: Data, in folder: URL) -> URL {
            let file = folder.appendingPathComponent(name)
            try? data.write(to: file)
            return file
        }

        // On this Mac.
        let plan = write("plan.md", Data("# Plan\n".utf8), in: work), chart = write("chart.png", Data([0x89, 0x50, 0, 1]), in: work)
        pick("plan.md")
        check(shown.map(\.url.path) == [plan.path] && shown.first?.way == .editor && news.isEmpty, "a relative path on this Mac is in the folder that window works in, and text goes to the editor")
        pick(chart.path)
        check(shown.map(\.url.path) == [chart.path] && shown.first?.way == .viewer, "a picture is shown as usual")
        pick("missing.md")
        check(shown.isEmpty && news == ["missing.md didn't open: it isn't there"], "a path that leads nowhere says so")
        _ = folder("work/Trick.app")
        try? files.createSymbolicLink(at: work.appendingPathComponent("link.png"), withDestinationURL: work.appendingPathComponent("Trick.app"))
        if let bookmark = try? work.appendingPathComponent("Trick.app").bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil) {
            try? URL.writeBookmarkData(bookmark, to: work.appendingPathComponent("alias.png"))
        }
        for name in ["Trick.app", "link.png", "alias.png"] {
            pick(name)
            check(shown.count == 1 && shown[0].way == .finder, "\(name) leads to an app: it is shown in Finder, not started")
        }
        pick("localhost:3000/a")
        check(shown.map(\.url.absoluteString) == ["http://localhost:3000/a"] && shown.first?.way == .page && !files.fileExists(atPath: log.path), "this Mac's own pages just open")
        place = nil
        pick("https://example.com/")
        check(shown.map(\.url.absoluteString) == ["https://example.com/"], "a web address opens from any window")
        pick("plan.md")
        check(shown.isEmpty && news.count == 1, "a path in a window that can't be told says so: \(news)")

        // From another machine.
        place = .machine(Terminals.Login(host: "me@box"))
        let far = folder("far"), whole = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 / 7) })
        let picture = write("chart.png", whole, in: far)
        pick(picture.path, until: isDone)
        let copy = shown.first?.url
        check(shown.count == 1 && shown[0].way == .viewer && copy.flatMap { try? Data(contentsOf: $0) } == whole, "a file on another machine is fetched and shown")
        check(news == ["Opening chart.png from box", "Opened chart.png from box"], "and you see where it comes from: \(news)")
        check(copy.map { Pictures.isOurs($0.lastPathComponent) && $0.lastPathComponent.hasSuffix("-chart.png") } == true
              && copy.flatMap { try? files.attributesOfItem(atPath: $0.path)[.posixPermissions] as? Int } == 0o400, "it is a copy only you can read, which goes after a day")
        check(copy.flatMap { try? $0.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties } != nil, "and macOS treats it as a download")
        let odd = write("it's $(touch oops) `x` \"q\".txt", Data("odd".utf8), in: far)
        pick(odd.path, until: isDone)
        check(shown.first.flatMap { try? Data(contentsOf: $0.url) } == Data("odd".utf8) && shown.first?.way == .editor, "whatever is in a path, it is only a path")
        _ = write("notes.txt", Data("home".utf8), in: home)
        pick("~/notes.txt", until: isDone)
        check(shown.first.flatMap { try? Data(contentsOf: $0.url) } == Data("home".utf8), "~ is your folder over there")
        _ = write("empty.log", Data(), in: far)
        pick(far.path + "/empty.log", until: isDone)
        check(shown.first?.way == .editor && shown.first.flatMap { try? Data(contentsOf: $0.url) } == Data(), "an empty file is fetched too")
        // A program with a terminal of its own, working in that folder.
        let unique = "only-\(UUID().uuidString.prefix(6)).csv", terminal = Process()
        _ = write(unique, Data("a,b\n".utf8), in: far)
        terminal.executableURL = URL(fileURLWithPath: "/usr/bin/script")
        terminal.arguments = ["-q", "/dev/null", "/bin/sh", "-c", "cd '\(far.path)' && exec sleep 30"]
        terminal.standardInput = Pipe()
        terminal.standardOutput = FileHandle.nullDevice
        try? terminal.run()
        spin(0.5)
        let began = Date()
        pick(unique, until: isDone)
        check(shown.first.flatMap { try? Data(contentsOf: $0.url) } == Data("a,b\n".utf8) && shown.first?.way == .viewer, String(format: "a relative path is looked for where your programs there work (%.1f s): \(news)", Date().timeIntervalSince(began)))
        terminal.terminate()
        let huge = far.appendingPathComponent("huge.mov")
        files.createFile(atPath: huge.path, contents: nil)
        try? FileHandle(forWritingTo: huge).truncate(atOffset: UInt64(Pictures.most) + 1)
        let before = (try? files.contentsOfDirectory(atPath: fetched.path))?.count
        for (path, host, why) in [(far.path, "box", "far on box didn't open: it is a folder"), (huge.path, "box", "huge.mov on box didn't open: it is over 100 MB"), (far.path + "/gone.md", "box", "gone.md on box didn't open: it isn't there"),
                                  (picture.path, "shut", "chart.png on shut didn't open: it wants a password"), (picture.path, "cut", "chart.png on cut didn't open: ssh gave up")] {
            place = .machine(Terminals.Login(host: host))
            pick(path, until: isDone)
            check(shown.isEmpty && news.last == why, "\(news.last ?? "nothing")")
        }
        check((try? files.contentsOfDirectory(atPath: fetched.path))?.count == before, "and nothing is left of those")
        place = .machine(Terminals.Login(host: "chatty"))
        pick(picture.path, until: isDone)
        check(shown.first.flatMap { try? Data(contentsOf: $0.url) } == whole, "a greeting at login doesn't end up in the file")

        // Its pages.
        guard let port = Ports.free(0) else { return check(false, "this Mac has a free port") }
        place = .machine(Terminals.Login(options: ["-p", "2222"], host: "me@box"))
        pick("http://0.0.0.0:\(port)/a?b", until: isDone)
        check(shown.map(\.url.absoluteString) == ["http://localhost:\(port)/a?b"] && shown.first?.way == .page && Ports.isTaken(port), "a page on another machine opens through a tunnel, by the same port: \(news)")
        check((try? String(contentsOf: log, encoding: .utf8))?.contains("me@box 127.0.0.1:\(port):localhost:\(port)\n") == true, "which only this Mac can use")
        spin(1)
        pick("localhost:\(port)/c", until: isDone)
        check(shown.map(\.url.absoluteString) == ["http://localhost:\(port)/c"] && opener.openTunnels == [port], "another page there uses the same tunnel")
        spin(1)
        check(opener.openTunnels == [port], "which then stays longer")
        spin(1.2)
        check(opener.openTunnels.isEmpty && !Ports.isTaken(port), "but not once it isn't needed any more")
        place = .machine(Terminals.Login(host: "box"))
        pick("localhost:\(port)", until: isDone)
        place = .machine(Terminals.Login(host: "other"))
        pick("localhost:\(port)", until: isDone)
        let ports = opener.openTunnels
        check(ports.count == 2 && Set(ports).count == 2 && ports.contains(port) && shown.first?.url.port.map { $0 != Int(port) } == true, "a port that is taken here gets another number: \(shown.map(\.url.absoluteString))")
        opener.closeTunnels()
        spin(0.5)
        check(ports.allSatisfy { !Ports.isTaken($0) }, "the tunnels close when the app quits")
        place = .machine(Terminals.Login(host: "shut"))
        pick("localhost:\(port)", until: isDone)
        check(shown.isEmpty && news.last == "localhost:\(port) on shut didn't open: it wants a password" && opener.openTunnels.isEmpty, "one that can't be made says why")

        // What ssh itself makes of the options; -G only prints them.
        func settings(_ arguments: [String]) -> [String] {
            let process = Process(), said = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            process.arguments = ["-G", "-F", "none"] + arguments
            process.standardOutput = said
            try? process.run()
            return String(decoding: said.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").map(String.init)
        }
        let tunnel = settings(Opener.tunnelCommand(to: 8000, by: 3000, at: Terminals.Login(options: ["-S", "/tmp/shared", "-p", "2222", "-o", "RemoteCommand=tmux"], host: "me@box")))
        check(["localforward [127.0.0.1]:3000 [localhost]:8000", "controlmaster false", "port 2222", "batchmode yes", "user me", "forwardagent no"].allSatisfy(tunnel.contains) && !tunnel.contains { $0.hasPrefix("controlpath /") || $0.contains("tmux") }, "ssh reads the tunnel's options as they are meant")

        // The window in front. A stand-in takes it, so macOS has nothing to ask.
        let shot = WindowShot()
        var allowed = false, asked = 0, front: WindowShot.Front? = WindowShot.Front(window: 42, app: "Preview"), told: [WindowShot.News] = []
        final class Taken: @unchecked Sendable { var windows: [Int] = []; var works = true }
        let taken = Taken()
        shot.isAllowed = { allowed }
        shot.ask = { asked += 1 }
        shot.front = { front }
        shot.take = { window in
            taken.windows.append(window)
            return taken.works
        }
        shot.news = { told.append($0) }
        shot.shoot()
        check(told == [.notAllowed] && asked == 1 && taken.windows.isEmpty, "without the permission macOS is asked, and nothing is taken")
        allowed = true
        shot.shoot()
        shot.shoot()  // a key that bounces
        spin(0.2)
        check(told.last == .taken("Preview") && taken.windows == [42] && asked == 1, "with it, the window in front is taken, once")
        taken.works = false
        shot.shoot()
        spin(0.2)
        check(told.last == .failed && taken.windows == [42, 42], "one that can't be taken says so")
        front = nil
        shot.shoot()
        check(told.last == .noWindow && taken.windows.count == 2, "and so does an app without a window")
        var pressed: EventRef?
        told = []
        var others = 0
        check(Shortcut.answer(to: .window) { shot.shoot() } && Shortcut.answer(to: .waiting) { others += 1 }, "both shortcuts are free")
        func press(_ key: UInt32, _ kind: Int = kEventHotKeyPressed) -> Bool {
            var id = EventHotKeyID(signature: 0, id: key)
            guard CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kind), 0, 0, &pressed) == noErr else { return false }
            SetEventParameter(pressed, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &id)
            return SendEventToEventTarget(pressed, GetApplicationEventTarget()) == noErr
        }
        check(press(Shortcut.Key.window.rawValue) && told == [.noWindow] && others == 0, "the app answers to the one for a window")
        check(press(Shortcut.Key.waiting.rawValue) && told == [.noWindow] && others == 1, "and to the one for a waiting Claude, each with its own")
        check(!press(99), "and to no other")

        // The Mac's own keyboard.
        let mac = MacKeys(on: true)
        var acts: [String] = [], pastes = 0, may = false
        mac.act = { acts.append("\($0) \($1 ? "down" : "up")") }
        mac.mayPress = { may }
        mac.press = { pastes += 1 }
        mac.start()
        for act in MacKeys.Act.allCases { _ = press(act.key.rawValue) }
        check(acts == ["waiting down", "clipboard down", "download down", "talk down", "window down"], "Control, Option and a letter start each thing: \(acts)")
        acts = []
        check(press(Shortcut.Key.macTalk.rawValue, kEventHotKeyReleased) && acts == ["talk up"], "and letting go is noticed, to stop talking")
        check(Set(MacKeys.Act.allCases.map(\.letter)).count == MacKeys.Act.allCases.count, "each has its own letter")
        check(!mac.paste() && pastes == 0, "without permission it doesn't press Cmd + V")
        may = true
        check(mac.paste() && pastes == 1 && mac.canPaste, "with it, it does")
        mac.setOn(false)
        check(!press(Shortcut.Key.macWaiting.rawValue) && press(Shortcut.Key.waiting.rawValue), "switched off they are free for other apps, and the keyboards' stay")
        mac.setOn(true)
        check(press(Shortcut.Key.macWaiting.rawValue), "and back on they work again")
        mac.setOn(false)

        // Alacritty's side.
        var heard: [String] = []
        let bell = "local.piantor-companion.test-\(UUID().uuidString.prefix(8))"
        check(!Doorbell.ring("x", folder: "/", name: bell), "without the app there is nobody to tell")
        check(Doorbell.listen(name: bell) { heard = [$0, $1] } && Doorbell.ring("docs/é a.md", folder: "/tmp/b c", name: bell), "with it, what you picked is passed on")
        spin(0.2)
        check(heard == ["docs/é a.md", "/tmp/b c"], "whole, with the folder it was in: \(heard)")
    }
}
