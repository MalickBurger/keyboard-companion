import AppKit
import CompanionCore
import SwiftUI

/// What Claude asks, answered from a popup. Claude Code runs this app's program for each question
/// (ClaudeHook), which hands it over here and waits. Claude shows the question in its own window as well:
/// the first answer counts, and the other is taken away.
@MainActor
final class ClaudeQuestions: ObservableObject {
    @Published private(set) var isOn = false
    @Published private(set) var trouble: String?
    enum News: Equatable { case sent(String), goneMeanwhile }
    var news: (News) -> Void = { _ in }

    private struct Open {
        let asks: ClaudeAsks
        let line: ClaudeLine.Caller
        var state: Waiting.State?
    }
    private var open: [Open] = []
    private var listener: ClaudeLine.Listener?
    private(set) var panel: AskPanel?
    private var onScreen: Waiting.Conversation?
    private var timer: Timer?

    private let settings: URL, place: URL, command: String, demo: Bool
    /// What the conversations are doing; the tests put in their own.
    var states: () -> [String: Waiting.State]

    init(settings: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json"), place: URL = ClaudeLine.place,
         program: String = Bundle.main.executablePath ?? "", states: @escaping () -> [String: Waiting.State] = WaitingClaude.Files().states, demo: Bool = false) {
        self.settings = settings
        self.place = place
        self.states = states
        self.demo = demo
        command = ClaudeHook.command(program: program)
        guard !demo else { return }
        isOn = (try? String(contentsOf: settings, encoding: .utf8)).map { ClaudeHook.isOn($0, command: command) } ?? false
        if isOn { listen() }
    }

    /// Whether Claude Code is on this Mac.
    var isPossible: Bool { demo || FileManager.default.fileExists(atPath: settings.deletingLastPathComponent().path) }

    func setOn(_ on: Bool) {
        guard !demo else { return }
        do {
            // The settings can be a link to a file kept elsewhere, and can hold secrets: they stay where and as closed as they are.
            let file = settings.resolvingSymlinksInPath(), files = FileManager.default
            let isThere = files.fileExists(atPath: file.path)
            let old = isThere ? try String(contentsOf: file, encoding: .utf8) : ""
            let access = try isThere ? files.attributesOfItem(atPath: file.path)[.posixPermissions] : 0o600
            let new = try ClaudeHook.settings(old, with: on ? command : nil)
            try Data(new.utf8).write(to: file, options: .atomic)
            try files.setAttributes([.posixPermissions: access ?? 0o600], ofItemAtPath: file.path)
            trouble = nil
        } catch ClaudeHook.Trouble.unreadable {
            trouble = "Claude's settings aren't as this app knows them, so they were left alone."
            return
        } catch {
            trouble = "Claude's settings couldn't be changed: \(error.localizedDescription)"
            return
        }
        isOn = on
        if on { listen() } else { stop() }
    }

    private func listen() {
        guard listener == nil else { return }
        listener = ClaudeLine.Listener(at: place) { [weak self] in self?.heard($0, from: $1) }
        if listener == nil { trouble = "The line to Claude couldn't be opened, so it asks in its own window alone." }
    }

    func stop() {
        listener = nil
        open.forEach { $0.line.hangUp() }
        open = []
        close()
    }

    // MARK: Questions

    private func heard(_ message: Data, from line: ClaudeLine.Caller) {
        // One in a terminal, or that needs Claude's own window, is left to Claude.
        guard let asks = ClaudeAsks(message), let state = states()[asks.session], AskView.height(of: asks, title: "") != nil else { return line.hangUp() }
        open.append(Open(asks: asks, line: line, state: state.isWaiting ? state : nil))
        line.hungUp = { [weak self, unowned line] in self?.drop { $0.line === line } }
    }

    /// Those answered in Claude's own window: it doesn't tell the hook, but its state has changed.
    func check() {
        guard !open.isEmpty else { return }
        let now = states()
        for at in open.indices where open[at].state == nil {
            if let state = now[open[at].asks.session], state.isWaiting { open[at].state = state }
        }
        drop { $0.state != nil && now[$0.asks.session] != $0.state }
    }

    private func drop(_ isGone: (Open) -> Bool) {
        let gone = open.filter(isGone)
        guard !gone.isEmpty else { return }
        open.removeAll { one in gone.contains { $0.line === one.line } }
        gone.forEach { $0.line.hangUp() }
        if let onScreen, gone.contains(where: { $0.asks.session == onScreen.session }) {
            close()
            news(.goneMeanwhile)
        }
    }

    /// The keys that open the conversation: a keyboard's, or the Mac's own.
    var opens = "D + K"

    /// False when it is not known what this one asks.
    func show(_ conversation: Waiting.Conversation) -> Bool {
        guard conversation.asks, let one = open.first(where: { $0.asks.session == conversation.session }) else { return false }
        close()
        let answering = Answering(asks: one.asks, title: conversation.title, opens: opens)
        let panel = AskPanel(answering) { [weak self] in self?.finish(one, conversation, $0) }
        (self.panel, onScreen) = (panel, conversation)
        panel.open()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
        return true
    }

    /// The conversation that is asked about on the screen, which goes: you are on your way there.
    func leave() -> Waiting.Conversation? {
        defer { close() }
        return onScreen
    }

    private func finish(_ one: Open, _ conversation: Waiting.Conversation, _ chosen: [Set<Int>]?) {
        close()
        guard let chosen, let answer = one.asks.answer(chosen), open.contains(where: { $0.line === one.line }) else { return }
        open.removeAll { $0.line === one.line }
        news(one.line.say(answer) ? .sent(conversation.title) : .goneMeanwhile)
        one.line.hangUp()
    }

    private func close() {
        timer?.invalidate()
        let old = panel
        (timer, panel, onScreen) = (nil, nil, nil)
        old?.goAway()
    }
}

extension ClaudeQuestions.News {
    var text: String {
        switch self {
        case let .sent(title): "Answered: \(title)"
        case .goneMeanwhile: "That was already answered in Claude"
        }
    }
}

/// What is picked so far.
@MainActor
final class Answering: ObservableObject {
    let asks: ClaudeAsks
    let title: String
    let opens: String
    @Published private(set) var at = 0
    @Published private(set) var chosen: [Set<Int>]

    init(asks: ClaudeAsks, title: String, opens: String = "D + K") {
        self.asks = asks
        self.title = title
        self.opens = opens
        chosen = asks.questions.map { _ in [] }
    }

    var question: ClaudeAsks.Question { asks.questions[at] }
    var isLast: Bool { at == asks.questions.count - 1 }

    func choose(_ option: Int) {
        guard question.options.indices.contains(option) else { return }
        if question.takesSeveral { chosen[at].formSymmetricDifference([option]) } else { chosen[at] = [option] }
    }

    /// On to the next question; true when that was the last. Nothing happens until something is picked.
    func next() -> Bool {
        guard !chosen[at].isEmpty else { return false }
        if isLast { return true }
        at += 1
        return false
    }

    func back() { at = max(0, at - 1) }
}

/// The popup. Like the search window it takes the keyboard without bringing this app to the front, so the
/// window you were typing in is still there when it has gone.
@MainActor
final class AskPanel: NSPanel {
    static let keys = ["h", "j", "k", "l"]
    let answering: Answering
    private let done: (_ chosen: [Set<Int>]?) -> Void
    private var closing = false

    init(_ answering: Answering, done: @escaping (_ chosen: [Set<Int>]?) -> Void) {
        self.answering = answering
        self.done = done
        let size = CGSize(width: AskView.width, height: AskView.height(of: answering.asks, title: answering.title) ?? AskView.most)
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: AskView(answering: answering).frame(width: size.width, height: size.height, alignment: .top).background(AskView.back))
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: size)
        contentView = host
    }

    override var canBecomeKey: Bool { true }

    func open() {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let area = screen?.visibleFrame {
            setFrameOrigin(NSPoint(x: area.midX - frame.width / 2, y: area.minY + (area.height - frame.height) * 0.62))
        }
        makeKeyAndOrderFront(nil)
    }

    override func sendEvent(_ event: NSEvent) {
        guard event.type == .keyDown else { return super.sendEvent(event) }
        // Nothing else is typed here, and a key held down counts once.
        if !event.isARepeat { press(event.keyCode, event.charactersIgnoringModifiers ?? "") }
    }

    func press(_ code: UInt16, _ character: String) {
        switch code {
        case 36, 76: if answering.next() { finish(answering.chosen) }
        case 51: answering.back()
        case 53: finish(nil)
        default: if let option = Self.keys.firstIndex(of: character.lowercased()) { answering.choose(option) }
        }
    }

    private func finish(_ chosen: [Set<Int>]?) {
        guard !closing else { return }
        goAway()
        done(chosen)
    }

    func goAway() {
        closing = true
        orderOut(nil)
    }

    /// A click anywhere else closes it. The question stays open.
    override func resignKey() {
        super.resignKey()
        finish(nil)
    }
}

struct AskView: View {
    @ObservedObject var answering: Answering
    static let width: CGFloat = 640
    static let most: CGFloat = 640

    /// As tall as the longest of its questions, so that nothing moves from one to the next. Nil if that
    /// doesn't fit: then it is for Claude's own window.
    static func height(of asks: ClaudeAsks, title: String) -> CGFloat? {
        let tallest = asks.questions.indices.map { at in
            NSHostingController(rootView: AskView(answering: Answering(asks: asks, title: title), page: at).frame(width: width).fixedSize(horizontal: false, vertical: true)).sizeThatFits(in: NSSize(width: width, height: 10_000)).height
        }.max() ?? 0
        return tallest <= most ? ceil(tallest) : nil
    }

    private let page: Int?
    init(answering: Answering, page: Int? = nil) {
        self.answering = answering
        self.page = page
    }

    private var at: Int { page ?? answering.at }

    static var back: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(white: 0.11).opacity(0.98))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
    }

    var body: some View {
        let question = answering.asks.questions[at], count = answering.asks.questions.count
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(answering.title).lineLimit(1)
                Spacer()
                if count > 1 { Text("\(at + 1) of \(count)").monospacedDigit() }
            }
            .font(.system(size: 12)).foregroundStyle(.secondary)
            Text(question.question).font(.system(size: 17, weight: .semibold)).fixedSize(horizontal: false, vertical: true).padding(.top, 8)
            Text(question.takesSeveral ? "Pick one or more" : "Pick one").font(.system(size: 12)).foregroundStyle(.secondary).padding(.top, 3).padding(.bottom, 12)
            VStack(spacing: 6) {
                ForEach(Array(question.options.enumerated()), id: \.offset) { index, option in row(index, option) }
            }
            Spacer(minLength: 14)  // the hints stay where they are, under a shorter question too
            HStack(spacing: 8) {
                KeyHint(key: "↩", what: at == count - 1 ? "send" : "next")
                if count > 1 { KeyHint(key: "⌫", what: "back").opacity(at > 0 ? 1 : 0.4) }
                KeyHint(key: answering.opens, what: "open the conversation")
                KeyHint(key: "esc", what: "close")
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(18)
        .environment(\.colorScheme, .dark)
    }

    private func row(_ index: Int, _ option: ClaudeAsks.Option) -> some View {
        let isChosen = answering.chosen[at].contains(index)
        return HStack(alignment: .top, spacing: 12) {
            Text(AskPanel.keys[index].uppercased()).font(.system(size: 13, weight: .semibold)).frame(width: 26, height: 24)
                .background(RoundedRectangle(cornerRadius: 6).fill(isChosen ? Theme.good : Color.white.opacity(0.14)))
                .foregroundStyle(isChosen ? Theme.onColor : Color.primary)
            VStack(alignment: .leading, spacing: 2) {
                Text(option.label).font(.system(size: 14, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                if let about = option.description, !about.isEmpty {
                    Text(about).font(.system(size: 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, 3)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(isChosen ? 0.12 : 0.04)))
        .contentShape(Rectangle())
        .onTapGesture { answering.choose(index) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
    }
}
