import Foundation

/// The 32-byte reports exchanged with the keyboard. The firmware side is companion.c in the
/// "daily" keymap; keep the two in step.
public enum Wire {
    public static let magic: UInt8 = 0xC0
    public static let size = 32
    public static let perChunk = 13
    public static let awayPerChunk = 6
    public static let protocolVersion = 3
    /// Tap-duration bands the keyboard keeps per key: 25 ms each, the last one open-ended.
    public static let timingBands = 13
    public static let bandMs = 25
    /// The keyboard keeps counters for at most this many layers.
    public static let countedLayers = 8
    public static let routesPerChunk = 3
    /// Same-finger counts: 10 fingers x 3 sizes of jump.
    public static let fingerCounts = 30
    public static var fingerChunks: Int { (fingerCounts + perChunk - 1) / perChunk }

    public enum Command: UInt8 {
        case hello = 0x01, keymap = 0x02, counts = 0x03, setLayer = 0x04
        case awaySummary = 0x05, awayCounts = 0x06, awayClear = 0x07, boot = 0x08, timing = 0x09
        case routes = 0x0A, sameFinger = 0x0B, paste = 0x0C, collect = 0x0D, run = 0x0E, trackpad = 0x0F
        case layersEvent = 0x10, capsEvent = 0x11, recordingEvent = 0x12, pickerEvent = 0x13, pickerKeyEvent = 0x14, searchEvent = 0x15, talkEvent = 0x16, tryTrackpad = 0x17, trackpadMore = 0x18
        case notebookList = 0x20, notebookRead = 0x21, notebookFill = 0x22, notebookSave = 0x23, notebookForget = 0x24, unknown = 0xFF
    }

    /// What a keyboard says about itself, and how it is right now.
    public struct Hello: Equatable, Sendable {
        public var version = Wire.protocolVersion
        public var layers = 0, rows = 0, cols = 0, topLayer = 0
        public var state: UInt32 = 0
        public var caps = false, recording = false
        public var build: UInt32 = 0
        public var picker = false, search = false, talk = false, notebook = false, pictures = false
        /// It hands over everything it counted in answer to one request.
        public var countsAtOnce = false
        /// It counts runs of keys that type nothing.
        public var runs = false
        public var number: UInt8 = 0
        /// How many pages its notebook has.
        public var pages = 256
        /// The Toucan2's right half: which firmware it has, 0 if that isn't known, and whether that is another than goes with the left's.
        public var rightBuild: UInt32 = 0, otherRightHalf = false
        /// Nil for a keyboard without any, or with firmware that doesn't say.
        public var batteries: Batteries?
        /// Nil for a keyboard without a trackpad, or with firmware that doesn't say.
        public var trackpad: TrackpadNumbers?

        public init() {}
    }

    public enum Message: Equatable {
        case hello(Hello)
        case keymap(layer: Int, chunk: Int, keycodes: [UInt16])
        case counts(layer: Int, chunk: Int, kind: Int, counts: [UInt16])
        case setLayer(layer: Int, on: Bool)
        /// Totals the keyboard saved while the app wasn't listening; layerMask marks layers with any.
        case awaySummary(batch: UInt32, presses: UInt32, holds: UInt32, layerMask: UInt8, layers: Int)
        case awayCounts(layer: Int, chunk: Int, kind: Int, counts: [UInt32])
        case awayCleared(ok: Bool, batch: UInt32)
        case boot(ok: Bool)
        /// Tap durations of one key position in 25 ms bands, and its current tapping term.
        case timing(position: Int, term: Int, bands: [UInt16])
        case layers(topLayer: Int, state: UInt32)
        case caps(Bool)
        /// A recording (record and replay) started or ended. What it holds stays on the keyboard.
        case recording(Bool)
        /// Uses of modifier shortcuts and combos since last asked; `total` is how many there are in all.
        case routes(chunk: Int, total: Int, entries: [RouteUse])
        /// Same-finger presses in a row since last asked, finger * 3 + jump.
        case sameFinger(chunk: Int, counts: [UInt16])
        /// One of the runs since last asked, nil when there is none, and how many there are after it.
        case run(index: Int, left: Int, KeyRun?)
        /// What was done on the trackpad since last asked, in the order of TrackpadCount.
        case trackpad([UInt16])
        /// A part of what else it counted, and where that is in the list (see TrackpadMore).
        case trackpadMore(from: Int, [UInt16])
        /// Whether the trackpad took a setting to try.
        case triedTrackpad(which: Int, ok: Bool)
        /// V is being held for the clipboard picker, or no longer. `plain`: let go after Space, so
        /// the newest copy is to be pasted as plain text. `yours`: let go, and the paste is this app's.
        case picker(open: Bool, plain: Bool, yours: Bool = false)
        case pickerKey(position: Int)
        /// Num was tapped while V was held.
        case search
        /// The talk key is held, or let go of.
        case talk(Bool)
        case pasted(ok: Bool)
        /// Everything counted since last asked has been sent, in this many reports.
        case collected(reports: Int)
        /// Pages of the notebook in use, from `from` on; `next` is where to go on from.
        case notebookList(from: Int, next: Int, pages: [Int: PageName])
        case notebookRead(page: Int, at: Int, bytes: [UInt8])
        case notebookFilled(at: Int)
        /// A page is taken, and will be stored at the next pause in typing.
        case notebookSave(page: Int, ok: Bool)
        case notebookForgotten(page: Int)
        case unknown
    }

    /// Where a report to the Toucan2 carries the number from its last hello; it changes when you go to another
    /// computer, whose app has to say hello first. The Piantor gives none.
    static let numberAt = 31

    static func report(_ bytes: [UInt8]) -> [UInt8] {
        var report = [UInt8](repeating: 0, count: size)
        report[0] = magic
        for (i, byte) in bytes.enumerated() where i + 1 < size { report[i + 1] = byte }
        return report
    }

    /// `picker`: this app has a clipboard history for the keyboard's picker, which it can search.
    /// `talk`: it does the listening while the talk key is held. `pastes`: it does the next paste, too.
    /// `swipes`: the modifiers of the shortcuts for three fingers (see SwipeShortcuts); it also takes the trackpad's counts,
    /// those in TrackpadMore as well, which a keyboard keeps from an app that would lose them.
    /// `fineTrackpad`: it has the Mac go by the trackpad's fine steps.
    public static func hello(picker: Bool = false, talk: Bool = false, pastes: Bool = false, swipes: [UInt8]? = nil, fineTrackpad: Bool = false) -> [UInt8] {
        let offers: UInt8 = (picker ? 3 : 0) | (talk ? 4 : 0) | (pastes ? 8 : 0) | (swipes == nil ? 0 : 16 | 64) | (fineTrackpad ? 32 : 0)
        return report([Command.hello.rawValue, offers] + (swipes ?? []))
    }
    /// Tries a setting of the trackpad, by its number in the firmware (trackpad_try.c), until the keyboard restarts.
    public static func tryTrackpad(_ which: Int, _ value: Int) -> [UInt8] {
        report([Command.tryTrackpad.rawValue, UInt8(clamping: which), low(value), high(value)])
    }
    /// What won't end in a paste after all: a search closed without a choice, or nothing said.
    public enum Unpasted: UInt8 { case search = 1, talk = 2 }
    /// Presses Cmd + V on the keyboard, in answer to a key tapped in the picker, a paste left to this app or something said.
    public static func paste(forget: Unpasted? = nil) -> [UInt8] { report([Command.paste.rawValue, forget?.rawValue ?? 0]) }
    public static func keymap(layer: Int, chunk: Int) -> [UInt8] {
        report([Command.keymap.rawValue, UInt8(layer), UInt8(chunk)])
    }
    /// kind 0 = presses, 1 = held as a modifier or layer, 2 = held then Backspace, 3 = held alone.
    public static func counts(layer: Int, chunk: Int, kind: Int) -> [UInt8] {
        report([Command.counts.rawValue, UInt8(layer), UInt8(chunk), UInt8(kind)])
    }
    public static func setLayer(_ layer: Int, on: Bool) -> [UInt8] {
        report([Command.setLayer.rawValue, UInt8(layer), on ? 1 : 0])
    }

    public static func awaySummary() -> [UInt8] { report([Command.awaySummary.rawValue]) }
    public static func awayCounts(layer: Int, chunk: Int, kind: Int) -> [UInt8] {
        report([Command.awayCounts.rawValue, UInt8(layer), UInt8(chunk), UInt8(kind)])
    }
    /// Clears the away totals, but only if they are still the batch the app saved.
    public static func awayClear(batch: UInt32) -> [UInt8] {
        report([Command.awayClear.rawValue] + (0..<4).map { UInt8((batch >> (8 * UInt32($0))) & 0xFF) })
    }

    /// Asks for everything that was counted, all at once.
    public static func collect() -> [UInt8] { report([Command.collect.rawValue]) }

    /// Restarts the keyboard into its flashing drive, or the half of it that the cable isn't in.
    public static func boot(otherHalf: Bool = false) -> [UInt8] { report([Command.boot.rawValue] + Array("BOOT".utf8) + [otherHalf ? 1 : 0]) }
    public static func timing(position: Int) -> [UInt8] { report([Command.timing.rawValue, UInt8(position)]) }
    public static func routes(chunk: Int) -> [UInt8] { report([Command.routes.rawValue, UInt8(chunk)]) }
    public static func sameFinger(chunk: Int) -> [UInt8] { report([Command.sameFinger.rawValue, UInt8(chunk)]) }
    public static func run(index: Int) -> [UInt8] { report([Command.run.rawValue, UInt8(index)]) }
    static let runSteps = 8

    public static let pageSize = 4096
    static let perRead = 27
    /// How much of a page fits in a report, one byte less where the number takes the last one.
    static func perFill(numbered: Bool) -> Int { numbered ? 27 : 28 }
    private static func low(_ n: Int) -> UInt8 { UInt8(n & 0xFF) }
    private static func high(_ n: Int) -> UInt8 { UInt8(n >> 8 & 0xFF) }
    public static func notebookList(from: Int) -> [UInt8] { report([Command.notebookList.rawValue, low(from), high(from)]) }
    public static func notebookRead(page: Int, at: Int) -> [UInt8] { report([Command.notebookRead.rawValue, UInt8(page), low(at), high(at)]) }
    public static func notebookFill(at: Int, _ bytes: Data) -> [UInt8] { report([Command.notebookFill.rawValue, low(at), high(at)] + bytes) }
    public static func notebookSave(page: Int) -> [UInt8] { report([Command.notebookSave.rawValue, UInt8(page)]) }
    public static func notebookForget(page: Int) -> [UInt8] { report([Command.notebookForget.rawValue, UInt8(page)]) }

    static func u16(_ r: [UInt8], _ at: Int) -> UInt16 { UInt16(r[at]) | UInt16(r[at + 1]) << 8 }
    static func u32(_ r: [UInt8], _ at: Int) -> UInt32 {
        (0..<4).reduce(UInt32(0)) { $0 | UInt32(r[at + $1]) << (8 * UInt32($1)) }
    }

    /// Reads a report from the keyboard; nil if it isn't one of ours.
    public static func parse(_ r: [UInt8]) -> Message? {
        guard r.count >= size, r[0] == magic, let command = Command(rawValue: r[1]) else { return nil }
        switch command {
        case .hello:
            var hello = Hello()
            hello.version = Int(r[2])
            (hello.layers, hello.rows, hello.cols, hello.topLayer) = (Int(r[3]), Int(r[4]), Int(r[5]), Int(r[6]))
            hello.state = u32(r, 7)
            (hello.caps, hello.recording) = (r[11] != 0, r[12] != 0)
            hello.build = u32(r, 13)
            let has = { (bit: Int) in r[17] & (1 << bit) != 0 }
            (hello.picker, hello.search, hello.talk, hello.notebook, hello.pictures, hello.countsAtOnce) = (has(0), has(1), has(2), has(3), has(4), has(5))
            hello.runs = has(6)
            hello.number = r[18]
            hello.pages = r[19] == 0 ? 256 : Int(r[19])
            if has(7) {
                let level = { (at: Int) -> Int? in r[at] == 0 ? nil : Int(r[at]) }
                hello.batteries = Batteries(left: level(20), right: level(21), cables: Int(r[22]))
                (hello.otherRightHalf, hello.rightBuild) = (r[22] & 64 != 0, u32(r, 27))
            }
            if u16(r, 23) > 0, r[25] > 0, r[26] > 0 {
                hello.trackpad = TrackpadNumbers(perInch: Int(u16(r, 23)), perStep: Int(r[25]), everyMs: Int(r[26]))
            }
            return .hello(hello)
        case .keymap:
            let n = min(Int(r[4]), perChunk)
            return .keymap(layer: Int(r[2]), chunk: Int(r[3]), keycodes: (0..<n).map { u16(r, 5 + 2 * $0) })
        case .counts:
            let n = min(Int(r[5]), perChunk)
            return .counts(layer: Int(r[2]), chunk: Int(r[3]), kind: Int(r[4]), counts: (0..<n).map { u16(r, 6 + 2 * $0) })
        case .setLayer:
            return .setLayer(layer: Int(r[2]), on: r[3] != 0)
        case .awaySummary:
            return .awaySummary(batch: u32(r, 2), presses: u32(r, 6), holds: u32(r, 10), layerMask: r[14], layers: Int(r[15]))
        case .awayCounts:
            let n = min(Int(r[5]), awayPerChunk)
            return .awayCounts(layer: Int(r[2]), chunk: Int(r[3]), kind: Int(r[4]), counts: (0..<n).map { u32(r, 6 + 4 * $0) })
        case .awayClear:
            return .awayCleared(ok: r[2] != 0, batch: u32(r, 3))
        case .boot:
            return .boot(ok: r[2] != 0)
        case .timing:
            let n = min(Int(r[3]), timingBands)
            return .timing(position: Int(r[2]), term: Int(u16(r, 4)), bands: (0..<n).map { u16(r, 6 + 2 * $0) })
        case .routes:
            let n = min(Int(r[4]), routesPerChunk)
            return .routes(chunk: Int(r[2]), total: Int(r[3]), entries: (0..<n).map { i in
                let at = 5 + 8 * i
                return RouteUse(kind: Int(r[at]), mods: r[at + 1], key: u16(r, at + 2), result: u16(r, at + 4), count: Int(u16(r, at + 6)))
            })
        case .sameFinger:
            let n = min(Int(r[3]), perChunk)
            return .sameFinger(chunk: Int(r[2]), counts: (0..<n).map { u16(r, 4 + 2 * $0) })
        case .run:
            let steps = (0..<min(Int(r[4]), runSteps)).map { KeyRun.Step(u16(r, 7 + 3 * $0), times: Int(r[9 + 3 * $0])) }
            return .run(index: Int(r[2]), left: Int(r[3]), steps.isEmpty ? nil : KeyRun(steps, count: Int(u16(r, 5))))
        case .trackpad:
            return .trackpad(TrackpadCount.allCases.indices.map { u16(r, 2 + 2 * $0) })
        case .trackpadMore:
            return .trackpadMore(from: Int(r[2]), (0..<TrackpadMore.perReport).map { u16(r, 3 + 2 * $0) })
        case .tryTrackpad:
            return .triedTrackpad(which: Int(r[2]), ok: r[3] != 0)
        case .layersEvent:
            return .layers(topLayer: Int(r[2]), state: u32(r, 3))
        case .capsEvent:
            return .caps(r[2] != 0)
        case .recordingEvent:
            return .recording(r[2] != 0)
        case .pickerEvent:
            return .picker(open: r[2] != 0, plain: r[3] != 0, yours: r[4] != 0)
        case .pickerKeyEvent:
            return .pickerKey(position: Int(r[2]))
        case .searchEvent:
            return .search
        case .talkEvent:
            return .talk(r[2] != 0)
        case .paste:
            return .pasted(ok: r[2] != 0 || r[3] != 0)  // told to forget it, there was nothing to press
        case .collect:
            return .collected(reports: Int(r[2]))
        case .notebookList:
            let n = min(Int(r[4]), 2)
            return .notebookList(from: Int(u16(r, 2)), next: Int(u16(r, 5)), pages: (0..<n).reduce(into: [:]) { pages, i in
                let at = 7 + 11 * i
                pages[Int(r[at])] = PageName(mac: u32(r, at + 1), day: Int(u16(r, at + 9)), version: u32(r, at + 5))
            })
        case .notebookRead:
            return .notebookRead(page: Int(r[2]), at: Int(u16(r, 3)), bytes: Array(r[5..<(5 + perRead)]))
        case .notebookFill:
            return .notebookFilled(at: Int(u16(r, 2)))
        case .notebookSave:
            return .notebookSave(page: Int(r[2]), ok: r[3] != 0)
        case .notebookForget:
            return .notebookForgotten(page: Int(r[2]))
        case .unknown:
            return .unknown
        }
    }
}

/// One modifier shortcut (Ctrl + , gives {) or combo, and how often it was used.
public struct RouteUse: Equatable, Sendable, Codable {
    /// 0 for a modifier shortcut, 1 for a combo.
    public var kind: Int
    /// The modifiers asked for, left ones in the low four bits, right ones in the high four.
    public var mods: UInt8
    public var key: UInt16
    public var result: UInt16
    public var count: Int

    public init(kind: Int, mods: UInt8, key: UInt16, result: UInt16, count: Int) {
        self.kind = kind
        self.mods = mods
        self.key = key
        self.result = result
        self.count = count
    }

    /// Names the shortcut itself, whatever its count.
    public var id: String { "\(kind):\(mods):\(key):\(result)" }
}
