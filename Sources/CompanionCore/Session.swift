import Foundation

/// Everything one collection brings back. Counts are [layer][position]; timing is by position.
public struct CollectedTotals: Equatable, Sendable {
    public var presses: [[UInt16]]
    public var holds: [[UInt16]]
    /// Held as a modifier or layer, and the very next key was Backspace: a likely misfire.
    public var heldThenBackspace: [[UInt16]]
    /// Held past the tapping term with no other key, so its letter was lost.
    public var heldAlone: [[UInt16]]
    /// Pressed, and the very next key was Backspace: a likely mistake.
    public var thenBackspace: [[UInt16]]
    /// Whether the keyboard reported that count at all (older firmware doesn't).
    public var countsMistakes = false
    /// Tap durations per position, in Wire.timingBands bands of Wire.bandMs.
    public var tapBands: [Int: [UInt16]] = [:]
    /// The tapping term each dual-role position currently uses, in ms.
    public var terms: [Int: Int] = [:]
    /// Every modifier shortcut and combo the keyboard has, with its uses since last asked.
    public var routes: [RouteUse] = []
    /// How many the keyboard has: an answer may have got lost. Nil if it didn't say.
    public var routesInAll: Int?
    /// Same-finger presses in a row, finger * 3 + jump; empty if the keyboard doesn't count them.
    public var sameFinger: [UInt16] = []
    /// Runs of keys that type nothing, and whether the keyboard counts them.
    public var runs: [KeyRun] = []
    public var countsRuns = false
    /// What was done on the trackpad, in the order of TrackpadCount; empty if nothing was.
    public var trackpad: [UInt16] = []
    /// What else was counted there, in the order of TrackpadMore; empty if nothing was.
    public var trackpadMore: [UInt16] = []

    public init(layers: Int, positions: Int) {
        let empty = Array(repeating: Array(repeating: UInt16(0), count: positions), count: layers)
        presses = empty
        holds = empty
        heldThenBackspace = empty
        heldAlone = empty
        thenBackspace = empty
    }
}

/// The conversation with one connected keyboard: say hello, fetch the keymap, follow layer
/// changes, collect press totals. Requests go one at a time; the transport is injected so the
/// logic can be tested without a keyboard.
public final class KeyboardSession {
    public enum State: Equatable {
        case disconnected
        /// Connected, but no answer yet (or old firmware without the companion link).
        case connecting
        case ready
        /// The firmware speaks a different protocol version.
        case outdated(Int)
    }

    public private(set) var state = State.disconnected
    public private(set) var layerCount = 0
    public private(set) var rows = 0
    public private(set) var cols = 0
    /// keymap[layer][row * cols + col]
    public private(set) var keymap: [[UInt16]] = []
    public private(set) var topLayer = 0
    public private(set) var layerState: UInt32 = 0
    public private(set) var capsWord = false
    /// The keyboard is recording keys for its Replay key.
    public private(set) var recording = false
    /// Whether the keyboard counts shortcut routes and same-finger presses: nil until asked,
    /// false for firmware from before it did.
    public private(set) var countsRoutes: Bool?
    /// Whether the keyboard counts presses followed by Backspace: nil until asked.
    public private(set) var countsMistakes: Bool?
    /// Which version of the keymap folder the firmware was built from (see Firmware.fingerprint);
    /// 0 for firmware that doesn't say.
    public private(set) var build: UInt32 = 0
    /// Whether the firmware has the clipboard picker (V kept down with Cmd).
    public private(set) var hasPicker = false
    /// Whether the firmware opens the search (Num while V is held).
    public private(set) var hasSearch = false
    /// Whether the firmware tells the app about the talk key.
    public private(set) var hasTalk = false
    /// Whether the keyboard keeps pages of totals that the app gives it (see Notebook).
    public private(set) var hasNotebook = false
    /// Whether the firmware has Enter + G, and leaves a paste to the app when told to.
    public private(set) var hasPictures = false
    /// How full its batteries were at the last hello; nil if it has none or doesn't say.
    public private(set) var batteries: Batteries?
    /// How fine its trackpad can be; nil if it has none or doesn't say.
    public private(set) var trackpad: TrackpadNumbers?
    /// The Toucan2's right half: which firmware it has, 0 if that isn't known, and whether that is another than goes with
    /// the left half's.
    public private(set) var rightBuild: UInt32 = 0
    public private(set) var otherRightHalf = false
    /// How many pages its notebook has, and how much of one fits in a report.
    public private(set) var notebookPages = 256
    var perFill: Int { Wire.perFill(numbered: number != 0) }
    private var countsAtOnce = false
    private var countsRuns = false
    /// Counts the connections, so that a keyboard that was plugged into another Mac meanwhile, or used on it over
    /// Bluetooth, isn't taken to be as it was before.
    public private(set) var connection = 0
    /// Whether the app keeps a clipboard history; the keyboard is told with every hello.
    public var offersPicker = false
    /// Whether the app listens itself while the talk key is held; told the same way.
    public var takesTalk = false
    /// Whether the app wants to do the next paste itself; told the same way.
    public var takesPaste = false
    /// The modifiers for swipes of three fingers (see SwipeShortcuts); told the same way.
    public var swipes: [UInt8]?
    /// Whether the app has the Mac go by the trackpad's fine steps; told the same way.
    public var fineTrackpad = false

    /// How often to say hello, in seconds: at every heartbeat, or less often to spare a battery.
    public var helloEvery: TimeInterval = 0

    public var send: ([UInt8]) -> Bool
    public var changed: () -> Void = {}
    /// Something was done on this keyboard, told before what it was. `asks`: it is for the app to act on.
    public var used: (_ asks: Bool) -> Void = { _ in }
    /// The keyboard is ready, or is back from another computer.
    public var begun: () -> Void = {}
    /// Everything counted since the last collection.
    public var collected: (CollectedTotals) -> Void = { _ in }
    /// Totals the keyboard counted while the app wasn't listening. Save them before returning:
    /// on true the keyboard is told to clear them; on false it keeps them for the next time.
    public var awayCollected: (_ batch: UInt32, _ presses: [[UInt32]], _ holds: [[UInt32]]) -> Bool = { _, _, _ in false }
    /// Whether this batch of away totals was already saved (its clear didn't reach the keyboard).
    public var awayAlreadySaved: (_ batch: UInt32, _ total: Int) -> Bool = { _, _ in false }

    /// V is held for the clipboard picker, or let go of; and a key was tapped meanwhile.
    public var pickerChanged: (_ open: Bool, _ plain: Bool, _ yours: Bool) -> Void = { _, _, _ in }
    public var pickerKey: (_ position: Int) -> Void = { _ in }
    public var searchAsked: () -> Void = {}
    /// The talk key is held, or let go of.
    public var talkChanged: (_ on: Bool) -> Void = { _ in }
    /// An answer about the notebook.
    public var notebookAnswered: (Wire.Message) -> Void = { _ in }
    /// Whether the keyboard pressed Cmd + V when asked to.
    public var pasted: (_ ok: Bool) -> Void = { _ in }

    private var queue: [[UInt8]] = []
    private var inFlight: [UInt8]?
    private var sentAt = Date.distantPast
    private var saidHelloAt = Date.distantPast
    /// What the keyboard wants to see on every report (see Wire.numberAt); 0 for none.
    private var number: UInt8 = 0
    /// Keymap chunks and away totals still to come, as requests, so one that arrives twice (late,
    /// after it was asked for again) isn't taken for another.
    private var keymapWanted: Set<[UInt8]> = []
    private var awayWanted: Set<[UInt8]> = []
    private var countRepliesLeft = 0
    private var collection = CollectedTotals(layers: 0, positions: 0)
    private var awayBatch: UInt32 = 0
    private var awayPresses: [[UInt32]] = []
    private var awayHolds: [[UInt32]] = []

    public init(send: @escaping ([UInt8]) -> Bool) {
        self.send = send
    }

    public var positions: Int { rows * cols }
    public var chunks: Int { positions == 0 ? 0 : (positions + Wire.perChunk - 1) / Wire.perChunk }
    public var isCollecting: Bool { countRepliesLeft > 0 }
    /// Positions that are a dual-role (tap/hold) key on some layer.
    public var dualRolePositions: [Int] {
        (0..<positions).filter { at in keymap.contains { at < $0.count && Keycodes.isDualRole($0[at]) } }
    }
    var awayChunks: Int { positions == 0 ? 0 : (positions + Wire.awayPerChunk - 1) / Wire.awayPerChunk }
    /// Requests that are part of a collection: each must be answered, or given up on, before it is done.
    private static let counted = Set([Wire.Command.counts, .timing, .routes, .sameFinger, .run, .trackpad, .trackpadMore, .collect].map(\.rawValue))
    private static let extras = Set([Wire.Command.routes, .sameFinger].map(\.rawValue))
    /// Requests that change nothing on the keyboard if repeated, so a lost one is sent again.
    private static let retried = Set([Wire.Command.keymap, .awaySummary, .awayCounts, .awayClear,
                                      .notebookList, .notebookRead, .notebookFill, .notebookSave, .notebookForget].map(\.rawValue))
    /// How many bytes after the command a reply repeats from its request, to tell which it answers.
    private static let echoed: [UInt8: Int] = [Wire.Command.keymap.rawValue: 2, Wire.Command.counts.rawValue: 3, Wire.Command.awayCounts.rawValue: 3,
                                               Wire.Command.timing.rawValue: 1, Wire.Command.routes.rawValue: 1, Wire.Command.sameFinger.rawValue: 1,
                                               Wire.Command.run.rawValue: 1,
                                               Wire.Command.notebookList.rawValue: 2, Wire.Command.notebookRead.rawValue: 3, Wire.Command.notebookFill.rawValue: 2,
                                               Wire.Command.notebookSave.rawValue: 1, Wire.Command.notebookForget.rawValue: 1]

    private static func answers(_ report: [UInt8], _ request: [UInt8]) -> Bool {
        report[1] == Wire.Command.unknown.rawValue || report[1..<(2 + echoed[request[1], default: 0])] == request[1..<(2 + echoed[request[1], default: 0])]
    }

    public func connected() {
        reset()
        connection += 1
        state = .connecting
        enqueue(hello)
        changed()
    }

    public func disconnected() {
        reset()
        state = .disconnected
        changed()
    }

    private func reset() {
        queue = []
        inFlight = nil
        number = 0
        layerCount = 0
        rows = 0
        cols = 0
        keymap = []
        topLayer = 0
        layerState = 0
        countsRoutes = nil
        countsMistakes = nil
        capsWord = false
        recording = false
        build = 0
        hasPicker = false
        hasSearch = false
        hasTalk = false
        hasNotebook = false
        hasPictures = false
        batteries = nil
        trackpad = nil
        fineTrackpad = false
        (rightBuild, otherRightHalf) = (0, false)
        countsAtOnce = false
        countsRuns = false
        collection = CollectedTotals(layers: 0, positions: 0)
        keymapWanted = []
        awayWanted = []
        countRepliesLeft = 0
        awayPresses = []
        awayHolds = []
    }

    /// Call every few seconds: keeps the keyboard sending events and retries lost requests.
    public func heartbeat(now: Date = Date()) {
        guard state != .disconnected else { return }
        if let request = inFlight, abs(now.timeIntervalSince(sentAt)) > 1.5 {
            inFlight = nil
            if Self.counted.contains(request[1]) { countReplied() }
            if Self.retried.contains(request[1]) { queue.insert(request, at: 0) }  // safe to ask again
        }
        if abs(now.timeIntervalSince(saidHelloAt)) >= helloEvery, !queue.contains(where: { $0[1] == Wire.Command.hello.rawValue }) { enqueue(hello, now: now) }
        pump(now: now)
    }

    private var hello: [UInt8] { Wire.hello(picker: offersPicker, talk: takesTalk, pastes: takesPaste, swipes: swipes, fineTrackpad: fineTrackpad) }

    /// Tells the keyboard at once what the app does for it now, ahead of anything waiting.
    public func tellOffers() {
        guard state == .ready else { return }
        queue.removeAll { $0[1] == Wire.Command.hello.rawValue }
        queue.insert(hello, at: 0)
        pump()
    }

    /// The app quits, and with it goes what it did for the trackpad. There is no time to wait for an answer.
    public func leaveTrackpad() {
        guard fineTrackpad else { return }
        fineTrackpad = false
        _ = deliver(hello)
    }

    public func tryTrackpad(_ which: Int, _ value: Int) {
        if state == .ready { enqueue(Wire.tryTrackpad(which, value)) }
    }

    /// Asks for the press totals; `collected` is called once all replies are in.
    public func collectCounts() {
        guard state == .ready, !isCollecting else { return }
        if countsAtOnce {
            // One request, for the battery's sake. What arrives after the time is up counts the next time.
            countRepliesLeft = 1
            enqueue(Wire.collect())
            checkAway()
            return
        }
        let layers = min(layerCount, Wire.countedLayers)
        collection = CollectedTotals(layers: layers, positions: positions)
        var requests: [[UInt8]] = []
        for layer in 0..<layers {
            // Misfires only happen on layers that have tap/hold keys.
            let hasDualRole = layer < keymap.count && keymap[layer].contains(where: Keycodes.isDualRole)
            for chunk in 0..<chunks {
                for kind in (hasDualRole ? 0...3 : 0...1) { requests.append(Wire.counts(layer: layer, chunk: chunk, kind: kind)) }
                if countsMistakes != false { requests.append(Wire.counts(layer: layer, chunk: chunk, kind: 4)) }
            }
        }
        requests += dualRolePositions.map { Wire.timing(position: $0) }
        if countsRoutes != false {
            // The first chunk of routes says how many there are; the rest are asked for as it arrives.
            requests.append(Wire.routes(chunk: 0))
            requests += (0..<Wire.fingerChunks).map { Wire.sameFinger(chunk: $0) }
        }
        if countsRuns { requests.append(Wire.run(index: 0)) }  // as with routes
        countRepliesLeft = requests.count
        for request in requests { enqueue(request) }
        checkAway()
    }

    /// Asks whether the keyboard holds away totals; they are fetched, handed to `awayCollected`
    /// and then cleared on the keyboard.
    public func checkAway() {
        guard state == .ready, awayWanted.isEmpty,
              inFlight?[1] != Wire.Command.awaySummary.rawValue,
              !queue.contains(where: { $0[1] == Wire.Command.awaySummary.rawValue }) else { return }
        enqueue(Wire.awaySummary())
    }

    private func becameReady() {
        state = .ready
        if countsAtOnce { collection = CollectedTotals(layers: layerCount, positions: positions) }
        changed()
        begun()
        checkAway()
    }

    /// Restarts the keyboard into its flashing drive (it disconnects straight after), or its other half.
    @discardableResult
    public func restartIntoFlashing(otherHalf: Bool = false) -> Bool {
        guard state == .ready else { return false }
        enqueue(Wire.boot(otherHalf: otherHalf))
        return true
    }

    public func setLayer(_ layer: Int, on: Bool) {
        guard state == .ready else { return }
        enqueue(Wire.setLayer(layer, on: on))
    }

    /// Has the keyboard press Cmd + V. It goes ahead of anything waiting: you are looking at it.
    public func paste() {
        guard state == .ready, deliver(Wire.paste()) else { return pasted(false) }
    }

    /// The search was closed without a choice, or nothing was said.
    public func forgetPaste(_ what: Wire.Unpasted) {
        if state == .ready { _ = deliver(Wire.paste(forget: what)) }
    }

    /// Sends a request about the notebook; `notebookAnswered` gets the answer.
    func askNotebook(_ request: [UInt8]) { enqueue(request) }

    private func enqueue(_ request: [UInt8], now: Date = Date()) {
        queue.append(request)
        pump(now: now)
    }

    private func deliver(_ request: [UInt8]) -> Bool {
        var report = request
        if number != 0 { report[Wire.numberAt] = number }
        return send(report)
    }

    private func pump(now: Date = Date()) {
        guard inFlight == nil, !queue.isEmpty else { return }
        let request = queue.removeFirst()
        if request[1] == Wire.Command.hello.rawValue { saidHelloAt = now }
        if deliver(request) {
            inFlight = request
            sentAt = now
        } else if Self.counted.contains(request[1]) {
            countReplied()
        } else if Self.retried.contains(request[1]) || request[1] == Wire.Command.setLayer.rawValue {
            queue.insert(request, at: 0)  // at the next heartbeat
        }
    }

    public func receive(_ report: [UInt8]) {
        guard let message = Wire.parse(report) else { return }
        // Events can arrive at any time; replies answer the request in flight.
        switch message {
        case let .layers(top, layers):
            used(false)
            topLayer = top
            layerState = layers
            changed()
            return
        case let .caps(on):
            used(false)
            capsWord = on
            changed()
            return
        case let .recording(on):
            used(false)
            recording = on
            changed()
            return
        case let .picker(open, plain, yours):
            used(true)
            pickerChanged(open, plain, yours)
            return
        case let .pickerKey(position):
            used(true)
            pickerKey(position)
            return
        case .search:
            used(true)
            searchAsked()
            return
        case let .talk(on):
            used(true)
            talkChanged(on)
            return
        case let .pasted(ok):
            // Sent outside the queue, so it answers nothing in it.
            pasted(ok)
            return
        default:
            break
        }
        let answered = inFlight.flatMap { Self.answers(report, $0) ? $0 : nil }
        if answered != nil { inFlight = nil }
        switch message {
        case let .hello(said):
            guard said.version == Wire.protocolVersion else {
                state = .outdated(said.version)
                changed()
                break
            }
            topLayer = said.topLayer
            layerState = said.state
            capsWord = said.caps
            recording = said.recording
            build = said.build
            hasPicker = said.picker
            hasSearch = said.search
            hasTalk = said.talk
            hasNotebook = said.notebook
            notebookPages = said.pages
            hasPictures = said.pictures
            batteries = said.batteries
            trackpad = said.trackpad
            (rightBuild, otherRightHalf) = (said.rightBuild, said.otherRightHalf)
            countsAtOnce = said.countsAtOnce
            countsRuns = said.runs
            if said.number != number {
                // It only listens to reports with its number on, so say hello again with this one.
                number = said.number
                if number != 0 { queue.insert(hello, at: 0) }
                if state == .ready {
                    connection += 1
                    begun()
                }
            }
            if state != .ready && keymapWanted.isEmpty {
                layerCount = said.layers
                rows = said.rows
                cols = said.cols
                keymap = Array(repeating: Array(repeating: 0, count: rows * cols), count: layerCount)
                for layer in 0..<layerCount {
                    for chunk in 0..<chunks {
                        let request = Wire.keymap(layer: layer, chunk: chunk)
                        queue.append(request)
                        keymapWanted.insert(request)
                    }
                }
                if keymapWanted.isEmpty { becameReady() }
            }
            changed()
        case let .keymap(layer, chunk, keycodes):
            guard layer < keymap.count else { break }
            for (i, keycode) in keycodes.enumerated() {
                let at = chunk * Wire.perChunk + i
                if at < positions { keymap[layer][at] = keycode }
            }
            keymapWanted.remove(Wire.keymap(layer: layer, chunk: chunk))
            if keymapWanted.isEmpty, state == .connecting { becameReady() }
        case let .counts(layer, chunk, kind, counts) where countsAtOnce:
            guard layer < collection.presses.count else { break }
            let kinds: [WritableKeyPath<CollectedTotals, [[UInt16]]>] = [\.presses, \.holds, \.heldThenBackspace, \.heldAlone, \.thenBackspace]
            if kind < kinds.count { Self.add(counts, at: chunk * Wire.perChunk, to: &collection[keyPath: kinds[kind]][layer]) }
        case let .timing(position, term, bands) where countsAtOnce:
            guard position < positions else { break }
            Self.add(bands, at: 0, to: &collection.tapBands[position, default: Array(repeating: 0, count: Wire.timingBands)])
            collection.terms[position] = term
        case let .routes(_, total, entries) where countsAtOnce:
            for entry in entries {
                if let at = collection.routes.firstIndex(where: { $0.id == entry.id }) { collection.routes[at].count += entry.count } else { collection.routes.append(entry) }
            }
            collection.routesInAll = total
        case let .sameFinger(chunk, counts) where countsAtOnce:
            if collection.sameFinger.isEmpty { collection.sameFinger = Array(repeating: 0, count: Wire.fingerCounts) }
            Self.add(counts, at: chunk * Wire.perChunk, to: &collection.sameFinger)
        case let .run(_, _, run) where countsAtOnce:
            if let run { collection.runs.append(run) }
        case let .trackpad(counts):
            if collection.trackpad.isEmpty { collection.trackpad = Array(repeating: 0, count: TrackpadCount.allCases.count) }
            Self.add(counts, at: 0, to: &collection.trackpad)
        case let .trackpadMore(from, counts):
            if collection.trackpadMore.isEmpty { collection.trackpadMore = Array(repeating: 0, count: TrackpadMore.size) }
            Self.add(counts, at: from, to: &collection.trackpadMore)
        case .collected:
            countsMistakes = true
            countsRoutes = true
            if answered != nil { countReplied() }
        case let .counts(layer, chunk, kind, counts):
            if kind == 4 {
                // Firmware from before mistakes were counted answers with nothing.
                countsMistakes = !counts.isEmpty
                if !counts.isEmpty { collection.countsMistakes = true }
            }
            if layer < collection.presses.count {
                for (i, count) in counts.enumerated() {
                    let at = chunk * Wire.perChunk + i
                    guard at < positions else { continue }
                    switch kind {
                    case 0: collection.presses[layer][at] = count
                    case 1: collection.holds[layer][at] = count
                    case 2: collection.heldThenBackspace[layer][at] = count
                    case 3: collection.heldAlone[layer][at] = count
                    case 4: collection.thenBackspace[layer][at] = count
                    default: break
                    }
                }
            }
            if answered != nil { countReplied() }
        case let .timing(position, term, bands):
            if position < positions {
                collection.tapBands[position] = bands
                collection.terms[position] = term
            }
            if answered != nil { countReplied() }
        case let .awaySummary(batch, presses, holds, mask, layers):
            guard presses > 0 || holds > 0, awayWanted.isEmpty else { break }
            if awayAlreadySaved(batch, Int(presses) + Int(holds)) {
                queue.append(Wire.awayClear(batch: batch))
                break
            }
            awayBatch = batch
            awayPresses = Array(repeating: Array(repeating: 0, count: positions), count: layers)
            awayHolds = awayPresses
            for layer in 0..<min(layers, 8) where mask & (1 << layer) != 0 {
                for chunk in 0..<awayChunks {
                    for kind in 0...1 {
                        let request = Wire.awayCounts(layer: layer, chunk: chunk, kind: kind)
                        queue.append(request)
                        awayWanted.insert(request)
                    }
                }
            }
        case let .awayCounts(layer, chunk, kind, counts):
            guard awayWanted.remove(Wire.awayCounts(layer: layer, chunk: chunk, kind: kind)) != nil else { break }
            if layer < awayPresses.count {
                for (i, count) in counts.enumerated() {
                    let at = chunk * Wire.awayPerChunk + i
                    guard at < positions else { continue }
                    if kind == 1 { awayHolds[layer][at] = count } else { awayPresses[layer][at] = count }
                }
            }
            if awayWanted.isEmpty, awayCollected(awayBatch, awayPresses, awayHolds) {
                queue.append(Wire.awayClear(batch: awayBatch))
            }
        case let .routes(chunk, total, entries):
            guard answered != nil else { break }
            countsRoutes = true
            collection.routes += entries
            collection.routesInAll = total
            if (chunk + 1) * Wire.routesPerChunk < total, isCollecting {
                countRepliesLeft += 1
                queue.append(Wire.routes(chunk: chunk + 1))
            }
            countReplied()
        case let .sameFinger(chunk, counts):
            if collection.sameFinger.isEmpty { collection.sameFinger = Array(repeating: 0, count: Wire.fingerCounts) }
            for (i, count) in counts.enumerated() where chunk * Wire.perChunk + i < Wire.fingerCounts {
                collection.sameFinger[chunk * Wire.perChunk + i] = count
            }
            if answered != nil { countReplied() }
        case let .run(index, left, run):
            guard answered != nil else { break }
            if let run { collection.runs.append(run) }
            if left > 0, index < Int(UInt8.max), isCollecting {
                countRepliesLeft += 1
                queue.append(Wire.run(index: index + 1))
            }
            countReplied()
        case .notebookList, .notebookRead, .notebookFilled, .notebookSave, .notebookForgotten:
            if answered != nil { notebookAnswered(message) }
        case .unknown:
            // Firmware from before these counts existed: stop asking, and don't wait for them.
            if let answered, Self.extras.contains(answered[1]) {
                countsRoutes = false
                countReplied()
            }
        case .awayCleared, .boot, .setLayer, .layers, .caps, .recording, .picker, .pickerKey, .search, .talk, .pasted, .triedTrackpad:
            break
        }
        // It is still at it, so its time isn't up.
        if inFlight?[1] == Wire.Command.collect.rawValue, Self.counted.contains(report[1]) { sentAt = Date() }
        pump()
    }

    private static func add(_ counts: [UInt16], at start: Int, to total: inout [UInt16]) {
        for (i, n) in counts.enumerated() where start + i < total.count { total[start + i] = UInt16(clamping: Int(total[start + i]) + Int(n)) }
    }

    private func countReplied() {
        guard countRepliesLeft > 0 else { return }
        countRepliesLeft -= 1
        guard countRepliesLeft == 0 else { return }
        var all = collection
        all.countsRuns = countsRuns
        if countsAtOnce {
            all.countsMistakes = countsMistakes == true
            collection = CollectedTotals(layers: layerCount, positions: positions)
        }
        collected(all)
    }
}
