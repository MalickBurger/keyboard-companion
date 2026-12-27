import Foundation

/// Puts new firmware on a keyboard: gets it, restarts the keyboard into its flashing drive (over the link, or by
/// hand), copies it and waits for the keyboard to return. The Toucan2's right half has firmware of its own, which
/// follows when it needs any.
@MainActor
public struct FirmwareUpdate {
    public enum Step: Equatable, Sendable {
        case idle
        case building
        case waitingForDrive(byHand: Bool)
        case copying
        case reconnecting
        /// The cable has to move to the other half, which only you can do.
        case waitingForRight
        case copyingRight
        case done(String)
        case failed(String)

        public var isRunning: Bool {
            switch self {
            case .idle, .done, .failed: false
            default: true
            }
        }
        /// Whether Stop does anything useful: not while a file is being written to the keyboard.
        public var canStop: Bool {
            switch self {
            case .building, .waitingForDrive, .waitingForRight: true
            default: false
            }
        }
    }

    /// The keyboard, as far as an update needs it.
    public struct Link {
        let isConnected: () -> Bool, isReady: () -> Bool, isWired: () -> Bool
        let build: () -> UInt32
        let collect: () async -> Void
        let restart: (_ otherHalf: Bool) -> Bool

        /// `isConnected`: also with firmware that the app can't talk to. `collect` fetches what it has counted, which
        /// a restart wipes. `restart` opens it, or its other half, for flashing; false if it isn't connected.
        public init(isConnected: @escaping () -> Bool, isReady: @escaping () -> Bool, isWired: @escaping () -> Bool, build: @escaping () -> UInt32,
                    collect: @escaping () async -> Void, restart: @escaping (_ otherHalf: Bool) -> Bool) {
            (self.isConnected, self.isReady, self.isWired) = (isConnected, isReady, isWired)
            (self.build, self.collect, self.restart) = (build, collect, restart)
        }
    }

    let board: Keyboard, drive: FlashDrive, link: Link
    let patience: Double
    let get: () async throws -> (first: URL, right: URL?)
    let version: () -> UInt32?
    let rightDone: () -> Void

    /// `get` builds or fetches the firmware, with a second file if the right half needs one; `rightDone` runs once that is on.
    /// `version`: the number the new firmware will report. `patience`: how much of the usual time to wait, for tests.
    public init(_ board: Keyboard, drive: FlashDrive, link: Link, patience: Double = 1, version: @escaping () -> UInt32?,
                get: @escaping () async throws -> (first: URL, right: URL?), rightDone: @escaping () -> Void = {}) {
        (self.board, self.drive, self.link, self.patience) = (board, drive, link, patience)
        (self.version, self.get, self.rightDone) = (version, get, rightDone)
    }

    public func run(_ show: (Step) -> Void) async {
        var opened = false, first = true
        do {
            show(.building)
            try checkCable()
            let version = version()
            let files = try await get()
            try Task.checkCancellation()
            // With the keyboard connected, a flashing drive belongs to some other board.
            if link.isConnected(), drive.isMounted { throw Firmware.Failure.otherDrive(drive.name) }
            try checkCable()  // it may have been unplugged meanwhile
            await link.collect()
            try Task.checkCancellation()
            opened = drive.isMounted || link.restart(false)
            show(.waitingForDrive(byHand: !opened))
            try await drive.wait(seconds: (opened ? 20 : 300) * patience)
            opened = true
            show(.copying)
            try await drive.copy(files.first)
            show(.reconnecting)
            try await wait(30) { link.isReady() }
            guard link.isReady() else {
                let rest = files.right == nil ? "" : " Then update once more, for the right half."
                return show(.done("The firmware was copied. The keyboard hasn't reconnected to the app yet; if it stays that way, unplug it and plug it back in.\(rest)"))
            }
            if let version, link.build() != version {
                return show(.failed("The keyboard is connected again but doesn't report the new firmware. Try the update once more."))
            }
            guard let right = files.right else { return show(.done("The keyboard restarted with the new firmware and is connected again.")) }

            first = false
            show(.waitingForRight)
            // Asked again until its drive shows: the halves need a moment to find each other after the restart.
            for turn in 0..<Int(300 * patience * 4) {
                if drive.isMounted { break }
                if turn % 12 == 0 { _ = link.restart(true) }
                try await Task.sleep(for: .milliseconds(250))
            }
            guard drive.isMounted else { throw Firmware.Failure.driveNeverAppeared(drive.name) }
            show(.copyingRight)
            try await drive.copy(right)
            rightDone()
            show(.done("Both halves have the new firmware. Put the cable back into the left half."))
        } catch is CancellationError {
            let back = board == .toucan ? "press the reset button on that half once" : "unplug it and plug it back in"
            show(!first ? .failed("Stopped. The left half has the new firmware, the right half still the one it had. If the right half doesn't type, press its reset button once.")
                : opened ? .failed("Stopped. The keyboard is in flashing mode and doesn't type. Update it again to finish, or \(back) to keep the firmware it had.")
                : .idle)
        } catch {
            show(.failed(first ? "\(error)" : "The left half has the new firmware, the right half doesn't yet.\n\(error)"))
        }
    }

    /// Bluetooth can't carry firmware.
    private func checkCable() throws {
        if board == .toucan, link.isReady(), !link.isWired() { throw ToucanFirmware.Failure.noCable }
    }

    private func wait(_ seconds: Double, until done: () -> Bool) async throws {
        for _ in 0..<Int(seconds * patience * 4) where !done() { try await Task.sleep(for: .milliseconds(250)) }
    }
}
