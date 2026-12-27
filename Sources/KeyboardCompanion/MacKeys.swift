import AppKit
import Carbon.HIToolbox
import CompanionCore
import SwiftUI

/// What the keyboards start with keys of their own, from the Mac's keyboard: hold Control and Option and tap a key.
/// macOS tells the app about these shortcuts alone, so they need no permission. Only pressing Cmd + V for you does.
@MainActor
final class MacKeys: ObservableObject {
    enum Act: CaseIterable {
        case waiting, clipboard, download, talk, window

        var key: Shortcut.Key {
            switch self {
            case .waiting: .macWaiting
            case .clipboard: .macClipboard
            case .download: .macDownload
            case .talk: .macTalk
            case .window: .macWindow
            }
        }
        var letter: String {
            switch self {
            case .waiting: "K"
            case .clipboard: "P"
            case .download: "N"
            case .talk: "M"
            case .window: "4"
            }
        }
        var what: String {
            switch self {
            case .waiting: "The next Claude that waits for you, and back"
            case .clipboard: "Paste an earlier copy"
            case .download: "Paste your newest download"
            case .talk: "Dictate for as long as you hold it"
            case .window: "Picture of the window in front, to paste"
            }
        }
    }

    static let held = "⌃ ⌥"

    @Published private(set) var isOn: Bool
    /// Whether macOS lets this app press Cmd + V.
    @Published private(set) var canPaste = false
    /// `down` is false when the key is let go of, which only matters for talking.
    var act: (_ act: Act, _ down: Bool) -> Void = { _, _ in }

    /// What the tests put their own in for.
    var mayPress: () -> Bool = { CGPreflightPostEventAccess() }
    var press: () -> Void = { MacKeys.pressPaste() }
    private let remembers: Bool

    init(on: Bool? = nil) {
        remembers = on == nil
        isOn = on ?? (UserDefaults.standard.object(forKey: "macKeys") as? Bool ?? true)
    }

    func start() {
        check()
        guard isOn else { return }
        for one in Act.allCases { Shortcut.answer(to: one.key, letGo: { [weak self] in self?.act(one, false) }) { [weak self] in self?.act(one, true) } }
    }

    func setOn(_ on: Bool) {
        guard on != isOn else { return }
        isOn = on
        if remembers { UserDefaults.standard.set(on, forKey: "macKeys") }
        if on { start() } else { Act.allCases.forEach { Shortcut.forget($0.key) } }
    }

    /// Presses Cmd + V, if macOS lets this app.
    func paste() -> Bool {
        check()
        if canPaste { press() }
        return canPaste
    }

    func check() {
        let may = mayPress()
        if may != canPaste { canPaste = may }
    }

    /// macOS asks once; after that it is a switch in System Settings.
    func askToPaste() {
        if !CGRequestPostEventAccess(), let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility") { NSWorkspace.shared.open(url) }
        check()
    }

    private static func pressPaste() {
        // Cmd alone, also when Control and Option are still down from the shortcut.
        let source = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: down)
            event?.flags = .maskCommand
            event?.post(tap: .cghidEventTap)
        }
    }
}

/// The shortcuts, in the settings. Nothing moves when they are switched off: they fade.
struct MacKeysCard: View {
    @ObservedObject var keys: MacKeys

    var body: some View {
        Card(title: "The Mac's own keyboard", info: "For when neither keyboard is with you. A picture of part of the screen has a shortcut on every Mac: Control, Shift, Command and 4. Layers, held letters and totals are in the keyboards themselves, so the Mac's own can't have those.") {
            SettingRow("Shortcuts with Control and Option", "Hold both and tap a key", isOn: Binding(get: { keys.isOn }, set: { keys.setOn($0) }))
            VStack(alignment: .leading, spacing: 6) {
                ForEach(MacKeys.Act.allCases, id: \.self) { act in
                    HStack(spacing: 10) {
                        Text("\(MacKeys.held) \(act.letter)")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .frame(width: 58, height: 22)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.well))
                        Text(act.what).font(.callout)
                    }
                }
            }
            .opacity(keys.isOn ? 1 : 0.45)
            HStack(spacing: 10) {
                Text(keys.canPaste ? "It pastes for you." : "What you pick is copied, and you press Cmd + V. With Accessibility allowed, the app presses it.")
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(2, reservesSpace: true)
                Spacer(minLength: 8)
                Button("Allow…") { keys.askToPaste() }.controlSize(.small).disabled(keys.canPaste || !keys.isOn)
            }
        }
        .onAppear { keys.check() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in keys.check() }
    }
}
