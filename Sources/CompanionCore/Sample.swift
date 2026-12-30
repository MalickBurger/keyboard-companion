import Foundation

/// A made-up copy of the "daily" keymap (base, nav and symbol layers), built with the
/// same encodings as QMK's macros. Used by the tests and for previews before the keyboard is
/// flashed; the app itself always shows what the keyboard reports.
public enum Sample {
    public static let rows = 8
    public static let cols = 6

    // QMK keycode encodings (quantum/quantum_keycodes.h)
    static func lsft(_ kc: UInt16) -> UInt16 { 0x0200 | kc }
    static func lgui(_ kc: UInt16) -> UInt16 { 0x0800 | kc }
    static func lalt(_ kc: UInt16) -> UInt16 { 0x0400 | kc }
    static func mt(_ mods: UInt16, _ kc: UInt16) -> UInt16 { 0x2000 | (mods & 0x1F) << 8 | kc & 0xFF }
    static func lt(_ layer: UInt16, _ kc: UInt16) -> UInt16 { 0x4000 | (layer & 0xF) << 8 | kc & 0xFF }
    static func osm(_ mods: UInt16) -> UInt16 { 0x52A0 | mods & 0x1F }
    static func to(_ layer: UInt16) -> UInt16 { 0x5200 | layer & 0x1F }
    static func letter(_ c: Character) -> UInt16 { UInt16(c.asciiValue! - 65 + 4) }

    static let no: UInt16 = 0, trns: UInt16 = 1
    static let ctl: UInt16 = 0x01, sft: UInt16 = 0x02, alt: UInt16 = 0x04, gui: UInt16 = 0x08, right: UInt16 = 0x10

    /// Layers in QMK's LAYOUT order (the order of Layout.keys).
    static var layoutOrder: [Int: [UInt16]] {
        // Row by row: Swift 6.2 gives up on it as one sum.
        let top: [UInt16] = "QWERTYUIOP".map(letter), bottom: [UInt16] = "ZXCVBNM".map(letter)
        let rightCtl: UInt16 = right | ctl, rightSft: UInt16 = right | sft, rightAlt: UInt16 = right | alt
        var base: [UInt16] = [no]
        base += top
        base += [no]
        base += [no, mt(gui, letter("A")), mt(alt, letter("S")), mt(sft, letter("D")), mt(ctl, letter("F")), letter("G")]
        base += [letter("H"), mt(rightCtl, letter("J")), mt(rightSft, letter("K")), mt(rightAlt, letter("L")), 0x34, no]
        base += [no]
        base += bottom
        base += [0x36, 0x37, 0x38, no]
        base += [0x27, lt(2, 0x2A), 0x2C, mt(gui, 0x28), lt(4, 0x72), 0x7C79]
        let nav: [UInt16] = [no, 0xA8, no, 0x7E40, 0x7E41, no, 0x7C7B, lgui(0x4F), lgui(0x50), no, no, no]
            + [no, osm(gui), osm(alt), osm(sft), osm(ctl), no, 0x50, 0x51, 0x52, 0x4F, 0x33, no]
            + [no, 0xAC, 0xAE, 0xAB, 0xAA, 0xA9, lalt(0x50), 0x4E, 0x2B, 0x4B, lalt(0x4F), no]
            + [no, no, 0x2C, 0x4C, trns, trns]
        let sym: [UInt16] = [no, 0x35, lsft(0x24), lsft(0x25), 0x34, lsft(0x2E), lsft(0x36), lsft(0x37), 0x2F, 0x30, lsft(0x38), no]
            + [no, lsft(0x34), lsft(0x21), lsft(0x22), lsft(0x23), 0x2E, 0x31, 0x2D, lsft(0x26), lsft(0x27), lsft(0x33), no]
            + [no, lsft(0x35), lsft(0x1E), lsft(0x1F), lsft(0x20), lsft(0x2D), lsft(0x31), 0x7E43, lsft(0x2F), lsft(0x30), 0x7E42, no]
            + [0x7C7B, trns, 0x2C, 0x28, trns, no]
        return [0: base, 2: nav, 4: sym]
    }

    /// The keymap's modifier shortcuts and combos, with made-up counts.
    /// Two questions as Claude asks them.
    public static let asks = ClaudeAsks(Data(#"""
    {"session_id": "sample", "hook_event_name": "PermissionRequest", "tool_name": "AskUserQuestion", "tool_input": {"questions": [
      {"question": "The importer copies each photo twice when the card is slow. How should I fix it?", "multiSelect": false, "options": [
        {"label": "Wait for the copy to finish (Recommended)", "description": "One change in one place. A slow card then takes longer, but nothing is copied twice."},
        {"label": "Compare the files afterwards", "description": "Keeps the speed, and needs a list of what was copied to compare with."},
        {"label": "Leave it for now", "description": "I note it as a follow-up and go on with the rest."}]},
      {"question": "Which of these should come with it?", "multiSelect": true, "options": [
        {"label": "A test with a slow card"}, {"label": "A line in the change log"}, {"label": "Tidying the old copies"}]}]}}
    """#.utf8))!

    public static var routes: [RouteUse] {
        let ctl: UInt8 = 0x11, sft: UInt8 = 0x22, alt: UInt8 = 0x44
        let shortcuts: [(UInt8, UInt16, UInt16, Int)] = [
            (ctl, 0x36, lsft(0x2F), 41), (alt, 0x36, 0x2F, 6), (ctl | sft, 0x36, lsft(0x35), 0), (alt | sft, 0x36, 0x31, 2),
            (ctl, 0x37, lsft(0x30), 38), (alt, 0x37, 0x30, 5), (ctl | sft, 0x37, lsft(0x2D), 3), (alt | sft, 0x37, lsft(0x31), 0),
            (alt | sft, letter("X"), lsft(0x26), 0), (alt | sft, letter("C"), lsft(0x27), 0),
            (sft, 0x2C, 0x29, 57), (ctl | sft, mt(gui, 0x28), 0x35, 1), (sft, lt(2, 0x2A), lalt(0x2A), 34),
        ]
        return shortcuts.map { RouteUse(kind: 0, mods: $0.0, key: $0.1, result: $0.2, count: $0.3) }
            + [RouteUse(kind: 1, mods: 0, key: 0, result: 0x7C73, count: 9), RouteUse(kind: 1, mods: 0, key: 0, result: 0x7E49, count: 21)]
    }

    /// Made-up mistakes for a layer's presses: a few keys are fumbled far more than the rest.
    public static func mistakes(for presses: [UInt16]) -> [UInt16] {
        presses.enumerated().map { at, n in UInt16(Int(n) * [1, 1, 2, 1, 9, 1, 3, 1, 1, 6, 2][at % 11] / 150) }
    }

    /// Made-up same-finger counts: finger * 3 + jump.
    public static let sameFinger: [UInt16] = [4, 9, 1, 6, 14, 2, 22, 31, 5, 30, 44, 9, 2, 0, 0,
                                              1, 0, 0, 38, 52, 12, 18, 35, 6, 9, 12, 1, 3, 8, 2]

    /// The whole keymap, six layers, for previews of the keymap sheet: the three layers above
    /// plus numbers, boot and function.
    public static var fullKeymap: [[UInt16]] {
        let f = { (n: UInt16) -> UInt16 in 0x3A + n - 1 }
        var layers = layoutOrder
        layers[0]![41] = lt(0, 0x73)
        layers[2]![2] = 0x7E48  // select word
        layers[2]![5] = 0x7E47  // delete line
        layers[2]![9] = 0x7E45  // replay
        layers[2]![10] = 0x7C53  // record
        // The right hand keeps its letters on the number layer.
        let through: [UInt16] = Array(repeating: trns, count: 5) + [no]
        layers[1] = [no, lsft(0x25), 0x24, 0x25, 0x26, lsft(0x2E)] + through
        layers[1]! += [no, 0x37, 0x21, 0x22, 0x23, 0x2E] + through
        layers[1]! += [no, 0x36, 0x1E, 0x1F, 0x20, 0x2D] + through
        layers[1]! += [0x27, to(0), 0x2C, mt(gui, 0x28), lt(4, 0x72), 0x2A]
        layers[3] = Array(repeating: no, count: 10) + [0x7C00, no] + Array(repeating: no, count: 24) + [no, to(0), no, no, no, no]
        layers[5] = [no, f(10), f(7), f(8), f(9), 0x701D, no, no, no, no, to(3), no]
            + [no, f(11), f(4), f(5), f(6), no, no, no, no, no, no, no]
            + [no, f(12), f(1), f(2), f(3), no, no, no, no, no, no, no]
            + Array(repeating: trns, count: 6)
        var map = Array(repeating: Array(repeating: UInt16(0), count: rows * cols), count: 6)
        for (layer, codes) in layers {
            for (i, key) in Layout.keys.enumerated() { map[layer][Layout.position(key, cols: cols)] = codes[i] }
        }
        return map
    }

    /// keymap[layer][row * cols + col], six layers, like the keyboard reports it.
    public static var keymap: [[UInt16]] {
        var map = Array(repeating: Array(repeating: UInt16(0), count: rows * cols), count: 6)
        for (layer, codes) in layoutOrder {
            for (i, key) in Layout.keys.enumerated() { map[layer][Layout.position(key, cols: cols)] = codes[i] }
        }
        return map
    }

    /// Made-up press totals shaped like ordinary typing, for previews.
    public static var presses: [Int: [Int]] {
        let frequency: [Character: Int] = ["E": 127, "T": 91, "A": 82, "O": 75, "I": 70, "N": 67, "S": 63, "H": 61, "R": 60,
                                           "D": 43, "L": 40, "C": 28, "U": 28, "M": 24, "W": 24, "F": 22, "G": 20, "Y": 20,
                                           "P": 19, "B": 15, "V": 10, "K": 8, "J": 2, "X": 2, "Q": 1, "Z": 1]
        var counts = Array(repeating: 0, count: rows * cols)
        let base = keymap[0]
        for (at, code) in base.enumerated() {
            let label = Keycodes.label(code).main
            if let letter = label.first, label.count == 1, let f = frequency[letter] { counts[at] = f * 10 }
            if code == 0x2C { counts[at] = 1800 }
            if code == lt(2, 0x2A) { counts[at] = 300 }
            if code == mt(gui, 0x28) { counts[at] = 90 }
            if [0x36, 0x37].contains(code) { counts[at] = 120 }
        }
        return [0: counts]
    }

    /// A second Mac, as if its totals had come through the keyboard: quieter, and up to yesterday.
    /// A week of made-up typing on both keyboards, here, on another Mac and without the app; less of it on the Toucan2.
    @discardableResult public static func fill(piantor: CountsStore, toucan: CountsStore) -> HabitPlan {
        let work = CountsStore(url: nil)
        work.name = "Work"
        piantor.computerName = "MacBook Pro"
        fill(piantor, typed: 1, otherMac: work)
        fill(toucan, typed: 0.4, otherMac: CountsStore(url: nil, twin: work))
        return addHabit(to: piantor)
    }

    private static func fill(_ store: CountsStore, typed: Double, otherMac: CountsStore) {
        // Two symbols that swapped places, so the heatmap's note about changed keys shows.
        var before = fullKeymap
        before[Layout.symbolLayer].swapAt(13, 14)
        store.note(keymap: before, cols: cols)
        store.note(keymap: fullKeymap, cols: cols)
        let counts = (presses[0] ?? []).map { Int(Double($0) * typed) }
        // Smaller totals on the Nav and Sym layers, so the layer picker has something to show.
        let layers = (0..<6).map { layer in counts.map { UInt16(layer == 0 ? $0 : layer == 2 ? $0 / 9 : layer == 4 ? $0 / 6 : 0) } }
        var typing = CollectedTotals(layers: 0, positions: 0)
        typing.presses = layers
        typing.holds = layers.map { $0.map { _ in 0 } }
        typing.thenBackspace = layers.map(mistakes)
        typing.countsMistakes = true
        store.add(typing)
        addTypingDay(to: store)
        var extras = CollectedTotals(layers: 0, positions: 0)
        extras.routes = routes
        extras.sameFinger = sameFinger
        store.add(extras)
        store.addAway(batch: 1, presses: [counts.map { UInt32($0 / 4) }], holds: [counts.map { _ in 0 }])
        addTyping(of: otherMac, to: store)
    }

    /// Two weeks of arrows that slowly make way for the keys that jump a word, taken up a few days ago.
    private static func addHabit(to store: CountsStore, now: Date = Date()) -> HabitPlan {
        let day = { (back: Int) in Calendar.current.date(byAdding: .day, value: -back, to: now) ?? now }
        let nav = fullKeymap[2]
        for (back, arrows) in [13: 74, 12: 91, 11: 66, 10: 83, 9: 79, 8: 58, 7: 88, 6: 96, 5: 104, 4: 92, 3: 71, 2: 62, 1: 44, 0: 30] {
            var c = CollectedTotals(layers: 3, positions: nav.count)
            for (at, code) in nav.enumerated() {
                if [0x50, 0x4F].contains(code) { c.presses[2][at] = UInt16(arrows * (back > 6 ? 2 : 20)) }
                if back < 5, [0x0450, 0x044F].contains(code) { c.presses[2][at] = UInt16(9 - back) }
                if back > 6, code == 0x2C { c.presses[0][at] = 9000 }
            }
            c.countsRuns = true
            c.runs = [
                KeyRun([.init(0x50, times: 7)], count: arrows / 9), KeyRun([.init(0x4F, times: 5)], count: arrows / 12), KeyRun([.init(0x002A, times: 8)], count: 11),
                KeyRun([.init(0x0806), .init(0x7E49), .init(0x0819)], count: 22 + back % 3), KeyRun([.init(0x51, times: 9)], count: 14 + back % 4),
                KeyRun([.init(0x0450, times: 5)], count: 9), KeyRun([.init(0x0250, times: 6), .init(0x2A)], count: 7), KeyRun([.init(0x0850), .init(0x0A4F), .init(0x0806)], count: 8),
            ]
            store.add(c, on: day(back))
        }
        var plan = HabitPlan()
        plan.start(.words, on: CountsStore.dayKey(day(4)))
        return plan
    }

    public static func addOtherMac(to store: CountsStore, now: Date = Date()) {
        let work = CountsStore(url: nil)
        work.name = "Work"
        addTyping(of: work, to: store, now: now)
    }

    private static func addTyping(of work: CountsStore, to store: CountsStore, now: Date = Date()) {
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: now) ?? now
        work.note(keymap: fullKeymap, cols: cols, on: yesterday)
        addTypingDay(to: work, now: yesterday)
        for page in work.pages(last: 5, titled: 0, now: yesterday) {
            if let content = work.content(of: page) { _ = store.take(page, content) }
        }
    }

    /// Made-up typing for previews: a week of days with hours of typing, tap timings and a few
    /// misfires, so the rhythm and timing screens have something to show.
    public static func addTypingDay(to store: CountsStore, now: Date = Date()) {
        let calendar = Calendar.current
        let base = keymap[0]
        let dualRole = (0..<base.count).filter { Keycodes.isDualRole(base[$0]) }
        let shape = presses[0] ?? Array(repeating: 0, count: base.count)
        // Tap-duration bands (25 ms each) for four kinds of finger.
        let slow: [UInt16] = [0, 1, 6, 14, 20, 16, 10, 6, 0, 0, 0, 0, 0]
        let usual: [UInt16] = [0, 3, 14, 24, 16, 6, 2, 0, 0, 0, 0, 0, 0]
        let quick: [UInt16] = [1, 10, 24, 16, 4, 1, 0, 0, 0, 0, 0, 0, 0]
        for back in 0..<7 {
            guard let day = calendar.date(byAdding: .day, value: -back, to: now) else { continue }
            for hour in [8, 9, 10, 11, 13, 14, 15, 16, 17, 20] where back > 0 || hour <= max(calendar.component(.hour, from: now), 11) {
                guard let date = calendar.date(bySettingHour: hour, minute: 30, second: 0, of: day) else { continue }
                let busy = [10: 3, 11: 3, 14: 2, 15: 3, 20: 1][hour] ?? 2
                for minute in 0..<(busy * 6 + back % 3) {
                    var c = CollectedTotals(layers: 1, positions: base.count)
                    let scale = UInt16(busy + 1)
                    for at in 0..<base.count where base[at] > 1 { c.presses[0][at] = UInt16(shape[at]) * scale / 120 + UInt16((at + minute) % 2) }
                    if minute % 4 == 0 {
                        for (n, at) in dualRole.enumerated() {
                            c.tapBands[at] = n % 4 == 0 ? slow : n % 4 == 3 ? quick : usual
                            c.terms[at] = 150
                            c.holds[0][at] = 2
                            if n == 2 && minute % 8 == 0 { c.heldThenBackspace[0][at] = 1 }
                            if n == 0 && minute % 16 == 0 { c.heldAlone[0][at] = 1 }
                        }
                    }
                    store.add(c, on: date.addingTimeInterval(Double(minute) * 60))
                }
            }
        }
    }
}
