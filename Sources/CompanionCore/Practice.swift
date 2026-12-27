import Foundation

/// One thing to type in practice mode: a symbol or digit and where it lives on the keyboard.
public struct PracticeItem: Hashable, Sendable, Identifiable {
    public let text: String
    public let layer: Int
    public let position: Int
    public var id: String { text }
}

/// How one item has gone so far: tries, misses, and the last few times to type it.
public struct PracticeRecord: Codable, Equatable, Sendable {
    public var tries = 0
    public var misses = 0
    public var recentMs: [Int] = []
    /// Where the item was when it was last typed. Once it moves, the score is for the wrong key.
    public var layer: Int?
    public var position: Int?

    public var averageMs: Int? { recentMs.isEmpty ? nil : recentMs.reduce(0, +) / recentMs.count }

    public init() {}
}

/// Picks what to practise and keeps score. Only per-symbol tries, misses and times are kept.
public final class PracticeSession {
    public let items: [PracticeItem]
    public private(set) var records: [String: PracticeRecord]
    public private(set) var current: PracticeItem?
    public private(set) var typed = ""
    private var shownAt = Date()
    /// In ms; after longer than this you were doing something else.
    static let longest = 20_000
    private var missedThisOne = false
    private var random: () -> Double

    public enum Outcome: Equatable {
        case partial
        case correct(ms: Int)
        case wrong(typed: String)
    }

    /// Symbols and digits on the given layers, in key order, each text once.
    public static func items(keymap: [[UInt16]], layers: [Int]) -> [PracticeItem] {
        var seen = Set<String>()
        var result: [PracticeItem] = []
        for layer in layers where layer < keymap.count {
            for (at, code) in keymap[layer].enumerated() {
                let label = Keycodes.label(code)
                let text = label.main
                guard label.kind == .symbol || (label.kind == .letter && text.allSatisfy(\.isNumber)),
                      (1...2).contains(text.count),
                      text.unicodeScalars.allSatisfy({ $0.isASCII && $0.value > 32 && $0.value < 127 }),
                      !text.contains(where: \.isLetter),
                      seen.insert(text).inserted else { continue }
                result.append(PracticeItem(text: text, layer: layer, position: at))
            }
        }
        return result
    }

    public init(items: [PracticeItem], records: [String: PracticeRecord] = [:], random: @escaping () -> Double = { Double.random(in: 0..<1) }) {
        self.items = items
        // A symbol that has moved starts over, which also brings it up more often.
        self.records = items.reduce(into: records) { kept, item in
            kept[item.text]?.recentMs.removeAll { !(0...Self.longest).contains($0) }  // saved before there was a limit
            guard let record = kept[item.text], let layer = record.layer, let position = record.position else { return }
            if layer != item.layer || position != item.position { kept[item.text] = nil }
        }
        self.random = random
    }

    /// Weighted towards items that are slow or often missed, and never the same twice running.
    @discardableResult
    public func next(now: Date = Date()) -> PracticeItem? {
        let choices = items.count > 1 ? items.filter { $0 != current } : items
        guard !choices.isEmpty else { current = nil; return nil }
        let weights = choices.map { item -> Double in
            let record = records[item.text] ?? PracticeRecord()
            let unseen = record.tries == 0 ? 2.0 : 0
            let missRate = Double(record.misses) / Double(max(record.tries, 1))
            let slowness = Double(record.averageMs ?? 1500) / 1000
            return 1 + unseen + 4 * missRate + slowness
        }
        var pick = random() * weights.reduce(0, +)
        var chosen = choices.last!
        for (item, weight) in zip(choices, weights) {
            if pick < weight { chosen = item; break }
            pick -= weight
        }
        current = chosen
        typed = ""
        shownAt = now
        missedThisOne = false
        return chosen
    }

    /// Feeds typed characters; a wrong character counts one miss for the item and starts it over.
    public func type(_ characters: String, now: Date = Date()) -> Outcome {
        guard let current else { return .partial }
        typed += characters
        if typed == current.text {
            var record = records[current.text] ?? PracticeRecord()
            record.tries += 1
            record.layer = current.layer
            record.position = current.position
            if missedThisOne { record.misses += 1 }
            let ms = Int(now.timeIntervalSince(shownAt) * 1000)
            if !missedThisOne, (0...Self.longest).contains(ms) {
                record.recentMs = Array((record.recentMs + [ms]).suffix(10))
            }
            records[current.text] = record
            return .correct(ms: ms)
        }
        if current.text.hasPrefix(typed) { return .partial }
        let wrong = typed
        typed = ""
        missedThisOne = true
        return .wrong(typed: wrong)
    }
}
