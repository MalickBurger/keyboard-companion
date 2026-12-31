import Foundation

/// What you can set about the Toucan2's trackpad. The keyboard forgets it when it restarts, so the app says it again.
public enum TrackpadDial: String, CaseIterable, Sendable {
    /// How fast scrolling is, in percent of the Mac's trackpad: macOS does this one, by how fine it takes the pad to be.
    case scrolling
    /// How long a page goes on after a flick: a third of its speed is left after this many milliseconds.
    case glide
    /// How far a resting finger may move before the pointer does, in the sensor's points.
    case still
    /// How long to hold still before moving drags, in milliseconds.
    case hold

    public var range: ClosedRange<Int> {
        switch self {
        case .scrolling: 50...150
        case .glide: 100...800
        case .still: 4...30
        case .hold: 250...850
        }
    }
    public var step: Int {
        switch self {
        case .scrolling: 5
        case .glide, .hold: 50
        case .still: 2
        }
    }
    /// What the firmware does by itself (toucan2/module).
    public var usual: Int {
        switch self {
        case .scrolling: 100
        case .glide: 400
        case .still: 14
        case .hold: 450
        }
    }

    public func text(_ value: Int) -> String {
        switch self {
        case .scrolling: value == 100 ? "As fast as on the Mac's trackpad" : "\(value)% of the Mac's trackpad"
        case .glide: String(format: "Slows to a third in %.2f s", Double(value) / 1000)
        case .still: String(format: "The pointer moves from %.2f mm on", Double(value) / 43)
        case .hold: String(format: "Rest a finger for %.2f s, then move", Double(value) / 1000)
        }
    }

    /// The number of the setting in the firmware (trackpad_try.c) and what it is to be there. None for what macOS does.
    public func setting(_ value: Int) -> (which: Int, value: Int)? {
        switch self {
        case .scrolling: nil
        case .glide: (16, value)
        case .still: (7, value)
        case .hold: (6, value - 150)  // on top of the longest tap
        }
    }
}

/// How each of them is set: what isn't in here is as usual.
public struct TrackpadDials: Equatable, Sendable {
    private var changed: [TrackpadDial: Int] = [:]

    public init() {}
    /// As kept in the app's settings; anything else in there is left out.
    public init(kept: [String: Any]?) {
        for (name, value) in kept ?? [:] {
            if let dial = TrackpadDial(rawValue: name), let value = value as? Int { self[dial] = value }
        }
    }
    public var kept: [String: Int] { Dictionary(uniqueKeysWithValues: changed.map { ($0.key.rawValue, $0.value) }) }

    public subscript(dial: TrackpadDial) -> Int {
        get { changed[dial] ?? dial.usual }
        set {
            let value = min(max(newValue, dial.range.lowerBound), dial.range.upperBound)
            changed[dial] = value == dial.usual ? nil : value
        }
    }
    public var areUsual: Bool { changed.isEmpty }

    /// What to tell a keyboard that was last told `before`; nil for one that has just connected, which may still have what
    /// another Mac set.
    public func settings(since before: TrackpadDials?) -> [(which: Int, value: Int)] {
        TrackpadDial.allCases.filter { before == nil || before?[$0] != self[$0] }.compactMap { $0.setting(self[$0]) }
    }
    /// What a half that restarted has forgotten.
    public var unusualSettings: [(which: Int, value: Int)] { settings(since: TrackpadDials()) }
}
