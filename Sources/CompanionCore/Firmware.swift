import CryptoKit
import Foundation

/// The disk that a board shows while it waits for new firmware.
public struct FlashDrive: Sendable {
    /// What its name in Finder begins with, and what the file on it says that it is.
    public let name: String
    let says: String
    let volumes: URL

    public init(name: String, says: String, volumes: URL = URL(fileURLWithPath: "/Volumes")) {
        self.name = name
        self.says = says
        self.volumes = volumes
    }

    /// Where it is; nil while there is none. Only disks of that name are looked at.
    public var url: URL? {
        ((try? FileManager.default.contentsOfDirectory(atPath: volumes.path)) ?? []).filter { $0.hasPrefix(name) }.map(volumes.appendingPathComponent).first {
            (try? String(contentsOf: $0.appendingPathComponent("INFO_UF2.TXT"), encoding: .utf8))?.contains(says) ?? false
        }
    }
    public var isMounted: Bool { url != nil }

    public func wait(seconds: Double) async throws {
        try await Firmware.waitUntil(seconds: seconds) { isMounted }
        if !isMounted { throw Firmware.Failure.driveNeverAppeared(name) }
    }

    /// Copies the firmware onto it; the board restarts with it once the copy ends.
    public func copy(_ firmware: URL) async throws {
        guard let url else { throw Firmware.Failure.driveNeverAppeared(name) }
        do {
            // Plain bytes only: no Finder metadata files on the keyboard's drive.
            try Data(contentsOf: firmware).write(to: url.appendingPathComponent(firmware.lastPathComponent))
        } catch {
            // The drive often vanishes as the last block lands, which can surface as an error.
            if isMounted { throw Firmware.Failure.copyFailed(error.localizedDescription) }
        }
        try await Firmware.waitUntil(seconds: 20) { !isMounted }
        if isMounted { throw Firmware.Failure.driveStayed }
    }
}

/// Builds the "daily" keymap's firmware with the qmk tool and copies it onto the keyboard's
/// flashing drive (the RP2040's "RPI-RP2" disk). The steps are separate so the app can show
/// each one and the command-line tool can try the build alone.
public enum Firmware {
    public static let keyboard = "beekeeb/piantor_pro"
    public static let keymap = "daily"
    public static let fileName = "beekeeb_piantor_pro_\(keymap).uf2"
    public static let drive = FlashDrive(name: "RPI-RP2", says: "RPI-RP2")

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case noQMK
        case buildFailed(String)
        case noFirmwareFile
        case otherDrive(String)
        case driveNeverAppeared(String)
        case copyFailed(String)
        case driveStayed

        public var description: String {
            switch self {
            case .noQMK: "The qmk tool wasn't found (looked in /opt/homebrew/bin, /usr/local/bin and ~/.local/bin)."
            case let .buildFailed(tail): "The firmware didn't build:\n\(tail)"
            case .noFirmwareFile: "The build finished but left no new \(fileName)."
            case let .otherDrive(name): "Another board's flashing drive (\(name)) is connected while the keyboard is running, and the firmware could end up on that board. Unplug it, then try again."
            case let .driveNeverAppeared(name): "The keyboard's flashing drive (\(name)) didn't appear."
            case let .copyFailed(why): "Copying onto the keyboard failed: \(why)"
            case .driveStayed: "The flashing drive is still there after copying; the keyboard may not have accepted the file."
            }
        }
    }

    /// The files the firmware is built from, in the order rules.mk reads them for its fingerprint.
    public static let sources = ["config.h", "rules.mk", "keymap.c", "companion.h", "companion.c", "notebook.h", "notebook.c", "timing.h"]

    /// The number a firmware built from this keymap folder reports about itself, so the app can
    /// tell whether the keyboard runs what is in the folder. Nil if a file is missing.
    public static func fingerprint(keymapFolder: URL) -> UInt32? {
        var hash = SHA256()
        for name in sources {
            guard let data = try? Data(contentsOf: keymapFolder.appendingPathComponent(name)) else { return nil }
            hash.update(data: data)
        }
        return hash.finalize().prefix(4).reduce(0) { $0 << 8 | UInt32($1) }
    }

    public static var qmkPath: String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["/opt/homebrew/bin/qmk", "/usr/local/bin/qmk", "\(home)/.local/bin/qmk"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Where the keymap is inside a QMK userspace folder.
    public static let keymapPath = "keyboards/\(keyboard)/keymaps/\(keymap)"

    /// The QMK userspace for a chosen folder: the folder itself, or `piantor` inside it or next to it,
    /// since the repository keeps one folder per keyboard and you may choose the Toucan2's.
    public static func userspace(at path: String) -> String {
        let has = { (folder: String) in FileManager.default.fileExists(atPath: "\(folder)/\(keymapPath)/keymap.c") }
        let beside = URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("piantor").path
        return [path, "\(path)/piantor", beside].first(where: has) ?? path
    }

    /// Runs `qmk compile` in the userspace folder; returns the firmware file it made.
    public static func build(userspace: URL, log: @escaping @Sendable (String) -> Void = { _ in }) async throws -> URL {
        guard let qmk = qmkPath else { throw Failure.noQMK }
        let started = Date()
        let compile = ["compile", "-kb", keyboard, "-km", keymap]
        var (status, output) = await run(qmk, compile, in: userspace, log: log)
        try Task.checkCancellation()
        // QMK's leftovers from the last build name the folder the keymap was in then. After that
        // folder moves they stop the build, so clear this keymap's and build once more.
        if status != 0, output.contains("No rule to make target"), let leftovers = await buildLeftovers(qmk: qmk, in: userspace) {
            try? FileManager.default.removeItem(at: leftovers)
            (status, output) = await run(qmk, compile, in: userspace, log: log)
            try Task.checkCancellation()
        }
        guard status == 0 else {
            throw Failure.buildFailed(output.split(separator: "\n").suffix(8).joined(separator: "\n"))
        }
        let file = userspace.appendingPathComponent(fileName)
        let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        guard modified >= started.addingTimeInterval(-2) else { throw Failure.noFirmwareFile }
        return file
    }

    /// The folder where QMK keeps this keymap's compiled parts between builds, if there is one.
    static func buildLeftovers(qmk: String, in userspace: URL) async -> URL? {
        let (status, output) = await run(qmk, ["env", "QMK_FIRMWARE"], in: userspace) { _ in }
        let home = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard status == 0, home.hasPrefix("/"), !home.contains("\n") else { return nil }
        let name = "obj_\(keyboard.replacingOccurrences(of: "/", with: "_"))_\(keymap)"
        let folder = URL(fileURLWithPath: home).appendingPathComponent(".build").appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: folder.path) ? folder : nil
    }

    static func waitUntil(seconds: Double, _ done: @escaping () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end {
            try await Task.sleep(for: .milliseconds(250))
        }
    }

    /// Runs a tool to its end; cancelling the task stops it, along with whatever it started.
    public static func run(_ tool: String, _ arguments: [String], in folder: URL, log: @escaping @Sendable (String) -> Void) async -> (Int32, String) {
        let running = RunningTool()
        return await withTaskCancellationHandler {
            await launch(tool, arguments, in: folder, as: running, log: log)
        } onCancel: {
            running.stop()
        }
    }

    private static func launch(_ tool: String, _ arguments: [String], in folder: URL, as running: RunningTool,
                               log: @escaping @Sendable (String) -> Void) async -> (Int32, String) {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            process.currentDirectoryURL = folder
            var environment = ProcessInfo.processInfo.environment
            // Apps started from Finder get a bare PATH; the build needs Homebrew's compilers.
            environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
            process.environment = environment
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            let collected = OutputBuffer()
            pipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                guard !data.isEmpty else { return }
                collected.append(data)
                for line in String(decoding: data, as: UTF8.self).split(separator: "\n") { log(String(line)) }
            }
            process.terminationHandler = { process in
                pipe.fileHandleForReading.readabilityHandler = nil
                let rest = pipe.fileHandleForReading.readDataToEndOfFile()
                collected.append(rest)
                continuation.resume(returning: (process.terminationStatus, collected.text))
            }
            do {
                try process.run()
                running.started(process)
            } catch {
                continuation.resume(returning: (-1, error.localizedDescription))
            }
        }
    }
}

/// Lets a cancelled task stop the tool it is waiting for.
private final class RunningTool: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var stopped = false

    func started(_ process: Process) {
        lock.lock(); defer { lock.unlock() }
        self.process = process
        if stopped { end(process) }
    }

    func stop() {
        lock.lock(); defer { lock.unlock() }
        stopped = true
        if let process { end(process) }
    }

    private func end(_ process: Process) {
        guard process.isRunning else { return }
        kill(-process.processIdentifier, SIGTERM)  // the compilers it started, when it leads a group
        process.terminate()
    }
}

private final class OutputBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    func append(_ data: Data) { lock.lock(); buffer += data; lock.unlock() }
    var text: String { lock.lock(); defer { lock.unlock() }; return String(decoding: buffer, as: UTF8.self) }
}
