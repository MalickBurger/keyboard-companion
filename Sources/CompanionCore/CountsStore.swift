import Foundation

/// Per-day press totals for each key position and layer. Only totals are kept: no order, no
/// times, so nothing typed can be read back from them.
public final class CountsStore {
    public enum Period: String, CaseIterable, Identifiable, Sendable {
        case today = "Today", week = "Last 7 days", all = "All time"
        public var id: String { rawValue }
    }

    /// Where the presses were counted: with the app listening, or saved on the keyboard while it
    /// wasn't (another computer, or this Mac before the app started).
    public enum Source: String, CaseIterable, Identifiable, Sendable {
        case here = "This Mac", away = "Away", both = "Both"
        public var id: String { rawValue }
    }

    struct Day: Codable {
        var presses: [String: [Int]] = [:]  // layer number -> totals by position
        var holds: [String: [Int]] = [:]
        var heldThenBackspace: [String: [Int]]?
        var heldAlone: [String: [Int]]?
        var mistakes: [String: [Int]]?  // pressed, then Backspace straight away
        var taps: [String: [Int]]?  // position -> tap-duration bands
        var hours: [Int]?  // presses in each hour of the day
        var activeMinutes: [Int]?  // minutes of steady typing in each hour
        var routes: [String: Int]?  // uses of each modifier shortcut and combo, by RouteUse.id
        var sameFinger: [Int]?  // same-finger presses in a row, finger * 3 + jump
    }

    /// One day's typing for the rhythm view.
    public struct DayActivity: Equatable, Sendable {
        public let day: String
        public let presses: Int
        public let activeMinutes: Int
    }

    /// A minute with at least this many presses counts as a minute of typing.
    public static let activeMinutePresses = 30

    struct File: Codable {
        var version = 1
        var days: [String: Day] = [:]
        /// Away totals, filed under the day they were collected (the keyboard has no clock).
        var away: [String: Day]?
        /// The last batch of away totals saved, so a batch whose clear was lost isn't added twice.
        var lastAwayBatch: UInt32?
        /// The tapping term of each dual-role position, as the keyboard last reported it.
        var terms: [String: Int]?
        /// The modifier shortcuts and combos the keyboard last listed (counts left at 0).
        var routeList: [RouteUse]?
        /// The first day shortcut uses and same-finger presses were collected.
        var countedSince: String?
        /// The first day presses followed by Backspace were collected.
        var mistakesSince: String?
        /// The keymap the keyboard last reported, and its matrix columns.
        var keymap: [[UInt16]]?
        var keymapCols: Int?
        /// Keys that type something else than they used to ("layer:position"), and from when.
        var keysFrom: [String: Restart]?
        /// Positions whose tapping term changed, and from when.
        var termsFrom: [String: Restart]?
    }

    /// Where counts start again after a change: what the day of the change had counted before it
    /// is left out, and so are the days before.
    struct Restart: Codable {
        var day: String
        var before: [String: Int] = [:]
        var bandsBefore: [Int]?

        /// The part of a day's count that came after the change.
        func after(_ n: Int, _ kind: String, on day: String) -> Int {
            day < self.day ? 0 : day == self.day ? max(0, n - before[kind, default: 0]) : n
        }
    }

    public let url: URL?
    private var file = File()
    /// Something the user should know about the totals file; nil when all is well.
    public private(set) var problem: String?
    /// Set when the file is there but can't be used or moved: it is then never written over.
    private var readOnly = false

    static let fileVersion = 1
    private var backup: URL? { url?.deletingPathExtension().appendingPathExtension("backup.json") }

    public init(url: URL?) {
        self.url = url
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return }
        guard let data = try? Data(contentsOf: url) else {
            readOnly = true
            problem = "The totals file can't be opened, so nothing new is being saved."
            return
        }
        let decode = { (data: Data) in try? JSONDecoder().decode(File.self, from: data) }
        if let saved = decode(data) {
            file = saved
            guard saved.version > Self.fileVersion else { return }
            readOnly = true
            problem = "The totals were saved by a newer version of this app, so nothing new is being saved."
            return
        }
        // Damaged: keep it, and carry on from the copy made the day before.
        let aside = url.deletingPathExtension().appendingPathExtension("damaged-\(Int(Date().timeIntervalSince1970)).json")
        do {
            try FileManager.default.moveItem(at: url, to: aside)
        } catch {
            readOnly = true
            problem = "The totals file is damaged and can't be moved, so nothing new is being saved."
            return
        }
        if let backup, let data = try? Data(contentsOf: backup), let saved = decode(data) {
            file = saved
            problem = "The totals file was damaged, so an earlier copy is in use. The damaged one is kept as \(aside.lastPathComponent)."
        } else {
            problem = "The totals file was damaged, so counting started again. The damaged one is kept as \(aside.lastPathComponent)."
        }
    }

    // MARK: The keymap the totals belong to

    /// The keymap the keyboard last reported, to show while it isn't connected.
    public var keymap: (layers: [[UInt16]], cols: Int)? {
        guard let layers = file.keymap, let cols = file.keymapCols, !layers.isEmpty else { return nil }
        return (layers, cols)
    }

    private static func name(_ layer: Int, _ at: Int) -> String { "\(layer):\(at)" }

    /// Remembers the keymap the keyboard reports. A key that types something else than last time
    /// starts counting again: its earlier presses belong to what it typed then.
    public func note(keymap: [[UInt16]], cols: Int, on date: Date = Date()) {
        guard !keymap.isEmpty, keymap != file.keymap || cols != file.keymapCols else { return }
        let today = Self.dayKey(date)
        let restart = { (layer: Int, at: Int, day: String) in
            func count(_ counts: [String: [Int]]?) -> Int { counts?[String(layer)].flatMap { at < $0.count ? $0[at] : nil } ?? 0 }
            let here = self.file.days[day], away = self.file.away?[day]
            self.file.keysFrom = self.file.keysFrom ?? [:]
            self.file.keysFrom?[Self.name(layer, at)] = Restart(day: day, before: [
                "presses": count(here?.presses), "holds": count(here?.holds), "mistakes": count(here?.mistakes),
                "awayPresses": count(away?.presses), "awayHolds": count(away?.holds),
            ].filter { $0.value > 0 })
        }
        if let old = file.keymap, file.keymapCols == cols {
            for (layer, codes) in keymap.enumerated() {
                for (at, code) in codes.enumerated() {
                    let was = layer < old.count && at < old[layer].count ? old[layer][at] : 0
                    guard Keycodes.label(was).main != Keycodes.label(code).main else { continue }
                    restart(layer, at, today)
                    if layer == 0, file.terms?[String(at)] != nil { restartTiming(at, on: today) }
                }
            }
        } else if file.keymap == nil, let day = file.mistakesSince, Layout.symbolLayer < keymap.count {
            // Totals from before the keymap was kept with them. The symbol layer was rearranged at
            // the latest in the firmware that began counting mistakes, so it counts from there.
            for (at, code) in keymap[Layout.symbolLayer].enumerated() where code > 1 { restart(Layout.symbolLayer, at, day) }
        }
        file.keymap = keymap
        file.keymapCols = cols
        save()
    }

    private func keysFrom() -> [Int: [Int: Restart]] {
        (file.keysFrom ?? [:]).reduce(into: [:]) { result, entry in
            let parts = entry.key.split(separator: ":").compactMap { Int($0) }
            if parts.count == 2 { result[parts[0], default: [:]][parts[1]] = entry.value }
        }
    }

    /// The keys of a layer whose counts start partway through a period because what they type
    /// changed: position -> the day it did.
    public func restarted(layer: Int, _ period: Period, now: Date = Date()) -> [Int: String] {
        let first = dayKeys(period, now: now)?.min() ?? ""
        return (keysFrom()[layer] ?? [:]).mapValues(\.day).filter { $0.value >= first }
    }

    private func restartTiming(_ at: Int, on day: String) {
        let today = file.days[day]
        let count = { (counts: [String: [Int]]?) in counts?["0"].flatMap { at < $0.count ? $0[at] : nil } ?? 0 }
        file.termsFrom = file.termsFrom ?? [:]
        file.termsFrom?[String(at)] = Restart(day: day, before: [
            "holds": count(today?.holds), "back": count(today?.heldThenBackspace), "alone": count(today?.heldAlone),
        ].filter { $0.value > 0 }, bandsBefore: today?.taps?[String(at)])
    }

    public static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    public func add(presses: [[UInt16]], holds: [[UInt16]], on date: Date = Date()) {
        var collection = CollectedTotals(layers: 0, positions: 0)
        collection.presses = presses
        collection.holds = holds
        add(collection, on: date)
    }

    /// When a minute of typing was last counted. An extra collection within that minute, as when a
    /// stats page opens, adds its presses but not another minute.
    private var lastActive: Date?

    /// Adds one collection (about a minute of typing) to its day.
    public func add(_ c: CollectedTotals, on date: Date = Date(), calendar: Calendar = .current) {
        let key = Self.dayKey(date, calendar: calendar)
        for (at, ms) in c.terms {
            if let old = file.terms?[String(at)], old != ms { restartTiming(at, on: key) }
        }
        var day = Self.merged(file.days[key] ?? Day(), c.presses.map { $0.map(Int.init) }, c.holds.map { $0.map(Int.init) })
        func addLayers(_ into: [String: [Int]]?, _ counts: [[UInt16]]) -> [String: [Int]]? {
            var result = into ?? [:]
            Self.merge(&result, counts.map { $0.map(Int.init) })
            return result.isEmpty ? into : result
        }
        day.heldThenBackspace = addLayers(day.heldThenBackspace, c.heldThenBackspace)
        day.heldAlone = addLayers(day.heldAlone, c.heldAlone)
        day.mistakes = addLayers(day.mistakes, c.thenBackspace)
        if file.mistakesSince == nil, c.countsMistakes { file.mistakesSince = key }
        if c.tapBands.values.contains(where: { $0.contains { $0 > 0 } }) {
            var taps = day.taps ?? [:]
            for (position, bands) in c.tapBands {
                var total = taps[String(position)] ?? Array(repeating: 0, count: bands.count)
                if total.count < bands.count { total += Array(repeating: 0, count: bands.count - total.count) }
                for (i, n) in bands.enumerated() { total[i] += Int(n) }
                taps[String(position)] = total
            }
            day.taps = taps
        }
        let pressed = c.presses.joined().reduce(0) { $0 + Int($1) }
        if pressed > 0 {
            let hour = calendar.component(.hour, from: date)
            var hours = day.hours ?? Array(repeating: 0, count: 24)
            var active = day.activeMinutes ?? Array(repeating: 0, count: 24)
            hours[hour] += pressed
            if pressed >= Self.activeMinutePresses, lastActive.map({ abs(date.timeIntervalSince($0)) >= 45 }) ?? true {
                active[hour] += 1
                lastActive = date
            }
            day.hours = hours
            day.activeMinutes = active
        }
        if file.countedSince == nil, !c.routes.isEmpty || !c.sameFinger.isEmpty { file.countedSince = key }
        if !c.routes.isEmpty {
            file.routeList = c.routes.map { RouteUse(kind: $0.kind, mods: $0.mods, key: $0.key, result: $0.result, count: 0) }
            var used = day.routes ?? [:]
            for route in c.routes where route.count > 0 { used[route.id, default: 0] += route.count }
            if !used.isEmpty { day.routes = used }
        }
        if c.sameFinger.contains(where: { $0 > 0 }) {
            var total = day.sameFinger ?? []
            if total.count < c.sameFinger.count { total += Array(repeating: 0, count: c.sameFinger.count - total.count) }
            for (i, n) in c.sameFinger.enumerated() { total[i] += Int(n) }
            day.sameFinger = total
        }
        file.days[key] = day
        if !c.terms.isEmpty {
            file.terms = (file.terms ?? [:]).merging(c.terms.map { (String($0.key), $0.value) }) { $1 }
        }
        save()
    }

    /// Adds a batch of away totals and remembers its number. False if it couldn't be saved: the
    /// keyboard must then keep them.
    @discardableResult
    public func addAway(batch: UInt32, presses: [[UInt32]], holds: [[UInt32]], on date: Date = Date()) -> Bool {
        guard !wasSaved(awayBatch: batch) else { return true }
        let before = file
        let key = Self.dayKey(date)
        var away = file.away ?? [:]
        away[key] = Self.merged(away[key] ?? Day(), presses.map { $0.map(Int.init) }, holds.map { $0.map(Int.init) })
        file.away = away
        file.lastAwayBatch = batch
        guard save() else {
            file = before
            return false
        }
        return true
    }

    public func wasSaved(awayBatch batch: UInt32) -> Bool { file.lastAwayBatch == batch }

    public var hasAway: Bool { !(file.away ?? [:]).isEmpty }

    public func discardAway() {
        file.away = nil
        save()
    }

    private static func merge(_ into: inout [String: [Int]], _ counts: [[Int]]) {
        for (layer, row) in counts.enumerated() where row.contains(where: { $0 > 0 }) {
            var total = into[String(layer)] ?? Array(repeating: 0, count: row.count)
            if total.count < row.count { total += Array(repeating: 0, count: row.count - total.count) }
            for (i, count) in row.enumerated() { total[i] += count }
            into[String(layer)] = total
        }
    }

    private static func merged(_ day: Day, _ presses: [[Int]], _ holds: [[Int]]) -> Day {
        var day = day
        merge(&day.presses, presses)
        merge(&day.holds, holds)
        return day
    }

    private func dayKeys(_ period: Period, now: Date) -> Set<String>? {
        let calendar = Calendar.current
        return switch period {
        case .today: [Self.dayKey(now)]
        case .week: Set((0..<7).compactMap { calendar.date(byAdding: .day, value: -$0, to: now) }.map { Self.dayKey($0) })
        case .all: nil
        }
    }

    private func days(_ period: Period, now: Date) -> [Day] {
        let wanted = dayKeys(period, now: now)
        return file.days.filter { wanted?.contains($0.key) ?? true }.map(\.value)
    }

    /// Adds days up: layer -> position -> count. With a kind, each key counts only from when it
    /// began typing what it types now.
    private func add(up days: [(day: String, counts: [String: [Int]])], kind: String?) -> [Int: [Int]] {
        let from = kind == nil ? [:] : keysFrom()
        var result: [Int: [Int]] = [:]
        for (day, counts) in days {
            for (key, row) in counts {
                guard let layer = Int(key) else { continue }
                let restarts = from[layer]
                var total = result[layer] ?? Array(repeating: 0, count: row.count)
                if total.count < row.count { total += Array(repeating: 0, count: row.count - total.count) }
                for (i, n) in row.enumerated() where n > 0 { total[i] += kind.flatMap { restarts?[i]?.after(n, $0, on: day) } ?? n }
                result[layer] = total
            }
        }
        return result
    }

    /// The modifier shortcuts and combos the keyboard has; empty until its firmware lists them.
    public var routeList: [RouteUse] { file.routeList ?? [] }

    /// The first day (as a day key) shortcut uses and same-finger presses were collected.
    public var countedSince: String? { file.countedSince }

    /// Uses of each shortcut and combo in a period (this Mac only), by RouteUse.id.
    public func routeUses(_ period: Period, since: String? = nil, now: Date = Date()) -> [String: Int] {
        let wanted = dayKeys(period, now: now)
        return file.days.reduce(into: [:]) { total, entry in
            guard wanted?.contains(entry.key) ?? true, entry.key >= since ?? "" else { return }
            for (id, n) in entry.value.routes ?? [:] { total[id, default: 0] += n }
        }
    }

    /// Same-finger presses in a row in a period (this Mac only): finger * 3 + jump, 30 counts.
    public func sameFinger(_ period: Period, now: Date = Date()) -> [Int] {
        days(period, now: now).reduce(into: Array(repeating: 0, count: Wire.fingerCounts)) { total, day in
            for (i, n) in (day.sameFinger ?? []).enumerated() where i < total.count { total[i] += n }
        }
    }

    /// The first day (as a day key) presses followed by Backspace were collected.
    public var mistakesSince: String? { file.mistakesSince }

    /// Presses followed straight away by Backspace in a period (this Mac only): layer -> position
    /// -> count. As in `totals`, `byLabel` leaves out what a key counted when it typed something else.
    public func mistakes(_ period: Period, byLabel: Bool = false, now: Date = Date()) -> [Int: [Int]] {
        let wanted = dayKeys(period, now: now)
        return add(up: file.days.filter { wanted?.contains($0.key) ?? true }.map { ($0.key, $0.value.mistakes ?? [:]) },
                   kind: byLabel ? "mistakes" : nil)
    }

    /// What the timing advice for one tap/hold key goes by. This Mac only.
    public struct KeyTiming: Equatable, Sendable {
        public var bands: [Int] = []
        public var holds = 0
        public var heldThenBackspace = 0
        public var heldAlone = 0

        public init() {}
    }

    /// Tap lengths and misfires of the base-layer key at a position. Only typing since its
    /// tapping term last changed counts, or the old limit's misfires would keep raising the new one.
    public func timing(_ period: Period, position at: Int, now: Date = Date()) -> KeyTiming {
        let wanted = dayKeys(period, now: now)
        let from = file.termsFrom?[String(at)]
        var result = KeyTiming()
        for (key, day) in file.days where wanted?.contains(key) ?? true {
            if let from, key < from.day { continue }
            let count = { (counts: [String: [Int]]?, kind: String) -> Int in
                let n = counts?["0"].flatMap { at < $0.count ? $0[at] : nil } ?? 0
                return from?.after(n, kind, on: key) ?? n
            }
            result.holds += count(day.holds, "holds")
            result.heldThenBackspace += count(day.heldThenBackspace, "back")
            result.heldAlone += count(day.heldAlone, "alone")
            var bands = day.taps?[String(at)] ?? []
            if let from, key == from.day, let before = from.bandsBefore {
                for i in bands.indices where i < before.count { bands[i] = max(0, bands[i] - before[i]) }
            }
            if result.bands.count < bands.count { result.bands += Array(repeating: 0, count: bands.count - result.bands.count) }
            for (i, n) in bands.enumerated() { result.bands[i] += n }
        }
        return result
    }

    /// The tapping term of each dual-role position, as last reported by the keyboard.
    public var terms: [Int: Int] {
        Dictionary(uniqueKeysWithValues: (file.terms ?? [:]).compactMap { key, ms in Int(key).map { ($0, ms) } })
    }

    /// Presses and minutes of typing in each hour of the day, summed over the period, and how
    /// many days in it had any.
    public func hourly(_ period: Period, now: Date = Date()) -> (presses: [Int], active: [Int], days: Int) {
        var presses = Array(repeating: 0, count: 24), active = presses, days = 0
        for day in self.days(period, now: now) {
            guard let hours = day.hours else { continue }
            days += 1
            for h in 0..<24 {
                presses[h] += h < hours.count ? hours[h] : 0
                active[h] += h < (day.activeMinutes?.count ?? 0) ? day.activeMinutes![h] : 0
            }
        }
        return (presses, active, days)
    }

    /// The last `count` days, oldest first, including days with no typing.
    public func daily(last count: Int, now: Date = Date()) -> [DayActivity] {
        let calendar = Calendar.current
        return (0..<count).reversed().compactMap { back in
            guard let date = calendar.date(byAdding: .day, value: -back, to: now) else { return nil }
            let key = Self.dayKey(date)
            let day = file.days[key]
            let presses = day?.presses.values.joined().reduce(0, +) ?? 0
            return DayActivity(day: key, presses: presses, activeMinutes: day?.activeMinutes?.reduce(0, +) ?? 0)
        }
    }

    /// Totals for a period: layer -> position -> count. `byLabel` is for views that show the
    /// counts under what each key types now: presses from before a key was changed are left out.
    public func totals(_ period: Period, holds: Bool, source: Source = .here, since: String? = nil, byLabel: Bool = false,
                       now: Date = Date()) -> [Int: [Int]] {
        let wanted = dayKeys(period, now: now)
        let pick = { (days: [String: Day]) in
            days.filter { (wanted?.contains($0.key) ?? true) && $0.key >= since ?? "" }.map { ($0.key, holds ? $0.value.holds : $0.value.presses) }
        }
        let here = source == .away ? [:] : add(up: pick(file.days), kind: byLabel ? (holds ? "holds" : "presses") : nil)
        let away = source == .here ? [:] : add(up: pick(file.away ?? [:]), kind: byLabel ? (holds ? "awayHolds" : "awayPresses") : nil)
        return here.merging(away) { a, b in
            (0..<max(a.count, b.count)).map { ($0 < a.count ? a[$0] : 0) + ($0 < b.count ? b[$0] : 0) }
        }
    }

    public var isEmpty: Bool { file.days.isEmpty && !hasAway }

    /// Erases every count, here and in the copy. The keymap and the last away batch aren't counts.
    public func eraseAll() {
        let old = file
        file = File()
        file.lastAwayBatch = old.lastAwayBatch
        file.keymap = old.keymap
        file.keymapCols = old.keymapCols
        if save(), let backup { try? FileManager.default.removeItem(at: backup) }
    }

    @discardableResult
    private func save() -> Bool {
        guard let url else { return true }
        guard !readOnly else { return false }
        do {
            let data = try JSONEncoder().encode(file)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            keepCopy()
            try data.write(to: url, options: .atomic)
            if saveFailed { problem = nil }
            saveFailed = false
            return true
        } catch {
            saveFailed = true
            problem = "The totals can't be saved: \(error.localizedDescription)"
            return false
        }
    }

    private var saveFailed = false

    /// Before the first save of a day, keeps the file as it was: something to go back to if it
    /// is ever damaged.
    private func keepCopy() {
        guard let url, let backup, let current = try? Data(contentsOf: url) else { return }
        let made = (try? FileManager.default.attributesOfItem(atPath: backup.path))?[.modificationDate] as? Date
        if let made, Self.dayKey(made) == Self.dayKey(Date()) { return }
        try? current.write(to: backup, options: .atomic)
    }
}
