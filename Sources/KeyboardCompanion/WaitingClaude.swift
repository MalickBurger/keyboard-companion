import AppKit
import CompanionCore
import SwiftUI

/// Counts the Claude conversations that wait for you, opens the next one, and after the last brings you back
/// to where you were.
@MainActor
final class WaitingClaude: ObservableObject {
    @Published private(set) var count = 0
    /// None waits, or only the one you are looking at; or that was the last, and you are back.
    enum News: Equatable { case none, onlyThisOne, back }
    var news: (News) -> Void = { _ in }

    /// The tests put in their own.
    var read: () -> [Waiting.Conversation]
    /// The conversation you looked at last, whether it waits or not.
    var lookedAt: () -> String?
    var isInFront: () -> Bool = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.anthropic.claudefordesktop" }
    var open: (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// The app in front, and how it is brought back there. One that you quit meanwhile isn't started again.
    var front: () -> URL? = { NSWorkspace.shared.frontmostApplication?.bundleURL }
    var bring: (URL) -> Bool = { app in
        guard NSWorkspace.shared.runningApplications.contains(where: { $0.bundleURL == app }) else { return false }
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
        return true
    }
    /// What Claude asks can be answered in a popup (ClaudeQuestions). `show` is false when there is nothing to
    /// show; `shown` is the conversation whose question is on the screen, which it takes off it.
    var show: (Waiting.Conversation) -> Bool = { _ in false }
    var shown: () -> Waiting.Conversation? = { nil }
    var looked: () -> Void = {}

    /// Claude writes down when you go to a conversation, not that you are still there when it finishes.
    private var seen: [String: Date] = [:]
    private var current: String?
    /// The one opened last, and when; which of those that wait had their turn in this round; and where you
    /// were before the first of them.
    private var last: String?
    private var opened = Date.distantPast
    private var had: [String: Date] = [:]
    private enum Place: Equatable { case app(URL), conversation(String) }
    private var from: Place?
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
        looked()
        return all
    }

    func openNext() {
        let all = look()
        // Claude writes down a moment later which one you are looking at.
        let current = Date().timeIntervalSince(opened) < 3 ? last : self.current
        // Anywhere else than where this brought you is where it brings you back to.
        let isThere = current != nil && current == last
        if !isThere { from = current.map(Place.conversation) ?? (isInFront() ? nil : front().map(Place.app)) }
        // Its question is on the screen, and you want to see the rest of it.
        if let asked = shown() { return go(to: asked) }
        // The one in front of you is passed over.
        let others = all.filter { $0.id != current }
        var left = others.filter { had[$0.id] != $0.since }
        if left.isEmpty {
            had = [:]
            if isThere, goBack(from: current) { return news(.back) }
            left = others
        }
        guard let next = left.first else { return news(all.isEmpty ? .none : .onlyThisOne) }
        if show(next) { had[next.id] = next.since } else { go(to: next) }
    }

    private func go(to conversation: Waiting.Conversation) {
        guard let link = conversation.link else { return }
        had[conversation.id] = conversation.since
        last = conversation.id
        opened = Date()
        open(link)
    }

    private func goBack(from current: String?) -> Bool {
        defer { (from, last) = (nil, nil) }
        switch from {
        case let .app(app): return bring(app)
        case let .conversation(id) where id != current:
            guard let link = Waiting.link(to: id) else { return false }
            open(link)
            return true
        default: return false
        }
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

        func states() -> [String: Waiting.State] {
            Waiting.states(running: Self.inside(running).filter { $0.pathExtension == "json" }.compactMap { try? Data(contentsOf: $0) })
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
        case .back: "That was the last one: back to where you were"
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
