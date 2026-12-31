import Foundation

/// What to print on a key cap for a QMK keycode.
public struct KeyLabel: Equatable, Sendable {
    public enum Kind: Sendable { case empty, transparent, letter, symbol, modifier, layer, special }
    public var main: String
    public var sub: String?
    public var kind: Kind
    /// A faint reminder under the key, such as the number a symbol is the shift of.
    public var hint: String?

    public init(_ main: String, sub: String? = nil, kind: Kind) {
        self.main = main
        self.sub = sub
        self.kind = kind
    }
}

/// Turns the 16-bit keycodes the keyboard reports into labels. The numeric ranges are QMK's
/// (quantum/keycodes.h, QMK as of late 2026); custom keycodes and layer names are this keymap's.
public enum Keycodes {
    /// Mouse is only in firmware from before 23 December 2026.
    public static let layerNames = ["Base", "Num", "Nav", "Boot", "Sym", "Fun", "Mouse"]

    /// The "daily" keymap's own keys, from QK_USER (0x7E40) up.
    static let userKeys: [UInt16: String] = [0x7E40: "⌘⇥", 0x7E41: "⇧⇥", 0x7E42: "->", 0x7E43: "=>", 0x7E44: "drag"]

    /// Long-press keys (V now; Z, X and C too in older firmware): a layer-tap to layer 0 on one types the letter when
    /// tapped and sends this shortcut when held.
    static let longPress: [UInt8: String] = [0x1D: "undo", 0x1B: "cut", 0x06: "copy", 0x19: "paste"]

    /// Mod-tap or layer-tap: a letter when tapped, a modifier or layer when held.
    /// A layer-tap to layer 0 is left out: its hold is an action of its own (Repeat / dictate).
    public static func isDualRole(_ code: UInt16) -> Bool { (0x2000...0x4FFF).contains(code) && !(0x4000...0x40FF).contains(code) }

    public static func layerName(_ layer: Int) -> String {
        layer >= 0 && layer < layerNames.count ? layerNames[layer] : "L\(layer)"
    }

    /// QMK's 5-bit modifier mask (bit 4 = right-hand) in Mac order: ⌃⌥⇧⌘.
    public static func modifiers(_ mask: UInt16) -> String {
        var text = ""
        if mask & 0x01 != 0 { text += "⌃" }
        if mask & 0x04 != 0 { text += "⌥" }
        if mask & 0x02 != 0 { text += "⇧" }
        if mask & 0x08 != 0 { text += "⌘" }
        return text
    }

    static let shifted: [UInt8: String] = [
        0x1E: "!", 0x1F: "@", 0x20: "#", 0x21: "$", 0x22: "%", 0x23: "^", 0x24: "&", 0x25: "*",
        0x26: "(", 0x27: ")", 0x2D: "_", 0x2E: "+", 0x2F: "{", 0x30: "}", 0x31: "|", 0x33: ":",
        0x34: "\"", 0x35: "~", 0x36: "<", 0x37: ">", 0x38: "?",
    ]

    /// Labels for the basic keycodes (USB HID usages plus QMK's media and mouse keys).
    public static func basic(_ code: UInt8) -> KeyLabel {
        switch code {
        case 0x00: return KeyLabel("", kind: .empty)
        case 0x01: return KeyLabel("▽", kind: .transparent)
        case 0x04...0x1D: return KeyLabel(String(UnicodeScalar(UInt8(ascii: "A") + code - 0x04)), kind: .letter)
        case 0x1E...0x26: return KeyLabel(String(code - 0x1E + 1), kind: .letter)
        case 0x27: return KeyLabel("0", kind: .letter)
        case 0x28: return KeyLabel("⏎", kind: .special)
        case 0x29: return KeyLabel("esc", kind: .special)
        case 0x2A: return KeyLabel("⌫", kind: .special)
        case 0x2B: return KeyLabel("⇥", kind: .special)
        case 0x2C: return KeyLabel("␣", kind: .special)
        case 0x2D: return KeyLabel("-", kind: .symbol)
        case 0x2E: return KeyLabel("=", kind: .symbol)
        case 0x2F: return KeyLabel("[", kind: .symbol)
        case 0x30: return KeyLabel("]", kind: .symbol)
        case 0x31: return KeyLabel("\\", kind: .symbol)
        case 0x33: return KeyLabel(";", kind: .symbol)
        case 0x34: return KeyLabel("'", kind: .symbol)
        case 0x35: return KeyLabel("`", kind: .symbol)
        case 0x36: return KeyLabel(",", kind: .symbol)
        case 0x37: return KeyLabel(".", kind: .symbol)
        case 0x38: return KeyLabel("/", kind: .symbol)
        case 0x39: return KeyLabel("caps", kind: .special)
        case 0x3A...0x45: return KeyLabel("F\(code - 0x3A + 1)", kind: .special)
        case 0x49: return KeyLabel("ins", kind: .special)
        case 0x4A: return KeyLabel("home", kind: .special)
        case 0x4B: return KeyLabel("PgUp", kind: .special)
        case 0x4C: return KeyLabel("⌦", kind: .special)
        case 0x4D: return KeyLabel("end", kind: .special)
        case 0x4E: return KeyLabel("PgDn", kind: .special)
        case 0x4F: return KeyLabel("→", kind: .special)
        case 0x50: return KeyLabel("←", kind: .special)
        case 0x51: return KeyLabel("↓", kind: .special)
        case 0x52: return KeyLabel("↑", kind: .special)
        case 0x68...0x73: return KeyLabel("F\(code - 0x68 + 13)", kind: .special)
        case 0xA8: return KeyLabel("mute", kind: .special)
        case 0xA9: return KeyLabel("vol+", kind: .special)
        case 0xAA: return KeyLabel("vol−", kind: .special)
        case 0xAB: return KeyLabel("next", kind: .special)
        case 0xAC: return KeyLabel("prev", kind: .special)
        case 0xAE: return KeyLabel("play", kind: .special)
        case 0xCD: return KeyLabel("M↑", kind: .special)
        case 0xCE: return KeyLabel("M↓", kind: .special)
        case 0xCF: return KeyLabel("M←", kind: .special)
        case 0xD0: return KeyLabel("M→", kind: .special)
        case 0xD1: return KeyLabel("click", kind: .special)
        case 0xD2: return KeyLabel("right", sub: "click", kind: .special)
        case 0xD3: return KeyLabel("middle", sub: "click", kind: .special)
        case 0xD9: return KeyLabel("Wh↑", kind: .special)
        case 0xDA: return KeyLabel("Wh↓", kind: .special)
        case 0xDB: return KeyLabel("Wh←", kind: .special)
        case 0xDC: return KeyLabel("Wh→", kind: .special)
        case 0xDD: return KeyLabel("slow", kind: .special)
        case 0xDF: return KeyLabel("fast", kind: .special)
        case 0xE0, 0xE4: return KeyLabel("⌃", kind: .modifier)
        case 0xE1, 0xE5: return KeyLabel("⇧", kind: .modifier)
        case 0xE2, 0xE6: return KeyLabel("⌥", kind: .modifier)
        case 0xE3, 0xE7: return KeyLabel("⌘", kind: .modifier)
        default: return KeyLabel(String(format: "%02X", code), kind: .special)
        }
    }

    /// The number a symbol belongs to: when a key holds a number's shifted symbol (! for 1) and
    /// the same key is that number on another layer, the number. Otherwise nil.
    public static func numberHint(keymap: [[UInt16]], layer: Int, position: Int) -> String? {
        guard layer < keymap.count, position < keymap[layer].count else { return nil }
        let code = keymap[layer][position]
        let number = code & 0xFF
        guard code & 0xFF00 == 0x0200, (0x1E...0x27).contains(number) else { return nil }  // Shift + a number
        let sameKey = keymap.enumerated().contains { $0.offset != layer && position < $0.element.count && $0.element[position] == number }
        return sameKey ? basic(UInt8(number)).main : nil
    }

    /// A key's label as it reads on its layer: the plain label, plus the number it belongs to.
    public static func label(keymap: [[UInt16]], layer: Int, position: Int) -> KeyLabel {
        guard layer < keymap.count, position < keymap[layer].count else { return label(0) }
        var result = label(keymap[layer][position])
        result.hint = numberHint(keymap: keymap, layer: layer, position: position)
        return result
    }

    public static func label(_ keycode: UInt16) -> KeyLabel {
        let low = UInt8(keycode & 0xFF)
        switch keycode {
        case 0x0000...0x00FF:
            return basic(low)
        case 0x0100...0x1FFF:  // modifier + key, e.g. LSFT(KC_9) = "("
            let mods = (keycode >> 8) & 0x1F
            if mods & 0x0F == 0x02, let symbol = shifted[low] { return KeyLabel(symbol, kind: .symbol) }
            let base = basic(low)
            return KeyLabel(modifiers(mods) + base.main, kind: base.kind == .letter ? .letter : .special)
        case 0x2000...0x3FFF:  // mod-tap: tap for the key, hold for the modifier
            var base = basic(low)
            base.sub = modifiers((keycode >> 8) & 0x1F)
            return base
        case 0x4000...0x4FFF:  // layer-tap
            let layer = Int((keycode >> 8) & 0x0F)
            if low == 0x72 {  // F23: this keymap's "tap toggles numbers" thumb
                return KeyLabel("Num", sub: layerName(layer), kind: .layer)
            }
            if low == 0x73 {  // F24: this keymap's "tap repeats, hold dictates" thumb
                return KeyLabel("repeat", sub: "talk", kind: .layer)
            }
            if layer == 0, let action = longPress[low] {
                return KeyLabel(basic(low).main, sub: action, kind: .letter)
            }
            var base = basic(low)
            base.sub = layerName(layer)
            base.kind = .layer
            return base
        case 0x5200...0x521F: return KeyLabel("→\(layerName(Int(keycode & 0x1F)))", kind: .layer)
        case 0x5220...0x523F: return KeyLabel(layerName(Int(keycode & 0x1F)), sub: "hold", kind: .layer)
        case 0x5260...0x527F: return KeyLabel(layerName(Int(keycode & 0x1F)), sub: "toggle", kind: .layer)
        case 0x5280...0x529F: return KeyLabel(layerName(Int(keycode & 0x1F)), sub: "once", kind: .layer)
        case 0x52A0...0x52BF: return KeyLabel(modifiers(keycode & 0x1F), sub: "once", kind: .modifier)
        case 0x7781: return KeyLabel("USB / BT", kind: .special)  // the Toucan2's, like the three below
        case 0x7784: return KeyLabel("USB", kind: .special)
        case 0x7792: return KeyLabel("forget", kind: .special)
        case 0x7793...0x7797: return KeyLabel("device \(keycode - 0x7792)", kind: .special)
        case 0x7C00: return KeyLabel("boot", kind: .special)
        case 0x7C53: return KeyLabel("record", kind: .special)
        case 0x7E45: return KeyLabel("replay", kind: .special)
        case 0x7E46: return KeyLabel("⌫", sub: "word", kind: .special)
        case 0x7E47: return KeyLabel("⌫", sub: "line", kind: .special)
        case 0x7E48: return KeyLabel("select", sub: "word", kind: .special)
        case 0x7E49: return KeyLabel("previous", sub: "app", kind: .special)
        case 0x7E4A: return KeyLabel("waiting", sub: "Claude", kind: .special)
        case 0x701D: return KeyLabel("⌘⌃", sub: "swap", kind: .special)
        case 0x7C73: return KeyLabel("CAPS", sub: "word", kind: .special)
        case 0x7C79: return KeyLabel("repeat", kind: .special)
        case 0x7C7B: return KeyLabel("lock", sub: "layer", kind: .layer)
        default:
            if let name = userKeys[keycode] { return KeyLabel(name, kind: .symbol) }
            return KeyLabel(String(format: "%04X", keycode), kind: .special)
        }
    }
}
