import CryptoKit
import Foundation

/// Whose page of the notebook it is, for which day, and how far that day had got.
public struct PageName: Hashable, Sendable {
    /// The Mac that wrote it, by the number it gave itself.
    public var mac: UInt32
    /// Days since 1 January 2000. 0 is a Mac's title page, with its name.
    public var day: Int
    /// Of two versions the higher is the newer one: for a day, everything counted on it added up.
    public var version: UInt32

    public init(mac: UInt32, day: Int, version: UInt32) {
        self.mac = mac
        self.day = day
        self.version = version
    }

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    private static let start = DateComponents(year: 2000, month: 1, day: 1)

    /// The number of a day such as "2026-12-24"; nil if it isn't one.
    public static func number(_ key: String) -> Int? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        let day = DateComponents(year: parts[0], month: parts[1], day: parts[2])
        return calendar.dateComponents([.day], from: start, to: day).day.flatMap { (1...0xFFFF).contains($0) ? $0 : nil }
    }

    static func key(_ number: Int) -> String {
        let date = calendar.date(byAdding: .day, value: number, to: calendar.date(from: start)!)!
        return CountsStore.dayKey(date, calendar: calendar)
    }
}

/// Carries the totals between your Macs. The keyboard keeps a notebook with a page for each day of
/// each Mac. This app writes only its own days, and copies the days of the others. A page always
/// holds a whole day, and a newer version takes its place, so nothing is counted twice; what
/// couldn't be written before the keyboard was unplugged is written the next time.
public final class Notebook {
    private let session: KeyboardSession
    private let store: CountsStore
    /// Totals from another Mac arrived.
    public var changed: () -> Void = {}

    /// How far back this Mac puts its days in the notebook. In a small one the oldest make room for newer ones.
    static let days = 62
    /// How long a page stays as it is before a newer version takes its place.
    static let rewriteAfter: TimeInterval = 10 * 60
    /// How often to look whether there is something to write.
    static let lookEvery: TimeInterval = 30

    private enum Step: Equatable {
        case closed
        case listing
        case idle
        case reading(Int, PageName)
        /// Pages being wiped; all of them after the totals were erased.
        case forgetting([Int], all: Bool)
        /// Put together on the keyboard, piece by piece.
        case writing(Int, PageName)
        /// Handed over; the keyboard stores it at the next pause in typing.
        case waiting(Int, PageName)
    }

    private var step = Step.closed
    private var connection = 0
    private var pages: [Int: PageName] = [:]
    /// What was read on this connection: never asked for twice, whatever came of it.
    private var read: Set<PageName> = []
    private var writtenAt: [Int: Date] = [:]
    private var data = Data()
    private var nextLook = Date.distantPast
    private var now = Date()
    private let pick: (Int) -> Int

    /// `pick` chooses one of so many free pages: at random, so that they all wear alike.
    public init(session: KeyboardSession, store: CountsStore, pick: @escaping (Int) -> Int = { Int.random(in: 0..<$0) }) {
        self.session = session
        self.store = store
        self.pick = pick
        session.notebookAnswered = { [weak self] in self?.answered($0) }
    }

    /// Whether everything there is to exchange with the connected keyboard has been, for now.
    public var isUpToDate: Bool { step == .idle && nextLook > now }

    /// Call every few seconds.
    public func tick(now: Date = Date()) {
        self.now = now
        guard session.state == .ready, session.hasNotebook else {
            step = .closed
            return
        }
        if step == .closed || connection != session.connection {
            connection = session.connection
            pages = [:]
            read = []
            writtenAt = [:]
            nextLook = .distantPast
            step = .listing
            session.askNotebook(Wire.notebookList(from: 0))
        } else if case let .waiting(page, _) = step {
            session.askNotebook(Wire.notebookList(from: page))
        } else if step == .idle, now >= nextLook || nextLook > now + Self.lookEvery {  // or the clock was put back
            next()
        }
    }

    /// Looks for something to do straight away, such as after a new name.
    public func hurry() { nextLook = .distantPast }

    private func answered(_ message: Wire.Message) {
        guard session.connection == connection else { return }
        switch (step, message) {
        case let (.listing, .notebookList(_, next, found)):
            pages.merge(found) { $1 }
            if next < session.notebookPages {
                session.askNotebook(Wire.notebookList(from: next))
            } else {
                self.next()
            }
        case let (.reading(page, name), .notebookRead(from, at, bytes)) where from == page && at == data.count:
            data += bytes
            let size = Self.size(data)
            if let size, data.count < size {
                session.askNotebook(Wire.notebookRead(page: page, at: data.count))
                return
            }
            if size != nil, let content = Self.content(data, of: name) {
                if store.take(name, content) { changed() }
            } else {
                // Damaged. Without it, the Mac it came from finds the day missing and writes it again.
                forget([page], all: false)
                return
            }
            next()
        case let (.forgetting(left, all), .notebookForgotten(page)) where left.first == page:
            pages[page] = nil
            forget(Array(left.dropFirst()), all: all)
        case let (.writing(page, _), .notebookFilled(at)):
            let done = at + session.perFill
            session.askNotebook(done < data.count ? Wire.notebookFill(at: done, data.dropFirst(done).prefix(session.perFill)) : Wire.notebookSave(page: page))
        case let (.writing(page, name), .notebookSave(_, ok)):
            // Refused: it may have been stored already, when the first answer got lost. Look again.
            if ok { step = .waiting(page, name) } else { step = .closed }
        case let (.waiting(page, name), .notebookList(_, _, found)) where found[page] == name:
            pages[page] = name
            writtenAt[name.day] = now
            next()
        default:
            break
        }
    }

    private func rest() {
        step = .idle
        nextLook = now + Self.lookEvery
    }

    /// The newest page of each day of each Mac.
    private var newest: [Int: PageName] {
        var best: [[Int]: (page: Int, name: PageName)] = [:]
        for (page, name) in pages {
            let key = [Int(name.mac), name.day]
            if best[key].map({ $0.name.version < name.version }) ?? true { best[key] = (page, name) }
        }
        return Dictionary(uniqueKeysWithValues: best.values.map { ($0.page, $0.name) })
    }

    /// Takes the next step: wipe what was erased, read what is new, then write what is new.
    private func next() {
        guard let mac = store.mac else { return rest() }  // the totals can't be saved, so nothing is shared
        if store.erasePages { return forget(pages.keys.sorted(), all: true) }
        let newest = newest
        let unread = newest.filter { !read.contains($0.value) && store.wants($0.value) }
        // Title pages come first: they say how to read the days.
        if let (page, name) = unread.min(by: { ($0.value.day, $0.key) < ($1.value.day, $1.key) }) {
            read.insert(name)
            step = .reading(page, name)
            data = Data()
            session.askNotebook(Wire.notebookRead(page: page, at: 0))
            return
        }
        let there = Dictionary(uniqueKeysWithValues: newest.values.filter { $0.mac == mac }.map { ($0.day, $0.version) })
        for name in store.pages(last: Self.days, titled: there[0] ?? 0, now: now) {
            if let version = there[name.day] {
                guard version < name.version else { continue }
                if name.day != 0, let at = writtenAt[name.day], abs(now.timeIntervalSince(at)) < Self.rewriteAfter { continue }
            }
            guard let page = place(for: name, newest: newest), let content = store.content(of: name),
                  let packed = Self.pack(content, as: name) else { continue }
            step = .writing(page, name)
            data = packed
            pages[page] = nil
            session.askNotebook(Wire.notebookFill(at: 0, packed.prefix(session.perFill)))
            return
        }
        rest()
    }

    /// A free page: never used, replaced by a newer version, or from long ago. When there
    /// is none the oldest day makes room, but only for a newer one. Of a day from long ago the last
    /// version goes last, or the other Macs would take an earlier one for it.
    private func place(for name: PageName, newest: [Int: PageName]) -> Int? {
        let today = PageName.number(CountsStore.dayKey(now)) ?? 0
        let free = (0..<session.notebookPages).filter { page in
            guard let name = newest[page] else { return true }
            return name.day != 0 && name.day <= today - Self.days
                && !pages.contains { $0.key != page && $0.value.mac == name.mac && $0.value.day == name.day }
        }
        if !free.isEmpty { return free[pick(free.count)] }
        let oldest = newest.filter { $0.value.day != 0 }.min { ($0.value.day, $0.key) < ($1.value.day, $1.key) }
        return oldest.flatMap { name.day == 0 || $0.value.day < name.day ? $0.key : nil }
    }

    private func forget(_ left: [Int], all: Bool) {
        guard let page = left.first else {
            if all {
                store.pagesErased()
                read = []
                writtenAt = [:]
            }
            return next()
        }
        step = .forgetting(left, all: all)
        session.askNotebook(Wire.notebookForget(page: page))
    }

    // MARK: How a page is stored (notebook.h)

    private static let mark = Array("KNB1".utf8), headSize = 20

    private static func bytes(_ n: UInt32, _ count: Int = 4) -> [UInt8] { (0..<count).map { UInt8(n >> (8 * UInt32($0)) & 0xFF) } }
    private static func check(_ packed: Data) -> [UInt8] { Array(SHA256.hash(data: packed).prefix(4)) }

    /// Nil when it doesn't fit on a page. A day takes up a few hundred bytes.
    static func pack(_ content: Data, as name: PageName) -> Data? {
        guard let packed = try? (content as NSData).compressed(using: .zlib) as Data, packed.count <= Wire.pageSize - headSize else { return nil }
        return Data(mark + bytes(name.mac) + bytes(name.version) + bytes(UInt32(name.day), 2) + bytes(UInt32(packed.count), 2) + check(packed)) + packed
    }

    /// The size of a page, from its first bytes; nil if they aren't the start of one.
    private static func size(_ data: Data) -> Int? {
        let head = Array(data.prefix(headSize))
        guard head.count == headSize, Array(head.prefix(4)) == mark else { return nil }
        let size = headSize + Int(Wire.u16(head, 14))
        return size <= Wire.pageSize ? size : nil
    }

    static func content(_ data: Data, of name: PageName) -> Data? {
        guard let size = size(data), data.count >= size else { return nil }
        let head = Array(data.prefix(headSize)), packed = Data(data.dropFirst(headSize).prefix(size - headSize))
        guard PageName(mac: Wire.u32(head, 4), day: Int(Wire.u16(head, 12)), version: Wire.u32(head, 8)) == name,
              Array(head[16..<20]) == check(packed) else { return nil }
        return try? (packed as NSData).decompressed(using: .zlib) as Data
    }
}
