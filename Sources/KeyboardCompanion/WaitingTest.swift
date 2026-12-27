import CompanionCore
import Foundation

/// D + K, on made-up files in a folder of its own. No conversation is opened, and Claude's files aren't read.
@MainActor
enum WaitingTest {
    static func run(in shelf: URL, check: (Bool, String) -> Void) {
        let files = FileManager.default, home = shelf.appendingPathComponent("claude-home")
        let running = home.appendingPathComponent(".claude/sessions")
        let kept = home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions/me/ours")
        for folder in [running, kept] { try? files.createDirectory(at: folder, withIntermediateDirectories: true) }
        func conversation(_ name: String, _ status: String, ended: Double, looked: Double) {
            let me = ProcessInfo.processInfo.processIdentifier
            try? Data(#"{"hostSessionId":"local_\#(name)","status":"\#(status)","statusUpdatedAt":\#(ended),"pid":\#(me)}"#.utf8).write(to: running.appendingPathComponent(name + ".json"))
            try? Data(#"{"title":"\#(name)","lastTurnEdgeAt":\#(ended),"lastFocusedAt":\#(looked)}"#.utf8).write(to: kept.appendingPathComponent("local_\(name).json"))
        }

        /// A new one each time, as if some time had passed since the last press.
        var isInFront = false, opened: [String] = [], told: [WaitingClaude.News] = []
        var front: URL? = URL(fileURLWithPath: "/Applications/Editor.app"), isThere = true
        func start() -> WaitingClaude {
            let waiting = WaitingClaude(files: WaitingClaude.Files(home: home))
            waiting.isInFront = { isInFront }
            waiting.open = { opened.append(String($0.lastPathComponent.dropFirst(6))) }
            waiting.news = { told.append($0) }
            waiting.front = { front }
            waiting.bring = {
                if isThere { opened.append($0.deletingPathExtension().lastPathComponent) }
                return isThere
            }
            return waiting
        }

        let none = start()
        none.openNext()
        check(told == [.none] && opened.isEmpty && none.count == 0, "when no Claude waits, a note says so")

        conversation("a", "idle", ended: 3000, looked: 1000)
        conversation("b", "idle", ended: 2000, looked: 1000)
        conversation("c", "busy", ended: 1000, looked: 9000)
        told = []
        let waiting = start()
        check(waiting.look().count == 2 && waiting.count == 2, "those that wait are counted, the one at work isn't")
        for _ in 0..<4 { waiting.openNext() }
        check(opened == ["b", "a", "Editor", "b"] && told == [.back], "each press opens the next, the longest wait first, and after the last it is back to the app you were in: \(opened)")

        (opened, told, isThere) = ([], [], false)
        let quit = start()
        for _ in 0..<4 { quit.openNext() }
        check(opened == ["b", "a", "b", "a"] && told.isEmpty, "an app that you quit meanwhile isn't started again: round once more: \(opened)")
        (isThere, opened) = (true, [])
        front = nil
        let nowhere = start()
        for _ in 0..<3 { nowhere.openNext() }
        check(opened == ["b", "a", "b"], "nor is there a way back from nowhere")
        front = URL(fileURLWithPath: "/Applications/Editor.app")

        (opened, told) = ([], [])
        isInFront = true
        let working = start()
        for _ in 0..<3 { working.openNext() }
        check(opened == ["b", "a", "c"] && told == [.back], "or back to the conversation you were in: \(opened)")

        (opened, told) = ([], [])
        start().openNext()
        check(opened == ["b"], "from one that doesn't wait, it goes to the longest wait")

        // It finishes while you are looking at it, and then you go to another app.
        conversation("c", "idle", ended: Date().timeIntervalSince1970 * 1000 - 500, looked: 9000)
        let watching = start()
        check(watching.look().map(\.title) == ["b", "a"], "one that finishes in front of you doesn't wait")
        isInFront = false
        check(watching.look().count == 2, "nor when you have gone to another app")
        isInFront = true
        conversation("d", "busy", ended: 1000, looked: 9100)
        check(watching.look().count == 2, "nor when you have gone to another conversation")
        try? files.removeItem(at: kept.appendingPathComponent("local_d.json"))
        isInFront = false
        conversation("c", "idle", ended: Date().timeIntervalSince1970 * 1000 + 500, looked: 9000)
        check(watching.look().count == 3, "but it does when it finishes again after that")
        isInFront = true
        conversation("c", "busy", ended: 1000, looked: 9000)

        // It asks something, and you are looking at it.
        opened = []
        conversation("b", "waiting", ended: 2000, looked: 9500)
        start().openNext()
        check(opened == ["a"], "the one you are looking at is passed over: \(opened)")
        isInFront = false
        opened = []
        start().openNext()
        check(opened == ["b"], "but not when you are in another app")

        opened = []
        isInFront = true
        conversation("a", "busy", ended: 3000, looked: 1000)
        let only = start()
        only.openNext()
        check(opened.isEmpty && told == [.onlyThisOne] && only.count == 1, "when it is the only one, a note says so")
        try? files.removeItem(at: running)
        only.look()
        check(only.count == 0, "without Claude's files the count is gone")
    }
}
