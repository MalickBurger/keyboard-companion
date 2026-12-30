import Charts
import CompanionCore
import SwiftUI

/// How the typing is shared between fingers, hands and rows, and roughly how far the fingers
/// travelled. Worked out from the same per-key totals as the heatmap, all layers together.
struct FingersView: View {
    @EnvironmentObject private var model: CompanionModel
    @Binding var period: CountsStore.Period
    @Binding var source: CountsStore.Source
    @Binding var board: Keyboard?
    @State private var measure = Measure.presses
    @State private var hovered: String?

    enum Measure: String, CaseIterable { case presses = "Presses", travel = "Travel" }

    private typealias Finger = FingerLoad.Finger

    /// The bars' order: left pinky to left thumb, a gap between the hands, right thumb to pinky.
    private static let order: [String] = {
        let left: [String] = Finger.allCases.prefix(5).map(id), right: [String] = Finger.allCases.suffix(5).map(id)
        return left + ["gap"] + right
    }()
    private static func id(_ finger: Finger) -> String { "f\(finger.rawValue)" }
    private static func finger(_ id: String?) -> Finger? { Finger.allCases.first { Self.id($0) == id } }

    var body: some View {
        let _ = model.totalsVersion
        let source = model.source(source, of: board), store = model.totals(board), cols = model[board ?? .piantor].cols
        let load = FingerLoad(totals: store.totals(period, holds: false, source: source), cols: cols)
        let twice = SameFinger(counts: store.sameFinger(period, source: source))
        // Same-finger presses are only counted while the app is there, from the day the keyboard began to.
        let counted = FingerLoad(totals: store.totals(period, holds: false, source: source, alongside: .shortcuts), cols: cols)
        let left = load.total > 0 ? Double(load.left) / Double(load.total) : 0
        Page(title: "Fingers", note: "How the work is shared between your hands, all layers together") {
            SourcePicker(source: $source, board: $board)
            PeriodPicker(period: $period)
        } content: {
            HStack(spacing: Theme.gap) {
                StatTile(title: "Left and right hand", value: load.total == 0 ? "–" : "\(percent(left)) · \(percent(1 - left))",
                         detail: "of \(load.total.formatted()) presses")
                StatTile(title: "Busiest finger", value: load.busiest?.fullName ?? "–",
                         detail: load.busiest.map { "\(percent(load.share($0))) of presses" } ?? " ")
                StatTile(title: "Finger travel", value: load.total == 0 ? "–" : "≈ " + FingerLoad.distance(load.totalTravel),
                         detail: load.total == 0 ? " " : "about \(Int((load.totalTravel / Double(load.total)).rounded())) mm a press")
                StatTile(title: "Same finger twice", value: twice.total == 0 || counted.total == 0 ? "–" : String(format: "%.1f%%", 100 * twice.rate(presses: counted.total)),
                         detail: model[board ?? .piantor].countsRoutes == false ? "needs the firmware update" : twice.total == 0 ? "nothing counted yet" : "of presses")
            }
            HStack(alignment: .top, spacing: Theme.gap) {
                Card(title: measure == .presses ? "Share of presses" : "Travel in metres",
                     info: measure == .presses ? "Which finger presses a key follows the columns: the index fingers also take the inner column."
                        : "An estimate from the keyboard's real switch positions (beekeeb's published Piantor board, which stands in for the Toucan2 as well). The order of what you type isn't kept, so each press counts as a trip from the finger's resting key and back. Rolls along a row make the real distance shorter.") {
                    Segmented(selection: $measure).frame(width: 170)
                } content: {
                    chart(value: { measure == .presses ? 100 * load.share($0) : load.travel[$0, default: 0] / 1000 },
                          axis: { measure == .presses ? "\(Int($0))%" : $0.formatted(.number.precision(.significantDigits(1...3))) },
                          hasData: load.total > 0) { finger in
                        ("\(load.presses[finger, default: 0].formatted()) presses · \(String(format: "%.1f%%", 100 * load.share(finger)))",
                         "≈ \(FingerLoad.distance(load.travel[finger, default: 0])) travelled")
                    }
                }
                Card(title: "By row") {
                    VStack(spacing: 14) {
                        ForEach(FingerLoad.Row.allCases) { row in
                            BarRow(name: row.name, share: load.share(row), value: load.total == 0 ? "–" : percent(load.share(row)),
                                   help: "\(row.name): \(load.rows[row, default: 0].formatted()) presses")
                        }
                    }
                }
                .frame(width: 310)
            }
            .frame(height: 252)
            HStack(alignment: .top, spacing: Theme.gap) {
                Card(title: "Same finger twice in a row",
                     info: "Times a key was pressed within half a second of a different key on the same finger. The finger has to jump, which is slower and more tiring than alternating. Counted while the app is open.") {
                    chart(value: { Double(twice.count($0)) }, axis: { Int($0).formatted() }, hasData: twice.total > 0) { finger in
                        let presses = counted.presses[finger, default: 0]
                        return ("\(twice.count(finger).formatted()) times" + (presses > 0 ? " · \(String(format: "%.1f%%", 100 * Double(twice.count(finger)) / Double(presses))) of its presses" : ""),
                                (0..<3).map { "\(twice.count(finger, jump: $0).formatted()) \(SameFinger.jumps[$0])" }.joined(separator: " · "))
                    }
                }
                Card(title: "By how far it jumped") {
                    VStack(spacing: 14) {
                        ForEach(0..<3, id: \.self) { jump in
                            let share = twice.total > 0 ? Double(twice.count(jump: jump)) / Double(twice.total) : 0
                            BarRow(name: SameFinger.jumps[jump].prefix(1).uppercased() + SameFinger.jumps[jump].dropFirst(), share: share,
                                   value: twice.total == 0 ? "–" : percent(share),
                                   help: "\(SameFinger.jumps[jump]): \(twice.count(jump: jump).formatted()) times")
                        }
                    }
                }
                .frame(width: 310)
            }
            .frame(height: 252)
        }
    }

    private func percent(_ share: Double) -> String { String(format: "%.0f%%", 100 * share) }

    /// Ten bars in the order the fingers sit on the keyboard, with a gap between the hands.
    private func chart(value: @escaping (Finger) -> Double, axis: @escaping (Double) -> String, hasData: Bool,
                       note: @escaping (Finger) -> (String, String)) -> some View {
        let peak = Finger.allCases.map(value).max() ?? 0
        return Chart {
            ForEach(Finger.allCases) { finger in
                BarMark(x: .value("Finger", Self.id(finger)), y: .value("Value", value(finger)), width: .fixed(24))
                    .foregroundStyle(Theme.data.opacity(hovered == nil || hovered == Self.id(finger) ? 1 : 0.4))
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4))
            }
            if let finger = Self.finger(hovered), hasData {
                RuleMark(x: .value("Finger", Self.id(finger)))
                    .foregroundStyle(.clear)
                    .annotation(position: .top, overflowResolution: .init(x: .fit, y: .fit)) {
                        ChartTip(title: finger.fullName, lines: [note(finger).0, note(finger).1])
                    }
            }
        }
        .chartXScale(domain: Self.order)
        // Room above the tallest bar for the names of the hands.
        .chartYScale(domain: 0...(peak > 0 ? peak * 1.25 : 1))
        .chartXSelection(value: $hovered)
        .chartXAxis {
            AxisMarks(values: Self.order.filter { $0 != "gap" }) { mark in
                AxisValueLabel { Text(Self.finger(mark.as(String.self))?.name ?? "") }
            }
        }
        .chartYAxis { quietAxis(axis) }
        .chartOverlay { proxy in
            GeometryReader { area in
                if let frame = proxy.plotFrame {
                    let plot = area[frame]
                    HStack(spacing: 0) {
                        Text("Left hand").frame(maxWidth: .infinity)
                        Text("Right hand").frame(maxWidth: .infinity)
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(width: plot.width)
                    .position(x: plot.midX, y: plot.minY + 7)
                    .allowsHitTesting(false)
                }
            }
        }
    }
}

/// Hairline grid lines with a few round numbers at the right.
func quietAxis(_ text: @escaping (Double) -> String = { Int($0).formatted() }) -> some AxisContent {
    AxisMarks(values: .automatic(desiredCount: 4)) { mark in
        AxisGridLine(stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(Color.primary.opacity(0.08))
        AxisValueLabel { Text(text(mark.as(Double.self) ?? 0)) }
    }
}

/// The note a chart shows for the bar under the pointer.
struct ChartTip: View {
    let title: String
    let lines: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            ForEach(lines.indices, id: \.self) { index in
                Text(lines[index]).font(index == 0 ? .callout.weight(.semibold) : .caption)
            }
        }
        .fixedSize()
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.key).shadow(color: .black.opacity(0.3), radius: 4, y: 1))
    }
}
