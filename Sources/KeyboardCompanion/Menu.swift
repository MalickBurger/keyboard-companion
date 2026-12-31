import AppKit
import CompanionCore
import SwiftUI

// What shows outside the window: the menu bar item and its menu, the layer popup and the badge.

struct MenuLabel: View {
    @ObservedObject var model: CompanionModel
    @ObservedObject var waiting: WaitingClaude

    var body: some View {
        if let layer = model.stickyLayer {
            Text(Keycodes.layerName(layer).uppercased())
        } else {
            Image(nsImage: MenuIcon.image(isReady: model.isReady, waiting: waiting.count))
        }
    }
}

/// The menu: how the keyboard and today are doing, the way into the window, and the one switch
/// that depends on the app you are in. Everything else is in the window.
struct MenuView: View {
    @EnvironmentObject private var model: CompanionModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let _ = model.totalsVersion
        let today = model.bothTotals.daily(last: 1, source: .all).last
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 9) {
                    Circle().fill(model.statusColor).frame(width: 8, height: 8).padding(.top, 5)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(model.statusTitle).font(.headline)
                        Text(model.statusLine).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 0) {
                    figure(Words.duration(today?.activeMinutes ?? 0), "typing today")
                    figure((today?.presses ?? 0).formatted(), "presses today")
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.well))
            VStack(spacing: 1) {
                MenuRow("Keymap", icon: AppSection.keymap.icon) { open(.keymap) }
                MenuRow("Your typing", icon: AppSection.heatmap.icon) { open(.heatmap) }
                MenuRow("Habits", icon: AppSection.habits.icon, detail: habit) { open(.habits) }
                MenuRow("Practice", icon: AppSection.practice.icon) { open(.practice) }
                MenuRow("Firmware", icon: AppSection.update.icon, detail: model.needsFirmware ? "Changes to install" : nil) { open(.update) }
                MenuRow("Settings", icon: AppSection.settings.icon) { open(.settings) }
            }
            Divider().padding(.horizontal, 8)
            numbers
            Divider().padding(.horizontal, 8)
            MenuRow("Quit Keyboard Companion", icon: "power", detail: "⌘Q") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
        .padding(10)
        .frame(width: 292)
    }

    /// The one you are working on, as a reminder.
    private var habit: String? { model.habits.current.map { model.habits.stuck($0) == nil ? $0.title : "It stuck" } }

    private func figure(_ value: String, _ name: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(.system(size: 17, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
            Text(name).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Whether the number layer stays on in the app you were just using.
    private var numbers: some View {
        let app = model.lastApp
        return HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text("Numbers stay on")
                Text(app.map { "while you are in \($0.name)" } ?? "in an app you switch to first").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Toggle("Numbers stay on", isOn: Binding(
                get: { app.map(model.numberApps.contains) ?? false },
                set: { on in
                    guard let app else { return }
                    if on { model.addNumberApp(app) } else { model.removeNumberApp(app) }
                }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(app == nil)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
    }

    /// Shows a section in the app's one window, opening the window if it is closed.
    private func open(_ section: AppSection) {
        model.section = section
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// A row that lights up under the pointer and acts when clicked, like a menu item.
private struct MenuRow: View {
    let title: String
    let icon: String
    var detail: String?
    let action: () -> Void
    @State private var hovered = false

    init(_ title: String, icon: String, detail: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.detail = detail
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 20, height: 16)
                    .foregroundStyle(hovered ? Color.white : Color.secondary)
                Text(title)
                Spacer()
                if let detail {
                    Text(detail).font(.callout).foregroundStyle(hovered ? Color.white.opacity(0.85) : Color.secondary)
                }
            }
            .foregroundStyle(hovered ? Color.white : Color.primary)
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovered ? Color.accentColor : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

// MARK: Popup and badge

/// The layer popup. It is handed the keymap as plain values, a snapshot, so nothing that changes
/// in the app later can make a popup that is already on screen redraw or resize.
struct LayerOverlay: View {
    let layer: Int
    let content: KeymapContent
    /// The keys of the habit you are working on.
    let quick: Set<Int>

    /// Of the keyboard in use unless another is named.
    @MainActor init(layer: Int, model: CompanionModel, board: Keyboard? = nil) {
        self.layer = layer
        let habit = model.habits.current.flatMap { model.habits.stuck($0) == nil ? model.habitKeys($0) : nil }
        quick = habit?.layer == layer ? habit?.quick ?? [] : []
        content = KeymapContent(model: model, board: board)
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 7) {
                Circle().fill(Theme.layer(layer)).frame(width: 9, height: 9)
                Text(Keycodes.layerName(layer)).font(.system(size: 16, weight: .bold))
            }
            Board(keys: content.keys, unit: 58) { key in
                let held = content.isHeld(key, on: layer), quick = quick.contains(content.position(key))
                LayerCap(legend: content.legend(key, on: layer), fill: quick ? Theme.good : held ? Theme.layer(layer) : Theme.key,
                         edge: quick || held ? .clear : Theme.keyEdge, ink: quick || held ? Theme.onColor : nil, size: 19)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
        .padding(.bottom, 16)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(white: 0.09).opacity(0.93)))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
        .environment(\.colorScheme, .dark)
    }
}

/// The small label in the corner while something stays on.
struct Badge: View {
    let text: String
    var color = Theme.layer(0)

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 9, height: 9)
            Text(text).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
        }
        .padding(.horizontal, 14)
        .frame(height: 32)
        .background(Capsule().fill(Color(white: 0.09).opacity(0.93)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
        .environment(\.colorScheme, .dark)
    }
}
