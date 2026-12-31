import Foundation
import IOKit.hidsystem

/// Has the Toucan2's trackpad move the pointer and scroll the way the Mac's own trackpad does. To macOS the pad is a
/// mouse: a slow finger moves the pointer more than twice as far as it would there, and each small step of scrolling
/// counts as a notch of a wheel. This hands macOS the curves of the Mac's own trackpad for it, and says that it is a
/// trackpad, so that it goes by the speeds set for those. It needs no permission, and lasts until the keyboard
/// connects again.
public final class TrackpadFeel {
    /// How fine the pad is and how often it reports, as the keyboard says.
    public var numbers = TrackpadNumbers.coarse {
        didSet { if numbers != oldValue { look() } }
    }
    /// How fast scrolling is, in percent of the Mac's trackpad.
    public var scrollSpeed = 100 {
        didSet { if scrollSpeed != oldValue { look() } }
    }
    /// How much more movement one of its reports holds than one of a Mac's trackpad, which sends 120 a second.
    public static func perReport(_ numbers: TrackpadNumbers) -> Double { 120 * Double(numbers.everyMs) / 1000 }

    /// What macOS keeps for the pointer, and in the same way for scrolling.
    private struct Part {
        let resolution, ownCurves, macsCurves, type, trackpad, mouse: String
        /// How fine macOS takes it to be by itself, in 65536ths.
        let usual: Int
        /// Those of the Mac's trackpad.
        var curves: [[String: Int]] = []
    }
    private static let pointer = Part(resolution: "HIDPointerResolution", ownCurves: "UserPointerAccelCurvesKey", macsCurves: "HIDAccelCurves",
                                      type: "HIDPointerAccelerationType", trackpad: "HIDTrackpadAcceleration", mouse: "HIDMouseAcceleration",
                                      usual: 400 << 16)
    private static let scrolling = Part(resolution: "HIDScrollResolution", ownCurves: "UserScrollAccelCurvesKey", macsCurves: "HIDScrollAccelCurves",
                                        type: "HIDScrollAccelerationType", trackpad: "HIDTrackpadScrollAcceleration", mouse: "HIDMouseScrollAcceleration",
                                        usual: 9 << 16)

    public var isOn: Bool {
        didSet {
            guard isOn != oldValue else { return }
            if isOn { look() } else { giveBack() }
        }
    }
    /// Whether this Mac has a trackpad to take after.
    public let isPossible: Bool
    private let parts: [Part]
    private var pads: [IOHIDServiceClient] = []
    /// What found the pads. Asking one of them anything once this is gone ends the app.
    private var client: IOHIDEventSystemClient?
    /// How many more times to search: a pad can turn up some seconds after the rest of its keyboard.
    private var searches = 0

    public init(isOn: Bool) {
        self.isOn = isOn
        parts = Self.withCurves([Self.pointer, Self.scrolling])
        isPossible = !parts.isEmpty
    }

    public func connected() {
        searches = 5
        look()
    }

    public func disconnected() {
        searches = 0
        pads = []
    }

    /// At every heartbeat: gives the curves to a pad that hasn't got them.
    public func look() {
        guard isOn, isPossible else { return }
        if searches > 0 {
            searches -= 1
            search()
        }
        for pad in pads {
            for part in parts where !has(pad, part) { set(pad, part, fine: fine(part), curves: curves(part), type: part.trackpad) }
        }
    }

    /// Whether this Mac has both curves. With one, the other would be far too fast for fine steps.
    public var takesFineSteps: Bool { parts.count == 2 }

    /// Whether macOS goes by the numbers now, for scrolling too: only then may the keyboard send steps that fine.
    public var isSet: Bool {
        isOn && takesFineSteps && !pads.isEmpty && pads.allSatisfy { pad in parts.allSatisfy { has(pad, $0) } }
    }

    private func fine(_ part: Part) -> Int { part.type == Self.scrolling.type ? Self.scrollFineness(numbers, speed: scrollSpeed) : numbers.perInch << 16 }
    /// How fine macOS is to take scrolling to be, in 65536ths of a step to the inch: the finer, the slower.
    public static func scrollFineness(_ numbers: TrackpadNumbers, speed: Int) -> Int { (numbers.perInch << 16) / numbers.perStep * 100 / speed }
    private func curves(_ part: Part) -> [[String: Int]] { Self.fitted(part.curves, perReport: Self.perReport(numbers)) }

    /// Back to what macOS does by itself, also when the app quits.
    public func giveBack() {
        for pad in pads {
            for part in parts where Self.value(part.type, of: pad) as? String == part.trackpad { set(pad, part, fine: part.usual, curves: [], type: part.mouse) }
        }
    }

    /// The same curves for a pad with more movement in each report: twice the movement in, twice the way out.
    public static func fitted(_ curves: [[String: Int]], perReport: Double) -> [[String: Int]] {
        // How each number has to change for that: a speed grows with it, a gain by the power it is raised to.
        let powers = ["HIDAccelTangentSpeedLinear": 1.0, "HIDAccelTangentSpeedParabolicRoot": 1.0,
                      "HIDAccelGainParabolic": -1.0 / 2, "HIDAccelGainCubic": -2.0 / 3, "HIDAccelGainQuartic": -3.0 / 4]
        return curves.map { curve in
            var fitted = curve
            for (name, power) in powers {
                if let value = curve[name] { fitted[name] = Int((Double(value) * pow(perReport, power)).rounded()) }
            }
            return fitted
        }
    }

    /// The full client: the one in Apple's headers may not change these. Looked up by name, so that a macOS without
    /// it leaves the pointer as it is and the app working.
    private static func makeClient() -> IOHIDEventSystemClient? {
        typealias Create = @convention(c) (CFAllocator?) -> Unmanaged<IOHIDEventSystemClient>?
        let anywhere = UnsafeMutableRawPointer(bitPattern: -2)
        guard let create = dlsym(anywhere, "IOHIDEventSystemClientCreate") else { return nil }
        return unsafeBitCast(create, to: Create.self)(nil)?.takeRetainedValue()
    }

    private static func services(_ client: IOHIDEventSystemClient?) -> [IOHIDServiceClient] {
        client.flatMap(IOHIDEventSystemClientCopyServices) as? [IOHIDServiceClient] ?? []
    }

    private static func value(_ name: String, of service: IOHIDServiceClient) -> Any? {
        IOHIDServiceClientCopyProperty(service, name as CFString)
    }

    /// With the curves of the Mac's trackpad, for those it has one for; none on a Mac without a trackpad.
    private static func withCurves(_ parts: [Part]) -> [Part] {
        let client = makeClient()
        return withExtendedLifetime(client) {
            for service in services(client) where value(pointer.type, of: service) as? String == pointer.trackpad {
                let found = parts.compactMap { part -> Part? in
                    guard let curves = value(part.macsCurves, of: service) as? [[String: Int]], !curves.isEmpty else { return nil }
                    var part = part
                    part.curves = curves
                    return part
                }
                if !found.isEmpty { return found }
            }
            return []
        }
    }

    /// A client only knows what was connected when it was made.
    private func search() {
        pads = []
        client = Self.makeClient()
        pads = Self.services(client).filter {
            Self.value(kIOHIDProductKey, of: $0) as? String == "Toucan" && IOHIDServiceClientConformsTo($0, 1, 2) != 0
        }
    }

    private func has(_ pad: IOHIDServiceClient, _ part: Part) -> Bool {
        guard Self.value(part.type, of: pad) as? String == part.trackpad, Self.value(part.resolution, of: pad) as? Int == fine(part) else { return false }
        return Self.value(part.ownCurves, of: pad) as? [[String: Int]] == curves(part)
    }

    /// The type last: macOS works the movement out again when it is set.
    private func set(_ pad: IOHIDServiceClient, _ part: Part, fine: Int, curves: [[String: Int]], type: String) {
        IOHIDServiceClientSetProperty(pad, part.resolution as CFString, fine as CFNumber)
        IOHIDServiceClientSetProperty(pad, part.ownCurves as CFString, curves as CFArray)
        IOHIDServiceClientSetProperty(pad, part.type as CFString, type as CFString)
    }
}
