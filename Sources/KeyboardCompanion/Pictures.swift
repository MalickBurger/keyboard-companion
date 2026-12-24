import AppKit
import CompanionCore
import SwiftUI

/// Gets a copied picture into a terminal, which only takes text: the picture becomes a file, on this
/// Mac or on the machine the terminal is connected to, and its path is what gets pasted.
@MainActor
final class Pictures: ObservableObject {
    @Published private(set) var isOn: Bool
    /// A picture is on its way to this machine, has arrived there, or didn't make it.
    enum News: Equatable { case sending(String), sent(String), failed(String, why: String) }
    var news: (News) -> Void = { _ in }
    /// Switched on or off.
    var changed: () -> Void = {}

    /// Whether the app in front is a terminal, and what its window shows; the tests put in their own.
    var terminalInFront: () -> Bool = { Pictures.frontTerminal != nil }
    var place: () -> Terminals.Place? = { Pictures.frontPlace() }
    /// Sends a file to a machine: nil once it is there, else what went wrong.
    var send: @Sendable (_ file: URL, _ path: String, _ login: Terminals.Login) async -> String? = { await Pictures.overSSH($0, to: $1, at: $2) }

    /// How long the files stay.
    nonisolated static let kept: TimeInterval = 24 * 60 * 60
    /// Short, and the same on every machine. The names can't be guessed, and nobody else can read the files.
    nonisolated static let folder = "/tmp"
    nonisolated static let prefix = "keyboard-companion-"
    private let folder: String
    private let demo: Bool

    init(folder: String = Pictures.folder, on: Bool? = nil, demo: Bool = false) {
        self.folder = folder
        self.demo = demo
        isOn = on ?? (UserDefaults.standard.object(forKey: "picturesAsPaths") as? Bool ?? true)
        if !demo { tidy() }
    }

    func setOn(_ on: Bool) {
        if !demo { UserDefaults.standard.set(on, forKey: "picturesAsPaths") }
        isOn = on
        changed()
    }

    /// The text to paste for this picture into the window in front; nil if it can be pasted as it is.
    /// It is there at once: another machine gets the picture in the seconds after, while you type.
    func text(for clip: Clip) -> String? {
        guard isOn, clip.kind == .image, terminalInFront(), let place = place(), let (data, ending) = Self.file(clip) else { return nil }
        let name = Self.prefix + UUID().uuidString.prefix(8).lowercased() + "." + ending
        let here = URL(fileURLWithPath: folder).appendingPathComponent(name)
        // The space keeps what you type next apart from the path.
        switch place {
        case .thisMac:
            guard Self.write(data, to: here) else { return nil }
            tidy()
            forget(here, after: Self.kept)
            return here.path + " "
        case let .machine(login):
            guard Self.write(data, to: here) else { return nil }
            let there = Self.folder + "/" + name
            news(.sending(login.name))
            Task { [send, weak self] in
                let trouble = await send(here, there, login)
                try? FileManager.default.removeItem(at: here)
                self?.news(trouble.map { .failed(login.name, why: $0) } ?? .sent(login.name))
            }
            return there + " "
        }
    }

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

    private func forget(_ file: URL, after wait: TimeInterval) {
        DispatchQueue.global().asyncAfter(wallDeadline: .now() + wait) { try? FileManager.default.removeItem(at: file) }
    }

    /// Takes away this app's own files from before, and no others: ones left when it was quit.
    func tidy(now: Date = Date()) {
        let files = (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where Self.isOurs(file.lastPathComponent) {
            guard let made = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, now.timeIntervalSince(made) > Self.kept else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    nonisolated static func isOurs(_ name: String) -> Bool {
        name.wholeMatch(of: #/keyboard-companion-[0-9a-f]{8}\.(png|jpg)/#) != nil
    }

    // MARK: The window in front

    private static var frontTerminal: NSRunningApplication? {
        guard let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier, Terminals.apps.contains(id) else { return nil }
        return app
    }

    private static func frontPlace() -> Terminals.Place? { frontTerminal.flatMap { place(of: $0.processIdentifier) } }

    /// The list of windows gives their sizes and order to any app; their titles and contents would
    /// need a permission, and aren't asked for.
    static func place(of app: Int32) -> Terminals.Place? {
        let screens = NSScreen.screens.compactMap { screen in
            (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID).map { (CGDisplayBounds($0), screen.backingScaleFactor) }
        }
        func windows(_ which: CGWindowListOption) -> [Terminals.Window] {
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
        return Terminals.place(app: app, front: windows(.optionOnScreenOnly).first, windows: windows(.optionAll))
    }

    // MARK: To another machine

    /// ssh, as it is set up on this Mac, with the options the terminal's own connection was given. It
    /// never stops to ask for a password. The file gets its name only once it is whole, and pictures
    /// of the day before go.
    nonisolated static func command(for path: String, at login: Terminals.Login) -> [String] {
        let half = path + ".part"
        let script = "umask 077; set -C; cat > \(half) && mv \(half) \(path) && find \(folder) -maxdepth 1 -type f -user \"$(id -un)\" -mmin +\(Int(kept / 60)) \\( -name \"\(prefix)????????.png\" -o -name \"\(prefix)????????.jpg\" \\) -delete 2>/dev/null; test -s \(path)"
        return login.options + ["-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=3",
                                "-o", "ClearAllForwardings=yes", "-o", "RemoteCommand=none", "--", login.host, "exec sh -c '\(script)'"]
    }

    nonisolated static func overSSH(_ file: URL, to path: String, at login: Terminals.Login) async -> String? {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: run(file, to: path, at: login)) }
        }
    }

    private nonisolated static func run(_ file: URL, to path: String, at login: Terminals.Login) -> String? {
        let ssh = Process()
        ssh.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        ssh.arguments = command(for: path, at: login)
        var environment = ProcessInfo.processInfo.environment
        // An app isn't given the shell's path; a ProxyCommand may need it.
        environment["PATH"] = (environment["PATH"] ?? "/usr/bin:/bin") + ":/opt/homebrew/bin:/usr/local/bin"
        ssh.environment = environment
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

/// The switch for it, on the Clipboard page.
struct PicturesCard: View {
    @ObservedObject var pictures: Pictures
    let hold: String
    /// It works from the clipboard history, so not without it.
    let isOn: Bool

    var body: some View {
        Card(title: "Pictures in a terminal") {
            Toggle("Paste pictures into terminals", isOn: Binding(get: { pictures.isOn && isOn }, set: { pictures.setOn($0) }))
                .labelsHidden().toggleStyle(.switch).controlSize(.small).disabled(!isOn)
        } content: {
            Text("A terminal only takes text, so there \(hold) pastes the path of a file with the picture. When the window is connected to another machine with ssh or mosh, the picture is sent there.\n\nThese files aren't encrypted, but only you can read them. They are deleted after a day, or on another machine the next time you paste a picture there.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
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
