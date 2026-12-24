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
    public struct Login: Equatable, Sendable {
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
    }

    public enum Place: Equatable, Sendable { case thisMac, machine(Login) }

    /// A running program, as far as it matters here.
    public struct Program: Equatable, Sendable {
        public var pid: Int32
        public var parent: Int32
        /// The terminal line it is on (ttys003), as the system numbers it; nil for one without.
        public var line: Int32?
        /// The group of programs that has the keyboard on that line.
        public var inFront: Int32
        public var started: Double

        public init(pid: Int32, parent: Int32, line: Int32?, inFront: Int32 = 0, started: Double = 0) {
            self.pid = pid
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
            return [window.scale, 1].contains { (-2...40).contains(window.width - width / $0) && (-2...90).contains(window.height - height / $0) }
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
    private static let kept = Set("46BbcFIiJlmop")

    public static func ssh(_ arguments: [String]) -> Login? {
        var options: [String] = []
        var at = 0
        while at < arguments.count {
            let argument = arguments[at]
            at += 1
            if argument == "--" { return at < arguments.count ? Login(options: options, host: arguments[at]) : nil }
            guard argument.hasPrefix("-"), argument.count > 1 else {
                return argument.isEmpty ? nil : Login(options: options, host: argument)
            }
            // "-vp 22" and "-p22" are both allowed: letters up to one that takes a value.
            var letters = Array(argument.dropFirst())
            while !letters.isEmpty {
                let letter = letters.removeFirst()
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
        return nil
    }

    /// mosh notes what it was asked for in its own arguments: "-# --ssh=… user@name command |".
    public static func mosh(_ arguments: [String]) -> Login? {
        guard let note = arguments.first(where: { $0.hasPrefix("-#") }) else { return nil }
        var words = note.dropFirst(2).split(separator: " ").map(String.init)
        if words.last == "|" { words.removeLast() }
        var options: [String] = []
        while let word = words.first {
            words.removeFirst()
            if word.hasPrefix("--ssh=") {
                // Its value may have had spaces, which the note doesn't mark: "--ssh=ssh -p 2222 name".
                return ssh(words)
            }
            if ["-p", "--port", "--bind-server"].contains(word) { words = Array(words.dropFirst()); continue }  // mosh's own port
            if word == "-4" || word == "-6" { options.append(word) }
            if word == "--" || word.hasPrefix("-") { continue }
            return Login(options: options, host: word)
        }
        return nil
    }
}

// MARK: Asking the system

extension Terminals {
    /// What the front window of this terminal app shows; nil if that can't be told.
    /// `windows` are all of the app's, `front` the first of them on screen.
    public static func place(app: Int32, front: Window?, windows: [Window]) -> Place? {
        let opened = opened(by: app, programs())
        let lines = opened.map(line(for:))
        guard let shown = line(shownIn: front, of: windows, lines: lines) else { return nil }
        // Only the program that leads there: a git push also runs ssh, but takes you nowhere.
        return place(arguments(of: shown.program.inFront))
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
                           inFront: entry.kp_eproc.e_tpgid, started: Double(started.tv_sec) + Double(started.tv_usec) / 1e6)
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
