import Foundation

/// The two keyboards the app knows, which can be connected at the same time. What shows is about the one
/// used last; a paste goes to the one that asked for it.
///
/// The Toucan2 counts nothing for the app, so the totals and the Firmware page are the Piantor's only.
public final class Keyboards {
    public let piantor: KeyboardSession
    public let toucan: KeyboardSession
    /// The one whose popup, search or talk key was used last.
    public private(set) var asker: KeyboardSession
    private var used: KeyboardSession
    /// Whether the app in front is one that wants numbers, and which keyboards were told.
    private var wantsNumbers = false
    private var numbersOn: Set<ObjectIdentifier> = []

    public init(piantor: KeyboardSession, toucan: KeyboardSession) {
        self.piantor = piantor
        self.toucan = toucan
        asker = piantor
        used = piantor
        toucan.counts = false
        toucan.helloEvery = 10  // it runs on a battery
        for keyboard in all {
            keyboard.used = { [unowned self, unowned keyboard] asks in
                used = keyboard
                if asks { asker = keyboard }
            }
            keyboard.begun = { [unowned self, unowned keyboard] in tellNumbers(keyboard, again: true) }
        }
    }

    public var all: [KeyboardSession] { [piantor, toucan] }

    /// The keyboard in use: the last one that did something, as long as it is connected.
    public var current: KeyboardSession {
        if used.state != .disconnected { return used }
        return all.first { $0.state == .ready } ?? all.first { $0.state != .disconnected } ?? piantor
    }

    public func heartbeat() { all.forEach { $0.heartbeat() } }

    /// What the app does for them, told with the next hello.
    public func offer(picker: Bool, talk: Bool, pastes: Bool) {
        for keyboard in all {
            keyboard.offersPicker = picker
            keyboard.takesTalk = talk
            keyboard.takesPaste = pastes
        }
    }

    public func tellOffers() { all.forEach { $0.tellOffers() } }

    public func paste() { asker.paste() }
    public func forgetPaste(_ what: Wire.Unpasted) { asker.forgetPaste(what) }

    /// Switches the number layer on for the app in front, or off again.
    public func setNumbers(_ on: Bool) {
        wantsNumbers = on
        all.forEach { tellNumbers($0, again: false) }
    }

    /// Whether the number layer on the keyboard in use is on because the app in front wants it.
    public var numbersAreForApp: Bool { numbersOn.contains(ObjectIdentifier(current)) }

    /// `again`: the keyboard may have restarted on its base layer, or kept the number layer on through a pause in
    /// the connection, so what it was told before is said again either way.
    private func tellNumbers(_ keyboard: KeyboardSession, again: Bool) {
        let id = ObjectIdentifier(keyboard)
        let were = numbersOn.contains(id)
        guard keyboard.state == .ready, were != wantsNumbers || (again && were) else { return }
        if wantsNumbers { numbersOn.insert(id) } else { numbersOn.remove(id) }
        keyboard.setLayer(Layout.numberLayer, on: wantsNumbers)
    }
}
