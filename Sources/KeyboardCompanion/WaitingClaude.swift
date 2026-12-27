import AppKit
import CompanionCore
import SwiftUI

/// Counts the Claude conversations that wait for you, and opens the next one.
@MainActor
final class WaitingClaude: ObservableObject {
    @Published private(set) var count = 0
    /// None waits, or only the one you are looking at.
    enum News: Equatable { case none, onlyThisOne }
    var news: (News) -> Void = { _ in }

    /// The tests put in their own.
    var read: () -> [Waiting.Conversation]
    /// The conversation you looked at last, whether it waits or not.
    var lookedAt: () -> String?
    var isInFront: () -> Bool = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.anthropic.claudefordesktop" }
    var open: (URL) -> Void = { NSWorkspace.shared.open($0) }

    /// Claude writes down when you go to a conversation, not that you are still there when it finishes.
    private var seen: [String: Date] = [:]
    private var current: String?
    private var last: Waiting.Conversation?
    private var opened = Date.distantPast
    private var timer: Timer?

    init(files: Files = Files()) {
        read = files.list
        lookedAt = files.lookedAt
    }

    /// A look takes a few milliseconds.
    func watch(every seconds: Double = 5) {
        look()
        timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: true) { [weak self] _ in MainActor.assumeIsolated { _ = self?.look() } }
        timer?.tolerance = seconds / 4
    }

    @discardableResult
    func look() -> [Waiting.Conversation] {
        current = isInFront() ? lookedAt() : nil
        if let current { seen[current] = Date() }
        let all = read().filter { $0.asks || $0.since > seen[$0.id] ?? .distantPast }
        if count != all.count { count = all.count }
        return all
    }

    func openNext() {
        let all = look()
        guard !all.isEmpty else { return news(.none) }
        // The one in front of you is passed over. Claude writes down a moment later which one that is.
        let current = Date().timeIntervalSince(opened) < 3 ? last?.id : self.current
        let from = all.first { $0.id == current } ?? last
        guard let next = Waiting.next(in: all.filter { $0.id != current }, after: from), let link = next.link else { return news(.onlyThisOne) }
        last = next
        opened = Date()
        open(link)
    }

    /// Where Claude keeps them. Only read, never written to.
    final class Files {
        private let running: URL, kept: URL
        private var places: [String: URL] = [:]
        private var looks: [URL: (written: Date, looked: Double?)] = [:]

        init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
            running = home.appendingPathComponent(".claude/sessions")
            kept = home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
        }

        func list() -> [Waiting.Conversation] {
            let now = Self.inside(running).filter { $0.pathExtension == "json" }.compactMap { try? Data(contentsOf: $0) }
            return now.isEmpty ? [] : Waiting.list(running: now, kept: about, alive: { kill($0, 0) == 0 })
        }

        func lookedAt() -> String? {
            // There can be hundreds: only those written since the last time are read again.
            var now: [URL: (written: Date, looked: Double?)] = [:]
            for file in Self.inside(kept).flatMap(Self.inside).flatMap(Self.inside) where file.pathExtension == "json" {
                guard let written = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date else { continue }
                now[file] = looks[file].flatMap { $0.written == written ? $0 : nil } ?? (written, (try? Data(contentsOf: file)).flatMap(Waiting.looked))
            }
            looks = now
            return now.max { ($0.value.looked ?? 0) < ($1.value.looked ?? 0) }?.key.deletingPathExtension().lastPathComponent
        }

        private func about(_ id: String) -> Data? {
            if let place = places[id], let data = try? Data(contentsOf: place) { return data }
            // In a folder for the account, in one for the organisation.
            places[id] = Self.inside(kept).flatMap(Self.inside).map { $0.appendingPathComponent(id + ".json") }.first { FileManager.default.fileExists(atPath: $0.path) }
            return places[id].flatMap { try? Data(contentsOf: $0) }
        }

        private static func inside(_ folder: URL) -> [URL] {
            (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        }
    }
}

extension WaitingClaude.News {
    var text: String {
        switch self {
        case .none: "No Claude conversation is waiting for you"
        case .onlyThisOne: "Only this one is waiting for you"
        }
    }
}

/// The keyboard in the menu bar, with how many conversations wait. The number has a place of its own that
/// is kept free, so what is next to it in the menu bar never moves.
enum MenuIcon {
    static func image(isReady: Bool, waiting: Int) -> NSImage {
        let size = NSSize(width: 30, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            let symbol = NSImage(systemSymbolName: isReady ? "keyboard.fill" : "keyboard", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
            if let symbol { symbol.draw(at: NSPoint(x: 0, y: (size.height - symbol.size.height) / 2), from: .zero, operation: .sourceOver, fraction: 1) }
            guard waiting > 0 else { return true }
            let text = NSAttributedString(string: waiting > 9 ? "+" : String(waiting), attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold), .foregroundColor: NSColor.black])
            text.draw(at: NSPoint(x: size.width - text.size().width, y: (size.height - text.size().height) / 2))
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = waiting > 0 ? "Keyboard Companion, \(waiting) Claude waiting" : "Keyboard Companion"
        return image
    }
}
