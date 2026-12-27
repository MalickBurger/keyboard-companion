import Foundation
import JavaScriptCore

/// What Claude asks with a list of answers to pick from, as Claude Code hands it to a hook, and the answer
/// that it takes back.
public struct ClaudeAsks {
    public struct Option: Decodable, Equatable, Sendable {
        public let label: String
        public let description: String?
        let preview: String?
    }
    public struct Question: Decodable, Equatable, Sendable {
        public let question: String
        public let multiSelect: Bool?
        public let options: [Option]
        public var takesSeveral: Bool { multiSelect == true }
    }

    /// Claude Code's name for the conversation.
    public let session: String
    public let questions: [Question]
    private let input: [String: Any]

    /// Nil for anything that is not such a question, or that needs Claude's own window: one with pictures or
    /// code to compare, or with more answers than there are keys for.
    public init?(_ hook: Data) {
        struct Hook: Decodable {
            struct Input: Decodable { let questions: [Question] }
            let hook_event_name: String, tool_name: String, session_id: String, tool_input: Input
        }
        guard let read = try? JSONDecoder().decode(Hook.self, from: hook), read.hook_event_name == "PermissionRequest", read.tool_name == "AskUserQuestion",
              let input = (try? JSONSerialization.jsonObject(with: hook) as? [String: Any])?["tool_input"] as? [String: Any] else { return nil }
        let questions = read.tool_input.questions
        // The answers go back by the question's text.
        guard !questions.isEmpty, Set(questions.map(\.question)).count == questions.count,
              questions.allSatisfy({ (1...Self.most).contains($0.options.count) && $0.options.allSatisfy { ($0.preview ?? "").isEmpty } }) else { return nil }
        session = read.session_id
        self.questions = questions
        self.input = input
    }

    public static let most = 4

    /// What the hook has to print. `chosen`: for each question, which of its options.
    public func answer(_ chosen: [Set<Int>]) -> Data? {
        guard chosen.count == questions.count, zip(questions, chosen).allSatisfy({ question, picks in
            !picks.isEmpty && picks.allSatisfy(question.options.indices.contains) && (picks.count == 1 || question.takesSeveral)
        }) else { return nil }
        var updated = input
        updated["answers"] = Dictionary(uniqueKeysWithValues: zip(questions, chosen).map { question, picks in
            (question.question, picks.sorted().map { question.options[$0].label }.joined(separator: ", "))
        })
        let output: [String: Any] = ["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": ["behavior": "allow", "updatedInput": updated]] as [String: Any]]
        return try? JSONSerialization.data(withJSONObject: output)
    }
}

/// The entry in Claude Code's settings that has it run this app's program when Claude asks something.
public enum ClaudeHook {
    public static let flag = "--claude-asks"
    public enum Trouble: Error { case unreadable }

    /// Without the app, or with an older one, this does nothing and Claude asks in its own window alone.
    public static func command(program: String) -> String {
        "'" + program.replacingOccurrences(of: "'", with: "'\\''") + "' \(flag) 2>/dev/null || true"
    }

    /// The settings with the entry in them, or without it. Everything else stays as it is, and in its order,
    /// which is why this goes through JavaScript: Swift's own reader loses that.
    public static func settings(_ text: String, with command: String?) throws -> String {
        let script = """
        (function (text, flag, command, indent) {
            const all = text.trim() === "" ? {} : JSON.parse(text), isObject = (x) => typeof x === "object" && x !== null && !Array.isArray(x);
            if (!isObject(all) || (all.hooks !== undefined && !isObject(all.hooks))) return null;
            const hooks = all.hooks ?? {}, asked = hooks.PermissionRequest ?? [];
            if (!Array.isArray(asked)) return null;
            const isOurs = (hook) => typeof hook?.command === "string" && hook.command.includes(" " + flag + " ");
            const kept = asked.map((group) => Array.isArray(group?.hooks) && group.hooks.some(isOurs) ? { ...group, hooks: group.hooks.filter((hook) => !isOurs(hook)) } : group)
                .filter((group, at) => group === asked[at] || group.hooks.length > 0);
            if (command) kept.push({ matcher: "AskUserQuestion", hooks: [{ type: "command", command, timeout: 86400 }] });
            if (kept.length > 0) hooks.PermissionRequest = kept; else delete hooks.PermissionRequest;
            if (Object.keys(hooks).length > 0) all.hooks = hooks; else delete all.hooks;
            return JSON.stringify(all, null, indent);
        })
        """
        let indent = text.split(separator: "\n").dropFirst().first.map { String($0.prefix { $0 == " " || $0 == "\t" }) } ?? ""
        guard let context = JSContext(), let change = context.evaluateScript(script),
              let new = change.call(withArguments: [text, flag, command ?? NSNull(), indent.isEmpty ? "  " : indent]), new.isString, let out = new.toString(),
              isOn(out, command: command ?? "") == (command != nil) else { throw Trouble.unreadable }
        return out + (text.isEmpty || text.hasSuffix("\n") ? "\n" : "")
    }

    /// Whether the entry is there, and runs this program.
    public static func isOn(_ text: String, command: String) -> Bool {
        struct Settings: Decodable {
            struct Group: Decodable { struct Hook: Decodable { let command: String? }; let hooks: [Hook]? }
            let hooks: [String: [Group]]?
        }
        guard !command.isEmpty, let settings = try? JSONDecoder().decode(Settings.self, from: Data(text.utf8)) else { return false }
        return settings.hooks?["PermissionRequest"]?.contains { $0.hooks?.contains { $0.command == command } == true } == true
    }
}
