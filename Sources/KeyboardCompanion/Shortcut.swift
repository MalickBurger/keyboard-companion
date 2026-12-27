import Carbon.HIToolbox

/// Shortcuts that the keyboard presses for this app to answer to. They need no permission: macOS tells
/// this app about these alone, and about no other key.
@MainActor
enum Shortcut {
    /// All of them have Ctrl, Option, Shift and Cmd, which no other app is likely to use.
    enum Key: UInt32 { case window = 1, waiting }
    private static let codes: [Key: Int] = [.window: kVK_ANSI_4, .waiting: kVK_ANSI_J]
    private static let signature: OSType = 0x4B43_5753
    private static var actions: [UInt32: () -> Void] = [:]
    private static var isListening = false

    @discardableResult
    static func answer(to key: Key, _ action: @escaping () -> Void) -> Bool {
        listen()
        actions[key.rawValue] = action
        var known: EventHotKeyRef?
        return RegisterEventHotKey(UInt32(codes[key]!), UInt32(cmdKey | shiftKey | optionKey | controlKey), EventHotKeyID(signature: signature, id: key.rawValue), GetApplicationEventTarget(), 0, &known) == noErr
    }

    /// One listener for all, which looks at which of them it was.
    private static func listen() {
        guard !isListening else { return }
        isListening = true
        var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var pressed = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &pressed) == noErr else { return OSStatus(eventNotHandledErr) }
            let id = pressed.id
            return MainActor.assumeIsolated { Shortcut.press(id) } ? noErr : OSStatus(eventNotHandledErr)
        }, 1, &kind, nil, nil)
    }

    /// For the listener and the tests.
    @discardableResult
    static func press(_ id: UInt32) -> Bool {
        guard let action = actions[id] else { return false }
        action()
        return true
    }
}
