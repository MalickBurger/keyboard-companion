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
                    ClaudeCard(questions: model.questions)
                        .fixedSize(horizontal: false, vertical: true)
                    MacKeysCard(keys: model.macKeys)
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
                    Card(title: "Trackpad") {
                        SettingRow("Move and scroll like the Mac's trackpad", model.trackpadIsPossible ? "For the Toucan2, at the speeds set for your Mac's trackpad" : "This Mac has no trackpad to take after",
                                   isOn: $model.trackpadLikeMac)
                            .disabled(!model.trackpadIsPossible)
                        Divider().opacity(0.6)
                        TrackpadDialRow("Scroll speed", .scrolling, worksWithout: false)
                        TrackpadDialRow("Glide", .glide, worksWithout: false)
                        TrackpadDialRow("Small movements", .still)
                        TrackpadDialRow("Hold to drag", .hold)
                        HStack {
                            Text(model[.toucan].isReady && !model[.toucan].takesTrackpadSettings ? "Most of these need the firmware update" : "Kept on this Mac")
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("Reset") { model.trackpadDials = TrackpadDials() }.controlSize(.small).disabled(model.trackpadDials.areUsual)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Card(title: "Your totals", info: "The keyboard carries the last two months of each Mac's totals. A Mac adds its own every ten minutes while you type, and picks up the others' when you plug the keyboard in.") {
                        Text("How often each key was pressed, by day, and which keys that type nothing follow each other, such as copy and paste. Of the trackpad: how often, how well the pointer gets there, and which parts of the pad you touch. Never what you typed, or where on the screen you were. Kept on your Macs and on the keyboard, which carries them between the Macs.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Text("Name of this Mac")
                            Spacer()
                            MacNameField()
                        }
                        HStack(alignment: .firstTextBaseline) {
                            Text("Other Macs")
                            Spacer()
                            Text(otherMacs).foregroundStyle(.secondary).lineLimit(1).help(otherMacs)
                        }
                        HStack {
                            Text(model.lastCollected.map { "Last collected at \($0.formatted(date: .omitted, time: .shortened))" } ?? "Collected once a minute")
                                .font(.callout).foregroundStyle(.secondary)
                            Spacer()
                            Button("Erase…") { confirmErase = true }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    // Last, because it grows when it is switched on and would push the others down.
                    DictationCard(dictation: model.dictation, keyboardKnows: model.isReady ? !model.lacks(\.hasTalk) : nil, restoresClipboard: model.clipboard.access == .allowed)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .confirmationDialog("Erase collected totals?", isPresented: $confirmErase) {
            Button("Erase everything", role: .destructive) { model.eraseTotals() }
        } message: {
            Text("This can't be undone. It erases the totals of both keyboards and the history of the batteries on this Mac, and on each keyboard when it is next connected. Your other Macs keep what they have, and share their own typing again when a keyboard is next used there.")
        }
    }

    /// The other Macs and how far their totals go, or why there are none.
    private var otherMacs: String {
        let _ = model.totalsVersion
        if model.lacks(\.sharesTotals) { return "After the firmware update" }
        let macs = model.bothTotals.macs.map { mac in mac.until.map { "\(mac.name), up to \(Words.shortDay($0))" } ?? mac.name }
        return macs.isEmpty ? "None yet" : macs.joined(separator: " · ")
    }
}

/// Whether what Claude asks can be answered from a popup.
private struct ClaudeCard: View {
    @ObservedObject var questions: ClaudeQuestions

    var body: some View {
        Card(title: "Claude", info: "This puts a line in Claude Code's settings that has Claude tell this app what it asks. Switching it off takes that line out again. Questions are shown and forgotten, never kept. Claude shows each one in its own window as well, and the first answer counts.") {
            SettingRow("Answer Claude from a popup", questions.isPossible ? "D + K shows what it asks: pick an answer without leaving your window" : "Claude Code isn't on this Mac",
                       isOn: Binding(get: { questions.isOn }, set: { questions.setOn($0) }))
                .disabled(!questions.isPossible)
            if let trouble = questions.trouble {
                Text(trouble).font(.caption).foregroundStyle(Theme.warning).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The name your other Macs show for this one: the computer's own until you give it another.
private struct MacNameField: View {
    @EnvironmentObject private var model: CompanionModel
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Name of this Mac", text: $text, prompt: Text(model.computerName))
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .frame(width: 190)
            .focused($focused)
            .onAppear { text = model.macName }
            .onSubmit(save)
            .onChange(of: focused) { if !focused { save() } }
            .onDisappear(perform: save)
            .help("What your other Macs call this one, such as Home or Work")
    }

    private func save() {
        guard text != model.macName else { return }
        model.renameMac(text)
        text = model.macName
    }
}

/// One thing to set about the trackpad: what it is now stands under its name.
private struct TrackpadDialRow: View {
    @EnvironmentObject private var model: CompanionModel
    let title: String
    let dial: TrackpadDial
    /// Whether it does something while the trackpad isn't like the Mac's.
    let worksWithout: Bool
    /// While it is dragged; it is set once you let go.
    @State private var dragged: Int?

    init(_ title: String, _ dial: TrackpadDial, worksWithout: Bool = true) {
        self.title = title
        self.dial = dial
        self.worksWithout = worksWithout
    }

    private var works: Bool {
        guard worksWithout || (model.trackpadLikeMac && model.trackpadIsPossible) else { return false }
        return dial == .scrolling || !model[.toucan].isReady || model[.toucan].takesTrackpadSettings
    }

    var body: some View {
        let value = dragged ?? model.trackpadDials[dial]
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(dial.text(value)).font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Slider(value: Binding(get: { Double(value) }, set: { moved(to: $0) }), in: Double(dial.range.lowerBound)...Double(dial.range.upperBound)) { dragging in
                if !dragging, let value = dragged {
                    model.trackpadDials[dial] = value
                    dragged = nil
                }
            }
            .controlSize(.small)
            .labelsHidden()
            .accessibilityLabel(title)
            .accessibilityValue(dial.text(value))
            .frame(width: 150)
        }
        .disabled(!works)
        .opacity(works ? 1 : 0.5)
    }

    /// Rounded here, as a slider with steps of its own draws a mark for each.
    private func moved(to place: Double) {
        dragged = Int((place / Double(dial.step)).rounded()) * dial.step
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
