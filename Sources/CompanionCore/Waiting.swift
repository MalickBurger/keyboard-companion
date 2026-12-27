import Foundation

/// The Claude conversations that wait for you, from the small files Claude keeps on this Mac: one for
/// each running conversation (`~/.claude/sessions`), and one in which its app keeps when you last looked.
/// Only times, states and titles are read, never what was said. (What it asks is in ClaudeAsks, if you want that.)
public enum Waiting {
    public struct Conversation: Equatable, Sendable, Identifiable {
        public let id: String
        public let title: String
        /// Since when it waits.
        public let since: Date
        /// It can't go on without an answer, as opposed to finished and not looked at yet.
        public let asks: Bool
        /// Claude Code's own name for it.
        public let session: String?
        /// Opens it in the Claude app.
        public var link: URL? { Waiting.link(to: id) }
    }

    public static func link(to id: String) -> URL? { URL(string: "claude://claude.ai/epitaxy/" + id) }

    private struct Running: Decodable { let hostSessionId: String?; let sessionId: String?; let status: String?; let statusUpdatedAt: Double?; let pid: Int32? }
    private struct Kept: Decodable {
        struct Summary: Decodable { let asks_user: Bool? }
        let title: String?; let isArchived: Bool?; let lastFocusedAt: Double?; let lastTurnEdgeAt: Double?; let postTurnSummary: Summary?
    }

    /// The one that waits longest comes first. A file that can't be read, or that a newer Claude writes
    /// differently, is passed over.
    public static func list(running: [Data], kept: (String) -> Data?, alive: (Int32) -> Bool) -> [Conversation] {
        running.compactMap { data -> Conversation? in
            guard let now = try? JSONDecoder().decode(Running.self, from: data), let id = now.hostSessionId, isID(id),
                  let status = now.status, status != "busy", let pid = now.pid, alive(pid),
                  let file = kept(id).flatMap({ try? JSONDecoder().decode(Kept.self, from: $0) }), file.isArchived != true else { return nil }
            let title = file.title ?? "Claude"
            func at(_ ms: Double?) -> Date { Date(timeIntervalSince1970: (ms ?? 0) / 1000) }
            if status == "waiting" { return Conversation(id: id, title: title, since: at(now.statusUpdatedAt), asks: true, session: now.sessionId) }
            guard status == "idle", let ended = file.lastTurnEdgeAt else { return nil }
            let asks = file.postTurnSummary?.asks_user == true
            guard asks || ended > (file.lastFocusedAt ?? 0) else { return nil }
            return Conversation(id: id, title: title, since: at(ended), asks: asks, session: now.sessionId)
        }.sorted { ($0.since, $0.id) < ($1.since, $1.id) }
    }

    /// What a running conversation in Claude's app is doing, by Claude Code's own name for it.
    public struct State: Equatable, Sendable {
        public let isWaiting: Bool
        public let since: Double
        public init(isWaiting: Bool, since: Double) { (self.isWaiting, self.since) = (isWaiting, since) }
    }
    public static func states(running: [Data]) -> [String: State] {
        running.reduce(into: [:]) { states, data in
            guard let now = try? JSONDecoder().decode(Running.self, from: data), now.hostSessionId.map(isID) == true, let session = now.sessionId else { return }
            states[session] = State(isWaiting: now.status == "waiting", since: now.statusUpdatedAt ?? 0)
        }
    }

    /// When you last looked at a conversation, from the file that Claude's app keeps of it.
    public static func looked(_ kept: Data) -> Double? {
        struct Looked: Decodable { let lastFocusedAt: Double? }
        return (try? JSONDecoder().decode(Looked.self, from: kept))?.lastFocusedAt
    }

    /// It becomes part of a link and of a file's name.
    static func isID(_ id: String) -> Bool { id.hasPrefix("local_") && id.dropFirst(6).allSatisfy { $0.isASCII && ($0.isHexDigit || $0 == "-") } && id.count > 6 }
}
