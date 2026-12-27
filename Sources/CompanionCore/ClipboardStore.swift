import CryptoKit
import Foundation
import Security

/// The key the saved copies are encrypted with. It lives in the Mac's keychain, which gives it to
/// the app that made it and asks you before giving it to any other.
///
/// This app is signed without a certificate, so to macOS every new build is another app: it asks
/// once after each update, and "Always Allow" settles it until the next.
public enum ClipboardKey {
    /// The app's first name: another would leave the saved copies without their key.
    public static let service = "Piantor Companion clipboard history"

    public struct Refused: LocalizedError {
        let status: OSStatus
        public var errorDescription: String? { SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error \(status)" }
    }

    private static func item(_ service: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: "key"]
    }

    /// The key, made the first time it is asked for. Waits while macOS asks you.
    public static func fetch(service: String = service) throws -> SymmetricKey {
        for _ in 0..<2 {
            var found: AnyObject?
            let status = SecItemCopyMatching(item(service).merging([kSecReturnData: true]) { $1 } as CFDictionary, &found)
            if status == errSecSuccess, let data = found as? Data, data.count == 32 { return SymmetricKey(data: data) }
            guard status == errSecItemNotFound else { throw Refused(status: status == errSecSuccess ? errSecDecode : status) }
            let key = SymmetricKey(size: .bits256)
            let new: [CFString: Any] = [kSecValueData: key.withUnsafeBytes { Data($0) }, kSecAttrLabel: service]
            let added = SecItemAdd(item(service).merging(new) { $1 } as CFDictionary, nil)
            if added == errSecSuccess { return key }
            guard added == errSecDuplicateItem else { throw Refused(status: added) }
        }
        throw Refused(status: errSecItemNotFound)
    }

    public static func delete(service: String) { SecItemDelete(item(service) as CFDictionary) }
}

/// The copies and pins on disk, encrypted, so they are still there after a restart: one file for
/// each copy, written once, one for the pins, and a short list with the order of the copies. Only
/// your account can open the folder, and Time Machine leaves it out: a copy you deleted shouldn't
/// live on in a backup.
///
/// Reading and writing happen in line on a queue of its own, so neither a large picture nor macOS
/// asking for the keychain holds up the app.
public final class ClipboardStore: @unchecked Sendable {
    public struct Saved: Sendable {
        public var recent: [Clip] = []
        public var pinned: [Clip?] = []
        public init() {}
        init(recent: [Clip], pinned: [Clip?]) {
            self.recent = recent
            self.pinned = pinned
        }
    }

    private let folder: URL
    /// Where version 2.1 kept the pins, not encrypted. They move in here and that file goes.
    private let oldPins: URL?
    private let askForKey: @Sendable () throws -> SymmetricKey
    private let queue = DispatchQueue(label: "clipboard-store", qos: .userInitiated)
    /// Called on the store's queue: what went wrong with saving, or nil once it works again. Set it before use.
    public var trouble: @Sendable (String?) -> Void = { _ in }

    // Used on the queue only.
    private var key: SymmetricKey?
    private var saved: Set<UUID> = []
    private var order: [UUID] = []
    private var savedPins: [Clip?] = []
    private var hadTrouble = false
    /// There was a key, but it opened nothing.
    private var wrongKey = false
    private struct WrongKey: Error {}

    public init(folder: URL, oldPins: URL? = nil, key: @escaping @Sendable () throws -> SymmetricKey) {
        self.folder = folder
        self.oldPins = oldPins
        askForKey = key
    }

    private var list: URL { folder.appendingPathComponent("order.json") }
    private var pins: URL { folder.appendingPathComponent("pins.sealed") }
    private func file(_ id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).copy") }
    private var files: [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "copy" }
    }
    private func exists(_ url: URL?) -> Bool { url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }

    private func unlocked() throws -> SymmetricKey {
        if let key { return key }
        let new = try askForKey()
        key = new
        return new
    }

    private func open<T: Decodable>(_ type: T.Type, at url: URL) throws -> T {
        let box = try AES.GCM.SealedBox(combined: Data(contentsOf: url))
        return try PropertyListDecoder().decode(type, from: AES.GCM.open(box, using: unlocked()))
    }

    private func seal<T: Encodable>(_ value: T, at url: URL) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let sealed = try AES.GCM.seal(encoder.encode(value), using: unlocked()).combined else { throw CryptoKitError.incorrectParameterSize }
        try put(sealed, at: url)
    }

    private func put(_ data: Data, at url: URL) throws {
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Everything saved, the copies newest first. Throws when the key is refused or the wrong one;
    /// then nothing was read and nothing is lost. A file that can't be read is left alone and left out.
    public func load() throws -> Saved {
        try queue.sync {
            let files = files
            // Without anything to open, macOS needn't ask for anything.
            if !files.isEmpty || exists(pins) { _ = try unlocked() }
            let clips = files.compactMap { try? open(Clip.self, at: $0) }
            let opened = try? open([Clip?].self, at: pins)
            // Neither a copy nor the pins open: then it is the wrong key. Going on from nothing would delete them all.
            if clips.isEmpty, opened == nil, !files.isEmpty || exists(pins) {
                key = nil  // "Try again" asks for it anew
                wrongKey = true
                throw WrongKey()
            }
            wrongKey = false
            order = (try? Data(contentsOf: list)).flatMap { try? JSONDecoder().decode([UUID].self, from: $0) } ?? []
            saved = Set(clips.map(\.id))
            savedPins = opened ?? []
            var pinned = savedPins
            if !exists(pins), let oldPins, let data = try? Data(contentsOf: oldPins) { pinned = (try? JSONDecoder().decode([Clip?].self, from: data)) ?? [] }
            // One that isn't in the list was saved just before the app was cut off, so it is newer.
            let place = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
            let recent = clips.sorted { a, b in
                switch (place[a.id], place[b.id]) {
                case let (a?, b?): a < b
                case (nil, _?): true
                case (_?, nil): false
                case (nil, nil): a.copiedAt > b.copiedAt
                }
            }
            return Saved(recent: recent, pinned: pinned)
        }
    }

    /// Makes the folder match: writes what is new, deletes what is gone. `pinned: nil` leaves the
    /// pins as they are. Deleting needs no key.
    public func save(recent: [Clip], pinned: [Clip?]?) {
        queue.async { [self] in
            do {
                try write(recent)
                if let pinned { try write(pins: pinned) }
                if hadTrouble { trouble(nil) }
                hadTrouble = false
            } catch {
                hadTrouble = true
                trouble(error.localizedDescription)
            }
        }
    }

    private func write(_ clips: [Clip]) throws {
        let ids = clips.map(\.id), wanted = Set(ids)
        // Deleting comes first, and an empty history takes files that couldn't be read with it.
        for url in clips.isEmpty ? files : saved.subtracting(wanted).map(file) where exists(url) { try FileManager.default.removeItem(at: url) }
        saved.formIntersection(wanted)
        if clips.isEmpty {
            order = []
            if exists(list) { try FileManager.default.removeItem(at: list) }
            // Pins without their key would keep the history locked for good. They are put aside, not deleted.
            if wrongKey, exists(pins) { _ = try FileManager.default.replaceItemAt(folder.appendingPathComponent("pins.unreadable"), withItemAt: pins) }
            wrongKey = false
        }
        guard ids != order || saved.count != wanted.count else { return }
        try makeFolder()
        for clip in clips where !saved.contains(clip.id) {
            try seal(clip, at: file(clip.id))
            saved.insert(clip.id)
        }
        try put(JSONEncoder().encode(ids), at: list)
        order = ids
    }

    private func write(pins new: [Clip?]) throws {
        let none = new.allSatisfy { $0 == nil }
        if none {
            if exists(pins) { try FileManager.default.removeItem(at: pins) }
        } else if new != savedPins {
            try makeFolder()
            try seal(new, at: pins)
        }
        savedPins = new
        if let oldPins, exists(oldPins) { try FileManager.default.removeItem(at: oldPins) }
    }

    private func makeFolder() throws {
        guard !exists(folder) else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var folder = folder, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
    }

    /// Waits until everything asked for so far is on disk.
    public func finish() { queue.sync {} }
}
