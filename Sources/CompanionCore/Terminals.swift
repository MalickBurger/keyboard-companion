import Darwin
import Foundation

/// Works out what a terminal window is showing: something on this Mac, or another machine over ssh or
/// mosh. It goes by the list of running programs, which any app may read, and by each window's size
/// and place. What is typed or shown in the terminal is never looked at.
public enum Terminals {
    /// The apps whose windows are terminals and nothing else.
    public static let apps: Set<String> = [
        "org.alacritty", "io.alacritty", "com.apple.Terminal", "com.googlecode.iterm2",
        "com.mitchellh.ghostty", "net.kovidgoyal.kitty", "com.github.wez.wezterm",
    ]

    /// A machine someone is logged in to, and how to log in to it again.
    public struct Login: Hashable, Sendable {
        /// The options that decide which machine it is and how you get in, as they were given to ssh.
        public let options: [String]
        /// As it was typed: a name, an address or user@name.
        public let host: String
        /// Without the user, to show.
        public var name: String { host.split(separator: "@").last.map(String.init) ?? host }

        public init(options: [String] = [], host: String) {
            self.options = options
            self.host = host
        }

        /// A key or settings file given by a relative path is in the folder ssh was started in, not in this app's.
        func from(_ folder: String?) -> Login {
            guard let folder else { return self }
            var options = options
            func whole(_ path: String) -> String { path == "none" || path.first.map("/~%$".contains) ?? true ? path : folder + "/" + path }
            for at in options.indices.dropFirst() {
                if ["-i", "-F"].contains(options[at - 1]) {
                    options[at] = whole(options[at])
                } else if options[at - 1] == "-o", let name = ["identityfile=", "certificatefile="].first(where: options[at].lowercased().hasPrefix) {
                    options[at] = options[at].prefix(name.count) + whole(String(options[at].dropFirst(name.count)))
                }
            }
            return Login(options: options, host: host)
        }
    }

    public enum Place: Equatable, Sendable { case thisMac, machine(Login) }

    /// A path as a shell reads it back: in quotes, unless it needs none.
    public static func quoted(_ path: String) -> String {
        let plain = path.unicodeScalars.allSatisfy { $0.isASCII && ($0.properties.isAlphabetic || $0.properties.numericType != nil || "/._-+,:@%=".unicodeScalars.contains($0)) }
        return plain && !path.isEmpty ? path : "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// A running program, as far as it matters here.
    public struct Program: Equatable, Sendable {
        public var pid: Int32
        public var parent: Int32
        /// The terminal line it is on (ttys003), as the system numbers it; nil for one without.
        public var line: Int32?
        /// The group of programs it belongs to, and the one that has the keyboard on that line.
        public var group: Int32
        public var inFront: Int32
        public var started: Double

        public init(pid: Int32, parent: Int32, line: Int32?, group: Int32 = 0, inFront: Int32 = 0, started: Double = 0) {
            self.pid = pid
            self.group = group
            self.parent = parent
            self.line = line
            self.inFront = inFront
            self.started = started
        }
    }

    public struct Window: Equatable, Sendable {
        public var number: Int
        public var width: Double
        public var height: Double
        /// Pixels to a point on its screen.
        public var scale: Double

        public init(number: Int, width: Double, height: Double, scale: Double = 2) {
            self.number = number
            self.width = width
            self.height = height
            self.scale = scale
        }
    }

    /// One terminal line: when it was opened, how large its text is, and when it was last typed into.
    public struct Line: Equatable, Sendable {
        public var program: Program
        /// In pixels, though Apple's Terminal counts points; nil if the terminal doesn't say.
        public var width: Double?
        public var height: Double?
        public var lastInput: Double

        public init(program: Program, width: Double? = nil, height: Double? = nil, lastInput: Double = 0) {
            self.program = program
            self.width = width
            self.height = height
            self.lastInput = lastInput
        }

        /// The text fills its window but for a title bar, a row of tabs and part of a line.
        func fits(_ window: Window) -> Bool {
            guard let width, let height else { return true }
            let beside: ClosedRange<Double> = -2...40, above: ClosedRange<Double> = -2...90
            return [window.scale, 1].contains { (scale: Double) -> Bool in
                let across: Double = window.width - width / scale
                let down: Double = window.height - height / scale
                return beside.contains(across) && above.contains(down)
            }
        }
    }

    /// The first program on each line that `app` opened. Lines opened by a program inside one of its
    /// windows aren't windows of the app.
    public static func opened(by app: Int32, _ programs: [Program]) -> [Program] {
        let byPid = Dictionary(programs.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        var found: [Int32: Program] = [:]
        for program in programs {
            guard let line = program.line else { continue }
            var at = program.parent
            for _ in 0..<8 where at != app {
                guard let above = byPid[at], above.line == nil else { break }
                at = above.parent
            }
            guard at == app else { continue }
            if let known = found[line], known.started <= program.started { continue }
            found[line] = program
        }
        return found.values.sorted { ($0.started, $0.pid) < ($1.started, $1.pid) }
    }

    /// The line that `front`, a window of the app, shows. Windows and lines are both numbered in the
    /// order they were opened, so with one line for each window they pair up. Where they don't (tabs),
    /// it is the one of the right size that was typed into last.
    public static func line(shownIn front: Window?, of windows: [Window], lines: [Line]) -> Line? {
        guard let front else { return lines.max { $0.lastInput < $1.lastInput } }
        let real = windows.filter { window in lines.contains { $0.fits(window) } }.sorted { $0.number < $1.number }
        if real.count == lines.count, let at = real.firstIndex(where: { $0.number == front.number }), lines[at].fits(front) { return lines[at] }
        let fitting = lines.filter { $0.fits(front) }
        return (fitting.isEmpty ? lines : fitting).max { $0.lastInput < $1.lastInput }
    }

    /// Where a program with these arguments has taken you.
    public static func place(_ arguments: [String]) -> Place {
        guard let name = arguments.first.map({ ($0 as NSString).lastPathComponent }) else { return .thisMac }
        let login: Login? = switch name {
        case "ssh": ssh(Array(arguments.dropFirst()))
        case "mosh-client": mosh(arguments)
        default: nil
        }
        return login.map(Place.machine) ?? .thisMac
    }

    /// ssh's options that take a value, and those of all of them that are needed to get in again. The
    /// others are about that one connection: forwarded ports, a log file, running in the background.
    private static let withValue = Set("BbcDEeFIiJLlmOoPpQRSWw")
    private static let kept = Set("46BbcFIiJlmoPpS")

    public static func ssh(_ arguments: [String]) -> Login? { read(arguments)?.login }

    /// `leads`: it takes you there, rather than running a command (git, rsync), a tunnel or the hop
    /// through a jump host, which is an ssh of its own.
    static func read(_ arguments: [String]) -> (login: Login, leads: Bool)? {
        var options: [String] = [], host: String?, given: Set<Character> = [], commandSeen = false
        var at = 0
        while at < arguments.count {
            let argument = arguments[at]
            at += 1
            if argument == "--" {
                if host == nil, at < arguments.count { host = arguments[at]; at += 1 }
                commandSeen = at < arguments.count
                break
            }
            guard argument.hasPrefix("-"), argument.count > 1 else {
                // Options may also follow the machine: "box -p 2222". The next word is a command.
                guard host == nil, !argument.isEmpty else { commandSeen = host != nil; break }
                host = argument
                continue
            }
            // "-vp 22" and "-p22" are both allowed: letters up to one that takes a value.
            var letters = Array(argument.dropFirst())
            while !letters.isEmpty {
                let letter = letters.removeFirst()
                given.insert(letter)
                if withValue.contains(letter) {
                    let value: String
                    if letters.isEmpty {
                        guard at < arguments.count else { return nil }
                        value = arguments[at]
                        at += 1
                    } else {
                        value = String(letters)
                        letters = []
                    }
                    if kept.contains(letter) { options += ["-\(letter)", value] }
                } else if kept.contains(letter) {
                    options.append("-\(letter)")
                }
            }
        }
        return host.map { (Login(options: options, host: $0), given.isDisjoint(with: "NTW") && (!commandSeen || given.contains("t"))) }
    }

    /// mosh notes what it was asked for in its own arguments: "-# --ssh=… user@name command |".
    public static func mosh(_ arguments: [String]) -> Login? {
        guard let note = arguments.first(where: { $0.hasPrefix("-#") }) else { return nil }
        var words = note.dropFirst(2).split(separator: " ").map(String.init)
        if words.last == "|" { words.removeLast() }
        var options: [String] = [], host: String?
        while !words.isEmpty {
            let word = words.removeFirst()
            if word == "--" {
                if host == nil { host = words.first }
                break
            }
            guard word.hasPrefix("-") else {
                if host == nil { host = word }  // options may still follow it
                continue
            }
            let parts = word.drop { $0 == "-" }.split(separator: "=", maxSplits: 1).map(String.init)
            guard let name = parts.first else { continue }
            if name == "4" || name == "6" { options.append(word) }
            guard ["client", "server", "predict", "port", "p", "family", "ssh", "bind-server", "experimental-remote-ip"].contains(name) else { continue }
            guard let value = parts.count > 1 ? parts[1] : words.isEmpty ? nil : words.removeFirst() else { return nil }
            // These two may have had spaces in them, which the note doesn't mark.
            if name == "server", !value.contains("mosh-server") {
                // One by another name is taken for a single word.
                if let end = words.firstIndex(where: { $0.contains("mosh-server") }) { words.removeFirst(end + 1) }
            } else if name == "ssh" {
                guard (value as NSString).lastPathComponent == "ssh" else { return nil }
                var mine: [String] = []
                while let next = words.first, next.hasPrefix("-"), !next.hasPrefix("--") {
                    mine.append(words.removeFirst())
                    // "-p 2222" and "-vp 2222", but not "-p2222".
                    if next.firstIndex(where: withValue.contains) == next.indices.last, !words.isEmpty { mine.append(words.removeFirst()) }
                }
                options += ssh(mine + ["box"])?.options ?? []
            }
        }
        return host.map { Login(options: options, host: $0) }
    }
}

// MARK: Asking the system

extension Terminals {
    /// What the front window of this terminal app shows; nil if that can't be told.
    /// `windows` are all of the app's, `front` the first of them on screen.
    public static func place(app: Int32, front: Window?, windows: [Window]) -> Place? {
        let all = programs()
        let lines = opened(by: app, all).map(line(for:))
        guard let shown = line(shownIn: front, of: windows, lines: lines) else { return nil }
        return place(on: shown.program, among: all, arguments: arguments(of:), folder: folder(of:))
    }

    /// Where the program in front on a line has taken you. Only the one that leads there counts: a git
    /// push also runs ssh, but takes you nowhere. A script may have run it for you; then it is in the
    /// same group, on the same line. Nil for a mosh that doesn't tell where it went: that isn't this Mac.
    public static func place(on line: Program, among all: [Program], arguments: (Int32) -> [String], folder: (Int32) -> String?) -> Place? {
        let front = line.inFront, first = arguments(front)
        if case let .machine(login) = place(first) { return .machine(login.from(folder(front))) }
        if first.first.map({ ($0 as NSString).lastPathComponent }) == "mosh-client" { return nil }
        for program in all where program.group == front && program.pid != front && program.line == line.line {
            let said = arguments(program.pid)
            if said.first.map({ ($0 as NSString).lastPathComponent }) == "ssh", read(Array(said.dropFirst()))?.leads != true { continue }
            if case let .machine(login) = place(said) { return .machine(login.from(folder(program.pid))) }
        }
        return .thisMac
    }

    /// The folder a program works in.
    static func folder(of pid: Int32) -> String? {
        var about = proc_vnodepathinfo()
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &about, Int32(MemoryLayout<proc_vnodepathinfo>.size)) > 0 else { return nil }
        return withUnsafeBytes(of: &about.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    public static func programs() -> [Program] {
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        var size = 0
        guard sysctl(&name, 3, nil, &size, nil, 0) == 0 else { return [] }
        let stride = MemoryLayout<kinfo_proc>.stride
        var list = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + 64)  // a few may start meanwhile
        size = list.count * stride
        guard sysctl(&name, 3, &list, &size, nil, 0) == 0 else { return [] }
        return list.prefix(size / stride).map { entry in
            let started = entry.kp_proc.p_un.__p_starttime
            return Program(pid: entry.kp_proc.p_pid, parent: entry.kp_eproc.e_ppid, line: entry.kp_eproc.e_tdev == -1 ? nil : entry.kp_eproc.e_tdev,
                           group: entry.kp_eproc.e_pgid, inFront: entry.kp_eproc.e_tpgid, started: Double(started.tv_sec) + Double(started.tv_usec) / 1e6)
        }
    }

    private static func line(for program: Program) -> Line {
        var line = Line(program: program)
        guard let number = program.line, let name = devname(number, S_IFCHR) else { return line }
        let path = "/dev/" + String(cString: name)
        var about = stat()
        if stat(path, &about) == 0 { line.lastInput = Double(about.st_atimespec.tv_sec) + Double(about.st_atimespec.tv_nsec) / 1e9 }
        let file = open(path, O_RDONLY | O_NOCTTY | O_NONBLOCK)  // to ask its size; nothing is read
        guard file >= 0 else { return line }
        defer { close(file) }
        var size = winsize()
        if ioctl(file, TIOCGWINSZ, &size) == 0, size.ws_xpixel > 0, size.ws_ypixel > 0 {
            line.width = Double(size.ws_xpixel)
            line.height = Double(size.ws_ypixel)
        }
        return line
    }

    /// How a program of yours was started. macOS tells nobody about other people's.
    public static func arguments(of pid: Int32) -> [String] {
        var name: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard pid > 0, sysctl(&name, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&name, 3, &bytes, &size, nil, 0) == 0, size > 4 else { return [] }
        return arguments(in: Array(bytes.prefix(size)))
    }

    /// A count, the program's path, some padding, and then that many arguments, each ending in a zero.
    /// What follows them (its environment) is left alone.
    public static func arguments(in bytes: [UInt8]) -> [String] {
        guard bytes.count > 4 else { return [] }
        let count = (0..<4).reduce(0) { $0 | Int(bytes[$1]) << (8 * $1) }
        var at = 4
        while at < bytes.count, bytes[at] != 0 { at += 1 }
        while at < bytes.count, bytes[at] == 0 { at += 1 }
        var found: [String] = []
        while found.count < count, at < bytes.count {
            let end = bytes[at...].firstIndex(of: 0) ?? bytes.count
            found.append(String(decoding: bytes[at..<end], as: UTF8.self))
            at = end + 1
        }
        return found
    }
}
