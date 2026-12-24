import CompanionCore
import SwiftUI

/// Every setting of the app, each in one place only.
struct SettingsView: View {
    @EnvironmentObject private var model: CompanionModel
    @State private var confirmErase = false

    var body: some View {
        Page(title: "Settings", note: "They apply straight away") {
            HStack(alignment: .top, spacing: Theme.gap) {
                VStack(spacing: Theme.gap) {
                    Card(title: "On screen") {
                        SettingRow("Layer popup", "Shows a layer's keys when you hold its key and hesitate", isOn: $model.showLayouts)
                        Divider().opacity(0.6)
                        SettingRow("Badge", "Shows in the corner while a layer, Caps Word or recording stays on", isOn: $model.showBadge)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Card(title: "Breaks") {
                        SettingRow("Suggest a break", "After a stretch of typing without a 5-minute pause", isOn: $model.breakReminders)
                        HStack {
                            Text("After").foregroundStyle(.secondary)
                            Spacer()
                            Text("\(model.breakAfterMinutes) min").monospacedDigit()
                            Stepper("Minutes of typing", value: $model.breakAfterMinutes, in: 20...120, step: 5).labelsHidden()
                        }
                        .font(.callout)
                        .disabled(!model.breakReminders)
                        .opacity(model.breakReminders ? 1 : 0.5)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Card(title: "This app") {
                        SettingRow("Open at login", "Totals are only collected while the app runs",
                                   isOn: Binding(get: { model.opensAtLogin }, set: { model.setOpensAtLogin($0) }))
                        if let note = model.loginNote {
                            Text(note).font(.caption).foregroundStyle(Theme.warning).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                VStack(spacing: Theme.gap) {
                    Card(title: "Numbers stay on in", info: "The number layer switches on by itself while one of these apps is in front, such as a spreadsheet, and off again when you leave it. Add an app from the menu bar while you are in it.") {
                        if model.numberApps.isEmpty {
                            Text("No apps yet. Switch to one, such as a spreadsheet, then turn on “Numbers stay on” in this app's menu.")
                                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        ForEach(model.numberApps) { app in
                            HStack {
                                Text(app.name)
                                Spacer()
                                Button("Remove") { model.removeNumberApp(app) }.controlSize(.small)
                            }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Card(title: "Your totals") {
                        Text("Kept on this Mac: how often each key was pressed, by day. Never what you typed or in what order.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Text(model.lastCollected.map { "Last collected at \($0.formatted(date: .omitted, time: .shortened))" } ?? "Collected once a minute")
                                .font(.callout).foregroundStyle(.secondary)
                            Spacer()
                            Button("Erase…") { confirmErase = true }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    // Last, because it grows when it is switched on and would push the others down.
                    DictationCard(dictation: model.dictation, keyboardKnows: model.isReady ? model.hasTalk : nil, restoresClipboard: model.clipboard.access == .allowed)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .confirmationDialog("Erase collected totals?", isPresented: $confirmErase) {
            Button("Erase everything", role: .destructive) { model.eraseTotals() }
            if model.store.hasAway {
                Button("Erase away totals only", role: .destructive) { model.discardAway() }
            }
        } message: {
            Text("This can't be undone. Away totals still on the keyboard arrive the next time it connects.")
        }
    }
}

/// A setting with what it does under it, and a switch at the right.
struct SettingRow: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    init(_ title: String, _ detail: String, isOn: Binding<Bool>) {
        self.title = title
        self.detail = detail
        _isOn = isOn
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }
}
