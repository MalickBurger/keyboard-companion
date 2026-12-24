import AppKit
import CompanionCore

/// Says what the terminal windows on this Mac are connected to, and sends a picture to a machine the
/// way Enter + V in a terminal does. It leaves the picture there, and prints its path.
@MainActor
enum PictureTest {
    static func run(host: String, file: URL) {
        for app in NSWorkspace.shared.runningApplications where Terminals.apps.contains(app.bundleIdentifier ?? "") {
            print("  \(app.localizedName ?? "?"): \(Pictures.place(of: app.processIdentifier).map { "\($0)" } ?? "no telling")")
        }
        final class Result: @unchecked Sendable { var done = false; var trouble: String? }
        let result = Result(), began = Date()
        let path = "\(Pictures.folder)/\(Pictures.prefix)\(UUID().uuidString.prefix(8).lowercased()).png"
        Task.detached {
            result.trouble = await Pictures.overSSH(file, to: path, at: Terminals.Login(host: host))
            result.done = true
        }
        while !result.done { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        print("  \(result.trouble.map { "FAIL  \($0)" } ?? "PASS  sent to \(path)") after \(String(format: "%.1f", Date().timeIntervalSince(began))) s")
        if result.trouble != nil { exit(1) }
    }
}
