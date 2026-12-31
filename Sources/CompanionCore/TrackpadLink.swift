import Foundation

/// What the keyboard says about its trackpad, so that the Mac can have it go as far as its own.
public struct TrackpadNumbers: Equatable, Sendable {
    /// How many points of the pointer make an inch, and how many of those one step of scrolling.
    public var perInch: Int, perStep: Int
    /// Milliseconds from one of its reports to the next.
    public var everyMs: Int

    public init(perInch: Int, perStep: Int, everyMs: Int) {
        self.perInch = perInch
        self.perStep = perStep
        self.everyMs = everyMs
    }

    /// What Beekeeb's own settings make of it: also what firmware that doesn't say has, and what the keyboard goes back
    /// to while no app has the Mac go by its fine steps.
    public static let coarse = TrackpadNumbers(perInch: 627, perStep: 20, everyMs: 13)
}

/// What the trackpad counts, in the order of the firmware (struct trackpad_counts in feel.h).
public enum TrackpadCount: String, CaseIterable, Sendable {
    /// Clicks that the pointer was moved for; how many of those went too far first; the small moves after the big one; and
    /// the time those took until the click, in hundredths of a second.
    case aims, overshoots, corrections, settling
    case taps, drags, thumbClicks
    /// Glides are the scrolls that went on by themselves; caught are those that a finger stopped, and turned back is how
    /// often a scroll went the other way within a second.
    case scrolls, glides, caught, turnedBack
    case swipes
}

/// More that it counts, as one long list in the order of the firmware (struct trackpad_more in feel.h). It comes in parts,
/// each of which says where in the list it begins.
public enum TrackpadMore {
    static let misses = 0..<TrackpadMisses.size
    static let trips = misses.upperBound..<misses.upperBound + TrackpadTrips.size
    static let touches = trips.upperBound..<trips.upperBound + TouchMap.size
    public static let size = touches.upperBound
    /// How many fit in a report.
    public static let perReport = 14
}

/// What three fingers do: the keyboard presses the shortcut that this Mac has for it, as you may have changed them.
public enum SwipeShortcuts {
    /// The modifiers to go with the arrow up, down, left and right, as a keyboard sends them; `off` for one that is
    /// switched off, or isn't on an arrow key.
    public static let off: UInt8 = 0xFF

    /// `saved` is what macOS keeps in com.apple.symbolichotkeys. What was never changed isn't in there.
    public static func modifiers(from saved: [String: Any]?) -> [UInt8] {
        // Mission Control, the windows of the app in front, and the Space to the left and to the right.
        [("32", 126), ("33", 125), ("79", 123), ("81", 124)].map { id, arrow in
            guard let entry = saved?[id] as? [String: Any] else { return 1 }  // Ctrl
            guard (entry["enabled"] as? NSNumber)?.boolValue ?? true else { return off }
            guard let value = entry["value"] as? [String: Any] else { return 1 }
            guard let keys = value["parameters"] as? [NSNumber], keys.count == 3, keys[1].intValue == arrow else { return off }
            let held = keys[2].intValue
            return [(0x40000, 1), (0x20000, 2), (0x80000, 4), (0x100000, 8)].reduce(0) { held & $1.0 == 0 ? $0 : $0 | $1.1 }
        }
    }

    public static func ofThisMac() -> [UInt8] {
        modifiers(from: UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys"))
    }
}
