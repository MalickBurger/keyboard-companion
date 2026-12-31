import Foundation

/// How full the Toucan2's batteries were at one moment. The totals file keeps those of a day as rows of numbers: the
/// minute of the day, left, right (-1 for one that isn't known), the cables (Batteries.cables), and the firmware.
public struct BatteryReading: Equatable, Sendable {
    public var at: Date
    public var batteries: Batteries
    /// Which firmware the keyboard had, 0 when it didn't say.
    public var build: UInt32

    public init(at: Date, _ batteries: Batteries, build: UInt32) {
        (self.at, self.batteries, self.build) = (at, batteries, build)
    }

    init?(_ row: [Int], on day: Date) {
        guard row.count == 5, (0..<1500).contains(row[0]) else { return nil }
        let level = { (n: Int) -> Int? in (1...100).contains(n) ? n : nil }
        at = day.addingTimeInterval(Double(row[0]) * 60)
        batteries = Batteries(left: level(row[1]), right: level(row[2]), cables: row[3])
        build = UInt32(clamping: row[4])
    }
}

/// What became of each charge of each half, and how long the present one will last.
public struct BatteryHistory: Equatable, Sendable {
    public typealias Half = Batteries.Half

    public struct Point: Equatable, Sendable {
        public let at: Date
        public let level: Int
    }

    /// From one time a half was charged to the next, or to now.
    public struct Charge: Equatable, Identifiable, Sendable {
        public let half: Half
        public let points: [Point]
        public let isCurrent: Bool
        /// Minutes of typing in it.
        public let typed: Int

        public var id: String { "\(half.rawValue) \(from.at.timeIntervalSince1970)" }
        public var from: Point { points[0] }
        public var to: Point { points[points.count - 1] }
        public var used: Int { max(0, from.level - to.level) }
        public var days: Double { to.at.timeIntervalSince(from.at) / 86400 }
        /// How long all of a charge would have lasted at this pace, in days; nil when too little was used to tell.
        public var wholeDays: Double? { used >= 20 && days >= 1 ? days * 100 / Double(used) : nil }
    }

    /// How far back to look.
    public enum Span: String, CaseIterable, Sendable {
        case halfDay = "12 hours", day = "24 hours", week = "7 days", month = "30 days", all = "All time"

        public var days: Double? {
            switch self {
            case .halfDay: 0.5
            case .day: 1
            case .week: 7
            case .month: 30
            case .all: nil
            }
        }
    }

    /// A half stops somewhere below this.
    static let empty = 5
    /// How much has to be used, and for how many days, before that says how fast it goes.
    public static let enoughUsed = 10, enoughDays = 2.0
    /// What counts for the pace: charges that lasted into the last so many days.
    static let paceDays = 30.0

    /// Of both halves, oldest first.
    public let charges: [Charge]
    /// The days on which the keyboard got new firmware.
    public let updates: [Date]
    private let now: Batteries?
    public func cable(_ half: Half) -> Batteries.Cable { now?.cable(half) ?? .out }
    public let asOf: Date

    public init(_ readings: [BatteryReading] = [], asOf: Date = Date(), typed: (Date, Date) -> Int = { _, _ in 0 }) {
        self.asOf = asOf
        now = readings.last?.batteries
        var charges: [Charge] = []
        for half in Half.allCases {
            let runs = Self.runs(of: half, in: readings)
            for (i, points) in runs.enumerated() {
                let minutes = typed(points[0].at, points[points.count - 1].at)
                charges.append(Charge(half: half, points: points, isCurrent: i == runs.count - 1, typed: minutes))
            }
        }
        self.charges = charges.sorted { ($0.from.at, $1.half.rawValue) < ($1.from.at, $0.half.rawValue) }

        var updates: [Date] = [], build: UInt32 = 0
        for reading in readings where reading.build != 0 {
            if build != 0, reading.build != build {
                if let last = updates.last, Calendar.current.isDate(last, inSameDayAs: reading.at) { updates.removeLast() }
                updates.append(reading.at)
            }
            build = reading.build
        }
        self.updates = updates
    }

    /// The levels of one half, from each time it was charged. A battery that rests gains a few percent, so without a
    /// cable that we know of it takes a rise of ten to be a charge.
    private static func runs(of half: Half, in readings: [BatteryReading]) -> [[Point]] {
        var runs: [[Point]] = []
        var low = 0, climbs = true, cable = false
        for reading in readings {
            if reading.batteries.cable(half) != .out {
                cable = true
                continue
            }
            guard let level = reading.batteries.level(half) else { continue }
            let point = Point(at: reading.at, level: level), last = runs.count - 1
            if last < 0 {
                runs = [[point]]
                low = level
            } else if climbs, level >= runs[last][0].level {
                // Still charging, so what is used starts from here.
                runs[last] = [point]
                low = level
            } else if level >= low + (cable ? 3 : 10) {
                // It was charging already while it rose to here.
                while runs[last].count > 1, runs[last][runs[last].count - 1].level > runs[last][runs[last].count - 2].level { runs[last].removeLast() }
                runs.append([point])
                (low, climbs) = (level, true)
            } else {
                if level <= runs[last][0].level - 3 { climbs = false }
                runs[last].append(point)
                low = min(low, level)
            }
            cable = false
        }
        return runs
    }

    public func current(_ half: Half) -> Charge? { charges.last { $0.half == half } }

    /// How much of a half's charge goes in a day, in percent; nil until there is enough to go by.
    public func pace(_ half: Half) -> Double? {
        var used = 0, days = 0.0
        for charge in charges where charge.half == half && asOf.timeIntervalSince(charge.to.at) < Self.paceDays * 86400 {
            used += charge.used
            days += charge.days
        }
        return used >= Self.enoughUsed && days >= Self.enoughDays ? Double(used) / days : nil
    }

    /// When a half runs out, if you go on like this. Nil while it charges, or when that can't be told yet.
    public func runsOut(_ half: Half) -> Date? {
        guard cable(half) == .out, let last = current(half)?.to, let pace = pace(half) else { return nil }
        return last.at.addingTimeInterval(Double(max(0, last.level - Self.empty)) / pace * 86400)
    }

    public func daysLeft(_ half: Half) -> Double? { runsOut(half).map { max(0, $0.timeIntervalSince(asOf) / 86400) } }

    /// Where a span begins. All of it is a week at least, so that the first days don't fill the whole width.
    public func start(of span: Span) -> Date {
        if let days = span.days { return asOf.addingTimeInterval(-days * 86400) }
        return min(charges.first?.from.at ?? asOf, asOf.addingTimeInterval(-7 * 86400))
    }

    /// The hours to name below a day or less: even ones, and none so near the edge that it wouldn't fit. Nil for longer.
    public func hours(of span: Span, calendar: Calendar = .current) -> [Date]? {
        guard let days = span.days, days <= 1 else { return nil }
        let start = start(of: span), edge = days * 86400 / 40, every = span == .halfDay ? 2 : 4
        guard let first = calendar.dateInterval(of: .hour, for: start)?.start else { return [] }
        // In small steps, here and below, for Swift 6.2.
        let earliest = start.addingTimeInterval(edge), latest = asOf.addingTimeInterval(-edge)
        let last = Int(days * 24) + 1
        var hours: [Date] = []
        for hour in 0...last {
            let at = first.addingTimeInterval(Double(hour) * 3600)
            guard at >= earliest, at <= latest else { continue }
            if calendar.component(.hour, from: at) % every == 0 { hours.append(at) }
        }
        return hours
    }

    /// The line of a charge from a moment on. One that began before that comes in at the edge, as high as it was then.
    public static func line(of charge: Charge, from start: Date) -> [Point] {
        guard let next = charge.points.firstIndex(where: { $0.at >= start }) else { return [] }
        let points = Array(charge.points[next...])
        guard next > 0, points[0].at > start else { return points }
        let before = charge.points[next - 1], after = points[0]
        let part = start.timeIntervalSince(before.at) / after.at.timeIntervalSince(before.at)
        let change: Double = Double(after.level - before.level) * part
        var line = [Point(at: start, level: before.level + Int(change.rounded()))]
        line += points
        return line
    }

    /// The new firmware that a moment on the chart is about: within a 60th of what is shown, and half a day at most.
    public func update(at date: Date, since start: Date) -> Date? {
        let near = min(43200, asOf.timeIntervalSince(start) / 60)
        return updates.filter { abs($0.timeIntervalSince(date)) <= near }.min { abs($0.timeIntervalSince(date)) < abs($1.timeIntervalSince(date)) }
    }

    /// How full a half was at a moment: as at the last reading before it.
    public func level(_ half: Half, at date: Date) -> Int? {
        for charge in charges.reversed() where charge.half == half && charge.from.at <= date {
            return charge.points.last { $0.at <= date }?.level
        }
        return nil
    }

    /// A length of time in round words, such as "9 days" or "5 weeks".
    public static func roughly(_ days: Double) -> String {
        if days < 1.5 { return "1 day" }
        if days < 14 { return "\(Int(days.rounded())) days" }
        if days < 60 { return "\(Int((days / 7).rounded())) weeks" }
        return "\(Int((days / 30.4).rounded())) months"
    }
}
