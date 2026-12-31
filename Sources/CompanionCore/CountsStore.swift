import Foundation

/// Per-day press totals for each key position and layer, of one keyboard or of both together. Only totals are
/// kept: no times but those of a battery's level, and no order but that of keys that type nothing, so nothing typed
/// can be read back from them.
public final class CountsStore {
    public enum Period: String, CaseIterable, Identifiable, Sendable {
        case today = "Today", week = "Last 7 days", all = "All time"
        public var id: String { rawValue }
    }

    /// Whose typing: this Mac's, another one's (its totals come through the keyboard, see
    /// Notebook), or what the keyboard counted itself while no app was listening.
    public enum Source: Hashable, Sendable {
        case all, here, mac(UInt32), away
    }

    /// Counts that only an app collects, and only since the firmware has them.
    public enum Extra: Sendable { case mistakes, shortcuts }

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
        var trackpad: [String: Int]?  // what was done on it, by TrackpadCount
        var misses: [Int]?, trips: [Int]?, touches: [Int]?  // more of it, see TrackpadTotals.swift
        var runs: [String: [Int]]?  // keys that type nothing, one after the other: times and presses, by RunPattern.id

        /// Of a day that is over, and of what goes to the other Macs: only the runs that were made more than twice, and
        /// of those the ones that took most presses.
        mutating func forgetRareRuns() {
            guard let all = runs else { return }
            let often = all.filter { $0.value.first ?? 0 > 2 }.sorted { ($1.value.last ?? 0, $0.key) < ($0.value.last ?? 0, $1.key) }.prefix(40)
            runs = often.isEmpty ? nil : Dictionary(uniqueKeysWithValues: often.map { ($0.key, $0.value) })
        }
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
        /// What was in it. The keyboard may lose power before it has stored that the batch was
        /// cleared, and count on from there.
        var lastAway: Day?
        /// The tapping term of each dual-role position, as the keyboard last reported it.
        var terms: [String: Int]?
        /// The modifier shortcuts and combos the keyboard last listed (counts left at 0).
        var routeList: [RouteUse]?
        /// The first day shortcut uses and same-finger presses were collected.
        var countedSince: String?
        /// The first day presses followed by Backspace were collected.
        var mistakesSince: String?
        /// The first day runs were collected.
        var runsSince: String?
        /// The keymap the keyboard last reported, and its matrix columns.
        var keymap: [[UInt16]]?
        var keymapCols: Int?
        /// Keys that type something else than they used to ("layer:position"), and from when.
        var keysFrom: [String: Restart]?
        /// Positions whose tapping term changed, and from when.
        var termsFrom: [String: Restart]?
        /// The number this Mac goes by in the notebook, and the name you gave it.
        var mac: UInt32?
        var name: String?
        /// This Mac's title page as it last was, and its version.
        var title: Title?
        var titleVersion: UInt32?
        /// What the other Macs counted, by their number.
        var others: [String: Other]?
        /// The totals were erased, and the pages on the keyboard are yet to follow.
        var erasePages: Bool?
        /// How full the batteries were, by day (see BatteryReading).
        var battery: [String: [[Int]]]?
    }

    /// What the other Macs need to know about one to read its days.
    struct Title: Codable, Equatable {
        var name: String
        var keysFrom: [String: Restart]?
        var termsFrom: [String: Restart]?
        var countedSince: String?
        var mistakesSince: String?
        var runsSince: String?
    }

    /// A day as it goes to the other Macs.
    struct SharedDay: Codable {
        var here: Day?
        var away: Day?
        var battery: [[Int]]?
    }

    struct Other: Codable {
        var title: Title?
        var days: [String: Day] = [:]
        var away: [String: Day] = [:]
        /// The version of each page taken over, by day number.
        var versions: [String: UInt32] = [:]
        var battery: [String: [[Int]]]?
    }

    /// Where counts start again after a change: what the day of the change had counted before it
    /// is left out, and so are the days before.
    struct Restart: Codable, Equatable {
        var day: String
        var before: [String: Int] = [:]
        var bandsBefore: [Int]?
        /// What it changed to: what the key types, after its tapping term if this is about that.
        var to: String?
        /// The whole day is from before the change.
        var whole: Bool?

        /// The part of a day's count that came after the change.
        func after(_ n: Int, _ kind: String, on day: String) -> Int {
            day < self.day || day == self.day && whole == true ? 0 : day == self.day ? max(0, n - before[kind, default: 0]) : n
        }
    }

    public let url: URL?
    private var file = File()
    private var trouble: String?
    /// Something the user should know about the totals file; nil when all is well.
    public var problem: String? { trouble ?? both.lazy.compactMap(\.problem).first }
    /// Set when the file is there but can't be used or moved: it is then never written over.
    private var readOnly = false

    static let fileVersion = 1
    private var backup: URL? { url?.deletingPathExtension().appendingPathExtension("backup.json") }

    /// The totals of the other keyboard, which has the number and name that this Mac goes by on both.
    private let twin: CountsStore?
    /// The totals this one adds up, when it is of both keyboards; it has none of its own.
    private let both: [CountsStore]

    /// The totals of these keyboards added up. Nothing can be added to them.
    public init(together both: [CountsStore]) {
        url = nil
        twin = nil
        self.both = both
    }

    public init(url: URL?, twin: CountsStore? = nil) {
        self.url = url
        self.twin = twin
        both = []
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return }
        guard let data = try? Data(contentsOf: url) else {
            readOnly = true
            trouble = "The totals file can't be opened, so nothing new is being saved."
            return
        }
        let decode = { (data: Data) in try? JSONDecoder().decode(File.self, from: data) }
        if let saved = decode(data) {
            file = saved
            guard saved.version > Self.fileVersion else { return }
            readOnly = true
            trouble = "The totals were saved by a newer version of this app, so nothing new is being saved."
            return
        }
        // Damaged: keep it, and carry on from the copy made the day before.
        let aside = url.deletingPathExtension().appendingPathExtension("damaged-\(Int(Date().timeIntervalSince1970)).json")
        do {
            try FileManager.default.moveItem(at: url, to: aside)
        } catch {
            readOnly = true
            trouble = "The totals file is damaged and can't be moved, so nothing new is being saved."
            return
        }
        if let backup, let data = try? Data(contentsOf: backup), let saved = decode(data) {
            file = saved
            trouble = "The totals file was damaged, so an earlier copy is in use. The damaged one is kept as \(aside.lastPathComponent)."
        } else {
            trouble = "The totals file was damaged, so counting started again. The damaged one is kept as \(aside.lastPathComponent)."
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
            ].filter { $0.value > 0 }, to: Keycodes.label(keymap[layer][at]).main)
        }
        if let old = file.keymap, file.keymapCols == cols {
            for (layer, codes) in keymap.enumerated() {
                for (at, code) in codes.enumerated() {
                    let was = layer < old.count && at < old[layer].count ? old[layer][at] : 0
                    guard Keycodes.label(was).main != Keycodes.label(code).main else { continue }
                    restart(layer, at, today)
                    if layer == 0, let ms = file.terms?[String(at)] { restartTiming(at, to: ms, of: keymap, on: today) }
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

    /// The keys of a layer whose counts start partway through a period because what they type
    /// changed: position -> the day it did (the last one, when Macs noticed on different days).
    public func restarted(layer: Int, _ period: Period, now: Date = Date()) -> [Int: String] {
        let first = dayKeys(period, now: now)?.min() ?? ""
        return parts(.all).reduce(into: [:]) { result, part in
            for (name, restart) in part.keysFrom where name.hasPrefix("\(layer):") && restart.day >= first {
                if let at = Int(name.dropFirst("\(layer):".count)) { result[at] = max(result[at] ?? "", restart.day) }
            }
        }
    }

    private func restartTiming(_ at: Int, to ms: Int, of keymap: [[UInt16]]?, on day: String) {
        let key = keymap?.first.flatMap { at < $0.count ? Keycodes.label($0[at]).main : nil } ?? ""
        let today = file.days[day]
        let count = { (counts: [String: [Int]]?) in counts?["0"].flatMap { at < $0.count ? $0[at] : nil } ?? 0 }
        file.termsFrom = file.termsFrom ?? [:]
        file.termsFrom?[String(at)] = Restart(day: day, before: [
            "holds": count(today?.holds), "back": count(today?.heldThenBackspace), "alone": count(today?.heldAlone),
        ].filter { $0.value > 0 }, bandsBefore: today?.taps?[String(at)], to: "\(ms) \(key)")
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
        if file.days[key] == nil { for day in file.days.keys { file.days[day]?.forgetRareRuns() } }
        for (at, ms) in c.terms {
            if let old = file.terms?[String(at)], old != ms { restartTiming(at, to: ms, of: file.keymap, on: key) }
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
            if c.routesInAll == nil || c.routesInAll == c.routes.count {  // else part of the answers got lost
                file.routeList = c.routes.map { RouteUse(kind: $0.kind, mods: $0.mods, key: $0.key, result: $0.result, count: 0) }
            }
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
        for (what, n) in zip(TrackpadCount.allCases, c.trackpad) where n > 0 {
            day.trackpad = day.trackpad ?? [:]
            day.trackpad?[what.rawValue, default: 0] += Int(n)
        }
        func addMore(_ range: Range<Int>, to total: inout [Int]?) {
            let more = c.trackpadMore.dropFirst(range.lowerBound).prefix(range.count).map(Int.init)
            guard let last = more.lastIndex(where: { $0 > 0 }) else { return }
            Self.add(Array(more[...last]), to: &total)
        }
        addMore(TrackpadMore.misses, to: &day.misses)
        addMore(TrackpadMore.trips, to: &day.trips)
        addMore(TrackpadMore.touches, to: &day.touches)
        if file.runsSince == nil, c.countsRuns { file.runsSince = key }
        if !c.runs.isEmpty {
            var runs = day.runs ?? [:]
            for run in c.runs {
                for (pattern, total) in run.patterns { Self.add(total.saved, to: &runs[pattern.id, default: []]) }
            }
            day.runs = runs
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
        let (presses, holds) = (presses.map { $0.map(Int.init) }, holds.map { $0.map(Int.init) })
        guard !wasSaved(awayBatch: batch, total: (presses + holds).joined().reduce(0, +)) else { return true }
        let before = file
        let key = Self.dayKey(date)
        var away = file.away ?? [:]
        let last = file.lastAwayBatch == batch ? file.lastAway : nil
        away[key] = Self.merged(away[key] ?? Day(), Self.more(presses, than: last?.presses), Self.more(holds, than: last?.holds))
        file.away = away
        file.lastAwayBatch = batch
        file.lastAway = Self.merged(Day(), presses, holds)
        guard save() else {
            file = before
            return false
        }
        return true
    }

    /// Whether there is nothing in this batch that isn't here yet.
    public func wasSaved(awayBatch batch: UInt32, total: Int = 0) -> Bool {
        guard file.lastAwayBatch == batch else { return false }
        guard let last = file.lastAway else { return true }
        return total <= [last.presses, last.holds].flatMap(\.values).joined().reduce(0, +)
    }

    private static func more(_ counts: [[Int]], than saved: [String: [Int]]?) -> [[Int]] {
        counts.enumerated().map { layer, row in
            let had = saved?[String(layer)] ?? []
            return row.enumerated().map { at, n in max(0, n - (at < had.count ? had[at] : 0)) }
        }
    }

    public var hasAway: Bool { !(file.away ?? [:]).isEmpty || others.values.contains { !$0.away.isEmpty } || both.contains(where: \.hasAway) }

    // MARK: Your Macs

    private var others: [String: Other] { file.others ?? [:] }

    /// What the Mac calls itself; the name until you give it another.
    public var computerName = "Mac"

    /// The name the other Macs show for this one.
    public var name: String {
        get { twin?.name ?? file.name ?? computerName }
        set {
            let name = String(newValue.trimmingCharacters(in: .whitespacesAndNewlines).prefix(24))
            file.name = name.isEmpty || name == computerName ? nil : name
            save()
        }
    }

    /// Another Mac whose totals came through the keyboard.
    public struct Mac: Identifiable, Equatable, Sendable {
        public let id: UInt32
        public let name: String
        /// The last day there is something from; nil when there is nothing yet.
        public let until: String?
    }

    /// The other Macs by name. Two with the same name are told apart by a number.
    public var macs: [Mac] {
        var used: [String: Int] = [:]
        // One that is known from both keyboards is one Mac, up to the later of the two days.
        let known = ([self] + both).reduce(into: [UInt32: (name: String?, until: String?)]()) { known, store in
            for (key, other) in store.others {
                guard let id = UInt32(key) else { continue }
                let until = Set(other.days.keys).union(other.away.keys).max()
                known[id] = (known[id]?.name ?? other.title?.name, [known[id]?.until, until].compactMap { $0 }.max())
            }
        }
        return known.sorted { $0.key < $1.key }.map { id, other in
            let name = other.name ?? "Another Mac"
            used[name, default: 0] += 1
            return Mac(id: id, name: used[name] == 1 ? name : "\(name) \(used[name]!)", until: other.until)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The number this Mac goes by: made up once and kept with the totals, whatever its name. Nil
    /// when the totals can't be saved, or the next start would make up another.
    public var mac: UInt32? {
        if let twin { return readOnly ? nil : twin.mac }
        if file.mac == nil {
            file.mac = UInt32.random(in: 1...UInt32.max)
            guard save() else {
                file.mac = nil
                return nil
            }
        }
        return readOnly ? nil : file.mac
    }

    /// Everything counted on a day added up. It only ever grows, so it also tells which of two
    /// versions of a day is the newer one. Runs are left out, as the rare ones are forgotten.
    private static func version(_ days: Day?...) -> UInt32 {
        // Loops, not one long sum: Swift 6.2 gives up on that.
        var sum = 0
        for case let day? in days {
            let layers: [[String: [Int]]?] = [day.presses, day.holds, day.heldThenBackspace, day.heldAlone, day.mistakes, day.taps]
            for case let layer? in layers {
                for counts in layer.values { sum += counts.reduce(0, +) }
            }
            let lists: [[Int]?] = [day.hours, day.activeMinutes, day.sameFinger, day.misses, day.trips, day.touches]
            for case let counts? in lists { sum += counts.reduce(0, +) }
            if let routes = day.routes { sum += routes.values.reduce(0, +) }
            if let trackpad = day.trackpad { sum += trackpad.values.reduce(0, +) }
        }
        return UInt32(clamping: sum)
    }

    /// The version of one of this Mac's own days. What was noted about the batteries only ever grows as well.
    private func version(on day: String) -> UInt32 {
        let noted = UInt32(file.battery?[day]?.count ?? 0)
        return Self.version(file.days[day], file.away?[day]).addingReportingOverflow(noted).partialValue
    }

    /// That number, as far as there is one yet.
    private var ownNumber: UInt32? { twin?.file.mac ?? file.mac }

    /// Whether a page on the keyboard has something that isn't here yet. Of this Mac's own days
    /// that is so when the totals file went back to an earlier copy.
    func wants(_ page: PageName) -> Bool {
        if page.mac == ownNumber {
            let day = PageName.key(page.day)
            return page.day != 0 && page.version > version(on: day)
        }
        return others[String(page.mac)]?.versions[String(page.day)] != page.version
    }

    /// Takes over a page from the keyboard. False if it can't be read.
    func take(_ page: PageName, _ content: Data) -> Bool {
        let day = PageName.key(page.day)
        if page.mac == ownNumber {
            guard let shared = try? JSONDecoder().decode(SharedDay.self, from: content) else { return false }
            file.days[day] = shared.here
            if let away = shared.away { file.away = (file.away ?? [:]).merging([day: away]) { $1 } }
            if let battery = shared.battery, battery.count > file.battery?[day]?.count ?? 0 { file.battery = (file.battery ?? [:]).merging([day: battery]) { $1 } }
        } else {
            var other = others[String(page.mac)] ?? Other()
            if page.day == 0 {
                guard let title = try? JSONDecoder().decode(Title.self, from: content) else { return false }
                other.title = title
            } else {
                guard let shared = try? JSONDecoder().decode(SharedDay.self, from: content) else { return false }
                other.days[day] = shared.here
                other.away[day] = shared.away
                if let battery = shared.battery { other.battery = (other.battery ?? [:]).merging([day: battery]) { $1 } }
            }
            other.versions[String(page.day)] = page.version
            file.others = others.merging([String(page.mac): other]) { $1 }
        }
        save()
        return true
    }

    /// This Mac's pages: its title page, then its last days, newest first. `titled` is the version
    /// of the title page on the keyboard, which a new one has to go beyond.
    func pages(last days: Int, titled: UInt32, now: Date) -> [PageName] {
        guard let mac else { return [] }
        let title = Title(name: name, keysFrom: file.keysFrom, termsFrom: file.termsFrom, countedSince: file.countedSince, mistakesSince: file.mistakesSince, runsSince: file.runsSince)
        if title != file.title || titled > file.titleVersion ?? 0 {
            file.title = title
            file.titleVersion = max(titled, file.titleVersion ?? 0) + 1
            save()
        }
        let today = PageName.number(Self.dayKey(now)) ?? 0
        let recent = Set(file.days.keys).union((file.away ?? [:]).keys).compactMap(PageName.number).filter { $0 > today - days }
        return [PageName(mac: mac, day: 0, version: file.titleVersion ?? 1)] + recent.sorted(by: >).map { number in
            let day = PageName.key(number)
            return PageName(mac: mac, day: number, version: version(on: day))
        }
    }

    /// What goes on one of this Mac's pages.
    func content(of page: PageName) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let day = PageName.key(page.day)
        if page.day == 0 { return try? encoder.encode(file.title) }
        var shared = SharedDay(here: file.days[day], away: file.away?[day], battery: file.battery?[day])
        shared.here?.forgetRareRuns()
        return try? encoder.encode(shared)
    }

    // MARK: The Toucan2's batteries

    /// More than a day has, but few enough for the day to fit on a page of the keyboard.
    static let batteryNotesPerDay = 200

    /// Notes how full the batteries are, where that differs from the last time or an hour has passed. False if there
    /// was nothing to note.
    @discardableResult
    public func note(_ batteries: Batteries, build: UInt32, at date: Date = Date(), calendar: Calendar = .current) -> Bool {
        let day = Self.dayKey(date, calendar: calendar), last = file.battery?[day]?.last
        let known = { (level: Int?, at: Int) -> Int in level ?? last?[at] ?? -1 }  // a half that dropped out is as full as it was
        let minute = calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
        var cables = batteries.cables
        if batteries.right == nil { cables |= (last?[3] ?? 0) & Batteries.rightBits }
        let row = [minute, known(batteries.left, 1), known(batteries.right, 2), cables, Int(build)]
        guard max(row[1], row[2]) >= 0, file.battery?[day]?.count ?? 0 < Self.batteryNotesPerDay else { return false }
        if let last {
            let passed = abs(minute - last[0]), moved = max(abs(row[1] - last[1]), abs(row[2] - last[2])) >= 2
            guard row[3...] != last[3...] || passed >= 60 || moved && passed >= 5 else { return false }
        }
        file.battery = file.battery ?? [:]
        file.battery?[day, default: []].append(row)
        save()
        return true
    }

    /// Everything noted about the batteries, at any of your Macs, oldest first.
    public func batteryReadings(calendar: Calendar = .current) -> [BatteryReading] {
        var noted = [file.battery ?? [:]]
        for other in others.values { noted.append(other.battery ?? [:]) }
        var readings: [BatteryReading] = []
        for days in noted {
            for (day, rows) in days {
                guard let start = Self.start(of: day, calendar) else { continue }
                for row in rows { if let reading = BatteryReading(row, on: start) { readings.append(reading) } }
            }
        }
        return readings.sorted { $0.at < $1.at }
    }

    private static func start(of day: String, _ calendar: Calendar) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        return parts.count == 3 ? calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) : nil
    }

    /// Minutes of typing between two moments, at any of your Macs. They are only known by the hour.
    public func activeMinutes(from: Date, to: Date, calendar: Calendar = .current) -> Int {
        let first = Self.dayKey(from, calendar: calendar), last = Self.dayKey(to, calendar: calendar)
        var minutes = 0
        for part in parts(.all) where !part.away {
            for (day, counts) in part.days where day >= first && day <= last {
                guard let active = counts.activeMinutes, let start = Self.start(of: day, calendar) else { continue }
                for (hour, n) in active.enumerated() {
                    let began = start.addingTimeInterval(Double(hour) * 3600)
                    if began.addingTimeInterval(3600) > from, began < to { minutes += n }
                }
            }
        }
        return minutes
    }

    var erasePages: Bool { file.erasePages == true }

    func pagesErased() {
        file.erasePages = nil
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

    /// The days of one Mac, or what the keyboard counted without an app, with what says from when
    /// its counts are good.
    private struct Part {
        var days: [String: Day]
        var away = false
        var keysFrom: [String: Restart] = [:]
        var termsFrom: [String: Restart] = [:]
        var countedSince: String?
        var mistakesSince: String?
        var runsSince: String?

        func since(_ extra: Extra?) -> String {
            switch extra {
            case .mistakes: mistakesSince ?? "9"
            case .shortcuts: countedSince ?? "9"
            case nil: ""
            }
        }
    }

    private func parts(_ source: Source) -> [Part] {
        var result = both.flatMap { $0.parts(source) }
        func part(_ days: [String: Day], away: [String: Day], keysFrom: [String: Restart]?, termsFrom: [String: Restart]?, countedSince: String?, mistakesSince: String?, runsSince: String?, picked: Bool) {
            let keys = keysFrom ?? [:], terms = termsFrom ?? [:]
            if source == .all || picked { result.append(Part(days: days, keysFrom: keys, termsFrom: terms, countedSince: countedSince, mistakesSince: mistakesSince, runsSince: runsSince)) }
            if source == .all || source == .away { result.append(Part(days: away, away: true, keysFrom: keys, termsFrom: terms)) }
        }
        part(file.days, away: file.away ?? [:], keysFrom: file.keysFrom, termsFrom: file.termsFrom, countedSince: file.countedSince, mistakesSince: file.mistakesSince, runsSince: file.runsSince, picked: source == .here)
        for (key, other) in others {
            // A change this Mac noticed first: whatever the other one had counted by then is from before it.
            // What the other one says comes first, unless that is about an earlier change of the same key.
            func known(_ theirs: [String: Restart]?, _ mine: [String: Restart]?) -> [String: Restart] {
                (mine ?? [:]).mapValues { Restart(day: $0.day, to: $0.to, whole: true) }.merging(theirs ?? [:]) { mine, theirs in
                    theirs.to == mine.to || theirs.day > mine.day ? theirs : mine
                }
            }
            part(other.days, away: other.away, keysFrom: known(other.title?.keysFrom, file.keysFrom), termsFrom: known(other.title?.termsFrom, file.termsFrom),
                 countedSince: other.title?.countedSince, mistakesSince: other.title?.mistakesSince, runsSince: other.title?.runsSince, picked: UInt32(key).map { source == .mac($0) } ?? false)
        }
        return result
    }

    /// The days an app was listening on.
    func watched(_ period: Period, _ source: Source, now: Date) -> [(day: String, counts: Day)] {
        let wanted = dayKeys(period, now: now)
        return parts(source).filter { !$0.away }.flatMap { part in
            part.days.filter { wanted?.contains($0.key) ?? true }.map { (day: $0.key, counts: $0.value) }
        }
    }

    private static func add(_ row: [Int], to total: inout [Int]?) {
        var sum = total ?? []
        add(row, to: &sum)
        total = sum
    }

    private static func add(_ row: [Int], to total: inout [Int]) {
        if total.count < row.count { total += Array(repeating: 0, count: row.count - total.count) }
        for (i, n) in row.enumerated() { total[i] += n }
    }

    /// Adds days up: layer -> position -> count. With a kind, each key counts only from when it
    /// began typing what it types now.
    private func add(up parts: [Part], _ period: Period, since: (Part) -> String = { _ in "" }, kind: (Part) -> String?, now: Date,
                     _ pick: (Day) -> [String: [Int]]?) -> [Int: [Int]] {
        let wanted = dayKeys(period, now: now)
        var result: [Int: [Int]] = [:]
        for part in parts {
            let first = since(part), kind = kind(part)
            for (day, counts) in part.days where (wanted?.contains(day) ?? true) && day >= first {
                for (key, row) in pick(counts) ?? [:] {
                    guard let layer = Int(key) else { continue }
                    let counted = kind.map { kind in
                        row.enumerated().map { at, n in n == 0 ? 0 : part.keysFrom[Self.name(layer, at)]?.after(n, kind, on: day) ?? n }
                    }
                    Self.add(counted ?? row, to: &result[layer, default: []])
                }
            }
        }
        return result
    }

    /// The modifier shortcuts and combos the keyboard has; empty until its firmware lists them.
    public var routeList: [RouteUse] {
        both.flatMap(\.routeList).reduce(into: file.routeList ?? []) { list, route in if !list.contains(where: { $0.id == route.id }) { list.append(route) } }
    }

    /// The first day (as a day key) shortcut uses and same-finger presses were collected.
    public func countedSince(_ source: Source = .here) -> String? { parts(source).compactMap(\.countedSince).min() }

    /// Uses of each shortcut and combo in a period, by RouteUse.id.
    public func routeUses(_ period: Period, source: Source = .here, since: String? = nil, now: Date = Date()) -> [String: Int] {
        watched(period, source, now: now).reduce(into: [:]) { total, entry in
            guard entry.day >= since ?? "" else { return }
            for (id, n) in entry.counts.routes ?? [:] { total[id, default: 0] += n }
        }
    }

    /// Same-finger presses in a row in a period: finger * 3 + jump, 30 counts.
    public func sameFinger(_ period: Period, source: Source = .here, now: Date = Date()) -> [Int] {
        watched(period, source, now: now).reduce(into: Array(repeating: 0, count: Wire.fingerCounts)) { total, entry in
            for (i, n) in (entry.counts.sameFinger ?? []).enumerated() where i < total.count { total[i] += n }
        }
    }

    /// Whether any keyboard has counted runs yet, for any of your Macs.
    public var hasRuns: Bool { parts(.all).contains { $0.runsSince != nil } }

    /// The runs of a period, and on how many days of typing they were counted.
    public func runs(_ period: Period, source: Source = .all, now: Date = Date()) -> (totals: [RunPattern: RunTotal], days: Int) {
        let wanted = dayKeys(period, now: now)
        var totals: [RunPattern: RunTotal] = [:], presses: [String: Int] = [:]
        for part in parts(source) where !part.away {
            for (day, counts) in part.days where (wanted?.contains(day) ?? true) && day >= part.runsSince ?? "9" {
                presses[day, default: 0] += counts.presses.values.joined().reduce(0, +)
                for (id, saved) in counts.runs ?? [:] {
                    guard let pattern = RunPattern(id: id), let total = RunTotal(saved) else { continue }
                    totals[pattern, default: RunTotal()].add(times: total.times, presses: total.presses)
                }
            }
        }
        return (totals, presses.values.filter { $0 >= HabitDay.enough }.count)
    }

    /// The runs that cost you most this week and that no habit covers.
    public func foundRuns(now: Date = Date()) -> [FoundRun] {
        let (totals, days) = runs(.week, now: now)
        return FoundRun.pick(from: totals, days: days, known: Set(Habit.allCases.filter { keys(of: $0) != nil }.flatMap(\.detours.keys)))
    }

    /// Presses followed straight away by Backspace in a period: layer -> position -> count. As in
    /// `totals`, `byLabel` leaves out what a key counted when it typed something else.
    public func mistakes(_ period: Period, source: Source = .here, byLabel: Bool = false, now: Date = Date()) -> [Int: [Int]] {
        add(up: parts(source).filter { !$0.away }, period, kind: { _ in byLabel ? "mistakes" : nil }, now: now, \.mistakes)
    }

    /// What the timing advice for one tap/hold key goes by.
    public struct KeyTiming: Equatable, Sendable {
        public var bands: [Int] = []
        public var holds = 0
        public var heldThenBackspace = 0
        public var heldAlone = 0

        public init() {}
    }

    /// Tap lengths and misfires of the base-layer key at a position. Only typing since its
    /// tapping term last changed counts, or the old limit's misfires would keep raising the new one.
    public func timing(_ period: Period, source: Source = .here, position at: Int, now: Date = Date()) -> KeyTiming {
        let wanted = dayKeys(period, now: now)
        var result = KeyTiming()
        for part in parts(source) where !part.away {
            let from = part.termsFrom[String(at)]
            for (key, day) in part.days where wanted?.contains(key) ?? true {
                if let from, key < from.day || key == from.day && from.whole == true { continue }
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
                Self.add(bands, to: &result.bands)
            }
        }
        return result
    }

    /// The tapping term of each dual-role position, as last reported by the keyboard.
    public var terms: [Int: Int] {
        Dictionary(uniqueKeysWithValues: (file.terms ?? [:]).compactMap { key, ms in Int(key).map { ($0, ms) } })
    }

    /// Presses and minutes of typing in each hour of the day, summed over the period, and how
    /// many days in it had any.
    public func hourly(_ period: Period, source: Source = .here, now: Date = Date()) -> (presses: [Int], active: [Int], days: Int) {
        var presses = Array(repeating: 0, count: 24), active = presses, days: Set<String> = []
        for (day, counts) in watched(period, source, now: now) {
            guard let hours = counts.hours else { continue }
            days.insert(day)
            Self.add(Array(hours.prefix(24)), to: &presses)
            Self.add(Array((counts.activeMinutes ?? []).prefix(24)), to: &active)
        }
        return (presses, active, days.count)
    }

    /// The last `count` days, oldest first, including days with no typing.
    public func daily(last count: Int, source: Source = .here, now: Date = Date()) -> [DayActivity] {
        let calendar = Calendar.current
        let days = Dictionary(grouping: watched(.all, source, now: now), by: \.day)
        return (0..<count).reversed().compactMap { back in
            guard let date = calendar.date(byAdding: .day, value: -back, to: now) else { return nil }
            let key = Self.dayKey(date)
            let counts = days[key]?.map(\.counts) ?? []
            return DayActivity(day: key, presses: counts.reduce(0) { $0 + $1.presses.values.joined().reduce(0, +) },
                               activeMinutes: counts.reduce(0) { $0 + ($1.activeMinutes?.reduce(0, +) ?? 0) })
        }
    }

    /// Where the keyboard this is about has a habit's keys; of both, the one whose firmware offers it.
    public func keys(of habit: Habit) -> Habit.Keys? {
        if both.isEmpty { return keymap.flatMap { habit.keys(keymap: $0.layers, cols: $0.cols, routes: routeList, runs: hasRuns) } }
        let found = both.compactMap { $0.keys(of: habit) }
        return found.first(where: \.isOffered) ?? found.first
    }

    /// Every day on which a habit could be counted, on all your Macs, for the keyboards that offer it (or for all of
    /// them, when none does yet).
    public func days(of habit: Habit) -> [HabitDay] {
        if !both.isEmpty {
            let offered = both.filter { $0.keys(of: habit)?.isOffered == true }
            return Self.together((offered.isEmpty ? both : offered).flatMap { $0.days(of: habit) }, of: habit)
        }
        guard let keys = keys(of: habit) else { return [] }
        return Self.together(parts(.all).filter { !$0.away }.flatMap { part in
            part.days.compactMap { day, counts -> HabitDay? in
                // Not from before the long way's keys were what they are now, nor the day itself. Backspaces
                // compare with the slips they took back, so they need a whole day of those too.
                guard !keys.slow.contains(where: { part.keysFrom[Self.name($0.layer, $0.at)].map { day <= $0.day } ?? false }),
                      habit != .deleting || day > part.mistakesSince ?? "9" else { return nil }
                let sum = { (rows: [String: [Int]]?) in rows?.values.joined().reduce(0, +) ?? 0 }
                let taps = { (spots: Set<Habit.Keys.Spot>) in
                    spots.reduce(0) { total, spot in
                        let count = { (rows: [String: [Int]], kind: String) -> Int in
                            let n = rows[String(spot.layer)].flatMap { spot.at < $0.count ? $0[spot.at] : nil } ?? 0
                            return part.keysFrom[Self.name(spot.layer, spot.at)]?.after(n, kind, on: day) ?? n
                        }
                        return total + max(0, count(counts.presses, "presses") - count(counts.holds, "holds"))
                    }
                }
                // What the runs say, on whole days that have them.
                var runs: (presses: Int, saves: Double)?
                if day > part.runsSince ?? "9" {
                    runs = (counts.runs ?? [:]).reduce((0, 0)) { sum, run in
                        guard let detour = habit.detours[run.key], let total = RunTotal(run.value) else { return sum }
                        return (sum.0 + total.presses, sum.1 + detour.saves(total))
                    }
                }
                let slow = taps(keys.slow), saves = runs.map { Int($0.saves.rounded()) }
                switch habit {
                case .words: return HabitDay(day: day, presses: sum(counts.presses), detours: slow, quick: taps(keys.used), saves: saves)
                case .lines, .selecting, .deletingLines:
                    guard let runs else { return nil }
                    return HabitDay(day: day, presses: sum(counts.presses), detours: runs.presses, quick: taps(keys.used), saves: saves)
                case .deleting:
                    let quick = keys.shortcut.flatMap { counts.routes?[$0] } ?? 0
                    return HabitDay(day: day, presses: sum(counts.presses), detours: max(0, slow - quick - sum(counts.mistakes)), quick: quick, saves: saves)
                case .numbers: return HabitDay(day: day, presses: sum(counts.presses), detours: slow, quick: max(0, taps(keys.used) - slow))
                }
            }
        }, of: habit)
    }

    private static func together(_ days: [HabitDay], of habit: Habit) -> [HabitDay] {
        // In small steps with their types: Swift 6.2 gives up on it as one expression.
        let byDay: [String: [HabitDay]] = Dictionary(grouping: days, by: \.day)
        let sums: [HabitDay] = byDay.map { day, all -> HabitDay in
            var sum = HabitDay(day: day, presses: 0, detours: 0, quick: 0)
            var saves = 0
            for one in all {
                sum.presses += one.presses
                sum.detours += one.detours
                sum.quick += one.quick
                saves += habit.saved(on: one)
            }
            if all.contains(where: { $0.saves != nil }) { sum.saves = saves }
            return sum
        }
        return sums.sorted { $0.day < $1.day }
    }

    /// Totals for a period: layer -> position -> count. `byLabel` is for views that show the
    /// counts under what each key types now: presses from before a key was changed are left out.
    /// `alongside` keeps to the typing in which that was counted too, to compare the two.
    public func totals(_ period: Period, holds: Bool, source: Source = .here, since: String? = nil, alongside: Extra? = nil, byLabel: Bool = false,
                       now: Date = Date()) -> [Int: [Int]] {
        add(up: parts(source).filter { alongside == nil || !$0.away }, period, since: { max(since ?? "", $0.since(alongside)) },
            kind: { byLabel ? (holds ? ($0.away ? "awayHolds" : "holds") : ($0.away ? "awayPresses" : "presses")) : nil }, now: now) { holds ? $0.holds : $0.presses }
    }

    public var isEmpty: Bool { file.days.isEmpty && others.isEmpty && !hasAway && both.allSatisfy(\.isEmpty) }

    /// Erases every count, here, in the copy, and on the keyboard as soon as it is there. The
    /// keymap, the last away batch and this Mac's name aren't counts.
    public func eraseAll() {
        let old = file
        file = File()
        file.lastAwayBatch = old.lastAwayBatch
        file.keymap = old.keymap
        file.keymapCols = old.keymapCols
        file.mac = old.mac
        file.name = old.name
        file.titleVersion = old.titleVersion
        file.erasePages = ownNumber == nil ? nil : true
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
            if saveFailed { trouble = nil }
            saveFailed = false
            return true
        } catch {
            saveFailed = true
            trouble = "The totals can't be saved: \(error.localizedDescription)"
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
