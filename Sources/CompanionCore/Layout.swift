import Foundation

/// One physical key: where it sits in the keyboard's matrix and where it sits on the desk,
/// in key widths ("units"). Taken from QMK's description of the Piantor Pro.
public struct PhysicalKey: Hashable, Sendable {
    public let row: Int
    public let col: Int
    public let x: Double
    public let y: Double
    public let w: Double
    public let h: Double

    /// Which hand types it (matrix rows 0-3 are the left half); the bottom three keys of each
    /// half are thumbs.
    public var isLeft: Bool { row < 4 }
    public var isThumb: Bool { y >= 3 }
}

public enum Layout {
    public static let vendorID = 0xBEEB
    public static let numberLayer = 1
    public static let symbolLayer = 4
    public static let mouseLayer = 6
    /// Holding the keys for both of the first two layers opens the third (the keymap's tri-layer).
    public static let bothLayers = (first: 2, second: 4, opens: 5)
    /// The order layers appear in on the keymap sheet: most used first, Boot last.
    public static let sheetOrder = [0, 1, 4, 2, 6, 5, 3]

    public static let keys: [PhysicalKey] = [
        PhysicalKey(row: 0, col: 0, x: 0, y: 0.25, w: 1, h: 1),
        PhysicalKey(row: 0, col: 1, x: 1, y: 0.25, w: 1, h: 1),
        PhysicalKey(row: 0, col: 2, x: 2, y: 0.125, w: 1, h: 1),
        PhysicalKey(row: 0, col: 3, x: 3, y: 0, w: 1, h: 1),
        PhysicalKey(row: 0, col: 4, x: 4, y: 0.125, w: 1, h: 1),
        PhysicalKey(row: 0, col: 5, x: 5, y: 0.25, w: 1, h: 1),
        PhysicalKey(row: 4, col: 5, x: 8, y: 0.25, w: 1, h: 1),
        PhysicalKey(row: 4, col: 4, x: 9, y: 0.125, w: 1, h: 1),
        PhysicalKey(row: 4, col: 3, x: 10, y: 0, w: 1, h: 1),
        PhysicalKey(row: 4, col: 2, x: 11, y: 0.125, w: 1, h: 1),
        PhysicalKey(row: 4, col: 1, x: 12, y: 0.25, w: 1, h: 1),
        PhysicalKey(row: 4, col: 0, x: 13, y: 0.25, w: 1, h: 1),
        PhysicalKey(row: 1, col: 0, x: 0, y: 1.25, w: 1, h: 1),
        PhysicalKey(row: 1, col: 1, x: 1, y: 1.25, w: 1, h: 1),
        PhysicalKey(row: 1, col: 2, x: 2, y: 1.125, w: 1, h: 1),
        PhysicalKey(row: 1, col: 3, x: 3, y: 1, w: 1, h: 1),
        PhysicalKey(row: 1, col: 4, x: 4, y: 1.125, w: 1, h: 1),
        PhysicalKey(row: 1, col: 5, x: 5, y: 1.25, w: 1, h: 1),
        PhysicalKey(row: 5, col: 5, x: 8, y: 1.25, w: 1, h: 1),
        PhysicalKey(row: 5, col: 4, x: 9, y: 1.125, w: 1, h: 1),
        PhysicalKey(row: 5, col: 3, x: 10, y: 1, w: 1, h: 1),
        PhysicalKey(row: 5, col: 2, x: 11, y: 1.125, w: 1, h: 1),
        PhysicalKey(row: 5, col: 1, x: 12, y: 1.25, w: 1, h: 1),
        PhysicalKey(row: 5, col: 0, x: 13, y: 1.25, w: 1, h: 1),
        PhysicalKey(row: 2, col: 0, x: 0, y: 2.25, w: 1, h: 1),
        PhysicalKey(row: 2, col: 1, x: 1, y: 2.25, w: 1, h: 1),
        PhysicalKey(row: 2, col: 2, x: 2, y: 2.125, w: 1, h: 1),
        PhysicalKey(row: 2, col: 3, x: 3, y: 2, w: 1, h: 1),
        PhysicalKey(row: 2, col: 4, x: 4, y: 2.125, w: 1, h: 1),
        PhysicalKey(row: 2, col: 5, x: 5, y: 2.25, w: 1, h: 1),
        PhysicalKey(row: 6, col: 5, x: 8, y: 2.25, w: 1, h: 1),
        PhysicalKey(row: 6, col: 4, x: 9, y: 2.125, w: 1, h: 1),
        PhysicalKey(row: 6, col: 3, x: 10, y: 2, w: 1, h: 1),
        PhysicalKey(row: 6, col: 2, x: 11, y: 2.125, w: 1, h: 1),
        PhysicalKey(row: 6, col: 1, x: 12, y: 2.25, w: 1, h: 1),
        PhysicalKey(row: 6, col: 0, x: 13, y: 2.25, w: 1, h: 1),
        PhysicalKey(row: 3, col: 3, x: 3.5, y: 3.25, w: 1, h: 1),
        PhysicalKey(row: 3, col: 4, x: 4.5, y: 3.5, w: 1, h: 1),
        PhysicalKey(row: 3, col: 5, x: 5.5, y: 3.75, w: 1, h: 1),
        PhysicalKey(row: 7, col: 5, x: 7.5, y: 3.75, w: 1, h: 1),
        PhysicalKey(row: 7, col: 4, x: 8.5, y: 3.5, w: 1, h: 1),
        PhysicalKey(row: 7, col: 3, x: 9.5, y: 3.25, w: 1, h: 1),
    ]

    public static let width = width(of: keys)
    public static let height = height(of: keys)

    public static func width(of keys: [PhysicalKey]) -> Double { keys.map { $0.x + $0.w }.max() ?? 0 }
    public static func height(of keys: [PhysicalKey]) -> Double { keys.map { $0.y + $0.h }.max() ?? 0 }

    /// The outer pinky column of each half, which the 36-key Piantor doesn't have.
    public static let outerColumn = keys.filter { $0.x == 0 || $0.x == 13 }

    /// The keys to draw: all 42, or the 36-key layout when the keymap leaves the outer column
    /// empty (no key or transparent) on every layer.
    public static func keys(for keymap: [[UInt16]], cols: Int) -> [PhysicalKey] {
        let outerUnused = outerColumn.allSatisfy { key in
            let at = position(key, cols: cols)
            return keymap.allSatisfy { layer in at >= layer.count || layer[at] <= 0x0001 }
        }
        guard outerUnused else { return keys }
        let outer = Set(outerColumn)
        return keys.filter { !outer.contains($0) }
            .map { PhysicalKey(row: $0.row, col: $0.col, x: $0.x - 1, y: $0.y, w: $0.w, h: $0.h) }
    }

    /// Index of a key in a keymap fetched from the keyboard (row-major matrix order).
    public static func position(_ key: PhysicalKey, cols: Int) -> Int { key.row * cols + key.col }
}
