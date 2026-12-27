import AppKit
import CompanionCore

/// The window in front, on the clipboard: what a second tap of G does while Enter is held. The Mac has
/// no shortcut for that, so the keyboard presses ⌃⌥⇧⌘4 and this app answers to it.
@MainActor
final class WindowShot {
    struct Front: Equatable {
        var window: Int
        var app: String
    }
    enum News: Equatable { case taken(String), noWindow, notAllowed, failed }
    var news: (News) -> Void = { _ in }

    /// What the tests put their own in for: macOS asks about recording the screen, and that is up to you.
    var front: () -> Front? = { WindowShot.inFront() }
    var isAllowed: () -> Bool = { CGPreflightScreenCaptureAccess() }
    /// macOS asks once. After that it only says no.
    var ask: () -> Void = { CGRequestScreenCaptureAccess() }
    var take: @Sendable (_ window: Int) async -> Bool = { await WindowShot.toClipboard($0) }
    private var isTaking = false

    func shoot() {
        guard !isTaking else { return }
        guard isAllowed() else {
            ask()
            return news(.notAllowed)
        }
        guard let front = front() else { return news(.noWindow) }
        isTaking = true
        Task { [take, weak self] in
            let done = await take(front.window)
            self?.isTaking = false
            self?.news(done ? .taken(front.app) : .failed)
        }
    }

    private static func inFront() -> Front? {
        guard let app = NSWorkspace.shared.frontmostApplication, let window = Pictures.windows(of: app.processIdentifier, .optionOnScreenOnly).first else { return nil }
        return Front(window: window.number, app: app.localizedName ?? "front")
    }

    /// The Mac's own screenshot program, without the shadow around the window.
    private nonisolated static func toClipboard(_ window: Int) async -> Bool {
        await withCheckedContinuation { done in
            let program = Process()
            program.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            program.arguments = ["-c", "-o", "-l\(window)"]
            program.standardError = FileHandle.nullDevice
            program.terminationHandler = { done.resume(returning: $0.terminationStatus == 0) }
            do { try program.run() } catch {
                program.terminationHandler = nil
                done.resume(returning: false)
            }
        }
    }
}

extension WindowShot.News {
    var text: String {
        switch self {
        case let .taken(app): "The \(app) window is on the clipboard"
        case .noWindow: "There is no window in front"
        case .notAllowed: "macOS has to allow Screen Recording for Keyboard Companion first"
        case .failed: "The window couldn't be taken"
        }
    }
}
