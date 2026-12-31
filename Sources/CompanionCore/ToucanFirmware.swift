import CryptoKit
import Foundation

/// Gets the Toucan2's firmware and knows what it was built from. GitHub builds it (.github/workflows/toucan2.yml), and
/// where there is a Docker for it, so does toucan2/build.py, in the same way and from files that aren't pushed yet. The
/// keyboard has two halves with a file each. Only the left one, which has the keymap, needs every update; the right one
/// passes its keys on.
public enum ToucanFirmware {
    /// What the bootloader of the board in both halves, a Seeed XIAO nRF52840, says about itself. Its disk is called
    /// XIAO-BOOT or XIAO-SENSE.
    public static let drive = FlashDrive(name: "XIAO", says: "Seeed XIAO nRF52840")
    public static let page = URL(string: "https://github.com/MalickBurger/keyboards/actions/workflows/toucan2.yml")!
    static let workflow = "toucan2.yml", branch = "main"

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case noFolder, noGH, github(String), neverBuilt, buildFailed, stillBuilding, expired, noFile, notPushed, noCable
        case didNotBuild(String), changed, unreachable(String)

        public var description: String {
            switch self {
            case .noFolder: "The folder doesn't have the Toucan2's keymap."
            case .noGH: "GitHub's gh tool wasn't found (looked in /opt/homebrew/bin, /usr/local/bin and ~/.local/bin). Without it, get the two files with Open GitHub below and copy each onto its half."
            case let .github(why): "GitHub didn't answer as expected:\n\(why)"
            case .neverBuilt: "GitHub hasn't built the Toucan2's firmware yet. It does when you push the main branch."
            case .buildFailed: "The firmware didn't build on GitHub. Open GitHub below says why."
            case .stillBuilding: "GitHub is still building the firmware. Try again in a few minutes."
            case .expired: "GitHub has deleted this firmware, as it does after a while. Choose Open GitHub below, open the newest run and choose Re-run all jobs. Then update again."
            case .noFile: "What GitHub built has no firmware in it."
            case .notPushed: "GitHub's newest firmware isn't of what is in your folder. Commit and push the main branch, then update again."
            case let .didNotBuild(why): "The firmware didn't build, or didn't pass its tests:\n\(why)"
            case .changed: "The files in your folder changed while the firmware was built. Update again."
            case let .unreachable(builder): "Docker on \(builder) didn't answer, and GitHub's newest firmware isn't of what is in your folder. Update again when it's back, or commit and push the main branch first."
            case .noCable: "The Toucan2 is on Bluetooth. Plug the cable into its left half, then update again."
            }
        }
    }

    /// The Toucan2's folder, next to the Piantor's in the repository; nil if it isn't there.
    public static func folder(userspace: String) -> URL? {
        let folder = URL(fileURLWithPath: userspace).deletingLastPathComponent().appendingPathComponent("toucan2")
        return FileManager.default.fileExists(atPath: folder.appendingPathComponent(keymap).path) ? folder : nil
    }

    static let keymap = "config/toucan.keymap"
    public static let timing = "config/timing.h"

    /// Every file the firmware is built from, by its path in the folder, in the order of its build (module/CMakeLists.txt).
    public static func sources(_ folder: URL) -> [String] {
        ["config", "module"].flatMap { part in
            ((try? FileManager.default.subpathsOfDirectory(atPath: folder.appendingPathComponent(part).path)) ?? []).map { "\(part)/\($0)" }
        }.filter { path in
            var isFolder: ObjCBool = false
            return !path.split(separator: "/").contains { $0.hasPrefix(".") }
                && FileManager.default.fileExists(atPath: folder.appendingPathComponent(path).path, isDirectory: &isFolder) && !isFolder.boolValue
        }.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    }

    /// The number a firmware built from this folder reports about itself. Nil if a file can't be read.
    public static func fingerprint(_ folder: URL) -> UInt32? { fingerprint(folder, of: sources(folder)) }

    /// The same for what the right half is built from: ZMK, the keyboard's own parts, the settings, and its battery and cable.
    public static func rightHalf(_ folder: URL) -> UInt32? { fingerprint(folder, of: rightHalfFiles) }

    /// What the right half is built from, but for the keymap, which only the left one uses. The build has the same list
    /// (RIGHT_HALF_FILES in module/CMakeLists.txt).
    public static let rightHalfFiles = ["config/toucan.conf", "config/toucan_right.conf", "config/west.yml", "module/src/battery_curve.c", "module/src/cable.c",
                                        "module/src/cable.h", "module/src/fingers.c", "module/src/fingers.h", "module/src/from_right.h", "module/src/tell_left.c",
                                        "module/src/touch_map.c", "module/src/touch_map.h", "module/src/tps43.patch", "module/src/trackpad_settings.h", "module/src/trackpad_try.c", "module/trackpad.overlay"]

    /// Whether the right half needs new firmware too. `says` is what it says it has, 0 if that isn't known: then it goes by
    /// what this Mac last put on it.
    public static func rightNeedsIt(_ wanted: UInt32?, says: UInt32, put: Int) -> Bool {
        guard let wanted else { return true }
        return says != 0 ? says != wanted : put != Int(wanted)
    }

    private static func fingerprint(_ folder: URL, of files: [String]) -> UInt32? {
        guard !files.isEmpty else { return nil }
        var lines = ""
        for file in files {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(file)) else { return nil }
            lines += "\(file) \(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())\n"
        }
        return SHA256.hash(data: Data(lines.utf8)).prefix(4).reduce(0) { $0 << 8 | UInt32($1) }
    }

    public static var ghPath: String? {
        ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/gh").path]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static let script = "build.py"

    /// The Docker that builds the firmware for this folder, as this Mac's git settings name it (git config keyboards.docker);
    /// nil where only GitHub does.
    public static func builder(_ folder: URL) async -> String? {
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent(script).path) else { return nil }
        let (status, output) = await Firmware.run("/usr/bin/git", ["config", "keyboards.docker"], in: folder) { _ in }
        let name = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return status == 0 && !name.isEmpty ? name : nil
    }

    /// Gets both halves' firmware of exactly what is in this folder: built with Docker where that is set up, and from
    /// GitHub where it isn't, or can't be reached.
    public static func get(_ folder: URL, builder: String?, gh: String? = ghPath, tries: Int = 120, every seconds: Double = 10,
                           log: @escaping @Sendable (String) -> Void = { _ in }) async throws -> (left: URL, right: URL) {
        guard let builder else { return try await fetch(folder, gh: gh, tries: tries, every: seconds, log: log) }
        if let built = try await build(folder, log: log) { return built }
        do {
            return try await fetch(folder, gh: gh, tries: tries, every: seconds, log: log)
        } catch Failure.notPushed {
            throw Failure.unreachable(builder)
        }
    }

    /// Builds and tests it with Docker; nil if there is none to reach.
    private static func build(_ folder: URL, log: @escaping @Sendable (String) -> Void) async throws -> (left: URL, right: URL)? {
        guard let wanted = fingerprint(folder) else { throw Failure.noFolder }
        let place = emptyPlace()
        log("Building it, which takes about 10 seconds")
        let (status, output) = await Firmware.run("/usr/bin/env", ["python3", folder.appendingPathComponent(script).path, "--to", place.path, "left", "right", "test"], in: folder, log: log)
        try Task.checkCancellation()
        if status == 3 { return nil }
        guard status == 0 else { throw Failure.didNotBuild(whatFailed(output)) }
        return try halves(in: place, of: wanted, otherwise: .changed)
    }

    /// The first errors, which the script shows below the part that failed; or else how it ended.
    static func whatFailed(_ output: String) -> String {
        let lines = output.split(separator: "\n").map(String.init)
        guard let first = lines.firstIndex(where: { $0.hasPrefix("FAILED") }) else { return tail(output) }
        return lines[first...].prefix(8).map { $0.hasPrefix("    ") ? String($0.dropFirst(4)) : $0 }.joined(separator: "\n")
    }

    private struct Run: Decodable {
        let databaseId: Int
        let status: String
        let conclusion: String?
    }

    /// Gets both halves' firmware into a folder of their own, waiting for GitHub if it is still at it. Fails unless
    /// they were built from exactly what is in this folder.
    public static func fetch(_ folder: URL, gh: String? = ghPath, tries: Int = 120, every seconds: Double = 10,
                             log: @escaping @Sendable (String) -> Void = { _ in }) async throws -> (left: URL, right: URL) {
        guard let gh else { throw Failure.noGH }
        guard let wanted = fingerprint(folder) else { throw Failure.noFolder }
        var built: Run?
        for _ in 0..<tries where built == nil {
            log("Asking GitHub for the newest build")
            let (status, output) = await Firmware.run(gh, ["run", "list", "--workflow", workflow, "--branch", branch, "--limit", "1", "--json", "databaseId,status,conclusion"],
                                                      in: folder) { _ in }
            try Task.checkCancellation()
            guard status == 0, let from = output.firstIndex(of: "["), let to = output.lastIndex(of: "]"),
                  let runs = try? JSONDecoder().decode([Run].self, from: Data(output[from...to].utf8)) else { throw Failure.github(tail(output)) }
            guard let run = runs.first else { throw Failure.neverBuilt }
            if run.status == "completed" {
                built = run
            } else {
                log("GitHub is still building it, which takes about 3 minutes")
                try await Task.sleep(for: .seconds(seconds))
            }
        }
        guard let built else { throw Failure.stillBuilding }
        guard built.conclusion == "success" else { throw Failure.buildFailed }

        log("Getting the firmware")
        let place = emptyPlace()
        let names = ["toucan2_left", "toucan2_right"]
        let (status, output) = await Firmware.run(gh, ["run", "download", String(built.databaseId), "--dir", place.path] + names.flatMap { ["--name", $0] }, in: folder, log: log)
        try Task.checkCancellation()
        guard status == 0 else { throw output.contains("no valid artifacts found") ? Failure.expired : .github(tail(output)) }
        return try halves(in: place, of: wanted, otherwise: .notPushed)
    }

    /// Where the firmware goes until it is on the keyboard. Takes away the last one.
    private static func emptyPlace() -> URL {
        let place = FileManager.default.temporaryDirectory.appendingPathComponent("toucan2-firmware")
        try? FileManager.default.removeItem(at: place)
        return place
    }

    /// Both halves' files, if they were built from what has this fingerprint.
    private static func halves(in place: URL, of wanted: UInt32, otherwise: Failure) throws -> (left: URL, right: URL) {
        let found = ((try? FileManager.default.subpathsOfDirectory(atPath: place.path)) ?? []).map(place.appendingPathComponent)
        let file = { (name: String) in found.first { $0.lastPathComponent == name } }
        guard let left = file("toucan2_left.uf2"), let right = file("toucan2_right.uf2"),
              let from = file("fingerprint.txt").flatMap({ try? String(contentsOf: $0, encoding: .utf8) }) else { throw Failure.noFile }
        guard UInt32(from.trimmingCharacters(in: .whitespacesAndNewlines), radix: 16) == wanted else { throw otherwise }
        return (left, right)
    }

    private static func tail(_ output: String) -> String { output.split(separator: "\n").suffix(6).joined(separator: "\n") }
}
