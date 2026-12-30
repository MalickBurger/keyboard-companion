import AppKit
import CompanionCore
import SwiftUI

// The look every page shares: colours, cards, the page frame and the small controls.

enum Theme {
    /// Every page's content has this width, so nothing jumps sideways between sections.
    static let contentWidth: CGFloat = 972
    static let sidebarWidth: CGFloat = 212
    static let gap: CGFloat = 16

    static func dynamic(light: UInt32, dark: UInt32) -> Color {
        func color(_ hex: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        let pair = (light: color(light), dark: color(dark))
        return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? pair.dark : pair.light })
    }

    /// Data, and nothing else: every bar and the heatmap.
    static let data = dynamic(light: 0xD9660A, dark: 0xE07B22)
    static let page = dynamic(light: 0xF6F6F7, dark: 0x1C1C1E)
    static let sidebar = dynamic(light: 0xEAEAED, dark: 0x252528)
    static let card = dynamic(light: 0xFFFFFF, dark: 0x28282A)
    static let key = dynamic(light: 0xFFFFFF, dark: 0x3A3A3D)
    static let keyEdge = dynamic(light: 0xD9D9DE, dark: 0x4A4A4E)
    static let well = Color.primary.opacity(0.07)
    static let good = dynamic(light: 0x15803D, dark: 0x4CC95F)
    static let warning = dynamic(light: 0xA15C00, dark: 0xF0B429)

    /// Each layer's own colour, on its keys and on the thumb key that opens it. Never the only
    /// clue: the layer is always named, and on the big keyboard it also has its own corner.
    static func layer(_ index: Int) -> Color {
        switch index {
        case 1: dynamic(light: 0x0A7A1B, dark: 0x4CC95F)  // Num
        case 2: dynamic(light: 0xB5266A, dark: 0xF284B4)  // Nav
        case 4: dynamic(light: 0x1B64BE, dark: 0x6FB1F5)  // Sym
        case 5: dynamic(light: 0x5236C8, dark: 0xB3A6F7)  // Fun
        case 6: dynamic(light: 0x8A5E00, dark: 0xE3AE3F)  // Mouse
        default: dynamic(light: 0x55555A, dark: 0xB4B4BA)  // Base, Boot
        }
    }

    /// Text on top of a layer colour, the good or the warning colour.
    static let onColor = dynamic(light: 0xFFFFFF, dark: 0x141414)
}

// MARK: Page

/// The frame of every page: the title and one line about it, the filters at the right, and the
/// content below. The header stays put while the content scrolls.
struct Page<Filters: View, Content: View>: View {
    let title: String
    let note: String
    @ViewBuilder var filters: Filters
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 24, weight: .bold))
                    Text(note).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 12)
                filters
            }
            .frame(width: Theme.contentWidth, height: 52)
            .padding(.top, 26)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity)
            GeometryReader { area in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: Theme.gap) { content }
                        .frame(width: Theme.contentWidth, alignment: .leading)
                        .padding(.top, 2)
                        .padding(.bottom, 24)
                        // Placed from the left, not centred: a scroll bar would push it out of line.
                        .padding(.leading, max(0, (area.size.width - Theme.contentWidth) / 2))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .background(Theme.page)
    }
}

extension Page where Filters == EmptyView {
    init(title: String, note: String, @ViewBuilder content: () -> Content) {
        self.init(title: title, note: note, filters: { EmptyView() }, content: content)
    }
}

// MARK: Cards

/// A rounded panel, with an optional title, an ⓘ for the fine print and something at the right.
struct Card<Trailing: View, Content: View>: View {
    var title: String?
    var info: String?
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                HStack(spacing: 6) {
                    Text(title).font(.headline)
                    if let info { InfoButton(text: info) }
                    Spacer(minLength: 8)
                    trailing
                }
                .frame(height: 24)
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .cardSurface()
    }
}

extension Card where Trailing == EmptyView {
    init(title: String? = nil, info: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title: title, info: info, trailing: { EmptyView() }, content: content)
    }
}

extension View {
    func cardSurface(_ radius: CGFloat = 12) -> some View {
        background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color.primary.opacity(0.07), lineWidth: 1))
    }
}

/// How something is counted, for when you want to know. It opens on a click, so the page itself
/// can stay short.
struct InfoButton: View {
    let text: String
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            Image(systemName: "info.circle").font(.callout).foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("About this")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 300, alignment: .leading)
                .padding(14)
        }
    }
}

/// One number with what it is and a detail. Always three lines, so a row of them lines up.
struct StatTile: View {
    let title: String
    let value: String
    var detail = " "

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            Text(value).font(.system(size: 24, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
        .accessibilityElement(children: .combine)
    }
}

/// A named bar with its value: rankings, rows and shares.
struct BarRow: View {
    let name: String
    let share: Double
    let value: String
    var nameWidth: CGFloat = 96
    var valueWidth: CGFloat = 52
    var help = ""

    var body: some View {
        HStack(spacing: 10) {
            Text(name).font(.callout).lineLimit(1).minimumScaleFactor(0.8).frame(width: nameWidth, alignment: .leading)
            Bar(share: share)
            Text(value).font(.callout).monospacedDigit().lineLimit(1).frame(width: valueWidth, alignment: .trailing)
        }
        .frame(height: 20)
        .contentShape(Rectangle())
        .help(help)
        .accessibilityElement(children: .combine)
    }
}

/// A bar on its track: square where it starts, rounded where it ends.
struct Bar: View {
    let share: Double
    var height: CGFloat = 8

    var body: some View {
        GeometryReader { area in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.well)
                UnevenRoundedRectangle(topLeadingRadius: 1, bottomLeadingRadius: 1, bottomTrailingRadius: 4, topTrailingRadius: 4)
                    .fill(Theme.data)
                    .frame(width: share <= 0 ? 0 : max(3, area.size.width * min(share, 1)))
            }
        }
        .frame(height: height)
    }
}

/// A line that tells you something needs doing, with the button that does it.
struct Notice: View {
    enum Tone { case info, good, warning }
    let tone: Tone
    let text: String
    var button: String?
    var action: () -> Void = {}

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: tone == .good ? "checkmark.circle.fill" : tone == .warning ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .foregroundStyle(tone == .good ? Theme.good : tone == .warning ? Theme.warning : Color.secondary)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let button { Button(button, action: action) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .cardSurface()
    }
}

// MARK: Controls

/// A row of choices in equal segments of fixed size. The system's segmented control gives the
/// chosen segment a different width, so the whole row shifts as the choice moves; this one
/// changes only the highlight.
struct Segmented<Value: Hashable>: View {
    let options: [(value: Value, title: String)]
    @Binding var selection: Value
    @Environment(\.colorScheme) private var scheme

    init(options: [(Value, String)], selection: Binding<Value>) {
        self.options = options.map { (value: $0.0, title: $0.1) }
        _selection = selection
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options.indices, id: \.self) { index in
                let option = options[index]
                let chosen = option.value == selection
                let raised: Color = scheme == .dark ? .white.opacity(0.2) : .white
                Button { selection = option.value } label: {
                    Text(option.title)
                        .font(.system(size: 12.5))
                        .lineLimit(1)
                        .foregroundStyle(chosen ? Color.primary : Color.primary.opacity(0.7))
                        .frame(maxWidth: .infinity)
                        .frame(height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(chosen ? raised : Color.clear)
                                .shadow(color: .black.opacity(chosen && scheme != .dark ? 0.15 : 0), radius: 1, y: 0.5)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.well))
    }
}

extension Segmented where Value: CaseIterable & RawRepresentable, Value.RawValue == String {
    /// One segment per case, titled with its raw value.
    init(selection: Binding<Value>) {
        self.init(options: Value.allCases.map { ($0, $0.rawValue) }, selection: selection)
    }
}

/// The layers as buttons of equal width, each with its colour. `detail` is a small number.
struct LayerPicker: View {
    /// nil stands for all layers together.
    let layers: [Int?]
    @Binding var selection: Int?
    /// The layer that is on right now on the keyboard, if it should be marked.
    var live: Int?
    var detail: (Int?) -> String? = { _ in nil }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(layers, id: \.self) { layer in
                let chosen = layer == selection
                Button { selection = layer } label: {
                    HStack(spacing: 6) {
                        if let layer {
                            CornerMark(layer: layer)
                        } else {
                            Image(systemName: "square.grid.2x2").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).frame(width: 12)
                        }
                        Text(layer.map(Keycodes.layerName) ?? "All layers").font(.system(size: 12.5, weight: .medium))
                        if let text = detail(layer) {
                            Text(text).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                    .frame(height: 28)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(chosen ? Color.primary.opacity(0.14) : Theme.well.opacity(0.6)))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(layer.map(Theme.layer) ?? .clear, lineWidth: 1.5)
                        .opacity(live != nil && live == layer ? 1 : 0))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
    }
}

/// A tiny key with a dot where the layer's label sits on the big keyboard's keys.
struct CornerMark: View {
    let layer: Int

    var body: some View {
        let corner = KeymapContent.corners.first { $0.layer == layer }?.place
        ZStack(alignment: corner ?? .center) {
            RoundedRectangle(cornerRadius: 3).strokeBorder(Color.secondary.opacity(0.6), lineWidth: 1)
            Circle().fill(Theme.layer(layer)).frame(width: 5.5, height: 5.5).padding(corner == nil ? 0 : 1.5)
        }
        .frame(width: 12, height: 12)
    }
}
