import AppKit
import CompanionCore
import SwiftUI

// Drawing the keyboard: what is printed on a key, and the key itself.

/// What a key shows: a symbol or a short text, a word under it, and its full name.
struct Legend: Equatable {
    var text: String
    /// An SF Symbol shown in place of the text.
    var icon: String?
    var caption: String?
    /// The whole thing in words, for search, tooltips and VoiceOver.
    var name: String
    var kind: KeyLabel.Kind
    var hint: String?

    /// Keys that a symbol or a plain word says better than the short label, by label and second line.
    private static let better: [String: (icon: String?, caption: String?, name: String)] = [
        "mute": ("speaker.slash.fill", "mute", "Mute"),
        "vol+": ("speaker.plus.fill", "louder", "Volume up"),
        "vol−": ("speaker.minus.fill", "quieter", "Volume down"),
        "play": ("playpause.fill", "play", "Play or pause"),
        "next": ("forward.end.fill", "next", "Next track"),
        "prev": ("backward.end.fill", "previous", "Previous track"),
        "M↑": ("arrowtriangle.up.fill", "pointer", "Pointer up"),
        "M↓": ("arrowtriangle.down.fill", "pointer", "Pointer down"),
        "M←": ("arrowtriangle.left.fill", "pointer", "Pointer left"),
        "M→": ("arrowtriangle.right.fill", "pointer", "Pointer right"),
        "Wh↑": ("chevron.up.2", "scroll", "Scroll up"),
        "Wh↓": ("chevron.down.2", "scroll", "Scroll down"),
        "Wh←": ("chevron.left.2", "scroll", "Scroll left"),
        "Wh→": ("chevron.right.2", "scroll", "Scroll right"),
        "click": ("cursorarrow.click", "click", "Click"),
        "right click": ("contextualmenu.and.cursorarrow", "right click", "Right click"),
        "middle click": ("computermouse", "middle", "Middle click"),
        "drag": ("hand.draw.fill", "drag", "Drag: hold the mouse button until pressed again"),
        "slow": ("tortoise.fill", "slow", "Slow pointer"),
        "fast": ("hare.fill", "fast", "Fast pointer"),
        "lock layer": ("lock.fill", "lock layer", "Lock layer: stay on it without holding"),
        "record": ("record.circle", "record", "Record keys"),
        "replay": ("play.circle", "replay", "Replay the recorded keys"),
        "repeat": ("repeat", nil, "Repeat the last key"),
        "select word": ("character.cursor.ibeam", "select word", "Select word"),
        "boot": ("bolt.fill", "flash", "Flashing mode"),
        "USB / BT": ("cable.connector", "USB / BT", "Switch between USB and Bluetooth"),
        "USB": ("cable.connector", "USB", "Type on the computer at the end of the cable"),
        "forget": ("xmark.circle", "forget", "Forget the pairing with the Bluetooth device picked last"),
        "device 1": ("1.circle", "device", "Type on Bluetooth device 1"),
        "device 2": ("2.circle", "device", "Type on Bluetooth device 2"),
        "device 3": ("3.circle", "device", "Type on Bluetooth device 3"),
        "device 4": ("4.circle", "device", "Type on Bluetooth device 4"),
        "device 5": ("5.circle", "device", "Type on Bluetooth device 5"),
        "⌘⌃ swap": ("arrow.left.arrow.right", "⌘⌃ swap", "Swap ⌘ and ⌃ (for Windows)"),
        "⌫": ("delete.left", nil, "Backspace"),
        "⌫ word": ("delete.left", "word", "Delete word"),
        "⌫ line": ("delete.left", "line", "Delete line"),
        "⌦": ("delete.right", nil, "Delete forward"),
        "⏎": ("return", nil, "Enter"),
        "␣": ("space", nil, "Space"),
        "⇥": ("arrow.right.to.line", nil, "Tab"),
        "esc": (nil, nil, "Escape"),
        "←": ("arrow.left", nil, "Left arrow"),
        "→": ("arrow.right", nil, "Right arrow"),
        "↑": ("arrow.up", nil, "Up arrow"),
        "↓": ("arrow.down", nil, "Down arrow"),
        "PgUp": (nil, "page up", "Page up"),
        "PgDn": (nil, "page down", "Page down"),
        "⌘→": (nil, "line end", "End of line"),
        "⌘←": (nil, "line start", "Start of line"),
        "⌥→": (nil, "next word", "Next word"),
        "⌥←": (nil, "prev word", "Previous word"),
        "⌘⇥": (nil, "next app", "Next app"),
        "⇧⇥": (nil, "apps back", "Back through the apps"),
        "⌘Z": (nil, "undo", "Undo"),
        "⌘X": (nil, "cut", "Cut"),
        "⌘C": (nil, "copy", "Copy"),
        "⌘V": (nil, "paste", "Paste"),
        "⌘ once": (nil, "next key", "⌘ for the next key"),
        "⌥ once": (nil, "next key", "⌥ for the next key"),
        "⇧ once": (nil, "next key", "⇧ for the next key"),
        "⌃ once": (nil, "next key", "⌃ for the next key"),
        "CAPS word": ("capslock.fill", "caps word", "Caps Word"),
    ]

    init(text: String, icon: String? = nil, caption: String? = nil, name: String, kind: KeyLabel.Kind) {
        self.text = text
        self.icon = icon
        self.caption = caption
        self.name = name
        self.kind = kind
    }

    init(_ label: KeyLabel) {
        let whole = label.sub.map { "\(label.main) \($0)" } ?? label.main
        let known = Self.better[whole]
        let main = known ?? Self.better[label.main]
        text = label.main
        icon = main?.icon
        kind = label.kind
        hint = label.hint
        if let known {
            caption = known.caption
            name = known.name
        } else {
            // A second line of its own: what the key does when held.
            caption = label.sub ?? main?.caption
            name = [main?.name ?? label.main, label.sub.map { "held: \($0)" }].compactMap { $0 }.joined(separator: ", ")
        }
        if label.main.hasPrefix("→"), label.kind == .layer, label.main.count > 1 {
            text = String(label.main.dropFirst())
            icon = "arrow.turn.up.left"
            caption = text
            name = "Go to the \(text) layer"
        }
    }

    var isBlank: Bool { kind == .empty || kind == .transparent }

    func matches(_ query: String) -> Bool {
        guard !query.isEmpty, !isBlank else { return false }
        // A single character means exactly that key; a word may match anywhere in the name.
        if query.count == 1 { return text.caseInsensitiveCompare(query) == .orderedSame }
        return text.localizedCaseInsensitiveContains(query) || name.localizedCaseInsensitiveContains(query)
            || (caption?.localizedCaseInsensitiveContains(query) ?? false)
    }
}

/// The symbol or text of a legend at a size.
struct LegendMark: View {
    let legend: Legend
    let size: CGFloat
    var weight = Font.Weight.semibold

    /// Long texts one step smaller, so they fit without squeezing.
    private var textSize: CGFloat {
        let letters = legend.text.count
        if letters > 3 { return size * 0.62 }
        return letters > 1 ? size * 0.82 : size
    }

    var body: some View {
        if let icon = legend.icon {
            Image(systemName: icon).font(.system(size: size * 0.86, weight: weight)).frame(height: size * 1.2)
        } else {
            Text(legend.text)
                .font(.system(size: textSize, weight: weight, design: .rounded))
                .frame(height: size * 1.2)
        }
    }
}

/// The body of a key: its face, a thin edge and a little depth.
struct KeyFace: View {
    var fill = Theme.key
    var edge = Theme.keyEdge
    var radius: CGFloat = 9
    var empty = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if empty {
            shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        } else {
            shape.fill(fill)
                .shadow(color: .black.opacity(0.18), radius: 0.5, y: 1)
                .overlay(shape.strokeBorder(edge, lineWidth: 1))
        }
    }
}

/// Lays keys out where they sit on the desk. What each looks like is up to the caller.
struct Board<Cap: View>: View {
    let keys: [PhysicalKey]
    let unit: CGFloat
    var gap: CGFloat = 5
    @ViewBuilder let cap: (PhysicalKey) -> Cap

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(keys, id: \.self) { key in
                cap(key)
                    .frame(width: key.w * unit - gap, height: key.h * unit - gap)
                    .offset(x: key.x * unit + gap / 2, y: key.y * unit + gap / 2)
            }
        }
        .frame(width: Layout.width(of: keys) * unit, height: Layout.height(of: keys) * unit, alignment: .topLeading)
    }
}

/// A key as it is on one layer: a large legend, and a word under it.
struct LayerCap: View {
    let legend: Legend
    var fill = Theme.key
    var edge = Theme.keyEdge
    /// For fills that carry data or a highlight.
    var ink: Color?
    var captionColor: Color?
    var size: CGFloat = 20
    /// A last line in place of the caption, such as a percentage. A space keeps its place.
    var footer: String?

    var body: some View {
        let text = ink ?? Color.primary
        ZStack {
            KeyFace(fill: fill, edge: edge, radius: size * 0.45, empty: legend.kind == .empty)
            VStack(spacing: 1) {
                LegendMark(legend: legend, size: size)
                    .foregroundStyle(legend.kind == .transparent ? text.opacity(0.32) : text)
                if let footer {
                    Text(footer).font(.system(size: 10.5, weight: .medium)).monospacedDigit().foregroundStyle(text.opacity(0.85))
                } else if let caption = legend.caption ?? legend.hint {
                    Text(caption)
                        .font(.system(size: max(size * 0.48, 7), weight: .medium))
                        .foregroundStyle(legend.kind == .transparent ? text.opacity(0.32) : captionColor ?? text.opacity(0.62))
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, 2)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(legend.name)
    }
}

/// A key with all its layers: the base legend in the middle, and one layer in each corner.
struct MergedCap: View {
    let content: KeymapContent
    let key: PhysicalKey
    var query = ""
    /// The layer that is on right now: its corner stands out and the rest steps back.
    var focus: Int?

    var body: some View {
        let base = content.legend(key, on: 0)
        let opens = content.opens(key)
        let holding = opens != nil && opens == focus
        ZStack {
            KeyFace(edge: holding ? Theme.layer(opens!) : Theme.keyEdge)
            VStack(spacing: key.isThumb ? 2 : 0) {
                LegendMark(legend: base, size: key.isThumb ? 19 : 22)
                    .foregroundStyle(Color.primary.opacity(faded(base) ? 0.18 : focus != nil && !holding ? 0.3 : 1))
                if let opens {
                    // The key that opens a layer says so in that layer's colour.
                    Text(Keycodes.layerName(opens))
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(Theme.onColor)
                        .padding(.horizontal, 6)
                        .frame(height: 14)
                        .background(Capsule().fill(Theme.layer(opens)))
                        .opacity(!query.isEmpty || (focus != nil && !holding) ? 0.35 : 1)
                } else if let caption = base.caption {
                    Text(caption).font(.system(size: 9.5, weight: .medium)).foregroundStyle(Color.secondary.opacity(faded(base) || focus != nil ? 0.35 : 1))
                }
            }
            ForEach(KeymapContent.corners, id: \.layer) { corner in
                if let legend = content.corner(key, layer: corner.layer) {
                    let hit = legend.matches(query)
                    LegendMark(legend: legend, size: 13.5)
                        .foregroundStyle(hit ? Theme.onColor : Theme.layer(corner.layer).opacity(faded(legend) || (focus != nil && focus != corner.layer) ? 0.22 : 1))
                        .padding(.horizontal, hit ? 4 : 0)
                        .background(RoundedRectangle(cornerRadius: 4).fill(hit ? Theme.layer(corner.layer) : .clear))
                        .padding(.horizontal, hit ? 3 : 7)
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: corner.place)
                }
            }
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.primary, lineWidth: 2)
                .opacity(base.matches(query) ? 0.9 : 0)
        }
        .lineLimit(1)
        .help(content.summary(key))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(content.summary(key))
    }

    private func faded(_ legend: Legend) -> Bool { !query.isEmpty && !legend.matches(query) }
}

// MARK: What the keymap says

/// Everything the keymap page, the layer popup and the PDF show, gathered once so they agree:
/// the layers the keyboard reports, plus the combos and modifier shortcuts from keymap.c.
struct KeymapContent {
    let board: Keyboard
    let keymap: [[UInt16]]
    let keys: [PhysicalKey]
    let cols: Int
    let combos: [KeymapGuide.Shortcut]
    let overrides: [KeymapGuide.Shortcut]
    let howTos: [KeymapGuide.HowTo]

    /// Which corner of a key each layer's legend sits in.
    static let corners: [(layer: Int, place: Alignment)] = [
        (Layout.symbolLayer, .topLeading), (Layout.numberLayer, .topTrailing),
        (Layout.bothLayers.first, .bottomLeading), (Layout.mouseLayer, .bottomTrailing),
    ]

    /// Of the keyboard in use unless another is named.
    @MainActor init(model: CompanionModel, board: Keyboard? = nil) {
        self.board = board ?? model.inUse
        keymap = model.keymap(of: self.board)
        cols = model[self.board].cols
        keys = Layout.keys(for: keymap, cols: cols)
        let found = model.shortcuts
        combos = found.combos
        overrides = found.overrides
        var tips = KeymapGuide.howTos(keymap: keymap, keys: keys, cols: cols) + KeymapGuide.howTos(combos: combos)
        if let steps = KeymapGuide.flashingSteps(keymap: keymap, keys: keys, cols: cols) {
            tips.append(KeymapGuide.HowTo(title: "Flash by hand", steps: steps.joined(separator: ". ") + ". The Firmware page normally does this for you."))
        }
        howTos = tips
    }

    func position(_ key: PhysicalKey) -> Int { Layout.position(key, cols: cols) }

    /// Layers to choose from: the ones with more than a key or two (Boot has its how-to).
    var layers: [Int] {
        let order = Layout.sheetOrder.filter { $0 < keymap.count } + keymap.indices.filter { !Layout.sheetOrder.contains($0) }
        return order.filter { layer in keymap[layer].filter { $0 > 1 }.count > 3 }
    }

    /// The keys you hold to be on a layer: its own, or both keys for the layer two of them open.
    func held(on layer: Int) -> Set<Int> {
        let holds = { (layer: Int) in KeymapGuide.holdPositions(for: layer, base: keymap.first ?? []) }
        let both = Layout.bothLayers
        return layer == both.opens ? holds(both.first).union(holds(both.second)) : holds(layer)
    }

    /// The key that, held together with this layer's own key, opens a third layer.
    private func alsoHeld(on layer: Int) -> Set<Int> {
        let both = Layout.bothLayers
        guard let other = layer == both.first ? both.second : layer == both.second ? both.first : nil else { return [] }
        return held(on: other)
    }

    func isHeld(_ key: PhysicalKey, on layer: Int) -> Bool { held(on: layer).contains(position(key)) }

    /// The layer a base-layer key opens while held.
    func opens(_ key: PhysicalKey) -> Int? { keymap.indices.first { isHeld(key, on: $0) } }

    /// What to print on a key on a layer. One that does the same as on the base layer shows that,
    /// marked transparent so it can be drawn faint.
    func legend(_ key: PhysicalKey, on layer: Int) -> Legend {
        let at = position(key)
        if held(on: layer).contains(at) { return Legend(text: "held", name: "Held for this layer", kind: .special) }
        if alsoHeld(on: layer).contains(at) {
            let name = Keycodes.layerName(Layout.bothLayers.opens)
            return Legend(text: name, caption: "hold too", name: "Hold as well for the \(name) layer", kind: .layer)
        }
        let code = layer < keymap.count && at < keymap[layer].count ? keymap[layer][at] : 0
        if code == 1, let base = keymap.first, at < base.count {
            var legend = Legend(Keycodes.label(base[at]))
            legend.kind = legend.kind == .empty ? .empty : .transparent
            legend.caption = nil
            return legend
        }
        return Legend(Keycodes.label(keymap: keymap, layer: layer, position: at))
    }

    /// A layer's legend for a corner of the merged key; nil when there is nothing new to say.
    func corner(_ key: PhysicalKey, layer: Int) -> Legend? {
        guard layer < keymap.count, !isHeld(key, on: layer), !alsoHeld(on: layer).contains(position(key)) else { return nil }
        let legend = legend(key, on: layer)
        return legend.isBlank || legend.text == self.legend(key, on: 0).text ? nil : legend
    }

    /// "K" or "the right inner thumb".
    func place(_ key: PhysicalKey) -> String {
        KeymapGuide.thumbName(key, among: keys).map { "the \($0)" } ?? legend(key, on: 0).text
    }

    /// Everything a key does, one layer per line, for its tooltip.
    func summary(_ key: PhysicalKey) -> String {
        layers.compactMap { layer -> String? in
            let legend = legend(key, on: layer)
            return legend.isBlank || isHeld(key, on: layer) ? nil : "\(Keycodes.layerName(layer)): \(legend.name)"
        }.joined(separator: "\n")
    }

    // MARK: Search

    /// One way to get what was searched for, in steps.
    struct Answer: Identifiable {
        let legend: Legend
        let layer: Int?
        let steps: String
        let id: String
    }

    func answers(to query: String) -> [Answer] {
        guard !query.isEmpty else { return [] }
        var found: [Answer] = []
        // Undo, cut, copy and paste with the Cmd thumb: on no key's legend, so they are named here.
        if query.count > 1, let base = keymap.first, let thumb = KeymapGuide.commandThumb(base: base, keys: keys, cols: cols) {
            for (name, code) in KeymapGuide.commandLetters where name.localizedCaseInsensitiveContains(query) {
                guard let key = keys.first(where: { Keycodes.label(base[position($0)]).main == Keycodes.basic(code).main }) else { continue }
                found.append(Answer(legend: Legend(Keycodes.label(0x0800 | UInt16(code))), layer: 0,
                                    steps: "Hold \(place(thumb)), then press \(place(key))", id: "command:\(name)"))
            }
        }
        for layer in layers {
            for key in keys {
                let legend = legend(key, on: layer)
                guard legend.matches(query), !isHeld(key, on: layer) else { continue }
                // What only a hold gives, such as "talk", isn't a press.
                let onlyHeld = layer == 0 && query.count > 1 && !legend.text.localizedCaseInsensitiveContains(query)
                    && Keycodes.label(keymap[0][position(key)]).sub?.localizedCaseInsensitiveContains(query) == true
                found.append(Answer(legend: legend, layer: layer, steps: onlyHeld ? "Hold \(place(key)) a moment" : steps(key, on: layer), id: "\(layer):\(position(key))"))
            }
        }
        for shortcut in overrides + combos where shortcut.result.localizedCaseInsensitiveContains(query) {
            let isCombo = combos.contains(shortcut)
            found.append(Answer(legend: Legend(text: shortcut.result, name: shortcut.result, kind: .symbol), layer: nil,
                                steps: isCombo ? "Press \(shortcut.keys) together" : "Press \(shortcut.keys)", id: shortcut.keys))
        }
        return found
    }

    private func steps(_ key: PhysicalKey, on layer: Int) -> String {
        guard layer != 0 else { return "Press \(place(key))" }
        if layer == Layout.numberLayer, let num = keys.first(where: { keymap[0][position($0)] & 0xF0FF == 0x4072 }) {
            return "Tap \(place(num)), then press \(place(key))"
        }
        let both = Layout.bothLayers
        if layer == both.opens, let a = keys.first(where: { isHeld($0, on: both.first) }), let b = keys.first(where: { isHeld($0, on: both.second) }) {
            return "Hold \(place(a)) and \(place(b)), then press \(place(key))"
        }
        if let hold = keys.first(where: { isHeld($0, on: layer) }) { return "Hold \(place(hold)), then press \(place(key))" }
        // A layer that stays on once a key on another one has switched to it, such as Boot.
        for from in keymap.indices where from == 0 || KeymapGuide.isHeld(layer: from, base: keymap[0]) {
            if let way = keys.first(where: { keymap[from][position($0)] == 0x5200 + UInt16(layer) }) {
                return "\(steps(way, on: from)). Let go, then press \(place(key))"
            }
        }
        return "Press \(place(key))"
    }

    /// Which keys hold each modifier, such as "⌘ is A or ⏎".
    var modifierHomes: String {
        guard let base = keymap.first else { return "" }
        var homes: [(String, [String])] = []
        for key in keys {
            let code = base[position(key)]
            guard (0x2000...0x3FFF).contains(code) else { continue }
            let label = Keycodes.label(code)
            guard let glyph = label.sub else { continue }
            if let index = homes.firstIndex(where: { $0.0 == glyph }) { homes[index].1.append(label.main) } else { homes.append((glyph, [label.main])) }
        }
        return homes.map { "\($0.0) is \($0.1.joined(separator: " or "))" }.joined(separator: ", ")
    }
}
