import AppKit
import SwiftUI

/// The app's icon, drawn in code: a dark tile with the two halves of a split keyboard and one
/// orange key on each. `--icon <folder>` writes it as an .iconset for iconutil (see build-app.sh).
struct AppIconView: View {
    let side: CGFloat

    /// Keys of the left half on a 100-unit square: three staggered columns and two thumb keys.
    private static let left: [(x: CGFloat, y: CGFloat, accent: Bool)] = [
        (15, 32, false), (15, 43, false), (15, 54, false),
        (26, 28, false), (26, 39, true), (26, 50, false),
        (37, 31, false), (37, 42, false), (37, 53, false),
        (27, 66, false), (38, 69, false),
    ]

    var body: some View {
        let unit = side / 100
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 18.5 * unit, style: .continuous)
                .fill(LinearGradient(colors: [Color(white: 0.24), Color(white: 0.11)], startPoint: .top, endPoint: .bottom))
                .overlay(RoundedRectangle(cornerRadius: 18.5 * unit, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: max(0.6 * unit, 0.5)))
                .frame(width: 82 * unit, height: 82 * unit)
                .offset(x: 9 * unit, y: 9 * unit)
            ForEach(0..<Self.left.count * 2, id: \.self) { index in
                let key = Self.left[index % Self.left.count]
                let mirrored = index >= Self.left.count
                RoundedRectangle(cornerRadius: 2.2 * unit, style: .continuous)
                    .fill(key.accent ? Color(red: 1, green: 0.62, blue: 0.2) : Color.white.opacity(0.86))
                    .frame(width: 10 * unit, height: 10 * unit)
                    .offset(x: (mirrored ? 100 - key.x - 10 : key.x) * unit, y: key.y * unit)
            }
        }
        .frame(width: side, height: side, alignment: .topLeading)
    }
}

@MainActor
enum AppIcon {
    static func write(iconset folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
            let renderer = ImageRenderer(content: AppIconView(side: CGFloat(points)))
            renderer.scale = CGFloat(scale)
            guard let image = renderer.cgImage else { continue }
            let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
            let bitmap = NSBitmapImageRep(cgImage: image)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name))
        }
    }
}
