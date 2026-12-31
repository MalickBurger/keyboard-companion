import Foundation

/// How full the batteries in the Toucan2's halves are, in percent; nil for one the keyboard hasn't heard from.
public struct Batteries: Equatable, Sendable {
    public enum Half: String, CaseIterable, Codable, Sendable { case left = "Left", right = "Right" }

    public var left: Int?, right: Int?
    /// The cable in each half. With one in, the half's number says more than there is. The right half tells of its own
    /// only with firmware from January 2027 on, as both do of the charging.
    public var leftCable: Cable, rightCable: Cable

    /// `plugged`: there is one, and that is all that is known.
    public enum Cable: Sendable { case out, plugged, charging, full }

    public init(left: Int?, right: Int?, leftCable: Cable = .out, rightCable: Cable = .out) {
        (self.left, self.right, self.leftCable, self.rightCable) = (left, right, leftCable, rightCable)
    }

    public func cable(_ half: Half) -> Cable { half == .left ? leftCable : rightCable }

    /// What there is to go by: nothing for a half that has a cable in.
    func level(_ half: Half) -> Int? { cable(half) != .out ? nil : half == .left ? left : right }

    // MARK: As the keyboard tells it, and as it is kept

    /// The bits for the left half: whether there is a cable, it charges, it is full. The right half's are one up.
    private static let plugged = 1, charging = 4, full = 16
    static let rightBits = (plugged | charging | full) << 1

    init(left: Int?, right: Int?, cables bits: Int) {
        let cable = { (bits: Int) -> Cable in
            guard bits & Self.plugged != 0 else { return .out }
            return bits & Self.full != 0 ? .full : bits & Self.charging != 0 ? .charging : .plugged
        }
        self.init(left: left, right: right, leftCable: cable(bits), rightCable: cable(bits >> 1))
    }

    var cables: Int {
        let bits = { (cable: Cable) -> Int in
            switch cable {
            case .out: 0
            case .plugged: Self.plugged
            case .charging: Self.plugged | Self.charging
            case .full: Self.plugged | Self.full
            }
        }
        return bits(leftCable) | bits(rightCable) << 1
    }

    /// Both halves in a few words, such as "Left 82% · right 94%"; nil when nothing is known.
    public var line: String? {
        var parts: [String] = []
        for half in Half.allCases {
            let name = half.rawValue.lowercased()
            switch cable(half) {
            case .plugged: parts.append("\(name) on the cable")
            case .charging: parts.append("\(name) charging")
            case .full: parts.append("\(name) full")
            case .out: if let level = level(half) { parts.append("\(name) \(level)%") }
            }
        }
        guard let first = parts.first else { return nil }
        parts[0] = first.prefix(1).uppercased() + first.dropFirst()
        return parts.joined(separator: " · ")
    }
}

/// Says that a half is about to run out: once, and not again until it has been charged.
public struct BatteryWarning: Equatable, Codable, Sendable {
    /// Low enough to charge it the same day, and full enough again to have been charged.
    static let low = 20, charged = 30
    private var said: Set<Batteries.Half> = []

    public init() {}

    /// What to say now, if anything. `quiet`: you have just stopped typing. Without that it is kept for later.
    public mutating func look(_ batteries: Batteries, quiet: Bool, now: Date = Date(), runsOut: (Batteries.Half) -> Date? = { _ in nil }) -> String? {
        for half in said where (batteries.level(half) ?? 0) >= Self.charged { said.remove(half) }
        let low = Batteries.Half.allCases.filter { half in
            guard let level = batteries.level(half) else { return false }
            return level <= Self.low && !said.contains(half)
        }
        guard quiet, let half = low.first, let level = batteries.level(half) else { return nil }
        said.formUnion(low)
        if low.count > 1 { return "Both halves of the Toucan2 are low, charge them tonight" }
        var advice = "charge it tonight"
        if let end = runsOut(half) {
            let days = end.timeIntervalSince(now) / 86400
            if days >= 6 {
                advice = "about \(BatteryHistory.roughly(days)) left"
            } else if days >= 1.5 {
                advice = "runs out around \(end.formatted(.dateTime.weekday(.wide)))"
            }
        }
        return "\(half.rawValue) half is low (\(level)%), \(advice)"
    }
}
