import Foundation

/// The words on the keymap sheet: how to switch each layer on (worked out from the keymap the
/// keyboard reports) and the combos and modifier shortcuts (read from keymap.c, which is the
/// only place they are written down).
public enum KeymapGuide {
    public struct Shortcut: Equatable, Sendable {
        public let keys: String
        public let result: String

        public init(keys: String, result: String) {
            self.keys = keys
            self.result = result
        }
    }

    /// Where a key is, in words, when it is a thumb key; nil for finger keys.
    public static func thumbName(_ key: PhysicalKey, among keys: [PhysicalKey]) -> String? {
        guard key.isThumb else { return nil }
        let hand = keys.filter { $0.isThumb && $0.isLeft == key.isLeft }.sorted { $0.x < $1.x }
        guard let index = hand.firstIndex(of: key), hand.count == 3 else { return nil }
        let names = key.isLeft ? ["outer", "middle", "inner"] : ["inner", "middle", "outer"]
        return "\(key.isLeft ? "left" : "right") \(names[index]) thumb"
    }

    /// The base-layer keys that switch a layer on while held (layer-tap or hold-for-layer).
    public static func holdPositions(for layer: Int, base: [UInt16]) -> Set<Int> {
        guard layer != 0 else { return [] }  // nothing is held for the base layer
        return Set(base.indices.filter { at in
            let code = base[at]
            if (0x4000...0x4FFF).contains(code) { return Int((code >> 8) & 0x0F) == layer }
            if (0x5220...0x523F).contains(code) { return Int(code & 0x1F) == layer }
            return false
        })
    }

    /// One line on how to get to a layer, such as "Hold ⌫ (left middle thumb)".
    public static func howToReach(layer: Int, keymap: [[UInt16]], keys: [PhysicalKey], cols: Int) -> String {
        guard layer != 0, let base = keymap.first else { return "The layer you type on" }
        let name = { (key: PhysicalKey) -> String in
            let label = Keycodes.label(base[Layout.position(key, cols: cols)]).main
            return thumbName(key, among: keys).map { "\(label) (\($0))" } ?? label
        }
        let holders = { (layer: Int) -> [PhysicalKey] in
            let held = holdPositions(for: layer, base: base)
            return keys.filter { held.contains(Layout.position($0, cols: cols)) }
        }
        var ways: [String] = []
        if layer == Layout.numberLayer {
            // This keymap's number thumb: a layer-tap whose tap (F23) toggles the number layer.
            for key in keys where base[Layout.position(key, cols: cols)] & 0xF0FF == 0x4072 {
                ways.append("Tap \(name(key)) to switch on and off")
            }
        }
        for key in holders(layer) { ways.append("Hold \(name(key))") }
        let both = Layout.bothLayers
        if layer == both.opens, let a = holders(both.first).first, let b = holders(both.second).first {
            let short = { (key: PhysicalKey) in Keycodes.label(base[Layout.position(key, cols: cols)]).main }
            ways.append("Hold \(short(a)) and \(short(b)) together (the two middle thumbs)")
        }
        for (from, codes) in keymap.enumerated() where from != layer {
            for key in keys {
                let code = codes[Layout.position(key, cols: cols)]
                let switches = [0x5200, 0x5260, 0x5280].contains { Int(code) == $0 + layer }
                guard switches else { continue }
                let place = thumbName(key, among: keys) ?? "the \(Keycodes.label(base[Layout.position(key, cols: cols)]).main) key"
                ways.append("On \(Keycodes.layerName(from)): tap the \(place)".replacingOccurrences(of: "the the", with: "the"))
            }
        }
        return ways.isEmpty ? "" : ways.joined(separator: ", or ")
    }

    /// How to go a page down and up from the keys, such as "Hold ⌫ for Nav: “M” is page down and “.” is page up". Nil if
    /// the keymap has no such keys.
    public static func pageKeys(keymap: [[UInt16]], cols: Int) -> String? {
        guard let base = keymap.first else { return nil }
        let board = Layout.keys(for: keymap, cols: cols).map { Layout.position($0, cols: cols) }
        for layer in keymap.indices.dropFirst() {
            func key(_ code: UInt16) -> Int? { board.first { $0 < keymap[layer].count && keymap[layer][$0] == code } }
            guard let down = key(0x4E), let up = key(0x4B), let hold = holdPositions(for: layer, base: base).min() else { continue }
            func name(_ at: Int) -> String { Keycodes.label(base[at]).main }
            return "Hold \(name(hold)) for \(Keycodes.layerName(layer)): “\(name(down))” is page down and “\(name(up))” is page up"
        }
        return nil
    }

    /// The presses that put the keyboard in flashing mode by hand, one step per line, worked out
    /// from the keymap it last reported. Nil if the keymap has no way there.
    public static func flashingSteps(keymap: [[UInt16]], keys: [PhysicalKey], cols: Int) -> [String]? {
        guard let base = keymap.first else { return nil }
        let at = { (key: PhysicalKey) in Layout.position(key, cols: cols) }
        let place = { (key: PhysicalKey) in thumbName(key, among: keys).map { "the \($0)" } ?? Keycodes.label(base[at(key)]).main }
        let find = { (code: UInt16) -> (layer: Int, key: PhysicalKey)? in
            for (layer, codes) in keymap.enumerated() {
                if let key = keys.first(where: { at($0) < codes.count && codes[at($0)] == code }) { return (layer, key) }
            }
            return nil
        }
        let holder = { (layer: Int) in keys.first { holdPositions(for: layer, base: base).contains(at($0)) } }
        guard let boot = find(0x7C00), let way = find(0x5200 + UInt16(boot.layer)) else { return nil }
        let press = "Let go, then press \(place(boot.key))"
        let both = Layout.bothLayers
        if way.layer == 0 { return ["Tap \(place(way.key))", press] }
        if way.layer == both.opens, let a = holder(both.first), let b = holder(both.second) {
            return ["Hold \(place(a)) and \(place(b)) together", "While holding them, tap \(place(way.key))", press]
        }
        guard let hold = holder(way.layer) else { return nil }
        return ["Hold \(place(hold))", "While holding it, tap \(place(way.key))", press]
    }

    // MARK: When the layer popup is wanted

    /// Whether a layer has been used since it came on: the Mac saw a key press more recently
    /// than the layer started. Once you have pressed a key there, you knew where it was, so the
    /// popup stays away. The slack covers a press that arrives just ahead of the layer news.
    public static func layerUsed(secondsSinceLayerOn: Double, secondsSinceInput: Double, slack: Double = 0.05) -> Bool {
        secondsSinceInput < secondsSinceLayerOn + slack
    }

    /// Whether a layer is on only while its key (or both keys, for the one two of them open) is
    /// held, and not switched on by a tap.
    public static func isHeld(layer: Int, base: [UInt16]) -> Bool {
        let both = Layout.bothLayers
        return (layer == both.opens ? [both.first, both.second] : [layer]).allSatisfy { !holdPositions(for: $0, base: base).isEmpty }
    }

    public enum LayerPopup: Sendable { case keys, nothing, badge }

    /// What to show for a layer that is still on, `seconds` after its popup was due. The keys stay
    /// up for as long as you hold the layer, until you press one of them. A layer switched on by a
    /// tap would leave them over your work, so after three seconds only a badge is left.
    public static func layerPopup(after seconds: Double, used: Bool, held: Bool) -> LayerPopup {
        if seconds >= 3, used || !held { return .badge }
        return used ? .nothing : .keys
    }

    // MARK: How to use the keys that need more than a press

    /// One thing the keyboard can do that a key label cannot explain, with the steps.
    public struct HowTo: Equatable, Sendable {
        public let title: String
        public let steps: String

        public init(title: String, steps: String) {
            self.title = title
            self.steps = steps
        }
    }

    /// The thumb key that is Cmd while held, if the keymap has one.
    public static func commandThumb(base: [UInt16], keys: [PhysicalKey], cols: Int) -> PhysicalKey? {
        keys.first {
            let code = base[Layout.position($0, cols: cols)]
            return $0.isThumb && (0x2000...0x3FFF).contains(code) && (code >> 8) & 0x0F == 0x08
        }
    }

    /// The left hand's shortcuts with Cmd that have a name, as keycodes: undo, cut, copy, paste.
    public static let commandLetters: [(name: String, key: UInt8)] = [("undo", 0x1D), ("cut", 0x1B), ("copy", 0x06), ("paste", 0x19)]

    /// What to hold for the clipboard popup: Enter and V, or V alone in firmware from before 23 December 2026.
    public static func pickerKeys(base: [UInt16], keys: [PhysicalKey], cols: Int) -> String {
        guard !base.contains(0x4019), let command = commandThumb(base: base, keys: keys, cols: cols) else { return "V" }
        return "\(Keycodes.basic(UInt8(base[Layout.position(command, cols: cols)] & 0xFF)).main) and V"
    }

    /// What to press for a screenshot: Enter and G; nil for a keymap without Cmd on a thumb.
    public static func screenshotKeys(base: [UInt16], keys: [PhysicalKey], cols: Int) -> String? {
        guard base.contains(0x0A), let command = commandThumb(base: base, keys: keys, cols: cols) else { return nil }
        return "\(Keycodes.basic(UInt8(base[Layout.position(command, cols: cols)] & 0xFF)).main) and G"
    }

    /// The steps for the long-press letters, record and replay, and dictation, for whichever of
    /// them this keymap has. Places are read from the keymap, so the words follow the keys.
    public static func howTos(keymap: [[UInt16]], keys: [PhysicalKey], cols: Int) -> [HowTo] {
        guard let base = keymap.first else { return [] }
        let at = { (key: PhysicalKey) in Layout.position(key, cols: cols) }
        let place = { (key: PhysicalKey) in thumbName(key, among: keys).map { "the \($0)" } ?? Keycodes.label(base[at(key)]).main }
        let list = { (words: [String]) -> String in
            words.count < 2 ? words.joined() : words.dropLast().joined(separator: ", ") + " or " + words.last!
        }
        var tips: [HowTo] = []

        if let command = commandThumb(base: base, keys: keys, cols: cols) {
            let name = Keycodes.basic(UInt8(base[at(command)] & 0xFF)).main
            tips.append(HowTo(title: "⌘ with your thumb", steps: "Hold \(name) (\(place(command))) and tap a key with your left hand: Z undoes, X cuts, C copies, V pastes. There is nothing to wait for. Q, W and the right hand's keys need \(name) held a moment first, so typing on after it can't quit or close anything."))
        }

        let long = keys.compactMap { key -> (letter: String, action: String, code: UInt8)? in
            let code = base[at(key)]
            guard (0x4000...0x40FF).contains(code), let action = Keycodes.longPress[UInt8(code & 0xFF)] else { return nil }
            return (Keycodes.label(code).main, action, UInt8(code & 0xFF))
        }
        if long.contains(where: { $0.action != "paste" }) {  // V on its own has its own steps below
            var steps = "Hold \(list(long.map(\.letter))) a moment for \(long.map(\.action).joined(separator: ", ")). A quick tap still types the letter."
            if let undo = long.first(where: { $0.action == "undo" }) { steps += " Shift with a held \(undo.letter) redoes." }
            steps += " Repeat straight after does it again."
            tips.append(HowTo(title: "Long press", steps: steps))
        }
        if let command = commandThumb(base: base, keys: keys, cols: cols), base.contains(0x19) {
            let name = Keycodes.basic(UInt8(base[at(command)] & 0xFF)).main
            tips.append(HowTo(title: "Paste an earlier copy", steps: "Hold \(name), press V and keep it down: your last copies appear on the right-hand keys. Let go of \(name) and tap one to paste it. If you know the key, you needn't wait for them to appear. Letting go of V without a tap pastes the newest. With them showing, tap Space for plain text, or Num to search everything you copied. The Clipboard page switches it on, and can put your newest download on one of the keys."))
        } else if let paste = long.first(where: { $0.action == "paste" }) {
            tips.append(HowTo(title: "Paste an earlier copy", steps: "Hold \(paste.letter) and your last copies appear on the right-hand keys: tap one to paste it. Letting go without a tap pastes the newest. Tap Space first for plain text, or Num to search everything you copied. The Clipboard page switches it on."))
        }

        if let command = commandThumb(base: base, keys: keys, cols: cols), base.contains(0x0A) {
            let name = Keycodes.basic(UInt8(base[at(command)] & 0xFF)).main
            tips.append(HowTo(title: "Screenshot", steps: "Hold \(name) and tap G, let go of both, then drag over what you want to show; Esc calls it off. For the window in front tap G twice before you let go of \(name); macOS asks once whether the app may. It is on the clipboard, so \(name) and V pastes it. In a terminal that pastes the path of a file with the picture, also when the terminal is connected to another machine."))
        }

        let find = { (wanted: UInt16) -> (layer: Int, key: PhysicalKey)? in
            for (layer, codes) in keymap.enumerated() {
                if let key = keys.first(where: { at($0) < codes.count && codes[at($0)] == wanted }) { return (layer, key) }
            }
            return nil
        }
        let repeatKey = keys.first { Keycodes.label(base[at($0)]).main == "repeat" }
        if let num = keys.first(where: { (0x4000...0x4FFF).contains(base[at($0)]) && base[at($0)] & 0xFF == 0x72 }) {
            tips.append(HowTo(title: "Numbers", steps: "Tap \(place(num)) for numbers: they switch off by themselves at the next Space, Enter or letter, so 5pm and 3 k need no extra tap. The right hand keeps its letters meanwhile; hold J, K or L for a modifier with a number. Tap it twice and they stay on until you tap it again."))
        }
        if let select = find(0x7E48) {
            var steps = "\(Keycodes.layerName(select.layer)) \(place(select.key)) selects the word under the cursor."
            if let repeatKey { steps += " A tap of \(place(repeatKey)) straight after takes one more word." }
            tips.append(HowTo(title: "Select a word", steps: steps))
        }
        if let record = find(0x7C53), let replay = find(0x7E45) {
            let recordAt = "\(Keycodes.layerName(record.layer)) \(place(record.key))"
            let replayAt = "\(Keycodes.layerName(replay.layer)) \(place(replay.key))"
            var steps = "Tap record (\(recordAt)), type what you want typed again, then tap record once more to stop. Tap replay (\(replayAt)) to play it back."
            if let repeatKey { steps += " A tap of \(place(repeatKey)) straight after plays it again." }
            steps += " It is forgotten when the keyboard is unplugged."
            tips.append(HowTo(title: "Record and replay", steps: steps))
        }

        if let repeatKey, Keycodes.label(base[at(repeatKey)]).sub == "talk" {
            tips.append(HowTo(title: "Dictation", steps: "Hold \(place(repeatKey)) to talk and let go to stop. A tap still repeats the last key."))
        }
        return tips
    }

    /// The steps for keys pressed together whose name doesn't say enough, for whichever of them keymap.c has.
    public static func howTos(combos: [Shortcut]) -> [HowTo] {
        combos.filter { $0.result == "Waiting Claude" }.map {
            HowTo(title: $0.result, steps: "Press \($0.keys.replacingOccurrences(of: " + ", with: " and ")) together to open the conversation in Claude's app that has waited longest, and again for the next. After the last one it takes you back to where you were. One waits when it asks you something, or has finished and you haven't looked at it since. The number beside the keyboard in the menu bar is how many wait. With the switch in Settings on, a question shows in a popup first: H, J, K and L pick, Enter sends, and you stay in your window.")
        }
    }

    // MARK: Reading keymap.c

    /// What Option + Backspace does, for a shortcut that types it.
    static let deleteWord = "Delete word"

    static let names: [String: String] = [
        "COMM": ",", "DOT": ".", "SLSH": "/", "SCLN": ";", "QUOT": "'", "GRV": "`", "MINS": "-", "EQL": "=",
        "LBRC": "[", "RBRC": "]", "BSLS": "\\", "SPC": "Space", "SPACE": "Space", "ENT": "Enter", "ENTER": "Enter",
        "ESC": "Esc", "TAB": "Tab", "BSPC": "⌫", "DEL": "⌦", "LCBR": "{", "RCBR": "}", "LPRN": "(", "RPRN": ")",
        "TILD": "~", "UNDS": "_", "PIPE": "|", "PLUS": "+", "COLN": ":", "DQUO": "\"", "LT": "<", "GT": ">",
        "QUES": "?", "EXLM": "!", "AT": "@", "HASH": "#", "DLR": "$", "PERC": "%", "CIRC": "^", "AMPR": "&", "ASTR": "*",
    ]

    static let modifierMasks: [String: String] = [
        "MOD_MASK_CTRL": "⌃", "MOD_MASK_ALT": "⌥", "MOD_MASK_SHIFT": "⇧", "MOD_MASK_GUI": "⌘",
        "MOD_MASK_CS": "⌃⇧", "MOD_MASK_CA": "⌃⌥", "MOD_MASK_SA": "⌥⇧", "MOD_MASK_CG": "⌃⌘",
        "MOD_MASK_AG": "⌥⌘", "MOD_MASK_SG": "⇧⌘", "MOD_MASK_CSA": "⌃⌥⇧", "MOD_MASK_CAG": "⌃⌥⌘",
    ]

    /// A readable name for a key as it is written in keymap.c, such as `KC_COMM` or `LSFT(KC_9)`.
    public static func name(ofSource text: String) -> String {
        let code = text.trimmingCharacters(in: .whitespaces)
        if code == "CW_TOGG" { return "Caps Word" }
        if code == "PREV_APP" { return "Previous app" }
        if code == "NEXT_WAITING" { return "Waiting Claude" }
        if code == "A(KC_BSPC)" { return deleteWord }
        if code == "NAV_BS" { return "⌫" }
        if code.hasPrefix("LSFT("), code.hasSuffix(")") {
            let inner = name(ofSource: String(code.dropFirst(5).dropLast()))
            return ["9": "(", "0": ")"][inner] ?? "⇧\(inner)"
        }
        for prefix in ["KC_", "HM_", "LP_", "CMD_"] where code.hasPrefix(prefix) {
            let rest = String(code.dropFirst(prefix.count))
            return names[rest] ?? rest
        }
        return code
    }

    /// Combos (keys pressed together) and key overrides (modifier + key gives another key).
    public static func shortcuts(inKeymapSource text: String) -> (combos: [Shortcut], overrides: [Shortcut]) {
        var chords: [String: String] = [:]
        let chord = try! Regex(#"const\s+uint16_t\s+PROGMEM\s+(\w+)\[\]\s*=\s*\{([^}]*)\}"#)
        for match in text.matches(of: chord) {
            guard let name = match.output[1].substring, let list = match.output[2].substring else { continue }
            let keys = list.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && $0 != "COMBO_END" }
            chords[String(name)] = keys.map { self.name(ofSource: $0) }.joined(separator: " + ")
        }
        var combos: [Shortcut] = []
        let combo = try! Regex(#"COMBO\(\s*(\w+)\s*,\s*([^)]+?)\s*\)"#)
        for match in text.matches(of: combo) {
            guard let name = match.output[1].substring, let result = match.output[2].substring,
                  let keys = chords[String(name)] else { continue }
            combos.append(Shortcut(keys: keys, result: self.name(ofSource: String(result))))
        }
        var overrides: [Shortcut] = []
        let over = try! Regex(#"=\s*ko_make_(?:with_layers_negmods_and_options|when)\(\s*(\w+)\s*,\s*(\w+)\s*,\s*((?:[^,()]|\([^)]*\))+?)\s*,"#)
        for match in text.matches(of: over) {
            guard let mask = match.output[1].substring, let key = match.output[2].substring,
                  let result = match.output[3].substring else { continue }
            let mods = modifierMasks[String(mask)] ?? String(mask)
            overrides.append(Shortcut(keys: "\(mods) \(self.name(ofSource: String(key)))", result: self.name(ofSource: String(result))))
        }
        return (combos, overrides)
    }
}
