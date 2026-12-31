import AppKit
import CompanionCore
import SwiftUI

/// Runs the update of one keyboard at a time (see FirmwareUpdate).
@MainActor
final class FirmwareUpdater: ObservableObject {
    typealias Step = FirmwareUpdate.Step

    @Published private var step = Step.idle
    /// The keyboard that is being updated, or was last.
    @Published private(set) var board = Keyboard.piantor
    @Published private(set) var lastLine = ""
    @Published private(set) var stopping = false
    private var task: Task<Void, Never>?

    init(preview step: Step = .idle, of board: Keyboard = .piantor) {
        (self.step, self.board) = (step, board)
    }

    var isRunning: Bool { step.isRunning }
    var canStop: Bool { step.canStop && !stopping }

    /// The step for a keyboard's page: an update that is done is old news once the folder has changed again.
    func shown(_ board: Keyboard, _ match: CompanionModel.FirmwareMatch) -> Step {
        if board != self.board { return .idle }
        return if case .done = step, match == .different { .idle } else { step }
    }

    func start(_ model: CompanionModel, _ board: Keyboard) {
        guard !isRunning else { return }
        (self.board, stopping, lastLine) = (board, false, "")
        let log: @Sendable (String) -> Void = { [weak self] line in Task { @MainActor in self?.lastLine = line } }
        let link = FirmwareUpdate.Link(isConnected: { model[board].status != .searching }, isReady: { model[board].isReady }, isWired: { model.isWired(board) },
                                       build: { model[board].build }, collect: { await model.collectBeforeRestart(board) },
                                       restart: { model.restartIntoFlashing(board, otherHalf: $0) })
        let update = switch board {
        case .piantor:
            FirmwareUpdate(board, drive: Firmware.drive, link: link, version: { Firmware.fingerprint(keymapFolder: model.keymapFolder) }) {
                (try await Firmware.build(userspace: URL(fileURLWithPath: model.userspacePath), log: log), nil)
            }
        case .toucan:
            toucanUpdate(model.toucanFolder, says: model[.toucan].rightBuild, link: link, log: log)
        }
        task = Task {
            await update.run { [weak self] in self?.step = $0 }
            stopping = false
        }
    }

    /// The right half gets its file only when it needs it. `says`: the firmware it says it has.
    private func toucanUpdate(_ folder: URL?, says: UInt32, link: FirmwareUpdate.Link, log: @escaping @Sendable (String) -> Void) -> FirmwareUpdate {
        let right = folder.flatMap(ToucanFirmware.rightHalf), key = "toucanRightHalf"
        let needsIt = ToucanFirmware.rightNeedsIt(right, says: says, put: UserDefaults.standard.integer(forKey: key))
        return FirmwareUpdate(.toucan, drive: ToucanFirmware.drive, link: link, version: { folder.flatMap(ToucanFirmware.fingerprint) }, get: {
            guard let folder else { throw ToucanFirmware.Failure.noFolder }
            let files = try await ToucanFirmware.get(folder, builder: await ToucanFirmware.builder(folder), log: log)
            return (files.left, needsIt ? files.right : nil)
        }, rightDone: { UserDefaults.standard.set(right.map { Int($0) }, forKey: key) })
    }

    /// Asks the update to stop. `step` follows once the build has really ended, so a second
    /// update can't start next to it.
    func cancel() {
        guard canStop else { return }
        stopping = true
        task?.cancel()
    }
}

struct UpdateView: View {
    @EnvironmentObject private var model: CompanionModel
    @EnvironmentObject private var updater: FirmwareUpdater
    /// Until you choose: the one being updated, else the one that needs it, else the one in use.
    @State var chosen: Keyboard?
    @State private var confirm = false

    private var board: Keyboard {
        updater.isRunning ? updater.board : chosen ?? Keyboard.allCases.first(where: model.needsFirmware) ?? model.inUse
    }
    private var match: CompanionModel.FirmwareMatch { model.firmwareMatch(board) }
    private var step: FirmwareUpdater.Step { updater.shown(board, match) }
    /// Whether the firmware is built from the folder as it is, rather than from what was pushed.
    private var buildsHere: Bool { board == .piantor || model.toucanBuilder != nil }

    var body: some View {
        Page(title: "Firmware", note: "Puts your keymap on the keyboard") {
            Picker("Keyboard", selection: Binding(get: { board }, set: { chosen = $0 })) {
                ForEach(Keyboard.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(updater.isRunning)
        } content: {
            headline
            Card(title: "Steps", info: stepsInfo) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(steps.indices, id: \.self) { step(at: $0) }
                }
                Text(step == .building && !updater.lastLine.isEmpty ? updater.lastLine : " ")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if step == .waitingForDrive(byHand: true) || step == .waitingForRight { byHand }
            Card(title: "Built from") {
                HStack(spacing: 12) {
                    Image(systemName: "folder.fill").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(((board == .piantor ? model.userspacePath : folder.path) as NSString).abbreviatingWithTildeInPath).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                        Text(builtWhere).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    if board == .toucan { Button("Open GitHub") { NSWorkspace.shared.open(ToucanFirmware.page) } }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                        .disabled(match == .noFolder)
                    Button("Change…") { chooseFolder() }
                        .disabled(updater.isRunning)
                }
            }
        }
        .task(id: model.userspacePath) { await model.lookForBuilder() }
        .confirmationDialog("Update the \(board.rawValue) now?", isPresented: $confirm) {
            Button(buildsHere ? "Build and update" : "Fetch and update") { updater.start(model, board) }
        } message: {
            Text("The keyboard stops typing for about 10 seconds. \(board == .toucan ? "Keep the cable in the left half until the app asks you to move it." : "Keep the cable in the same half until it's done.")")
        }
    }

    private var builtWhere: String {
        if board == .piantor { return "On this Mac, from the keymap \(Firmware.keymap)" }
        return model.toucanBuilder.map { "With Docker on \($0), or on GitHub when that can't be reached" } ?? "On GitHub, when you push the main branch"
    }

    private var folder: URL {
        board == .piantor ? model.keymapFolder
            : model.toucanFolder ?? URL(fileURLWithPath: model.userspacePath).deletingLastPathComponent().appendingPathComponent("toucan2")
    }

    private var stepsInfo: String {
        let first = "The keyboard stops typing for about 10 seconds while it restarts. Counts it hasn't handed over yet are fetched first."
        if board == .piantor { return "\(first) The update goes to the half the cable is plugged into, so keep the cable there until it's done." }
        let built = buildsHere ? "The Toucan2's firmware is built and tested with Docker, from what is in your folder, pushed or not." : "GitHub builds the Toucan2's firmware from what you pushed."
        return "\(first) \(built) The left half has your keymap. The right half needs new firmware only now and then: the first time, and when the settings or ZMK itself changed."
    }

    // MARK: Where things stand

    /// How it stands in a few words: the update that is running or just ended, or else whether
    /// the keyboard has what is in the folder.
    private var standing: (icon: String, color: Color, title: String, text: String) {
        switch step {
        case .building, .waitingForDrive(byHand: false), .copying, .reconnecting, .copyingRight:
            return ("arrow.triangle.2.circlepath", .secondary, updater.stopping ? "Stopping…" : "Updating the keyboard", "Leave the cable where it is.")
        case .waitingForDrive(byHand: true):
            return ("hand.tap.fill", Theme.warning, "Your turn", "Put the keyboard in flashing mode with the steps below.")
        case .waitingForRight:
            return ("hand.tap.fill", Theme.warning, "Your turn", "The left half is done. Move the cable to the right half.")
        case let .done(text): return ("checkmark.circle.fill", Theme.good, "Updated", text)
        case let .failed(text): return ("exclamationmark.triangle.fill", Theme.warning, "The update didn't finish", text)
        case .idle: break
        }
        switch match {
        case .same: return ("checkmark.circle.fill", Theme.good, "Up to date", "The \(board.rawValue) runs what is in your keymap folder.")
        case .different: return ("arrow.up.circle.fill", Theme.warning, "Changes to install", "Your keymap folder has changes that aren't on the \(board.rawValue) yet.\(buildsHere ? "" : " Commit and push them first: GitHub builds what is on the main branch.")")
        case .rightDiffers: return ("arrow.up.circle.fill", Theme.warning, "The right half needs it too", "The left half runs what is in your keymap folder, but the right half has other firmware. Update again, and move the cable when the app asks for it.")
        case .doesNotSay: return ("questionmark.circle.fill", .secondary, "Can't compare yet", "The firmware on the keyboard doesn't say which keymap it was built from. After the next update it does.")
        case .notConnected: return ("cable.connector.slash", .secondary, "Not connected", "Plug in the \(board.rawValue) to compare it with your keymap folder. You can also update it by hand.")
        case .noFolder where board == .toucan && model[.toucan].otherRightHalf:
            return ("exclamationmark.triangle.fill", Theme.warning, "The halves don't match", "The right half has other firmware than goes with the left one. Update the keyboard from the Mac that has your keymap, or choose its folder below.")
        case .noFolder: return ("folder.badge.questionmark", .secondary, "No keymap folder here", "Update the keyboard from the Mac that has your keymap, or choose its folder below.")
        }
    }

    private var headline: some View {
        let now = standing
        let failed = if case .failed = step { true } else { false }
        return HStack(spacing: 18) {
            Image(systemName: now.icon).font(.system(size: 34, weight: .medium)).foregroundStyle(now.color).frame(width: 46)
            VStack(alignment: .leading, spacing: 4) {
                Text(now.title).font(.title2.weight(.semibold))
                Text(now.text)
                    .font(failed ? .callout.monospaced() : .callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 16)
            if updater.isRunning {
                Button("Stop") { updater.cancel() }.disabled(!updater.canStop)
            } else if match == .same {
                Button("Install again…") { confirm = true }
            } else {
                Button("Update keyboard…") { confirm = true }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(match == .noFolder)
            }
        }
        .controlSize(.large)
        .padding(20)
        .frame(minHeight: 96)
        .cardSurface()
    }

    // MARK: Steps

    private var steps: [(title: String, detail: String)] {
        let piantor = board == .piantor
        var steps: [(title: String, detail: String)] = [buildsHere ? ("Build", "Turns your keymap into firmware") : ("Fetch", "GitHub built it from your keymap")]
        steps += [("Restart", "The keyboard opens for flashing"), ("Copy", "The new firmware goes on"), ("Reconnect", "The keyboard comes back")]
        if !piantor { steps.append(("Right half", "Only when it needs it")) }
        return steps
    }

    private var current: Int? {
        switch step {
        case .building: 0
        case .waitingForDrive: 1
        case .copying: 2
        case .reconnecting: 3
        case .waitingForRight, .copyingRight: 4
        case .done: 5
        default: nil
        }
    }

    private func step(at index: Int) -> some View {
        let finished = current.map { index < $0 } ?? false
        let running = current == index
        return VStack(alignment: .leading, spacing: 8) {
            Capsule().fill(finished ? Theme.good : running ? Color.accentColor : Color.primary.opacity(0.12)).frame(height: 4)
            HStack(spacing: 7) {
                ZStack {
                    if finished { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.good) }
                    else if running { ProgressView().controlSize(.small) }
                    else { Text("\(index + 1)").font(.callout.weight(.semibold)).foregroundStyle(.secondary) }
                }
                .frame(width: 16, height: 16)
                Text(steps[index].title).font(.callout.weight(.semibold))
            }
            Text(steps[index].detail).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// What only you can do: getting the keyboard into flashing mode, read from the keymap it last reported, or
    /// moving the cable.
    private var byHand: some View {
        let right = step == .waitingForRight
        let map = model.keymap(of: board), cols = model[board].cols
        let steps = board == .toucan ? ["Plug the cable into the \(right ? "right" : "left") half", "If nothing happens within 10 seconds, press the small reset button on that half twice, quickly"]
            : KeymapGuide.flashingSteps(keymap: map, keys: Layout.keys(for: map, cols: cols), cols: cols)
            ?? ["Hold the BOOTSEL button on the half with the cable", "Unplug that half and plug it back in", "Let go of the button"]
        return Card(title: right ? "Move the cable to the right half" : "Put the keyboard in flashing mode") {
            VStack(alignment: .leading, spacing: 9) {
                ForEach(steps.indices, id: \.self) { index in
                    HStack(spacing: 10) {
                        Text("\(index + 1)")
                            .font(.callout.weight(.bold))
                            .foregroundStyle(Theme.onColor)
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(Theme.warning))
                        Text(steps[index]).font(.body)
                    }
                }
            }
            Text("\(right ? "" : "The app isn't connected to the keyboard, so it can't do this itself. ")It carries on once the keyboard's drive appears, for up to 5 minutes.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = URL(fileURLWithPath: model.userspacePath)
        panel.message = "Choose the keyboards folder, which holds both keymaps."
        if panel.runModal() == .OK, let url = panel.url { model.userspacePath = Firmware.userspace(at: url.path) }
    }
}
