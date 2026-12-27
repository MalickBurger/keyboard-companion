import AppKit
import CompanionCore
import UniformTypeIdentifiers

/// Opens what you pick on a terminal's screen, from the machine that window is on: a file is fetched and
/// shown here, and a page of its own (localhost:3000) comes through a tunnel.
@MainActor
final class Opener {
    var news: (Pictures.News) -> Void = { _ in }
    /// What the window in front shows, and how a thing is shown here; the tests put in their own.
    var place: () -> Terminals.Place? = { Pictures.frontPlace() }
    var show: (URL, Openable.Way) -> Void = { Opener.show($0, $1) }

    private let pictures: Pictures
    private let ssh: String
    private let stays: Double

    /// `stays`: how long a tunnel is kept for you to come back to. A page that is still open keeps it longer.
    init(pictures: Pictures, ssh: String = "/usr/bin/ssh", stays: Double = 30 * 60) {
        self.pictures = pictures
        self.ssh = ssh
        self.stays = stays
    }

    /// `folder`: where the program in front in that window works, for a path that is relative on this Mac.
    func open(_ text: String, from folder: String) {
        guard let thing = Openable.read(text) else { return }
        if case let .page(address) = thing { return show(address, .page) }
        let name = switch thing {
        case let .local(page): page.name
        case let .path(path): Pictures.short((path as NSString).lastPathComponent)
        case .page: ""
        }
        guard let place = place() else { return news(.notOpened(name, from: nil, why: "this window doesn't tell which machine it is on")) }
        switch (thing, place) {
        case (.page, _): break
        case let (.local(page), .thisMac): if let address = page.url() { show(address, .page) }
        case let (.path(path), .thisMac): openHere(path, name, folder)
        case let (.local(page), .machine(login)): openPage(page, at: login)
        case let (.path(path), .machine(login)): fetch(path, name, from: login)
        }
    }

    // MARK: A file on this Mac

    private func openHere(_ path: String, _ name: String, _ folder: String) {
        let whole = path.hasPrefix("~/") ? NSHomeDirectory() + path.dropFirst() : path.hasPrefix("/") ? path : folder + "/" + path
        let file = URL(fileURLWithPath: whole).resolvingSymlinksInPath()
        guard let about = try? file.resourceValues(forKeys: [.isRegularFileKey, .isAliasFileKey]) else {
            return news(.notOpened(name, from: nil, why: "it isn't there"))
        }
        // A folder can be an app, and an alias can lead to one.
        show(file, about.isRegularFile == true && about.isAliasFile != true ? Self.way(toShow: file) : .finder)
    }

    private static func way(toShow file: URL) -> Openable.Way {
        let handle = try? FileHandle(forReadingFrom: file)
        defer { try? handle?.close() }
        guard let start = try? handle?.read(upToCount: 8192) ?? Data() else { return .finder }
        return Openable.way(toShow: file.lastPathComponent, start: start)
    }

    private static func show(_ thing: URL, _ way: Openable.Way) {
        switch way {
        case .page, .viewer: NSWorkspace.shared.open(thing)
        case .editor:
            guard let editor = NSWorkspace.shared.urlForApplication(toOpen: UTType.plainText) else { return show(thing, .finder) }
            NSWorkspace.shared.open([thing], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
        case .finder: NSWorkspace.shared.activateFileViewerSelecting([thing])
        }
    }

    // MARK: A file on another machine

    private func fetch(_ path: String, _ name: String, from login: Terminals.Login) {
        let here = URL(fileURLWithPath: pictures.folder).appendingPathComponent(Pictures.name(for: (path as NSString).lastPathComponent))
        news(.opening(name, from: login.name))
        Task { [ssh, weak self] in
            let trouble = await withCheckedContinuation { done in
                DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: Self.fetch(path, to: here, from: login, ssh: ssh)) }
            }
            guard let self else { return }
            if let trouble { return news(.notOpened(name, from: login.name, why: trouble)) }
            pictures.tidy()
            pictures.forget(here)
            news(.opened(name, from: login.name))
            show(here, Self.way(toShow: here))
        }
    }

    private nonisolated static let mark = "keyboard-companion:"

    /// The path goes in as input, so nothing in it can be taken for a command. A relative one is looked for
    /// in the folders your programs there work in, the terminal typed into last first. What a login prints
    /// by itself comes before the mark. No single quotes in here: the whole of it is in them.
    nonisolated static func fetchCommand(at login: Terminals.Login) -> [String] {
        let script = """
        say() { printf "\\n%s\\n" "\(mark)$1"; exit 0; }
        IFS= read -r p; f=
        case $p in
        "~/"*) f=$HOME/${p#??} ;;
        /*) f=$p ;;
        *)
          for l in $(cd /dev && ls -tu pts/[0-9]* ttys[0-9]* 2>/dev/null); do
            for i in $(ps -t $l -o pid= 2>/dev/null); do
              if test -e /proc/$$/cwd; then d=$(readlink /proc/$i/cwd 2>/dev/null); else d=$(lsof -a -d cwd -p $i -Fn 2>/dev/null | sed -n s/^n//p); fi
              if test -n "$d" && test -e "$d/$p"; then f=$d/$p; break 2; fi
            done
          done
          test -n "$f" || f=$HOME/$p ;;
        esac
        test -e "$f" || say none
        test -d "$f" && say folder
        test -f "$f" && test -r "$f" || say shut
        n=$(($(wc -c < "$f")))
        test $n -le \(Pictures.most) || say large
        printf "\\n%s\\n" "\(mark)$n"
        test $n -eq 0 || head -c $n "$f"
        """
        return Pictures.quiet + ["-o", "ClearAllForwardings=yes"] + login.options + ["--", login.host, "exec sh -c '\(script)'"]
    }

    /// Nil once the file is here and whole, else why not.
    private nonisolated static func fetch(_ path: String, to file: URL, from login: Terminals.Login, ssh: String) -> String? {
        let process = Pictures.process(ssh, fetchCommand(at: login)), asked = Pipe(), answer = Pipe(), complaints = Complaints()
        process.standardInput = asked
        process.standardOutput = answer
        process.standardError = complaints.pipe
        do { try process.run() } catch { return error.localizedDescription }
        // A connection that is refused at once has closed its end by now: that mustn't end this app.
        _ = fcntl(asked.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try? asked.fileHandleForWriting.write(contentsOf: Data((path + "\n").utf8))
        try? asked.fileHandleForWriting.close()
        let trouble = receive(answer.fileHandleForReading, to: file)
        if trouble != nil, process.isRunning { process.terminate() }
        process.waitUntilExit()
        guard let trouble else { return nil }
        try? FileManager.default.removeItem(at: file)
        return trouble.isEmpty ? Pictures.reason(complaints.all) : trouble
    }

    /// Empty for an answer that stopped early: then ssh says why.
    private nonisolated static func receive(_ answer: FileHandle, to file: URL) -> String? {
        var head = Data(), rest = Data(), said: String?
        let lead = Data(("\n" + mark).utf8), lineEnd = UInt8(ascii: "\n")
        while said == nil {
            guard head.count < 100_000, let more = try? answer.read(upToCount: 1), !more.isEmpty else { return "" }
            head.append(more)
            if let start = head.range(of: lead)?.upperBound, let end = head[start...].firstIndex(of: lineEnd) {
                said = String(decoding: head[start..<end], as: UTF8.self)
                rest = Data(head[(end + 1)...])
            }
        }
        guard let bytes = said.flatMap({ Int($0) }), (0...Pictures.most).contains(bytes) else {
            return ["none": "it isn't there", "folder": "it is a folder", "shut": "you can't read it there", "large": "it is over \(Pictures.most / 1_000_000) MB"][said ?? ""] ?? "its answer made no sense"
        }
        let handle = Darwin.open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard handle >= 0 else { return "there is no room for it here" }
        let out = FileHandle(fileDescriptor: handle, closeOnDealloc: true)
        var left = bytes - rest.count
        do {
            try out.write(contentsOf: rest)
            while left > 0 {
                let got = try autoreleasepool { () throws -> Int in
                    guard let more = try answer.read(upToCount: min(left, 1 << 20)), !more.isEmpty else { return 0 }
                    try out.write(contentsOf: more)
                    return more.count
                }
                guard got > 0 else { return "" }
                left -= got
            }
        } catch { return "there is no room for it here" }
        // It is a copy: what you change in it wouldn't go back. macOS checks it like any download.
        fchmod(handle, 0o400)
        var file = file
        var about = URLResourceValues()
        about.quarantineProperties = [kLSQuarantineAgentNameKey as String: "Keyboard Companion", kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String]
        try? file.setResourceValues(about)
        return nil
    }

    // MARK: A page on another machine

    private final class Tunnel {
        let process: Process
        let port: UInt16
        /// While this is open the tunnel stays. Once closed, ssh ends when no page uses it any more; that
        /// is also what happens when this app is gone.
        let hold = Pipe()
        let complaints = Complaints()
        var ending: Task<Void, Never>?
        var isEnding = false
        var ready: Task<String?, Never>?

        init(_ process: Process, port: UInt16) {
            self.process = process
            self.port = port
        }
    }

    private struct Far: Hashable {
        var login: Terminals.Login
        var port: UInt16
    }
    private var tunnels: [Far: Tunnel] = [:]
    /// For the tests.
    var openTunnels: [UInt16] { tunnels.values.filter(\.process.isRunning).map(\.port) }

    /// The page keeps its own port here when that is free, as some pages count on it.
    private func openPage(_ page: Openable.LocalPage, at login: Terminals.Login) {
        let far = Far(login: login, port: page.port)
        news(.opening(page.name, from: login.name))
        let tunnel: Tunnel
        if let known = tunnels[far], known.process.isRunning, !known.isEnding {
            tunnel = known
        } else if let port = Ports.free(page.port), let new = start(to: page.port, by: port, at: login) {
            tunnel = new
            tunnels[far] = new
        } else {
            return news(.notOpened(page.name, from: login.name, why: "no tunnel could be made"))
        }
        keep(tunnel)
        Task { [weak self] in
            let trouble = await tunnel.ready?.value
            guard let self else { return }
            if let trouble {
                if tunnels[far] === tunnel { tunnels[far] = nil }
                return news(.notOpened(page.name, from: login.name, why: trouble))
            }
            news(.opened(page.name, from: login.name))
            if let address = page.url(at: tunnel.port) { show(address, .page) }
        }
    }

    /// Only this Mac can use it. It has a connection of its own: through a shared one it would outlive us.
    nonisolated static func tunnelCommand(to port: UInt16, by here: UInt16, at login: Terminals.Login) -> [String] {
        var options = login.options
        while let at = options.firstIndex(of: "-S") { options.removeSubrange(at...min(at + 1, options.count - 1)) }
        return Pictures.quiet + ["-o", "ControlMaster=no", "-o", "ControlPath=none", "-o", "ForwardAgent=no", "-o", "ForwardX11=no", "-o", "GatewayPorts=no",
                                 "-L", "127.0.0.1:\(here):localhost:\(port)"] + options + ["--", login.host, "exec cat"]
    }

    private func start(to port: UInt16, by here: UInt16, at login: Terminals.Login) -> Tunnel? {
        let tunnel = Tunnel(Pictures.process(ssh, Self.tunnelCommand(to: port, by: here, at: login)), port: here)
        let process = tunnel.process, complaints = tunnel.complaints
        process.standardInput = tunnel.hold
        process.standardOutput = FileHandle.nullDevice
        process.standardError = complaints.pipe
        guard (try? process.run()) != nil else { return nil }
        tunnel.ready = Task {
            for _ in 0..<150 {
                try? await Task.sleep(for: .milliseconds(100))
                if !process.isRunning { return Pictures.reason(complaints.all) }
                if Ports.isTaken(here) { return nil }
            }
            process.terminate()
            return "no answer"
        }
        return tunnel
    }

    private func keep(_ tunnel: Tunnel) {
        tunnel.ending?.cancel()
        tunnel.ending = Task { [stays] in
            try? await Task.sleep(for: .seconds(stays))
            guard !Task.isCancelled else { return }
            tunnel.isEnding = true
            try? tunnel.hold.fileHandleForWriting.close()
        }
    }

    /// When the app quits.
    func closeTunnels() {
        for tunnel in tunnels.values where tunnel.process.isRunning { tunnel.process.terminate() }
        tunnels = [:]
    }
}

/// What a program complains about, read as it comes so that it never has to wait. Only the end is kept.
private final class Complaints: @unchecked Sendable {
    let pipe = Pipe()
    private let lock = NSLock(), ended = DispatchSemaphore(value: 0)
    private var said = Data()

    init() {
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let more = handle.availableData
            guard let self, !more.isEmpty else {
                handle.readabilityHandler = nil
                self?.ended.signal()
                return
            }
            lock.withLock { self.said = (self.said + more).suffix(4096) }
        }
    }

    /// Asked for once the program has ended.
    var all: String {
        _ = ended.wait(timeout: .now() + 1)
        return lock.withLock { String(decoding: said, as: UTF8.self) }
    }
}

/// Ports on this Mac.
enum Ports {
    /// This one if nobody has it, else any other.
    static func free(_ wanted: UInt16) -> UInt16? {
        let isFree = wanted > 0 && [("127.0.0.1", AF_INET), ("0.0.0.0", AF_INET), ("::1", AF_INET6), ("::", AF_INET6)].allSatisfy { address, family in
            let (_, trouble) = bind(wanted, address, family)
            return trouble != EADDRINUSE && trouble != EACCES
        }
        return isFree ? wanted : bind(0, "127.0.0.1", AF_INET).port
    }

    static func isTaken(_ port: UInt16) -> Bool { bind(port, "127.0.0.1", AF_INET).trouble == EADDRINUSE }

    /// Takes it for a moment, without listening.
    private static func bind(_ port: UInt16, _ address: String, _ family: Int32) -> (port: UInt16?, trouble: Int32) {
        let handle = socket(family, SOCK_STREAM, 0)
        guard handle >= 0 else { return (nil, errno) }
        defer { close(handle) }
        var yes: Int32 = 1
        setsockopt(handle, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var four = sockaddr_in(), six = sockaddr_in6()
        four.sin_family = sa_family_t(AF_INET)
        four.sin_port = port.bigEndian
        inet_pton(AF_INET, address, &four.sin_addr)
        six.sin6_family = sa_family_t(AF_INET6)
        six.sin6_port = port.bigEndian
        inet_pton(AF_INET6, address, &six.sin6_addr)
        func at<T>(_ place: inout T, _ call: (UnsafeMutablePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
            withUnsafeMutableBytes(of: &place) { call($0.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t($0.count)) }
        }
        let done = family == AF_INET ? at(&four) { Darwin.bind(handle, $0, $1) } : at(&six) { Darwin.bind(handle, $0, $1) }
        guard done == 0 else { return (nil, errno) }
        guard family == AF_INET else { return (port, 0) }
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        guard at(&four, { place, _ in getsockname(handle, place, &size) }) == 0 else { return (nil, errno) }
        return (UInt16(bigEndian: four.sin_port), 0)
    }
}

/// How the small program that Alacritty runs hands its text to this app: a port that only programs of
/// yours on this Mac can reach, and no web page.
enum Doorbell {
    static let name = "local.piantor-companion.open"
    private static let limit = 16_384

    /// False when the app isn't running.
    static func ring(_ text: String, folder: String, name: String = name) -> Bool {
        guard let port = CFMessagePortCreateRemote(nil, name as CFString) else { return false }
        let message = Data((folder + "\0" + text).utf8)
        return message.count <= limit && CFMessagePortSendRequest(port, 0, message as CFData, 2, 0, nil, nil) == kCFMessagePortSuccess
    }

    private final class Listener {
        let heard: @MainActor (_ text: String, _ folder: String) -> Void
        init(_ heard: @escaping @MainActor (String, String) -> Void) { self.heard = heard }
    }

    /// Answers for as long as the app runs.
    @discardableResult
    static func listen(name: String = name, _ heard: @escaping @MainActor (_ text: String, _ folder: String) -> Void) -> Bool {
        var about = CFMessagePortContext(version: 0, info: Unmanaged.passRetained(Listener(heard)).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let port = CFMessagePortCreateLocal(nil, name as CFString, { _, _, message, info in
            guard let message = message as Data?, let info, message.count <= Doorbell.limit else { return nil }
            let listener = Unmanaged<Listener>.fromOpaque(info).takeUnretainedValue()
            let parts = String(decoding: message, as: UTF8.self).split(separator: "\0", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            if parts.count == 2 { DispatchQueue.main.async { MainActor.assumeIsolated { listener.heard(parts[1], parts[0]) } } }
            return nil
        }, &about, nil)
        guard let port else { return false }
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMessagePortCreateRunLoopSource(nil, port, 0), .commonModes)
        return true
    }
}
