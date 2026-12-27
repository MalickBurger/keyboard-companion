import AppKit
import CompanionCore

/// Claude's questions in the popup: with the real program and line, but a folder, settings and conversations of
/// its own. Claude isn't asked anything, and its settings aren't touched.
@MainActor
enum ClaudeTest {
    static func run() {
        NSApplication.shared.setActivationPolicy(.accessory)
        var failed = 0
        func check(_ ok: Bool, _ what: String) {
            print("  \(ok ? "PASS" : "FAIL")  \(what)")
            if !ok { failed += 1 }
        }
        let shelf = FileManager.default.temporaryDirectory.appendingPathComponent("claude-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: shelf) }
        WaitingTest.run(in: shelf, check: check)
        run(in: shelf, check: check) { RunLoop.current.run(until: Date().addingTimeInterval($0)) }
        print(failed == 0 ? "claude test: all passed" : "claude test: \(failed) failed")
        if failed > 0 { exit(1) }
    }

    private static func run(in shelf: URL, check: (Bool, String) -> Void, spin: (Double) -> Void) {
        let files = FileManager.default, home = shelf.appendingPathComponent("c")
        try? files.createDirectory(at: home, withIntermediateDirectories: true)
        // A socket's name can't be long.
        let place = URL(fileURLWithPath: "/tmp/kc-\(ProcessInfo.processInfo.processIdentifier).sock")
        let real = home.appendingPathComponent("elsewhere.json"), settings = home.appendingPathComponent("settings.json")
        try? Data(#"{"model":"x"}"#.utf8).write(to: real)
        try? files.setAttributes([.posixPermissions: 0o640], ofItemAtPath: real.path)
        try? files.createSymbolicLink(at: settings, withDestinationURL: real)
        let program = Bundle.main.executablePath ?? CommandLine.arguments[0]

        var states: [String: Waiting.State] = ["s1": Waiting.State(isWaiting: true, since: 5)]
        var told: [ClaudeQuestions.News] = []
        let questions = ClaudeQuestions(settings: settings, place: place, program: program, states: { states })
        questions.news = { told.append($0) }
        defer { questions.stop() }

        /// What Claude Code does: runs the line in its settings, with the question as input.
        final class Asking {
            let process = Process(), said = Pipe()
            var isDone: Bool { !process.isRunning }
            var answer: [String: String]? {
                let output = try? JSONSerialization.jsonObject(with: said.fileHandleForReading.readDataToEndOfFile()) as? [String: Any]
                let decision = (output?["hookSpecificOutput"] as? [String: Any])?["decision"] as? [String: Any]
                return (decision?["updatedInput"] as? [String: Any])?["answers"] as? [String: String]
            }
        }
        func ask(_ session: String = "s1", _ list: String) -> Asking {
            let asking = Asking(), input = Pipe()
            asking.process.executableURL = URL(fileURLWithPath: "/bin/sh")
            asking.process.arguments = ["-c", ClaudeHook.command(program: program).replacingOccurrences(of: ClaudeHook.flag, with: "\(ClaudeHook.flag) \(place.path)")]
            asking.process.standardInput = input
            asking.process.standardOutput = asking.said
            try? asking.process.run()
            try? input.fileHandleForWriting.write(contentsOf: Data(#"{"session_id":"\#(session)","hook_event_name":"PermissionRequest","tool_name":"AskUserQuestion","tool_input":{"questions":[\#(list)]}}"#.utf8))
            try? input.fileHandleForWriting.close()
            return asking
        }
        func wait(for done: () -> Bool) -> Bool {
            for _ in 0..<150 where !done() { spin(0.02) }
            return done()
        }
        let long = String(repeating: "It has to be said at some length. ", count: 6)
        let fruit = #"{"question":"Which fruit?","options":[{"label":"Apple","description":"Red"},{"label":"Banana","description":"\#(long)"}]}"#
        let days = #"{"question":"Which days?","multiSelect":true,"options":[{"label":"Monday"},{"label":"Tuesday"},{"label":"Sunday"}]}"#
        func conversation(_ session: String = "s1", asks: Bool = true) -> Waiting.Conversation {
            let running = Data(#"{"hostSessionId":"local_1","sessionId":"\#(session)","status":"waiting","statusUpdatedAt":5,"pid":1}"#.utf8)
            return Waiting.list(running: [running], kept: { _ in Data(#"{"title":"Fruit basket"}"#.utf8) }, alive: { _ in true })[0]
        }

        let early = ask("s1", fruit)
        check(wait { early.isDone } && early.answer == nil && early.process.terminationStatus == 0, "without the app listening, Claude's own window is all there is")

        questions.setOn(true)
        let written = (try? String(contentsOf: real, encoding: .utf8)) ?? ""
        check(questions.isOn && written.contains(ClaudeHook.flag) && written.contains(#""model": "x""#), "the switch puts the line in Claude's settings")
        check((try? files.destinationOfSymbolicLink(atPath: settings.path)) != nil && (try? files.attributesOfItem(atPath: real.path)[.posixPermissions]) as? Int == 0o640, "which stay the link they were, and as closed")
        check(ClaudeQuestions(settings: settings, place: URL(fileURLWithPath: place.path + "2"), program: program, states: { states }).isOn, "and it is on the next time")

        let elsewhere = ask("terminal", fruit)
        check(wait { elsewhere.isDone } && elsewhere.answer == nil, "one in a terminal is left alone at once")
        check(!questions.show(conversation()), "nothing is shown that wasn't asked")

        let asking = ask("s1", fruit + "," + days)
        check(wait { questions.show(conversation()) }, "a question is shown when you ask for it")
        guard let panel = questions.panel else { return check(false, "the popup is there") }
        let size = panel.frame.size, answering = panel.answering
        check(panel.isVisible && answering.title == "Fruit basket" && size.height > 200, "with the conversation it is from")
        panel.press(36, "\r")
        check(answering.at == 0, "Enter does nothing until something is picked")
        panel.press(4, "h")
        panel.press(38, "j")
        panel.press(37, "l")
        check(answering.chosen[0] == [1], "J picks the second, in place of the first; a key without an answer does nothing")
        panel.press(36, "\r")
        panel.press(4, "h")
        panel.press(40, "K")
        panel.press(38, "j")
        panel.press(38, "j")
        check(answering.at == 1 && answering.chosen[1] == [0, 2] && panel.frame.size == size, "then the next question, where several can be picked, in a popup of the same size")
        panel.press(51, "")
        check(answering.at == 0 && answering.chosen[0] == [1], "Backspace goes back to the one before")
        panel.press(36, "\r")
        panel.press(36, "\r")
        check(wait { asking.isDone } && asking.answer == ["Which fruit?": "Banana", "Which days?": "Monday, Sunday"] && !panel.isVisible && told == [.sent("Fruit basket")], "Enter sends the answers to Claude")

        told = []
        let later = ask("s1", fruit)
        _ = wait { questions.show(conversation()) }
        questions.panel?.press(53, "")
        spin(0.1)
        check(questions.panel == nil && !later.isDone && told.isEmpty && questions.show(conversation()), "Esc closes it and Claude goes on waiting")
        check(questions.leave()?.title == "Fruit basket" && questions.panel == nil && !later.isDone, "so does going to the conversation")
        _ = questions.show(conversation())
        states["s1"] = Waiting.State(isWaiting: false, since: 6)
        check(wait { questions.panel == nil } && told == [.goneMeanwhile] && wait { later.isDone } && later.answer == nil, "answered in Claude's own window, it goes, and says so")

        states["s1"] = Waiting.State(isWaiting: true, since: 7)
        let stopped = ask("s1", fruit)
        _ = wait { questions.show(conversation()) }
        told = []
        stopped.process.terminate()
        kill(-stopped.process.processIdentifier, SIGTERM)
        states = [:]
        check(wait { questions.panel == nil }, "and it goes when Claude has gone")

        states["s1"] = Waiting.State(isWaiting: true, since: 8)
        let last = ask("s1", fruit)
        _ = wait { questions.show(conversation()) }
        questions.setOn(false)
        check(wait { last.isDone } && last.answer == nil && questions.panel == nil && !files.fileExists(atPath: place.path), "switched off, nothing waits any more")
        check((try? String(contentsOf: real, encoding: .utf8))?.contains("hooks") == false, "and the line is out of the settings")
        try? Data("not json".utf8).write(to: real)
        questions.setOn(true)
        check(!questions.isOn && questions.trouble != nil && (try? String(contentsOf: real, encoding: .utf8)) == "not json", "settings it can't read are left alone, and it says so")

        let tall = #"{"question":"Q","options":[{"label":"A","description":"\#(String(repeating: long, count: 30))"},{"label":"B"}]}"#
        let asks = ClaudeAsks(Data(#"{"session_id":"s","hook_event_name":"PermissionRequest","tool_name":"AskUserQuestion","tool_input":{"questions":[\#(tall)]}}"#.utf8))
        check(asks.map { AskView.height(of: $0, title: "T") == nil } == true, "a question that is too long for a popup is for Claude's window")
    }
}
