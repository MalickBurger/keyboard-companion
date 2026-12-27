import Foundation

/// Advice on one tap/hold key's tapping term, from how long its taps were held down and how
/// often it misfired. Plain numbers in, plain words out, so it can be checked without a keyboard.
public struct TimingAdvice: Equatable, Sendable {
    public enum Verdict: Equatable, Sendable {
        case needMoreTyping
        case fine
        /// Change the tapping term to this many milliseconds.
        case change(to: Int)
        /// Worth knowing, but a different tapping term won't help.
        case note
    }

    public let position: Int
    public let taps: Int
    /// 98% of taps were released within this many ms (nil until there are enough taps).
    public let slowTap: Int?
    public let term: Int
    public let holds: Int
    public let heldThenBackspace: Int
    public let heldAlone: Int
    public let verdict: Verdict
    /// The full explanation.
    public let reason: String
    /// The same in a few words, for a table row.
    public let summary: String

    /// Taps needed before advising.
    public static let minimumTaps = 150
    public static let longest = 250
    public static let shortest = 120

    public init(position: Int, bands: [Int], term: Int, holds: Int, heldThenBackspace: Int, heldAlone: Int) {
        self.position = position
        self.term = term
        self.holds = holds
        self.heldThenBackspace = heldThenBackspace
        self.heldAlone = heldAlone
        let taps = bands.reduce(0, +)
        self.taps = taps

        guard taps >= Self.minimumTaps else {
            slowTap = nil
            verdict = .needMoreTyping
            reason = "\(taps) of \(Self.minimumTaps) taps needed before advising."
            summary = "\(taps) of \(Self.minimumTaps) taps so far"
            return
        }
        // Upper edge of the band that holds the 98th percentile tap.
        var running = 0, band = bands.count - 1
        for (i, n) in bands.enumerated() {
            running += n
            if Double(running) >= 0.98 * Double(taps) { band = i; break }
        }
        let slow = (band + 1) * Wire.bandMs
        slowTap = slow
        let roundUp = { (ms: Int) in (ms + 9) / 10 * 10 }
        let aloneShare = Double(heldAlone) / Double(max(holds + heldAlone, 1))
        let undoneShare = Double(heldThenBackspace) / Double(max(holds, 1))

        if heldAlone >= 5 && aloneShare >= 0.05 {
            let to = min(Self.longest, roundUp(max(slow + 30, term + 20)))
            verdict = to > term ? .change(to: to) : .note
            reason = "Held too long with no other key \(heldAlone) times, so the letter was lost. A longer time gives slow taps more room."
            summary = "\(heldAlone) letter\(heldAlone == 1 ? "" : "s") lost to slow taps"
        } else if slow > term - 20 {
            let to = min(Self.longest, roundUp(slow + 30))
            verdict = to > term ? .change(to: to) : .note
            reason = "2% of taps are held \(slow - Wire.bandMs) ms or more, close to the \(term) ms limit, where a tap turns into a hold."
            summary = "2% of taps last \(slow - Wire.bandMs) ms or longer"
        } else if heldThenBackspace >= 5 && undoneShare >= 0.05 {
            verdict = .note
            reason = "Followed by Backspace after acting as a modifier in \(Int((undoneShare * 100).rounded()))% of holds. That usually comes from overlapping key rolls, which a different time won't change."
            summary = "\(Int((undoneShare * 100).rounded()))% of holds undone with ⌫: rolls, not timing"
        } else if slow <= term - 50 && heldAlone == 0 && undoneShare < 0.02 {
            let to = max(Self.shortest, roundUp(slow + 40), term - 30)  // gradually
            verdict = to < term ? .change(to: to) : .fine
            reason = "98% of taps are released within \(slow) ms. A shorter time makes the modifier act sooner when you hold it on its own."
            summary = "Taps end within \(slow) ms, so it can act sooner"
        } else {
            verdict = .fine
            reason = "98% of taps are released within \(slow) ms, comfortably inside the \(term) ms limit."
            summary = "98% of taps end within \(slow) ms"
        }
    }
}

/// Reads and changes the Toucan2's timing.h: a line for each key, `#define TERM_A 150  // 7`, with its place behind.
public enum ToucanTimingFile {
    private static let line = #"(#define TERM_\w+\s+)(\d+)(\s*//\s*)(\d+)"#

    /// position -> ms
    public static func parse(_ text: String) -> [Int: Int] {
        text.matches(of: try! Regex(line)).reduce(into: [:]) { terms, match in
            let number = { (i: Int) in match.output[i].substring.flatMap { Int($0) } }
            if let ms = number(2), let position = number(4) { terms[position] = ms }
        }
    }

    /// The same file with these terms instead; keys without a line stay as they are.
    public static func changed(_ text: String, _ terms: [Int: Int]) -> String {
        text.replacing(try! Regex(line)) { match in
            let part = { (i: Int) in String(match.output[i].substring ?? "") }
            return part(1) + (Int(part(4)).flatMap { terms[$0] }.map(String.init) ?? part(2)) + part(3) + part(4)
        }
    }
}

/// Reads and writes timing.h, the per-key tapping terms the Piantor's keymap compiles in.
public enum TimingFile {
    /// position -> ms, from lines like `{1, 1, 180}, \`.
    public static func parse(_ text: String, cols: Int) -> [Int: Int] {
        var terms: [Int: Int] = [:]
        let pattern = try! Regex(#"\{\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*\}"#)
        for match in text.matches(of: pattern) {
            let number = { (i: Int) in match.output[i].substring.flatMap { Int($0) } }
            guard let row = number(1), let col = number(2), let ms = number(3), row != 255 else { continue }
            terms[row * cols + col] = ms
        }
        return terms
    }

    public static func render(_ terms: [Int: Int], cols: Int, names: [Int: String]) -> String {
        var text = """
        // Per-key tapping terms, written by Keyboard Companion's timing advice (the Timing page).
        // Each entry is {matrix row, matrix column, milliseconds}; keys not listed use TAPPING_TERM.
        // Remove the entries (keep the last line) to go back to one time for every key.
        #pragma once

        #define COMPANION_TAPPING_TERMS \\

        """
        for (position, ms) in terms.sorted(by: { $0.key < $1.key }) {
            let name = names[position].map { "  /* \($0) */" } ?? ""
            text += "    {\(position / cols), \(position % cols), \(ms)},\(name) \\\n"
        }
        text += "    {255, 255, 0}\n"
        return text
    }
}
