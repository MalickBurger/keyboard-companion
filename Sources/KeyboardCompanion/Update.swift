import AppKit
import CompanionCore
import SwiftUI

/// Rebuilds the firmware from the userspace folder and puts it on the keyboard: build, restart
/// the keyboard into its flashing drive (over the link, or by hand), copy, wait for it to return.
@MainActor
final class FirmwareUpdater: ObservableObject {
    enum Step: Equatable {
        case idle
        case building
        case waitingForDrive(byHand: Bool)
        case copying
        case reconnecting
        case done(String)
        case failed(String)

        var isRunning: Bool {
            switch self {
            case .idle, .done, .failed: false
            default: true
            }
        }
    }

    @Published private(set) var step = Step.idle
    @Published private(set) var lastLine = ""
    @Published private(set) var stopping = false
    private var task: Task<Void, Never>?

    init(preview step: Step = .idle) {
        self.step = step
    }

    /// Whether Stop does anything useful: not while the file is being written to the keyboard.
    var canStop: Bool {
        switch step {
        case .building, .waitingForDrive: !stopping
        default: false
        }
    }

    /// The step for the page: an update that is done is old news once the folder has changed again.
    func shown(_ match: CompanionModel.FirmwareMatch) -> Step {
        if case .done = step, match == .different { .idle } else { step }
    }

    func start(_ model: CompanionModel) {
        guard !step.isRunning else { return }
        stopping = false
        task = Task { await run(model) }
    }

    /// Asks the update to stop. `step` follows once the build has really ended, so a second
    /// update can't start next to it.
    func cancel() {
        guard canStop else { return }
        stopping = true
        task?.cancel()
    }

    private func run(_ model: CompanionModel) async {
        let folder = URL(fileURLWithPath: model.userspacePath)
        var inFlashingMode = false
        do {
            step = .building
            lastLine = ""
            let version = Firmware.fingerprint(keymapFolder: model.keymapFolder)
            let firmware = try await Firmware.build(userspace: folder) { line in
                Task { @MainActor [weak self] in self?.lastLine = line }
            }
            try Task.checkCancellation()
            // With the keyboard connected, a flashing drive belongs to some other board.
            if model.status != .searching, Firmware.driveIsMounted { throw Firmware.Failure.otherDrive }
            await model.collectBeforeRestart()
            try Task.checkCancellation()
            inFlashingMode = Firmware.driveIsMounted || model.restartKeyboardIntoFlashing()
            step = .waitingForDrive(byHand: !inFlashingMode)
            try await Firmware.waitForDrive(seconds: inFlashingMode ? 20 : 300)
            inFlashingMode = true
            step = .copying
            try await Firmware.copy(firmware)
            step = .reconnecting
            for _ in 0..<120 where !model.isReady { try await Task.sleep(for: .milliseconds(250)) }
            if !model.isReady {
                step = .done("The firmware was copied. The keyboard hasn't reconnected to the app yet; if it stays that way, unplug it and plug it back in.")
            } else if let version, model.keyboardBuild != version {
                step = .failed("The keyboard is connected again but doesn't report the firmware that was just built. Try the update once more.")
            } else {
                step = .done("The keyboard restarted with the new firmware and is connected again.")
            }
        } catch is CancellationError {
            step = inFlashingMode
                ? .failed("Stopped. The keyboard is in flashing mode and doesn't type. Update it again to finish, or unplug it and plug it back in to keep the firmware it had.")
                : .idle
        } catch {
            step = .failed("\(error)")
        }
    }
}

struct UpdateView: View {
    @EnvironmentObject private var model: CompanionModel
    @EnvironmentObject private var updater: FirmwareUpdater
    @State private var confirm = false

    var body: some View {
        Page(title: "Firmware", note: "Builds your keymap and puts it on the Piantor") {
            headline
            Card(title: "Steps", info: "The keyboard stops typing for about 10 seconds while it restarts. Counts it hasn't handed over yet are fetched first. The update goes to the half the cable is plugged into, so keep the cable there until it's done.") {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(Self.steps.indices, id: \.self) { step(at: $0) }
                }
                Text(updater.step == .building && !updater.lastLine.isEmpty ? updater.lastLine : " ")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if updater.step == .waitingForDrive(byHand: true) { byHand }
            Card(title: "Built from") {
                HStack(spacing: 12) {
                    Image(systemName: "folder.fill").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text((model.userspacePath as NSString).abbreviatingWithTildeInPath).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                        Text("Keymap \(Firmware.keymap)").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([model.keymapFolder]) }
                        .disabled(model.firmwareMatch == .noFolder)
                    Button("Change…") { chooseFolder() }
                        .disabled(updater.step.isRunning)
                }
            }
            Card(title: "Toucan2", info: "Connect it by cable or Bluetooth. Its layers, clipboard history and dictation show here as the Piantor's do. It counts nothing, so the stats are the Piantor's.") {
                HStack(spacing: 12) {
                    Image(systemName: toucanIsReady ? "checkmark.circle.fill" : "keyboard").foregroundStyle(toucanIsReady ? Theme.good : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(toucanIsReady ? "Connected" : "Not connected")
                        Text("GitHub builds its firmware, a file for each half. Copy each onto its half in flashing mode.").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Open GitHub") { NSWorkspace.shared.open(URL(string: "https://github.com/MalickBurger/keyboards/actions/workflows/toucan2.yml")!) }
                }
            }
        }
        .confirmationDialog("Update the keyboard's firmware now?", isPresented: $confirm) {
            Button("Build and update") { updater.start(model) }
        } message: {
            Text("The keyboard stops typing for about 10 seconds. Keep the cable in the same half until it's done.")
        }
    }

    private var toucanIsReady: Bool { if case .ready = model.toucanStatus { true } else { false } }

    // MARK: Where things stand

    /// How it stands in a few words: the update that is running or just ended, or else whether
    /// the keyboard has what is in the folder.
    private var standing: (icon: String, color: Color, title: String, text: String) {
        switch updater.shown(model.firmwareMatch) {
        case .building, .waitingForDrive(byHand: false), .copying, .reconnecting:
            return ("arrow.triangle.2.circlepath", .secondary, updater.stopping ? "Stopping…" : "Updating the keyboard", "Leave the cable where it is.")
        case .waitingForDrive(byHand: true):
            return ("hand.tap.fill", Theme.warning, "Your turn", "Put the keyboard in flashing mode with the steps below.")
        case let .done(text): return ("checkmark.circle.fill", Theme.good, "Updated", text)
        case let .failed(text): return ("exclamationmark.triangle.fill", Theme.warning, "The update didn't finish", text)
        case .idle: break
        }
        switch model.firmwareMatch {
        case .same: return ("checkmark.circle.fill", Theme.good, "Up to date", "The keyboard runs what is in your keymap folder.")
        case .different: return ("arrow.up.circle.fill", Theme.warning, "Changes to install", "Your keymap folder has changes that aren't on the keyboard yet.")
        case .doesNotSay: return ("questionmark.circle.fill", .secondary, "Can't compare yet", "The firmware on the keyboard doesn't say which keymap it was built from. After the next update it does.")
        case .notConnected: return ("cable.connector.slash", .secondary, "Not connected", "Plug in the keyboard to compare it with your keymap folder. You can also update it by hand.")
        case .noFolder: return ("folder.badge.questionmark", .secondary, "No keymap folder here", "Update the keyboard from the Mac that has your keymap, or choose its folder below.")
        }
    }

    private var headline: some View {
        let now = standing
        let failed = if case .failed = updater.step { true } else { false }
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
            if updater.step.isRunning {
                Button("Stop") { updater.cancel() }.disabled(!updater.canStop)
            } else if model.firmwareMatch == .same {
                Button("Install again…") { confirm = true }
            } else {
                Button("Update keyboard…") { confirm = true }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.firmwareMatch == .noFolder)
            }
        }
        .controlSize(.large)
        .padding(20)
        .frame(minHeight: 96)
        .cardSurface()
    }

    // MARK: Steps

    private static let steps: [(title: String, detail: String)] = [
        ("Build", "Turns your keymap into firmware"),
        ("Restart", "The keyboard opens for flashing"),
        ("Copy", "The new firmware goes on"),
        ("Reconnect", "The keyboard comes back"),
    ]

    private var current: Int? {
        switch updater.shown(model.firmwareMatch) {
        case .building: 0
        case .waitingForDrive: 1
        case .copying: 2
        case .reconnecting: 3
        case .done: 4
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
                Text(Self.steps[index].title).font(.callout.weight(.semibold))
            }
            Text(Self.steps[index].detail).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// How to get the keyboard into flashing mode by hand, read from the keymap it last reported.
    private var byHand: some View {
        let steps = KeymapGuide.flashingSteps(keymap: model.shownKeymap, keys: model.shownKeys, cols: model.shownCols)
            ?? ["Hold the BOOTSEL button on the half with the cable", "Unplug that half and plug it back in", "Let go of the button"]
        return Card(title: "Put the keyboard in flashing mode") {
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
            Text("The app isn't connected to the keyboard, so it can't do this itself. It carries on once the keyboard's drive appears, for up to 5 minutes.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = URL(fileURLWithPath: model.userspacePath)
        panel.message = "Choose the QMK userspace folder that holds the \(Firmware.keymap) keymap."
        if panel.runModal() == .OK, let url = panel.url { model.userspacePath = Firmware.userspace(at: url.path) }
    }
}
