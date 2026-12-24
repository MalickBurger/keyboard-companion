import Foundation

/// How the work is shared between fingers, hands and rows, worked out from per-key totals.
/// Which finger presses a key follows the columns (touch typing on a column-staggered board);
/// the two index fingers also take the inner column, the pinkies the outer one.
public struct FingerLoad: Equatable, Sendable {
    public enum Finger: Int, CaseIterable, Identifiable, Sendable {
        case leftPinky, leftRing, leftMiddle, leftIndex, leftThumb
        case rightThumb, rightIndex, rightMiddle, rightRing, rightPinky

        public var id: Int { rawValue }
        public var isLeft: Bool { rawValue < 5 }
        public var name: String {
            switch self {
            case .leftPinky, .rightPinky: "Pinky"
            case .leftRing, .rightRing: "Ring"
            case .leftMiddle, .rightMiddle: "Middle"
            case .leftIndex, .rightIndex: "Index"
            case .leftThumb, .rightThumb: "Thumb"
            }
        }
        public var fullName: String { "\(isLeft ? "Left" : "Right") \(name.lowercased())" }
    }

    public enum Row: Int, CaseIterable, Identifiable, Sendable {
        case top, home, bottom, thumbs
        public var id: Int { rawValue }
        public var name: String { ["Top row", "Home row", "Bottom row", "Thumbs"][rawValue] }
    }

    /// Where each switch sits on the left half, in millimetres, by matrix row (0-2 finger rows,
    /// 3 thumbs) and column (0 outer pinky to 5 inner index; thumbs use columns 3-5). Read from
    /// the switch footprints in beekeeb's published Piantor PCB (github.com/beekeeb/piantor,
    /// pcb/left/keyboard_pcb.kicad_pcb). The right half is its mirror image, so the same table
    /// serves both hands. Keys are 18 mm apart sideways and 17 mm apart up and down ("Choc
    /// spacing"); the columns are staggered by up to 17 mm. The Piantor Pro's own PCB isn't
    /// published; it has the same layout, Choc v1 switches included.
    static let columnX = [74.0, 92, 110, 128, 146, 164]
    static let columnTopY = [70.0, 70, 58, 53, 58, 60]
    static let rowPitch = 17.0
    static let thumbs: [Int: (x: Double, y: Double)] = [3: (141, 113), 4: (163, 114), 5: (184, 121)]

    /// A key's centre on its own half, in millimetres.
    public static func place(of key: PhysicalKey) -> (x: Double, y: Double) {
        let col = min(max(key.col, 0), 5)
        if key.isThumb { return thumbs[col] ?? thumbs[4]! }
        return (columnX[col], columnTopY[col] + rowPitch * Double(min(key.row % 4, 2)))
    }

    public private(set) var presses: [Finger: Int] = [:]
    /// Estimated travel in millimetres; see `init`.
    public private(set) var travel: [Finger: Double] = [:]
    public private(set) var rows: [Row: Int] = [:]

    public var total: Int { presses.values.reduce(0, +) }
    public var left: Int { presses.filter { $0.key.isLeft }.values.reduce(0, +) }
    public var right: Int { total - left }
    public var totalTravel: Double { travel.values.reduce(0, +) }
    public var busiest: Finger? { total > 0 ? Finger.allCases.max { presses[$0, default: 0] < presses[$1, default: 0] } : nil }

    public func share(_ finger: Finger) -> Double { total > 0 ? Double(presses[finger, default: 0]) / Double(total) : 0 }
    public func share(_ row: Row) -> Double { total > 0 ? Double(rows[row, default: 0]) / Double(total) : 0 }

    /// Matrix columns run pinky to index on both halves; column 0 is the outer pinky column and
    /// column 5 the inner index column. The bottom three keys of each half are the thumb's.
    public static func finger(for key: PhysicalKey) -> Finger {
        if key.isThumb { return key.isLeft ? .leftThumb : .rightThumb }
        let fromPinky = [0, 0, 1, 2, 3, 3][min(max(key.col, 0), 5)]
        return Finger(rawValue: key.isLeft ? fromPinky : 9 - fromPinky)!
    }

    public static func row(of key: PhysicalKey) -> Row {
        key.isThumb ? .thumbs : Row(rawValue: min(key.row % 4, 2))!
    }

    /// Where a finger rests: its home-row key, or the middle thumb key.
    public static func isHome(_ key: PhysicalKey) -> Bool {
        key.isThumb ? key.col == 4 : key.row % 4 == 1 && (1...4).contains(key.col)
    }

    /// Millimetres from a key to its finger's resting key, centre to centre.
    public static func reach(_ key: PhysicalKey, keys: [PhysicalKey] = Layout.keys) -> Double {
        let finger = finger(for: key)
        guard let home = keys.first(where: { isHome($0) && Self.finger(for: $0) == finger }) else { return 0 }
        let from = place(of: home), to = place(of: key)
        return ((to.x - from.x) * (to.x - from.x) + (to.y - from.y) * (to.y - from.y)).squareRoot()
    }

    /// `totals` is layer -> key position -> presses, as the store returns them; layers are added
    /// together, since a finger doesn't care which layer is on. Travel is an estimate: the order
    /// of presses isn't kept, so every press is counted as a trip from the finger's resting key
    /// to the key and back. Rolls along a row make the real figure smaller.
    public init(totals: [Int: [Int]], cols: Int, keys: [PhysicalKey] = Layout.keys) {
        for key in keys {
            let at = Layout.position(key, cols: cols)
            let count = totals.values.reduce(0) { $0 + (at < $1.count ? $1[at] : 0) }
            guard count > 0 else { continue }
            let finger = Self.finger(for: key)
            presses[finger, default: 0] += count
            travel[finger, default: 0] += 2 * Self.reach(key, keys: keys) * Double(count)
            rows[Self.row(of: key), default: 0] += count
        }
    }

    /// A distance for reading: millimetres up to a metre, then metres, then kilometres.
    public static func distance(_ mm: Double) -> String {
        if mm < 1000 { return "\(Int(mm.rounded())) mm" }
        let m = mm / 1000
        if m < 100 { return String(format: "%.1f m", m) }
        if m < 1000 { return "\(Int(m.rounded())) m" }
        return String(format: "%.2f km", m / 1000)
    }
}
