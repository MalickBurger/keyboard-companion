import AppKit
import CompanionCore
import SwiftUI

/// What the search window shows: the words typed so far, the copies that have them, and which one
/// Enter pastes. It looks through the copies as they were when it opened.
@MainActor
final class ClipboardSearch: ObservableObject {
    @Published var query = "" { didSet { if query != oldValue { find() } } }
    @Published private(set) var found: [Clip] = []
    @Published private(set) var selected = 0
    private(set) var words: [String] = []
    private let history: ClipboardHistory

    init(history: ClipboardHistory) {
        self.history = history
        find()
    }

    private func find() {
        words = ClipSearch.words(query)
        found = history.search(query)
        selected = 0
    }

    var choice: Clip? { found.indices.contains(selected) ? found[selected] : nil }

    func move(by rows: Int) {
        guard !found.isEmpty else { return }
        selected = min(max(0, selected + rows), found.count - 1)
    }

    func select(_ clip: Clip) {
        if let at = found.firstIndex(where: { $0.id == clip.id }) { selected = at }
    }
}

/// The search window. It takes the keyboard without bringing this app to the front, so the app you
/// were in stays where it was, and a paste lands there once the window has gone.
@MainActor
final class SearchPanel: NSPanel {
    let search: ClipboardSearch
    private let done: (_ choice: Clip?, _ plain: Bool) -> Void
    private var closing = false

    init(search: ClipboardSearch, done: @escaping (_ choice: Clip?, _ plain: Bool) -> Void) {
        self.search = search
        self.done = done
        super.init(contentRect: NSRect(origin: .zero, size: SearchView.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: SearchView(search: search) { [weak self] in self?.finish($0) })
        host.sizingOptions = []  // as for the popup: the size is ours, not SwiftUI's to negotiate
        host.frame = NSRect(origin: .zero, size: SearchView.size)
        contentView = host
    }

    override var canBecomeKey: Bool { true }

    /// Opens on the screen the pointer is on, a little above the middle.
    func open() {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let area = screen?.visibleFrame {
            setFrameOrigin(NSPoint(x: area.midX - frame.width / 2, y: area.minY + (area.height - frame.height) * 0.62))
        }
        makeKeyAndOrderFront(nil)
        focusField()
    }

    /// SwiftUI leaves the focus alone in a window of an app that isn't in front.
    func focusField() {
        func field(in view: NSView?) -> NSTextField? {
            guard let view else { return nil }
            if let field = view as? NSTextField, field.isEditable { return field }
            return view.subviews.lazy.compactMap(field(in:)).first
        }
        contentView?.layoutSubtreeIfNeeded()
        if !(firstResponder is NSTextView), let field = field(in: contentView) { makeFirstResponder(field) }
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, handle(event) { return }
        super.sendEvent(event)
    }

    /// The keys that work the list; all others are typing. While an accent or a Japanese word is
    /// being put together, these keys belong to that.
    private func handle(_ event: NSEvent) -> Bool {
        if (firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
        switch event.keyCode {
        case 125: search.move(by: 1)
        case 126: search.move(by: -1)
        case 121: search.move(by: SearchView.rows)
        case 116: search.move(by: -SearchView.rows)
        case 36, 76:
            if let choice = search.choice { finish(choice, plain: event.modifierFlags.contains(.shift)) }
        case 53: finish(nil)
        case 48: break  // Tab would leave the search field, and there is nowhere to go
        default: return false
        }
        return true
    }

    private func finish(_ choice: Clip?, plain: Bool = false) {
        guard !closing else { return }
        closing = true
        orderOut(nil)
        done(choice, plain)
    }

    /// Goes for a new one: the keyboard still waits for the paste.
    func makeRoom() {
        closing = true
        orderOut(nil)
    }

    /// A click anywhere else closes it.
    override func resignKey() {
        super.resignKey()
        finish(nil)
    }
}

/// A search field whose hint is dimmer than what you type; macOS draws both alike.
struct HintedField: View {
    let hint: String
    @Binding var text: String

    var body: some View {
        TextField("", text: $text).textFieldStyle(.plain).accessibilityLabel(hint)
            .background(alignment: .leading) {
                if text.isEmpty { Text(hint).foregroundStyle(.tertiary).allowsHitTesting(false).accessibilityHidden(true) }
            }
    }
}

struct SearchView: View {
    @ObservedObject var search: ClipboardSearch
    let choose: (Clip) -> Void
    static let size = CGSize(width: 800, height: 470)
    static let rows = 8
    private static let row: CGFloat = 44

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 17, weight: .medium)).foregroundStyle(.secondary)
                HintedField(hint: "Search your copies", text: $search.query).font(.system(size: 19))
                Text(search.found.count == 1 ? "1 copy" : "\(search.found.count) copies").font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary)
            }
            .padding(.horizontal, 18)
            .frame(height: 56)
            line
            HStack(spacing: 0) {
                list.frame(width: 450)
                Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1)
                preview.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .frame(height: CGFloat(Self.rows) * Self.row + 16)
            line
            HStack(spacing: 8) {
                Spacer()
                KeyHint(key: "↩", what: "paste")
                KeyHint(key: "⇧↩", what: "plain text")
                KeyHint(key: "esc", what: "close")
            }
            .padding(.horizontal, 14)
            .frame(maxHeight: .infinity)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(white: 0.11).opacity(0.98)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .environment(\.colorScheme, .dark)
    }

    private var line: some View { Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1) }

    @ViewBuilder private var list: some View {
        if search.found.isEmpty {
            Text(search.words.isEmpty ? "Nothing copied yet" : "No copy has all of these words")
                .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { scroller in
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(search.found.enumerated()), id: \.element.id) { at, clip in
                            row(clip, selected: at == search.selected).id(clip.id)
                        }
                    }
                    .padding(8)
                }
                .scrollIndicators(.never)  // a scroll bar would make the rows narrower on long lists only
                .onChange(of: search.selected) { if let clip = search.choice { scroller.scrollTo(clip.id) } }
                .onChange(of: search.query) { if let clip = search.choice { scroller.scrollTo(clip.id, anchor: .top) } }
            }
        }
    }

    private func row(_ clip: Clip, selected: Bool) -> some View {
        HStack(spacing: 10) {
            ClipIcon(clip: clip).frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(marked(clip.excerpt(for: search.words))).font(.system(size: 13)).lineLimit(1)
                Text(marked(clip.origin)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(height: Self.row)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(selected ? 0.14 : 0)))
        .contentShape(Rectangle())
        .onTapGesture { choose(clip) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    /// The selected copy, larger, from where the first match is.
    @ViewBuilder private var preview: some View {
        if let clip = search.choice {
            VStack(alignment: .leading, spacing: 8) {
                switch clip.kind {
                case .image:
                    if let picture = Thumbnails.image(for: clip, largest: 640) {
                        Image(nsImage: picture).resizable().aspectRatio(contentMode: .fit)
                            .frame(maxWidth: picture.size.width, maxHeight: picture.size.height).clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                case .files:
                    ForEach(Array(clip.fileNames.prefix(12).enumerated()), id: \.offset) { _, name in
                        Label { Text(marked(name)).lineLimit(1).truncationMode(.middle) } icon: { Image(systemName: "doc").foregroundStyle(.secondary) }
                            .font(.system(size: 12.5))
                    }
                case .text, .link:
                    Text(marked(clip.passage(for: search.words))).font(.system(size: 12.5)).lineSpacing(2)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipped()
        }
    }

    /// The words that were found stand out.
    private func marked(_ text: String) -> AttributedString {
        var out = AttributedString(text)
        for range in ClipSearch.ranges(of: search.words, in: text) {
            guard let from = AttributedString.Index(range.lowerBound, within: out), let to = AttributedString.Index(range.upperBound, within: out) else { continue }
            out[from..<to].foregroundColor = Theme.data
            out[from..<to].inlinePresentationIntent = .stronglyEmphasized
        }
        return out
    }
}
