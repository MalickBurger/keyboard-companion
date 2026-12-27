import Carbon.HIToolbox

/// Shortcuts this app answers to, whether a keyboard presses them or you do on the Mac's own. They need no
/// permission: macOS tells this app about these alone, and about no other key.
@MainActor
enum Shortcut {
    /// The keyboards' have Ctrl, Option, Shift and Cmd, which no other app is likely to use. Yours have two, for one hand.
    enum Key: UInt32 { case window = 1, waiting, macWaiting, macClipboard, macDownload, macTalk, macWindow }
    private static let all = cmdKey | shiftKey | optionKey | controlKey, two = optionKey | controlKey
    private static let codes: [Key: (code: Int, held: Int)] = [
        .window: (kVK_ANSI_4, all), .waiting: (kVK_ANSI_J, all),
        .macWaiting: (kVK_ANSI_K, two), .macClipboard: (kVK_ANSI_P, two), .macDownload: (kVK_ANSI_N, two), .macTalk: (kVK_ANSI_M, two), .macWindow: (kVK_ANSI_4, two),
    ]
    private static let signature: OSType = 0x4B43_5753
    private struct Answer { let pressed: () -> Void, letGo: () -> Void, known: EventHotKeyRef? }
    private static var answers: [UInt32: Answer] = [:]
    private static var isListening = false

    @discardableResult
    static func answer(to key: Key, letGo: @escaping () -> Void = {}, _ pressed: @escaping () -> Void) -> Bool {
        listen()
        forget(key)
        var known: EventHotKeyRef?
        let (code, held) = codes[key]!
        let done = RegisterEventHotKey(UInt32(code), UInt32(held), EventHotKeyID(signature: signature, id: key.rawValue), GetApplicationEventTarget(), 0, &known) == noErr
        answers[key.rawValue] = Answer(pressed: pressed, letGo: letGo, known: known)
        return done
    }

    static func forget(_ key: Key) {
        if let known = answers.removeValue(forKey: key.rawValue)?.known { UnregisterEventHotKey(known) }
    }

    /// One listener for all, which looks at which of them it was.
    private static func listen() {
        guard !isListening else { return }
        isListening = true
        var kinds = [kEventHotKeyPressed, kEventHotKeyReleased].map { EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0)) }
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var which = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &which) == noErr else { return OSStatus(eventNotHandledErr) }
            let id = which.id, down = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            return MainActor.assumeIsolated { Shortcut.press(id, down: down) } ? noErr : OSStatus(eventNotHandledErr)
        }, kinds.count, &kinds, nil, nil)
    }

    /// For the listener and the tests.
    @discardableResult
    static func press(_ id: UInt32, down: Bool = true) -> Bool {
        guard let answer = answers[id] else { return false }
        if down { answer.pressed() } else { answer.letGo() }
        return true
    }
}
