import AppKit
import CompanionCore
import SwiftUI

/// Gets a copied picture or file into a terminal, which only takes text: what gets pasted is a path. A
/// picture becomes a file first. When the terminal is connected to another machine, the file goes there.
@MainActor
final class Pictures: ObservableObject {
    @Published private(set) var isOn: Bool
    enum Parcel: Equatable { case picture, file(String), files(Int) }
    /// Something is on its way to a machine, has arrived there, or didn't make it; or it wasn't sent at all.
    /// The last three are about what you pick on the screen to open (Opener.swift).
    enum News: Equatable {
        case sending(Parcel, to: String), sent(Parcel, to: String), failed(Parcel, to: String, why: String), refused(String)
        case opening(String, from: String), opened(String, from: String), notOpened(String, from: String?, why: String)
    }
    var news: (News) -> Void = { _ in }
    /// Switched on or off.
    var changed: () -> Void = {}

    /// Whether the app in front is a terminal, and what its window shows; the tests put in their own.
    var terminalInFront: () -> Bool = { Pictures.frontTerminal != nil }
    var place: () -> Terminals.Place? = { Pictures.frontPlace() }
    /// Sends a file to a machine: nil once it is there, else what went wrong.
    var send: @Sendable (_ file: URL, _ path: String, _ login: Terminals.Login) async -> String? = { await Pictures.overSSH($0, to: $1, at: $2) }

    /// The most that is sent at once: more would keep you waiting.
    nonisolated static let most = 100_000_000, mostFiles = 20
    /// How long the files stay.
    nonisolated static let kept: TimeInterval = 24 * 60 * 60
    /// Short, and the same on every machine. The names can't be guessed, and nobody else can read the files.
    nonisolated static let folder = "/tmp"
    nonisolated static let prefix = "keyboard-companion-"
    let folder: String
    private let kept: TimeInterval
    private let demo: Bool

    init(folder: String = Pictures.folder, kept: TimeInterval = Pictures.kept, on: Bool? = nil, demo: Bool = false) {
        self.folder = folder
        self.kept = kept
        self.demo = demo
        isOn = on ?? (UserDefaults.standard.object(forKey: "picturesAsPaths") as? Bool ?? true)
        if !demo { tidy(forgetting: true) }
    }

    func setOn(_ on: Bool) {
        if !demo { UserDefaults.standard.set(on, forKey: "picturesAsPaths") }
        isOn = on
        changed()
    }

    /// What to paste into the window in front: this text, the copy itself, or nothing, and then a note says why.
    enum Paste: Equatable { case text(String), asItIs, nothing }

    /// It is there at once: another machine gets the file in the seconds after, while you type.
    func paste(for clip: Clip) -> Paste {
        guard isOn, clip.needsPath, terminalInFront(), let place = place() else { return .asItIs }
        return clip.kind == .files ? paste(clip.files, to: place) : pastePicture(clip, to: place)
    }

    // The space after a path keeps what you type next apart from it.

    private func pastePicture(_ clip: Clip, to place: Terminals.Place) -> Paste {
        guard let (data, ending) = Self.file(clip) else { return .asItIs }
        let name = Self.prefix + Self.mark() + "." + ending
        let here = URL(fileURLWithPath: folder).appendingPathComponent(name)
        guard Self.write(data, to: here) else { return .asItIs }
        switch place {
        case .thisMac:
            tidy()
            forget(here)
            return .text(here.path + " ")
        case let .machine(login):
            let there = Self.folder + "/" + name
            post([(here, there)], .picture, to: login) { try? FileManager.default.removeItem(at: here) }
            return .text(there + " ")
        }
    }

    private func paste(_ files: [URL], to place: Terminals.Place) -> Paste {
        switch place {
        case .thisMac:
            // A line break in a name could run what you were typing.
            guard !files.contains(where: { $0.path.unicodeScalars.contains { $0.properties.generalCategory == .control } }) else { return .asItIs }
            return .text(files.map { Terminals.quoted($0.path) + " " }.joined())
        case let .machine(login):
            if let why = Self.objection(to: files) {
                news(.refused(why))
                return .nothing
            }
            let parcels = files.map { (file: $0, path: Self.folder + "/" + Self.name(for: $0.lastPathComponent)) }
            post(parcels, files.count == 1 ? .file(files[0].lastPathComponent) : .files(files.count), to: login)
            return .text(parcels.map { $0.path + " " }.joined())
        }
    }

    /// One after the other. The first that doesn't get there stops the rest.
    private func post(_ parcels: [(file: URL, path: String)], _ what: Parcel, to login: Terminals.Login, afterwards: @escaping @Sendable () -> Void = {}) {
        news(.sending(what, to: login.name))
        Task { [send, weak self] in
            var trouble: String?
            for parcel in parcels where trouble == nil { trouble = await send(parcel.file, parcel.path, login) }
            afterwards()
            self?.news(trouble.map { .failed(what, to: login.name, why: $0) } ?? .sent(what, to: login.name))
        }
    }

    /// Why these files can't be sent, if they can't.
    private static func objection(to files: [URL]) -> String? {
        guard files.count <= mostFiles else { return "\(mostFiles) files at a time is the most" }
        var bytes = 0
        for file in files {
            let name = short(file.lastPathComponent)
            guard let about = try? file.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey]) else { return "\(name) isn't there any more" }
            if about.isDirectory == true { return "\(name) is a folder" }
            bytes += about.fileSize ?? 0
            if bytes > most { return files.count == 1 ? "\(name) is over \(most / 1_000_000) MB" : "together they are over \(most / 1_000_000) MB" }
        }
        return nil
    }

    /// Can't be guessed.
    private nonisolated static func mark() -> String { UUID().uuidString.prefix(8).lowercased() }

    /// What a file is called on another machine. It ends in the file's own name, so that an agent can
    /// tell what it is, but in letters that mean nothing to a shell.
    nonisolated static func name(for file: String) -> String {
        let latin = file.applyingTransform(StringTransform("Any-Latin; Latin-ASCII"), reverse: false) ?? file
        let plain = latin.split { !($0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0))) }.joined(separator: "_")
        let ending = (plain as NSString).pathExtension.prefix(12), stem = (plain as NSString).deletingPathExtension.prefix(60)
        let name = "\(prefix)\(mark())-\(stem.isEmpty ? "file" : stem)"
        return ending.isEmpty ? name : "\(name).\(ending)"
    }

    /// A long name for a note on the screen.
    nonisolated static func short(_ name: String) -> String { name.count > 40 ? name.prefix(24) + "…" + name.suffix(15) : name }

    /// The picture in a form that agents read: a copied TIFF becomes a PNG.
    private static func file(_ clip: Clip) -> (Data, String)? {
        guard let item = clip.items.first else { return nil }
        if let png = item["public.png"] { return (png, "png") }
        if let jpeg = item["public.jpeg"] { return (jpeg, "jpg") }
        return item["public.tiff"].flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:]).map { ($0, "png") }
    }

    /// Only ever a new file, that only you can read.
    private static func write(_ data: Data, to file: URL) -> Bool {
        let handle = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard handle >= 0 else { return false }
        let out = FileHandle(fileDescriptor: handle, closeOnDealloc: true)
        do { try out.write(contentsOf: data) } catch {
            try? FileManager.default.removeItem(at: file)
            return false
        }
        return true
    }

    func forget(_ file: URL, after wait: TimeInterval? = nil) {
        DispatchQueue.global().asyncAfter(wallDeadline: .now() + (wait ?? kept)) { try? FileManager.default.removeItem(at: file) }
    }

    /// Takes away this app's own files from before, and no others: ones left when it was quit.
    /// `forgetting`: the younger ones go too once their day is over, for quitting stopped their timers.
    func tidy(now: Date = Date(), forgetting: Bool = false) {
        let files = (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where Self.isOurs(file.lastPathComponent) {
            guard let made = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { continue }
            let left = kept - now.timeIntervalSince(made)
            if left < 0 { try? FileManager.default.removeItem(at: file) } else if forgetting { forget(file, after: left) }
        }
    }

    nonisolated static func isOurs(_ name: String) -> Bool {
        name.wholeMatch(of: #/keyboard-companion-[0-9a-f]{8}(\.(png|jpg)|-[A-Za-z0-9._-]+)/#) != nil
    }

    // MARK: The window in front

    private static var frontTerminal: NSRunningApplication? {
        guard let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier, Terminals.apps.contains(id) else { return nil }
        return app
    }

    static func frontPlace() -> Terminals.Place? { frontTerminal.flatMap { place(of: $0.processIdentifier) } }

    static func place(of app: Int32) -> Terminals.Place? {
        Terminals.place(app: app, front: windows(of: app, .optionOnScreenOnly).first, windows: windows(of: app, .optionAll))
    }

    /// An app's windows, those on screen from front to back. The list gives their sizes and order to any
    /// app; their titles and contents would need a permission, and aren't asked for.
    static func windows(of app: Int32, _ which: CGWindowListOption) -> [Terminals.Window] {
        let screens = NSScreen.screens.compactMap { screen in
            (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID).map { (CGDisplayBounds($0), screen.backingScaleFactor) }
        }
        let all = CGWindowListCopyWindowInfo([which, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return all.compactMap { window in
            guard window[kCGWindowOwnerPID as String] as? Int32 == app, window[kCGWindowLayer as String] as? Int == 0,
                  let number = window[kCGWindowNumber as String] as? Int,
                  let bounds = (window[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }),
                  bounds.width > 60, bounds.height > 60 else { return nil }
            let screen = screens.first { $0.0.contains(CGPoint(x: bounds.midX, y: bounds.midY)) } ?? screens.first
            return Terminals.Window(number: number, width: bounds.width, height: bounds.height, scale: screen.map { Double($0.1) } ?? 2)
        }
    }

    // MARK: To another machine

    /// ssh, as it is set up on this Mac, with the options the terminal's own connection was given. It
    /// never stops to ask for a password. The file gets its name only once it is whole, `bytes` long,
    /// and those of the day before go. The slash after the folder is for a Mac, where /tmp is a link.
    nonisolated static func command(for path: String, bytes: Int, at login: Terminals.Login) -> [String] {
        let half = path + ".part", folder = (path as NSString).deletingLastPathComponent
        let names = [".png", ".jpg", ".png.part", ".jpg.part", "-*"].map { "-name \"\(prefix)\(String(repeating: "[0-9a-f]", count: 8))\($0)\"" }.joined(separator: " -o ")
        let script = "umask 077; set -C; { cat > \(half) && test $(wc -c < \(half)) -eq \(bytes) && mv \(half) \(path); } || { rm -f \(half); exit 1; }; find \(folder)/ -maxdepth 1 -type f -user \"$(id -un)\" -mmin +\(Int(kept / 60)) \\( \(names) \\) -delete 2>/dev/null; test -f \(path)"
        return quiet + ["-o", "ClearAllForwardings=yes"] + login.options + ["--", login.host, "exec sh -c '\(script)'"]
    }

    /// Of an option given twice ssh takes the first: "-o RemoteCommand=tmux" would leave no room for our command.
    nonisolated static let quiet = ["-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=3",
                                    "-o", "RemoteCommand=none"]

    nonisolated static func process(_ program: String, _ arguments: [String]) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        // An app isn't given the shell's path; a ProxyCommand may need it.
        environment["PATH"] = (environment["PATH"] ?? "/usr/bin:/bin") + ":/opt/homebrew/bin:/usr/local/bin"
        process.environment = environment
        return process
    }

    nonisolated static func overSSH(_ file: URL, to path: String, at login: Terminals.Login) async -> String? {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: run(file, to: path, at: login)) }
        }
    }

    private nonisolated static func run(_ file: URL, to path: String, at login: Terminals.Login) -> String? {
        let ssh = process("/usr/bin/ssh", command(for: path, bytes: (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0, at: login))
        let said = Pipe()
        do {
            ssh.standardInput = try FileHandle(forReadingFrom: file)
            ssh.standardOutput = FileHandle.nullDevice
            ssh.standardError = said
            try ssh.run()
        } catch { return error.localizedDescription }
        let words = String(decoding: said.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        ssh.waitUntilExit()
        guard ssh.terminationStatus != 0 else { return nil }
        return reason(words)
    }

    /// ssh's complaint in a few words, for a note on the screen.
    nonisolated static func reason(_ words: String) -> String {
        for (part, plain) in [("Permission denied", "it wants a password"), ("Host key verification failed", "its host key isn't known on this Mac"),
                              ("Could not resolve", "no machine by that name"), ("timed out", "no answer"), ("Connection refused", "it takes no ssh connections"),
                              ("No space left", "its disk is full")] where words.contains(part) { return plain }
        let last = words.split(whereSeparator: \.isNewline).last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return last.isEmpty ? "ssh gave up" : String(last.prefix(60))
    }
}

extension Pictures.News {
    /// For the screen. It names the machine, in case that is not the one you meant.
    var text: String {
        switch self {
        case let .sending(.picture, machine): "Sending the picture to \(machine)"
        case let .sending(.file(name), machine): "Sending \(Pictures.short(name)) to \(machine)"
        case let .sending(.files(count), machine): "Sending \(count) files to \(machine)"
        case let .sent(.picture, machine): "The picture is on \(machine)"
        case let .sent(.file(name), machine): "\(Pictures.short(name)) is on \(machine)"
        case let .sent(.files(count), machine): "\(count) files are on \(machine)"
        case let .failed(.picture, machine, why): "The picture didn't reach \(machine): \(why)"
        case let .failed(.file(name), machine, why): "\(Pictures.short(name)) didn't reach \(machine): \(why)"
        case let .failed(.files(count), machine, why): "The \(count) files didn't all reach \(machine): \(why)"
        case let .refused(why): "Nothing was sent: \(why)"
        case let .opening(name, machine): "Opening \(name) from \(machine)"
        case let .opened(name, machine): "Opened \(name) from \(machine)"
        case let .notOpened(name, machine?, why): "\(name) on \(machine) didn't open: \(why)"
        case let .notOpened(name, nil, why): "\(name) didn't open: \(why)"
        }
    }
}

/// The switch for it, on the Clipboard page.
struct PicturesCard: View {
    @ObservedObject var pictures: Pictures
    let hold: String
    /// It works from the clipboard history, so not without it.
    let isOn: Bool
    @State private var showsLines = false

    var body: some View {
        Card(title: "Pictures and files in a terminal") {
            Toggle("Paste pictures and files into terminals", isOn: Binding(get: { pictures.isOn && isOn }, set: { pictures.setOn($0) }))
                .labelsHidden().toggleStyle(.switch).controlSize(.small).disabled(!isOn)
        } content: {
            Text("A terminal only takes text, so there \(hold) pastes a path: of the file you copied, or of a new one with the picture. When the window is connected to another machine with ssh or mosh, the file is sent there.\n\nThese new files aren't encrypted, but only you can read them. They are deleted after a day, or on another machine the next time you send one there.\n\nThe other way round, Cmd + O in Alacritty opens a path or localhost address from the screen, whichever machine it is on. Alacritty needs a few lines for that.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("Lines for Alacritty") { showsLines = true }
                .controlSize(.small)
                .popover(isPresented: $showsLines, arrowEdge: .leading) { AlacrittyLines() }
        }
    }
}

/// What to add to Alacritty's settings; the app doesn't touch them itself.
struct AlacrittyLines: View {
    @State private var isCopied = false
    private let lines = Alacritty.lines(program: Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main.executablePath ?? "" : "/Applications/Keyboard Companion.app/Contents/MacOS/KeyboardCompanion")

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add these to the end of ~/.config/alacritty/alacritty.toml. Then Cmd + O puts a letter on every path and address on the screen, and tapping the letter opens it here. The last two make the Nav layer's word keys work in a shell.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            Text(lines).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(lines, forType: .string)
                isCopied = true
            } label: {
                // The longer of the two sets the width, so the button stays as it is.
                ZStack {
                    Text("Copied").opacity(isCopied ? 1 : 0)
                    Text("Copy").opacity(isCopied ? 0 : 1)
                }
            }
        }
        .padding(16)
        .frame(width: 560)
    }
}

/// The Mac's shortcut that Enter + G presses. It can be changed in System Settings, and then Enter + G
/// would do nothing.
enum ScreenshotShortcut {
    /// "Copy picture of selected area to the clipboard", in the numbers macOS uses: which shortcut it
    /// is, the 4 key, and Control, Shift and Command.
    private static let id = "31", key = 21, modifiers = 0x160000

    static var isSet: Bool {
        CFPreferencesAppSynchronize("com.apple.symbolichotkeys" as CFString)
        return isSet(in: CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, "com.apple.symbolichotkeys" as CFString) as? [String: Any])
    }

    /// Shortcuts that were never touched aren't listed.
    static func isSet(in shortcuts: [String: Any]?) -> Bool {
        guard let entry = shortcuts?[id] as? [String: Any] else { return true }
        guard (entry["enabled"] as? NSNumber)?.boolValue ?? true else { return false }
        guard let numbers = (entry["value"] as? [String: Any])?["parameters"] as? [NSNumber], numbers.count == 3 else { return true }
        return numbers[1].intValue == key && numbers[2].intValue == modifiers
    }

    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") { NSWorkspace.shared.open(url) }
    }
}
