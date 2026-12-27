import Foundation

/// Which of several ways to type the same symbol gets used. A symbol with a modifier shortcut
/// (Ctrl + , for {) often sits on a layer as well; two routes to one thing are one to forget.
public enum Routes {
    /// One way to type something, and how often it was used.
    public struct Way: Equatable, Sendable, Identifiable {
        public let how: String
        public let count: Int
        /// A modifier shortcut or combo, as opposed to a key on a layer.
        public let isShortcut: Bool
        public var id: String { how }

        public init(how: String, count: Int, isShortcut: Bool) {
            self.how = how
            self.count = count
            self.isShortcut = isShortcut
        }
    }

    public struct Symbol: Equatable, Sendable, Identifiable {
        public let symbol: String
        public let ways: [Way]
        public var id: String { symbol }
        public var total: Int { ways.reduce(0) { $0 + $1.count } }

        /// The way used most, once there are enough uses to say (10), and its share of them.
        public var favourite: (way: Way, share: Double)? {
            guard total >= 10, let top = ways.max(by: { $0.count < $1.count }) else { return nil }
            return (top, Double(top.count) / Double(total))
        }
    }

    /// A shortcut by what it is called on the sheet: its keys and what it gives.
    public struct Named: Equatable, Sendable {
        public let how: String
        public let result: String
        public let count: Int

        public init(how: String, result: String, count: Int) {
            self.how = how
            self.result = result
            self.count = count
        }
    }

    /// ⌃ ⌥ ⇧ ⌘ for a mask with left modifiers in the low four bits and right ones in the high four.
    public static func glyphs(mods: UInt8) -> String {
        let either = (mods & 0x0F) | (mods >> 4)
        return [(UInt8(1), "⌃"), (4, "⌥"), (2, "⇧"), (8, "⌘")].filter { either & $0.0 != 0 }.map(\.1).joined()
    }

    /// Names what the keyboard listed. It only says what a combo gives, so combos take their keys
    /// from `combos` (read from keymap.c), which lists them in the same order.
    public static func named(_ routes: [RouteUse], uses: [String: Int], combos: [KeymapGuide.Shortcut] = []) -> [Named] {
        var comboIndex = 0
        return routes.map { route in
            let label = Keycodes.label(route.result)
            let count = uses[route.id, default: 0]
            guard route.kind != 0 else {
                return Named(how: "\(glyphs(mods: route.mods)) \(Keycodes.label(route.key).main)", result: route.result == 0x042A ? KeymapGuide.deleteWord : label.main, count: count)
            }
            defer { comboIndex += 1 }
            let known = comboIndex < combos.count ? combos[comboIndex] : nil
            return Named(how: known?.keys ?? "combo", result: known?.result ?? [label.main, label.sub].compactMap { $0 }.joined(separator: " "), count: count)
        }
    }

    /// Every symbol that can be typed more than one way (a key on two layers, or a key and a
    /// modifier shortcut), and what only a shortcut gives. `presses` and `holds` are
    /// layer -> position -> count; a tap/hold key counts only its taps.
    public static func symbols(shortcuts: [Named], triggers: [String: Int] = [:], keymap: [[UInt16]], keys: [PhysicalKey], cols: Int,
                               presses: [Int: [Int]], holds: [Int: [Int]] = [:]) -> (duplicates: [Symbol], single: [Symbol]) {
        guard let base = keymap.first else { return ([], []) }
        var order: [String] = []
        var byShortcut: [String: [Way]] = [:]
        for shortcut in shortcuts {
            if byShortcut[shortcut.result] == nil { order.append(shortcut.result) }
            byShortcut[shortcut.result, default: []].append(Way(how: shortcut.how, count: shortcut.count, isShortcut: true))
        }
        var onLayers: [String: [Way]] = [:]
        for (layer, codes) in keymap.enumerated() {
            for key in keys {
                let at = Layout.position(key, cols: cols)
                guard at < codes.count, codes[at] > 1 else { continue }
                let label = Keycodes.label(codes[at])
                guard label.kind == .symbol || byShortcut[label.main] != nil else { continue }
                if byShortcut[label.main] == nil, !order.contains(label.main) { order.append(label.main) }
                let place = KeymapGuide.thumbName(key, among: keys) ?? Keycodes.label(base[at]).main
                let count = { (totals: [Int: [Int]]) in totals[layer].flatMap { at < $0.count ? $0[at] : nil } ?? 0 }
                // A press that a shortcut turned into something else didn't type this symbol.
                let turned = layer == 0 ? triggers[label.main, default: 0] : 0
                onLayers[label.main, default: []].append(Way(how: layer == 0 ? "\(place) key" : "\(Keycodes.layerName(layer)) \(place)",
                                                              count: max(0, count(presses) - count(holds) - turned), isShortcut: false))
            }
        }
        let all = order.map { Symbol(symbol: $0, ways: (onLayers[$0] ?? []) + (byShortcut[$0] ?? [])) }
        return (all.filter { $0.ways.count > 1 }, all.filter { $0.ways.count == 1 && $0.ways[0].isShortcut })
    }

    /// For symbols with a key that was changed, the day of the latest change: comparing its ways
    /// is only fair from there. `changed` is layer -> position -> day.
    public static func starts(keymap: [[UInt16]], changed: [Int: [Int: String]]) -> [String: String] {
        changed.reduce(into: [:]) { result, layer in
            for (at, day) in layer.value where layer.key < keymap.count && at < keymap[layer.key].count {
                let symbol = Keycodes.label(keymap[layer.key][at]).main
                result[symbol] = max(result[symbol] ?? "", day)
            }
        }
    }

    /// How often each key's press was turned into something else by a shortcut, by the key's label.
    public static func triggers(_ routes: [RouteUse], uses: [String: Int]) -> [String: Int] {
        routes.filter { $0.kind == 0 }.reduce(into: [:]) { $0[Keycodes.label($1.key).main, default: 0] += uses[$1.id, default: 0] }
    }
}

/// Same-finger presses in a row, as the keyboard counts them: a key pressed within half a
/// second of a different key on the same finger. 30 counts, finger * 3 + jump.
public struct SameFinger: Equatable, Sendable {
    public static let jumps = ["same row", "one row apart", "two rows apart"]
    public let counts: [Int]

    public init(counts: [Int]) {
        self.counts = counts + Array(repeating: 0, count: max(0, Wire.fingerCounts - counts.count))
    }

    public var total: Int { counts.reduce(0, +) }
    public func count(_ finger: FingerLoad.Finger, jump: Int) -> Int { counts[finger.rawValue * 3 + jump] }
    public func count(_ finger: FingerLoad.Finger) -> Int { (0..<3).reduce(0) { $0 + count(finger, jump: $1) } }
    public func count(jump: Int) -> Int { FingerLoad.Finger.allCases.reduce(0) { $0 + count($1, jump: jump) } }
    public var worst: FingerLoad.Finger? { total > 0 ? FingerLoad.Finger.allCases.max { count($0) < count($1) } : nil }
    /// Share of all presses that were a same-finger press.
    public func rate(presses: Int) -> Double { presses > 0 ? Double(total) / Double(presses) : 0 }
}
