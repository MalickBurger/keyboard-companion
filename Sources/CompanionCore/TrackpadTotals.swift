import Foundation

/// How the pointer's first big move to what you click ended, by which way it went and how far. The first small move after
/// it tells: on in the same direction and it was too short, back and it was too far.
public struct TrackpadMisses: Equatable, Sendable {
    /// All in the order of the firmware (feel.h).
    public enum Length: Int, CaseIterable, Sendable { case short, long }
    public enum Way: Int, CaseIterable, Sendable { case right, left, up, down }
    public enum End: Int, CaseIterable, Sendable { case there, short, far, aside }

    /// A finger that goes this far makes a long move, in millimetres.
    public static let longFrom = 10
    static let size = 32

    public private(set) var counts = Array(repeating: 0, count: size)

    public init(_ counts: [Int] = []) { add(counts) }

    mutating func add(_ more: [Int]) {
        for (i, n) in more.prefix(Self.size).enumerated() { counts[i] += n }
    }

    /// How many ended like this; leave something out for all of it.
    public func count(_ length: Length? = nil, _ way: Way? = nil, _ end: End? = nil) -> Int {
        var sum = 0
        for (i, n) in counts.enumerated() {
            if let length, i / 16 != length.rawValue { continue }
            if let way, i / 4 % 4 != way.rawValue { continue }
            if let end, i % 4 != end.rawValue { continue }
            sum += n
        }
        return sum
    }

    /// The part of the moves of a kind that ended like this. Nil until there are enough of them to say.
    public func share(_ end: End, _ length: Length? = nil, _ way: Way? = nil) -> Double? {
        let all = count(length, way)
        return all < TrackpadTotals.enough ? nil : Double(count(length, way, end)) / Double(all)
    }

    public enum Verdict: Equatable, Sendable { case tooLittle, even, far, short }

    /// Whether moves of a length end beyond the target more often than before it. Only a clear difference counts: half as
    /// many again, of at least one in ten.
    public func verdict(_ length: Length) -> Verdict {
        guard count(length) >= 100, let far = share(.far, length), let short = share(.short, length) else { return .tooLittle }
        guard max(far, short) >= 0.1, max(far, short) >= 1.5 * min(far, short) else { return .even }
        return far > short ? .far : .short
    }
}

/// How often the right hand went from the keys to the trackpad and straight back, and what for.
public struct TrackpadTrips: Equatable, Sendable {
    /// What was done there, in the order of the firmware. Only: nothing of what comes before it in this list.
    public enum Reason: Int, CaseIterable, Sendable { case clicked, scrolled, swiped, moved }
    static let size = 7

    public private(set) var counts = Array(repeating: 0, count: size)

    public init(_ counts: [Int] = []) { add(counts) }

    mutating func add(_ more: [Int]) {
        for (i, n) in more.prefix(Self.size).enumerated() { counts[i] += n }
    }

    public var count: Int { counts.prefix(4).reduce(0, +) }
    public subscript(reason: Reason) -> Int { counts[reason.rawValue] }

    /// From the last key to the trackpad and from there to the next key, for one trip, and on the trackpad; in seconds.
    public var way: Double? {
        guard count >= TrackpadTotals.enough else { return nil }
        let seconds = Double(counts[4] + counts[5]) / 100
        return seconds / Double(count)
    }
    public var stay: Double? { count < TrackpadTotals.enough ? nil : Double(counts[6]) / 10 / Double(count) }
    /// All of the time between keys and trackpad, in minutes.
    public var minutes: Double { Double(counts[4] + counts[5]) / 6000 }
}

/// Which parts of the pad the fingers use: for each part in how many touches one was there, never when or in what order.
public struct TouchMap: Equatable, Sendable {
    /// In the order of the firmware.
    public enum Edge: Int, CaseIterable, Sendable { case left, right, top, bottom }
    public static let columns = 7, rows = 6
    static let size = 1 + Edge.allCases.count + columns * rows

    public private(set) var counts = Array(repeating: 0, count: size)

    public init(_ counts: [Int] = []) { add(counts) }

    mutating func add(_ more: [Int]) {
        for (i, n) in more.prefix(Self.size).enumerated() { counts[i] += n }
    }

    /// How often the pad was touched.
    public var touches: Int { counts[0] }
    /// How often a finger ran off an edge.
    public subscript(edge: Edge) -> Int { counts[1 + edge.rawValue] }
    /// The touches that came through a part of the pad, from the top left.
    public subscript(column: Int, row: Int) -> Int { counts[1 + Edge.allCases.count + row * Self.columns + column] }

    public func share(_ n: Int) -> Double { touches > 0 ? min(1, Double(n) / Double(touches)) : 0 }
    public var peak: Int { counts.dropFirst(1 + Edge.allCases.count).max() ?? 0 }
}

/// What can be followed over the weeks.
public enum TrackpadMeasure: CaseIterable, Sendable {
    /// How well the pointer gets there. `tooFar` is what older firmware has instead of `firstTime`.
    case firstTime, tooFar, corrections, settling
    /// How often on a day.
    case taps, thumbClicks, drags, scrolls, swipes
    /// The part of the glides that a finger stopped, and of the scrolls that soon went the other way.
    case caught, turnedBack
}

/// Everything the trackpad counted, on one day or on several.
public struct TrackpadTotals: Equatable, Sendable {
    /// With fewer than this, an average says nothing.
    public static let enough = 20

    public var counts: [TrackpadCount: Int] = [:]
    public var misses = TrackpadMisses()
    public var trips = TrackpadTrips()
    public var touches = TouchMap()
    /// The days it was used on, and those that counted trips.
    public var days = 0, tripDays = 0

    public init() {}

    public subscript(what: TrackpadCount) -> Int { counts[what, default: 0] }

    /// One of the measures; nil until there is enough to say.
    public func value(_ measure: TrackpadMeasure) -> Double? {
        func part(_ n: Int, of all: Int) -> Double? { all < Self.enough ? nil : Double(n) / Double(all) }
        func perDay(_ what: TrackpadCount) -> Double? { days == 0 ? nil : Double(self[what]) / Double(days) }
        switch measure {
        case .firstTime: return misses.share(.there)
        case .tooFar: return part(self[.overshoots], of: self[.aims])
        case .corrections: return part(self[.corrections], of: self[.aims])
        case .settling: return part(self[.settling], of: self[.aims]).map { $0 / 100 }
        case .taps: return perDay(.taps)
        case .thumbClicks: return perDay(.thumbClicks)
        case .drags: return perDay(.drags)
        case .scrolls: return perDay(.scrolls)
        case .swipes: return perDay(.swipes)
        case .caught: return part(self[.caught], of: self[.glides])
        case .turnedBack: return part(self[.turnedBack], of: self[.scrolls])
        }
    }

    mutating func add(_ day: CountsStore.Day) {
        for (name, n) in day.trackpad ?? [:] {
            if let what = TrackpadCount(rawValue: name) { counts[what, default: 0] += n }
        }
        misses.add(day.misses ?? [])
        trips.add(day.trips ?? [])
        touches.add(day.touches ?? [])
    }
}

/// A day or a week of the trackpad's history.
public struct TrackpadPoint: Equatable, Identifiable, Sendable {
    /// The first of its days, as a day key.
    public let day: String
    public let totals: TrackpadTotals
    public var id: String { day }
}

/// How it went over time: by day at first, and by week once there is more than a month of it.
public struct TrackpadHistory: Equatable, Sendable {
    public let points: [TrackpadPoint]
    public let byWeek: Bool

    static let daysByDay = 35, weeks = 52

    init(_ days: [String: TrackpadTotals], now: Date, calendar: Calendar = .current) {
        let first = days.keys.min() ?? CountsStore.dayKey(now, calendar: calendar)
        let month = calendar.date(byAdding: .day, value: -Self.daysByDay, to: now).map { CountsStore.dayKey($0, calendar: calendar) } ?? ""
        byWeek = first <= month
        // Every day or week since the first, so that one without any leaves a gap.
        var keys: [String] = [], totals: [String: TrackpadTotals] = [:]
        let count = byWeek ? 7 * Self.weeks : Self.daysByDay
        for back in (0..<count).reversed() {
            guard let date = calendar.date(byAdding: .day, value: -back, to: now) else { continue }
            let day = CountsStore.dayKey(date, calendar: calendar)
            let start = byWeek ? calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? date : date
            let key = CountsStore.dayKey(start, calendar: calendar)
            guard day >= first else { continue }
            if keys.last != key { keys.append(key) }
            if let more = days[day] { totals[key, default: TrackpadTotals()].add(more) }
        }
        points = keys.map { TrackpadPoint(day: $0, totals: totals[$0] ?? TrackpadTotals()) }
    }
}

extension TrackpadTotals {
    mutating func add(_ more: TrackpadTotals) {
        for (what, n) in more.counts { counts[what, default: 0] += n }
        misses.add(more.misses.counts)
        trips.add(more.trips.counts)
        touches.add(more.touches.counts)
        days += more.days
        tripDays += more.tripDays
    }
}

extension CountsStore {
    /// What was done on the trackpad in a period.
    public func trackpad(_ period: Period, source: Source = .all, now: Date = Date()) -> TrackpadTotals {
        var total = TrackpadTotals()
        for day in trackpadDays(period, source: source, now: now).values { total.add(day) }
        return total
    }

    /// The same over time.
    public func trackpadHistory(source: Source = .all, now: Date = Date()) -> TrackpadHistory {
        TrackpadHistory(trackpadDays(.all, source: source, now: now), now: now)
    }

    /// Only the days it was used on.
    private func trackpadDays(_ period: Period, source: Source, now: Date) -> [String: TrackpadTotals] {
        var days: [String: TrackpadTotals] = [:]
        for (day, counts) in watched(period, source, now: now) {
            guard counts.trackpad != nil || counts.misses != nil || counts.trips != nil || counts.touches != nil else { continue }
            var totals = days[day] ?? TrackpadTotals()
            totals.add(counts)
            totals.days = 1
            totals.tripDays = totals.trips.count > 0 ? 1 : 0
            days[day] = totals
        }
        return days
    }
}
