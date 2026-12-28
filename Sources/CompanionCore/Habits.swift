import Foundation

/// A quicker way to do something you often do the long way. The totals say how often each is used, so the app can
/// pick the detour that costs you most, show the quicker key, and see whether it sticks.
public enum Habit: String, CaseIterable, Codable, Identifiable, Sendable {
    case words, lines, deleting, deletingLines, selecting, numbers

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .words: "Jump over words"
        case .lines: "Jump to the end of a line"
        case .deleting: "Delete whole words"
        case .deletingLines: "Delete the line so far"
        case .selecting: "Select a word with one key"
        case .numbers: "Let numbers end themselves"
        }
    }

    /// What is counted as the long way.
    public var detour: String {
        switch self {
        case .words: "Left and right arrow presses"
        case .lines: "Word jumps, three or more in a row"
        case .deleting: "Backspaces after the first"
        case .deletingLines: "Words deleted, three or more in a row"
        case .selecting: "Presses to select a few letters"
        case .numbers: "Numbers switched off by hand"
        }
    }

    /// How many presses each detour would have saved, where the runs don't say. Of the arrows and Backspaces only
    /// about half are part of a longer run; the rest were the right key.
    private var guess: Double { self == .numbers ? 1 : 0.5 }

    /// How many presses the quick way would have saved on a day.
    func saved(on day: HabitDay) -> Int { day.saves ?? Int((guess * Double(day.detours)).rounded()) }

    /// What a run costs over the quick way: a part of its presses, less what the quick way takes each time.
    struct Detour {
        var part: Double, quick: Double
        func saves(_ total: RunTotal) -> Double { max(0, part * Double(total.presses) - quick * Double(total.times)) }
    }

    /// The runs this habit makes shorter, by RunPattern.id. A word is some six letters, and a jump doesn't always end
    /// where you want to be. Of three words in a row, every second time that was just the right place.
    var detours: [String: Detour] { Self.detours[self] ?? [:] }
    private static let detours: [Habit: [String: Detour]] = {
        let letters = Detour(part: 5 / 6, quick: 1.5), words = Detour(part: 0.5, quick: 1), one = Detour(part: 1, quick: 1)
        return [
            .words: ["0050+": letters, "004F+": letters],
            .lines: ["0450+": words, "044F+": words],
            // Backspaces, or a few letters or a word selected and then deleted.
            .deleting: ["002A+": Detour(part: 5 / 6, quick: 1), "0250 002A": one, "0250+ 002A": letters, "024F 002A": one, "024F+ 002A": letters, "0650 002A": one, "064F 002A": one],
            .deletingLines: ["042A+": words, "0A50 002A": one],
            .selecting: ["0250+": letters, "024F+": letters, "0450 064F": one, "044F 0650": one],
        ]
    }()

    /// Where a keymap has the quick way and the long one.
    public struct Keys: Equatable, Sendable {
        struct Spot: Hashable { let layer: Int, at: Int }
        /// The layer the quick way is on, and its keys there.
        public var layer: Int
        public var quick: Set<Int>
        public var steps: String
        /// Whether the keyboard's firmware has the quick way.
        public var isOffered: Bool
        var slow: Set<Spot>
        /// Counted as uses of the quick way: keys, or a shortcut by its id.
        var used: Set<Spot> = []
        var shortcut: String?
    }

    /// Nil when the keymap has no such thing.
    /// `runs`: whether the keyboard counts them. Some habits only show in those.
    public func keys(keymap: [[UInt16]], cols: Int, routes: [RouteUse], runs: Bool = false) -> Keys? {
        guard let base = keymap.first else { return nil }
        let board = Layout.keys(for: keymap, cols: cols)
        func at(_ key: PhysicalKey) -> Int { Layout.position(key, cols: cols) }
        func places(_ code: UInt16, on layer: Int) -> [Int] {
            layer < keymap.count ? board.map(at).filter { $0 < keymap[layer].count && keymap[layer][$0] == code } : []
        }
        func name(_ at: Int) -> String { at < base.count ? Keycodes.label(base[at]).main : "" }
        func hold(_ layer: Int) -> String {
            KeymapGuide.holdPositions(for: layer, base: base).sorted().first.map { "Hold \(name($0)) for \(Keycodes.layerName(layer))" } ?? "On \(Keycodes.layerName(layer))"
        }
        /// The first layer that has all of these keys.
        func together(_ codes: [UInt16]) -> (layer: Int, at: [Int])? {
            for layer in keymap.indices.dropFirst() {
                let found = codes.compactMap { places($0, on: layer).first }
                if found.count == codes.count { return (layer, found) }
            }
            return nil
        }
        func found(_ quick: (layer: Int, at: [Int]), _ steps: String) -> Keys {
            Keys(layer: quick.layer, quick: Set(quick.at), steps: "\(hold(quick.layer)): \(steps)", isOffered: runs, slow: [], used: Set(quick.at.map { .init(layer: quick.layer, at: $0) }))
        }
        switch self {
        case .lines:
            return together([0x0850, 0x084F]).map { found($0, "\(name($0.at[0])) goes to the start of the line and \(name($0.at[1])) to its end.") }
        case .deletingLines:
            return together([0x7E47]).map { found($0, "\(name($0.at[0])) deletes everything back to the start of the line.") }
        case .selecting:
            return together([0x7E48]).map { found($0, "\(name($0.at[0])) selects the word you are in. Repeat then takes one more.") }
        case .words:
            for layer in keymap.indices.dropFirst() {
                guard let left = places(0x50, on: layer).first, let right = places(0x4F, on: layer).first,
                      let back = places(0x0450, on: layer).first, let on = places(0x044F, on: layer).first else { continue }
                return Keys(layer: layer, quick: [back, on], steps: "\(hold(layer)): \(name(back)) goes back a word and \(name(on)) goes on one. The arrows take a letter at a time.",
                            isOffered: true, slow: [.init(layer: layer, at: left), .init(layer: layer, at: right)], used: [.init(layer: layer, at: back), .init(layer: layer, at: on)])
            }
            return nil
        case .deleting:
            // Backspace, and the Shift of the other hand.
            guard let key = board.first(where: { at($0) < base.count && base[at($0)] >= 0x2000 && base[at($0)] & 0xFF == 0x2A }) else { return nil }
            let shift = board.first { at($0) < base.count && (0x2000...0x3FFF).contains(base[at($0)]) && (base[at($0)] >> 8) & 0x0F == 0x02 && $0.isLeft != key.isLeft }
            let route = routes.first { $0.kind == 0 && $0.key == base[at(key)] && $0.result & 0xFF == 0x2A && $0.result & 0x0400 != 0 }
            let slow = keymap.indices.flatMap { layer in (layer == 0 ? [at(key)] : places(0x2A, on: layer)).map { Keys.Spot(layer: layer, at: $0) } }
            return Keys(layer: 0, quick: Set([key, shift].compactMap { $0 }.map(at)),
                        steps: "Hold \(shift.map { "\(name(at($0))) for Shift" } ?? "Shift") and tap \(name(at(key))): the whole word goes. On its own it takes a letter at a time.",
                        isOffered: route != nil, slow: Set(slow), shortcut: route?.id)
        case .numbers:
            let layer = Layout.numberLayer
            guard layer < keymap.count, let out = places(0x5200, on: layer).first,
                  let num = board.map(at).first(where: { $0 < base.count && base[$0] & 0xF0FF == 0x4072 }) else { return nil }
            // The keys that end a number: letters the layer lets through, which older firmware blocks, Space and Enter.
            let letters = board.map(at).filter { $0 < base.count && keymap[layer][$0] == 1 && Keycodes.label(base[$0]).main.first?.isLetter == true && Keycodes.label(base[$0]).main.count == 1 }
            let ends = board.filter(\.isThumb).map(at).filter { [0x2C, 0x28].contains(keymap[layer][$0] & 0xFF) && keymap[layer][$0] < 0x4000 }
            return Keys(layer: layer, quick: Set(letters + ends), steps: "Type the number and carry on. Space, Enter or the next letter switches numbers off for you.",
                        isOffered: !letters.isEmpty, slow: [.init(layer: layer, at: out)], used: [.init(layer: 0, at: num)])
        }
    }
}

/// One day of typing, with how often you went the long way and the quick one.
public struct HabitDay: Equatable, Sendable {
    public var day: String
    public var presses: Int
    public var detours: Int
    public var quick: Int
    /// Presses the quick way would have saved, as far as the runs of that day tell.
    public var saves: Int?

    public init(day: String, presses: Int, detours: Int, quick: Int, saves: Int? = nil) {
        self.day = day
        self.presses = presses
        self.detours = detours
        self.quick = quick
        self.saves = saves
    }

    /// With fewer presses a day says nothing about a habit.
    public static let enough = 500

    /// How often in every 1,000 presses, so a busy day compares with a quiet one.
    public var rate: Double { Self.rate([self]) }
    static func rate(_ days: [HabitDay]) -> Double {
        let presses = days.reduce(0) { $0 + $1.presses }
        return presses > 0 ? 1000 * Double(days.reduce(0) { $0 + $1.detours }) / Double(presses) : 0
    }
}

/// How a habit is coming along since you took it up.
public struct HabitProgress: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        /// Too few typing days since then to tell.
        case early(days: Int)
        case stuck, notYet
    }

    /// Typing days it takes to pick a habit, and to say whether one stuck.
    public static let daysToPick = 3, daysToTell = 5
    private static let daysBefore = 10

    /// The typing days, oldest first.
    public let days: [HabitDay]
    /// Detours in every 1,000 presses before you took it up, and over the last typing days since.
    public let before: Double
    public let now: Double?
    /// Uses of the quick way since then.
    public let quick: Int
    public let state: State
    /// Presses a day you could save.
    public let worth: Int

    /// It counts from the day after you took it up.
    public init(_ habit: Habit, days all: [HabitDay], since: String?) {
        days = all.filter { $0.presses >= HabitDay.enough }.sorted { $0.day < $1.day }
        let earlier = days.filter { $0.day < since ?? "9" }.suffix(Self.daysBefore), later = days.filter { $0.day > since ?? "9" }
        before = HabitDay.rate(Array(earlier))
        let last = Array(later.suffix(Self.daysToTell))
        now = last.isEmpty ? nil : HabitDay.rate(last)
        quick = all.filter { $0.day >= since ?? "9" }.reduce(0) { $0 + $1.quick }
        state = last.count < Self.daysToTell ? .early(days: last.count) : HabitDay.rate(last) <= before / 2 ? .stuck : .notYet
        let recent = days.suffix(Self.daysBefore)
        worth = recent.isEmpty ? 0 : Int((Double(recent.reduce(0) { $0 + habit.saved(on: $1) }) / Double(recent.count)).rounded())
    }
}

/// The habit you are working on, one at a time, and the ones that stuck.
public struct HabitPlan: Codable, Equatable, Sendable {
    public private(set) var current: Habit?
    /// The day you took it up.
    public private(set) var since: String?
    /// The day each one stuck.
    private var stuck: [String: String] = [:]

    /// A detour that costs less than this a day isn't worth a habit.
    public static let worthwhile = 10

    public init() {}

    public func stuck(_ habit: Habit) -> String? { stuck[habit.rawValue] }

    public mutating func start(_ habit: Habit, on day: String) {
        current = habit
        since = day
        stuck[habit.rawValue] = nil
    }

    /// Picks the first one by itself, the most costly, and notes when the current one has stuck. The next one is
    /// yours to start. `days` gives nil for a habit your keyboards don't offer.
    public mutating func look(today: String, days: (Habit) -> [HabitDay]?) {
        if let habit = current, let days = days(habit) {
            if stuck(habit) == nil, HabitProgress(habit, days: days, since: since).state == .stuck { stuck[habit.rawValue] = today }
            return
        }
        (current, since) = (nil, nil)
        let found = Habit.allCases.compactMap { habit -> (habit: Habit, worth: Int)? in
            guard stuck(habit) == nil, let days = days(habit) else { return nil }
            let progress = HabitProgress(habit, days: days, since: nil)
            return progress.days.count >= HabitProgress.daysToPick && progress.worth >= Self.worthwhile ? (habit, progress.worth) : nil
        }
        if let most = found.max(by: { $0.worth < $1.worth }) { start(most.habit, on: today) }
    }
}
