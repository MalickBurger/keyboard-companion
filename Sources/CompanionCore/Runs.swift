import Foundation

/// Keys that type nothing, pressed one after the other, and how often that was done since last asked: six times
/// Left, or copy, previous app, paste. The keyboard leaves out everything that types something (see companion.h).
public struct KeyRun: Equatable, Sendable {
    public struct Step: Equatable, Sendable {
        /// The key, with its modifiers in the high byte as in Cmd + C.
        public var key: UInt16
        /// Pressed so many times in a row.
        public var times: Int

        public init(_ key: UInt16, times: Int = 1) {
            self.key = key
            self.times = times
        }
    }

    public var steps: [Step]
    public var count: Int

    public init(_ steps: [Step], count: Int = 1) {
        self.steps = steps
        self.count = count
    }

    /// What is kept of it: each key pressed several times in a row, and every two to four keys that follow each
    /// other. So a habit shows, however it began and went on that time.
    public var patterns: [RunPattern: RunTotal] {
        var steps: [Step] = []
        for var step in self.steps {
            if step.key == 0x022A { step.key = 0x042A }  // repeated, Shift + Backspace deletes a word as well
            if steps.last?.key == step.key { steps[steps.count - 1].times += step.times } else { steps.append(step) }
        }
        var found: [RunPattern: RunTotal] = [:]
        for step in steps where step.times >= RunPattern.several {
            found[RunPattern([.init(key: step.key, several: true)]), default: RunTotal()].add(times: count, presses: count * step.times)
        }
        for length in RunPattern.lengths where length <= steps.count {
            var free: [RunPattern: Int] = [:]  // where each may start again, so that none overlaps itself
            for start in 0...(steps.count - length) {
                let part = steps[start..<(start + length)], pattern = RunPattern(part.map { .init(key: $0.key, several: $0.times > 1) })
                guard start >= free[pattern] ?? 0 else { continue }
                free[pattern] = start + length
                found[pattern, default: RunTotal()].add(times: count, presses: count * part.reduce(0) { $0 + $1.times })
            }
        }
        return found
    }
}

/// How often a pattern was made, and in how many presses altogether.
public struct RunTotal: Equatable, Sendable {
    public var times = 0
    public var presses = 0

    public init(times: Int = 0, presses: Int = 0) {
        self.times = times
        self.presses = presses
    }

    mutating func add(times: Int, presses: Int) {
        self.times += times
        self.presses += presses
    }

    /// As it is kept with the totals.
    init?(_ saved: [Int]) {
        guard saved.count == 2 else { return nil }
        self.init(times: saved[0], presses: saved[1])
    }

    var saved: [Int] { [times, presses] }
}

/// One key several times in a row, or two to four keys one after the other.
public struct RunPattern: Hashable, Sendable {
    public struct Step: Hashable, Sendable {
        public var key: UInt16
        /// More than once in a row.
        public var several: Bool
    }

    static let several = 3
    static let lengths = 2...4

    public let steps: [Step]

    init(_ steps: [Step]) { self.steps = steps }

    /// "0806 7E49 0819" for copy, previous app, paste; "0050+" for Left several times.
    public init?(id: String) {
        var steps: [Step] = []
        for part in id.split(separator: " ") {
            guard let key = UInt16(part.prefix(4), radix: 16), part.count == 4 || part.count == 5 && part.last == "+" else { return nil }
            steps.append(Step(key: key, several: part.count == 5))
        }
        guard !steps.isEmpty else { return nil }
        self.steps = steps
    }

    public var id: String { steps.map { String(format: "%04X", $0.key) + ($0.several ? "+" : "") }.joined(separator: " ") }
}

/// A run you make often without there being a habit for it: nobody thought of it, it is in your typing.
public struct FoundRun: Equatable, Identifiable, Sendable {
    public enum Quicker: Sendable {
        /// The key repeats by itself when it is held down.
        case hold
        /// One key could do all of it, if the keymap had one.
        case ownKey
    }

    public let pattern: RunPattern
    public let quicker: Quicker
    /// On a usual day.
    public let times: Int
    public let saves: Int
    /// How many presses it takes each time, on average.
    public let length: Int

    public var id: String { pattern.id }

    /// How many are worth showing.
    public static let most = 4

    /// Arrows up and down, Page Up and Down, Delete and the volume. Left, Right and Backspace have habits of their own.
    private static let held: Set<UInt16> = [0x51, 0x52, 0x4B, 0x4E, 0x4C, 0xA9, 0xAA]
    /// Moving about and taking back, which goes another way each time.
    private static let plain: Set<UInt16> = [0x4F, 0x50, 0x51, 0x52, 0x2A, 0x4C]
    /// Of the keymap's own keys, the ones that another key could press as well: apps, delete line, select word.
    private static let ours: Set<UInt16> = [0x7E40, 0x7E47, 0x7E48, 0x7E49]

    private static func quicker(_ pattern: RunPattern) -> Quicker? {
        if pattern.steps.count == 1 { return held.contains(pattern.steps[0].key & 0xF9FF) ? .hold : nil }  // also with Shift or Option
        guard pattern.steps.allSatisfy({ !$0.several && ($0.key < 0x2000 || ours.contains($0.key)) }),
              !pattern.steps.allSatisfy({ plain.contains($0.key) }) else { return nil }
        return .ownKey
    }

    /// The ones that cost you most, over so many days of typing. `known` are those that a habit covers.
    public static func pick(from runs: [RunPattern: RunTotal], days: Int, known: Set<String>) -> [FoundRun] {
        guard days >= HabitProgress.daysToPick else { return [] }
        let all = runs.compactMap { pattern, total -> FoundRun? in
            guard !known.contains(pattern.id), let quicker = quicker(pattern) else { return nil }
            let a = { (n: Int) in Int((Double(n) / Double(days)).rounded()) }
            let found = FoundRun(pattern: pattern, quicker: quicker, times: a(total.times), saves: a(total.presses - total.times), length: Int((Double(total.presses) / Double(max(1, total.times))).rounded()))
            return found.saves >= HabitPlan.worthwhile ? found : nil
        }.sorted { ($1.saves, $0.id) < ($0.saves, $1.id) }
        // Copy, previous app, paste is also copy, previous app: one of each family is enough.
        return Array(all.reduce(into: [FoundRun]()) { picked, run in
            let keys = Set(run.pattern.steps)
            if !picked.contains(where: { keys.isSubset(of: $0.pattern.steps) || keys.isSuperset(of: $0.pattern.steps) }) { picked.append(run) }
        }.prefix(most))
    }
}
