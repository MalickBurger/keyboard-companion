import AppKit
import AVFoundation
import CompanionCore
import Speech
import SwiftUI

/// Dictation into any window: listens while the talk key is held, then has the words pasted.
/// Some apps, Alacritty among them, throw away what the Mac's own dictation types.
@MainActor
final class DictationModel: ObservableObject {
    enum Phase: Equatable { case idle, starting, listening, finishing, message(String) }

    /// What is still in the way, if anything.
    enum Readiness: Equatable { case checking, ready, macTooOld, unavailable, needsDownload, downloading, microphoneNotAsked, microphoneDenied }

    struct Language: Identifiable, Hashable {
        let id: String
        let name: String
    }

    @Published private(set) var phase = Phase.idle
    /// What has been understood so far.
    @Published private(set) var heard = ""
    @Published private(set) var level: Float = 0
    @Published private(set) var isOn: Bool
    @Published private(set) var readiness = Readiness.checking
    @Published private(set) var problem: String?
    @Published private(set) var languages: [Language] = []
    @Published private(set) var language: String
    @Published private(set) var fixes: [WordFix] = []

    /// The popup has to come up or go.
    var redrawn: () -> Void = {}
    var paste: (String) -> Void = { _ in }
    /// Nothing was said, so no paste will come.
    var forgetPaste: () -> Void = {}
    /// The talk key went down: a chance to look at the clipboard before the words are there.
    var began: () -> Void = {}

    private let demo: Bool
    private let makeSource: () -> SoundSource
    /// The dictation the key is held for, and the ones whose words are still being worked out.
    private var current: AnyObject?
    /// The key is held, but all it did was show what is in the way.
    private var turnedAway = false
    private var finishing: Task<Void, Never>?
    private var ending: Task<Void, Never>?
    private var messageTask: Task<Void, Never>?
    private var pastedAt: (time: Date, app: String?)?
    /// If the key's release never arrives, the microphone doesn't stay on.
    static let longest = 600.0

    init(source: @escaping () -> SoundSource = { Microphone() }, on: Bool? = nil, language: String? = nil, fixes: [WordFix]? = nil, demo: Bool = false) {
        self.demo = demo
        makeSource = source
        let defaults = UserDefaults.standard
        isOn = on ?? defaults.bool(forKey: "dictation")
        self.language = language ?? defaults.string(forKey: "dictationLanguage") ?? ""
        if let fixes {
            self.fixes = fixes
        } else if let saved = defaults.data(forKey: "dictationFixes"), let list = try? JSONDecoder().decode([WordFix].self, from: saved) {
            self.fixes = list
        }
        if demo {
            readiness = .ready
            languages = [Language(id: "en-GB", name: "English (United Kingdom)")]
            self.language = "en-GB"
        } else if isOn {
            check()
        }
    }

    private var isWorking: Bool { isOn && readiness == .ready }
    /// Whether the keyboard should leave the talk key to this app. Also when something you can put
    /// right is still in the way: the popup then says what, where the Mac's own dictation would start
    /// and, in Alacritty, lose every word.
    var takesKey: Bool { isWorking || obstacle != nil }
    var isVisible: Bool { phase != .idle }

    // MARK: Getting ready

    /// What you can put right before this works, for the popup.
    private var obstacle: String? {
        guard isOn else { return nil }
        return switch readiness {
        case .needsDownload: "macOS doesn't have this language yet. Open Keyboard Companion's Settings to download it."
        case .downloading: "macOS is still downloading the language."
        case .microphoneNotAsked: "macOS has to allow the microphone. Open Keyboard Companion's Settings to allow it."
        case .microphoneDenied: "The microphone is off for this app. Open Keyboard Companion's Settings to switch it on."
        case .checking, .ready, .macTooOld, .unavailable: nil
        }
    }

    func setOn(_ on: Bool) {
        isOn = on
        guard !demo else { return }
        UserDefaults.standard.set(on, forKey: "dictation")
        if on { check(ask: true) }
    }

    func choose(language id: String) {
        guard id != language else { return }
        language = id
        guard !demo else { return }
        UserDefaults.standard.set(id, forKey: "dictationLanguage")
        check()
    }

    /// Looks whether everything is there: macOS 26, the language, the microphone. `ask`: macOS may
    /// put up its question about the microphone.
    func check(ask: Bool = false) {
        guard !demo else { return }
        guard #available(macOS 26, *), SpeechTranscriber.isAvailable else { return readiness = .macTooOld }
        Task { await look(ask: ask) }
    }

    @available(macOS 26, *)
    private func look(ask: Bool) async {
        if languages.isEmpty {
            let all = await SpeechTranscriber.supportedLocales
            languages = all.map { locale in
                let id = locale.identifier(.bcp47)
                return Language(id: id, name: Locale.current.localizedString(forIdentifier: id) ?? id)
            }.sorted { $0.name < $1.name }
        }
        if !languages.contains(where: { $0.id == language }) {
            let mine = await SpeechTranscriber.supportedLocale(equivalentTo: .current)?.identifier(.bcp47)
            language = mine ?? "en-US"
        }
        switch await AssetInventory.status(forModules: [Listener.engine(for: Locale(identifier: language))]) {
        case .installed: break
        case .downloading: return readiness = .downloading
        case .supported: return readiness = .needsDownload
        default: return readiness = .unavailable
        }
        if ask, Self.microphone == .notDetermined { _ = await AVCaptureDevice.requestAccess(for: .audio) }
        switch Self.microphone {
        case .authorized: readiness = .ready
        case .notDetermined: readiness = .microphoneNotAsked
        default: readiness = .microphoneDenied
        }
    }

    private static var microphone: AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .audio) }

    static func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Microphone") { NSWorkspace.shared.open(url) }
    }

    /// Has macOS fetch the language, once, from Apple.
    func download() {
        guard #available(macOS 26, *), readiness == .needsDownload else { return }
        readiness = .downloading
        problem = nil
        Task {
            do {
                try await AssetInventory.assetInstallationRequest(supporting: [Listener.engine(for: Locale(identifier: language))])?.downloadAndInstall()
            } catch {
                problem = "The download didn't finish: \(error.localizedDescription)"
            }
            await look(ask: true)
        }
    }

    // MARK: Words it gets wrong

    func add(_ fix: WordFix) {
        fixes.removeAll { $0.id == fix.id }
        fixes.append(fix)
        saveFixes()
    }

    func remove(_ fix: WordFix) {
        fixes.removeAll { $0.id == fix.id }
        saveFixes()
    }

    private func saveFixes() {
        guard !demo, let data = try? JSONEncoder().encode(fixes) else { return }
        UserDefaults.standard.set(data, forKey: "dictationFixes")
    }

    // MARK: Talking

    /// The talk key is held, or let go of.
    func talk(_ on: Bool) {
        guard #available(macOS 26, *) else { return }
        if on { begin() } else { end() }
    }

    @available(macOS 26, *)
    private func begin() {
        guard current == nil else { return }
        if let obstacle {
            turnedAway = true
            show(obstacle, for: 5)
            return check()  // it may have been put right since
        }
        guard isWorking else { return }
        messageTask?.cancel()
        heard = ""
        level = 0
        phase = .starting
        redrawn()
        let id = UUID()
        let listener = Listener(locale: Locale(identifier: language), source: makeSource(), changed: { [weak self] text in
            Task { @MainActor in self?.understood(text, by: id) }
        }, level: { [weak self] level in
            Task { @MainActor in self?.sounded(level, to: id) }
        })
        let run = Run(id: id, listener: listener)
        // The microphone may take a moment to start, so not on the app's own thread.
        run.starting = Task.detached(priority: .userInitiated) { try listener.start() }
        current = run
        began()  // after the microphone: reading a large clipboard may take a while
        ending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.longest))
            if !Task.isCancelled { self?.end() }
        }
    }

    @available(macOS 26, *)
    private final class Run {
        let id: UUID
        let listener: Listener
        var starting: Task<Void, Error>?
        init(id: UUID, listener: Listener) { self.id = id; self.listener = listener }
    }

    private func sounded(_ level: Float, to id: UUID) {
        guard #available(macOS 26, *), (current as? Run)?.id == id else { return }
        if phase == .starting { phase = .listening }
        self.level = level
    }

    private func understood(_ text: String, by id: UUID) {
        guard #available(macOS 26, *), (current as? Run)?.id == id || current == nil else { return }
        heard = text
    }

    @available(macOS 26, *)
    private func end() {
        if turnedAway {
            turnedAway = false
            return forgetPaste()
        }
        guard let run = current as? Run else { return }
        ending?.cancel()
        current = nil
        level = 0
        phase = .finishing
        let before = finishing
        finishing = Task { [weak self] in
            var said = "", trouble: String?
            do {
                try await run.starting?.value
                said = try await run.listener.finish()
            } catch {
                trouble = error.localizedDescription
            }
            await before?.value  // in the order they were said
            self?.finished(said, trouble: trouble)
        }
    }

    private func finished(_ said: String, trouble: String?) {
        let text = Dictated.text(said, fixes: fixes, follows: follows)
        if text.isEmpty {
            forgetPaste()
        } else {
            paste(text)
            pastedAt = (Date(), Self.frontApp)
        }
        guard current == nil else { return }  // you are already talking again: the popup is for that
        if text.isEmpty {
            show(trouble ?? "Didn't hear any words", for: trouble == nil ? 1.5 : 4)
        } else {
            phase = .idle
            redrawn()
        }
    }

    private func show(_ message: String, for seconds: Double) {
        phase = .message(message)
        redrawn()
        messageTask?.cancel()
        messageTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.phase = .idle
            self?.redrawn()
        }
    }

    private static var frontApp: String? { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }

    /// Whether this goes on where the last dictation ended: the same app, and nothing typed or
    /// clicked since. Then a space goes in between.
    private var follows: Bool {
        guard let pastedAt, pastedAt.app == Self.frontApp else { return false }
        let since = Date().timeIntervalSince(pastedAt.time)
        // The keyboard's own Cmd + V comes just after the words were handed over.
        return since < 300 && Self.secondsSinceTyping() > since - 0.6
    }

    /// Only the time of the last key or click is read, never which.
    private static func secondsSinceTyping() -> Double {
        [CGEventType.keyDown, .leftMouseDown].map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? .infinity
    }

    // MARK: Pictures and tests

    func pretend(_ phase: Phase, heard: String = "", level: Float = 0, readiness: Readiness = .ready, on: Bool = true) {
        guard demo else { return }
        self.phase = phase
        self.heard = heard
        self.level = level
        self.readiness = readiness
        isOn = on
    }
}

/// Shown while the talk key is held, so you know when to speak and what was understood. Always the
/// same size: the words come and go inside it.
struct TalkOverlay: View {
    @ObservedObject var dictation: DictationModel

    var body: some View {
        HStack(spacing: 16) {
            ZStack {
                Circle().fill(listening ? Color.red : Color.white.opacity(0.14))
                Circle().strokeBorder(Color.red.opacity(0.45), lineWidth: 4).scaleEffect(1 + CGFloat(dictation.level) * 0.35).opacity(listening ? 1 : 0)
                Image(systemName: "mic.fill").font(.system(size: 19, weight: .semibold))
            }
            .frame(width: 44, height: 44)
            .animation(.linear(duration: 0.1), value: dictation.level)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                // The last two lines: earlier ones move up and out, so no word changes place in its line.
                Text(words).font(.system(size: 16)).lineSpacing(1).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .topLeading).fixedSize(horizontal: false, vertical: true)
                    .frame(height: 40, alignment: .bottomLeading).clipped()
            }
        }
        .padding(.horizontal, 20)
        .frame(width: 560, height: 96)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(white: 0.09).opacity(0.95)))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
        .environment(\.colorScheme, .dark)
    }

    private var listening: Bool { dictation.phase == .listening }

    private var title: String {
        switch dictation.phase {
        case .starting: "One moment"
        case .listening: "Listening · let go to paste"
        case .finishing: "Pasting"
        case .message, .idle: "Dictation"
        }
    }

    private var words: String {
        if case let .message(text) = dictation.phase { return text }
        return dictation.heard.trimmingCharacters(in: .whitespaces)
    }
}

/// The settings for it.
struct DictationCard: View {
    @ObservedObject var dictation: DictationModel
    /// Whether the connected keyboard's firmware tells the app about the talk key; nil without one.
    let keyboardKnows: Bool?
    /// Whether the app may read the clipboard, to put back what was on it.
    let restoresClipboard: Bool
    @State private var heard = ""
    @State private var write = ""

    var body: some View {
        Card(title: "Dictation", info: "Hold the right outer thumb, talk and let go. This Mac turns it into words and the keyboard pastes them, so it works in windows that ignore the Mac's own dictation, such as Alacritty. Neither the sound nor the words are saved or sent anywhere.\(restoresClipboard ? " What was on the clipboard comes back afterwards." : "")") {
            SettingRow("Dictate into any window", "Off: the key starts the Mac's own dictation",
                       isOn: Binding(get: { dictation.isOn }, set: { dictation.setOn($0) }))
            if dictation.isOn {
                hint
                Divider().opacity(0.6)
                HStack {
                    Text("Language").foregroundStyle(.secondary)
                    Spacer()
                    Picker("Language", selection: Binding(get: { dictation.language }, set: { dictation.choose(language: $0) })) {
                        ForEach(dictation.languages) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden().fixedSize()
                }
                .font(.callout)
                Divider().opacity(0.6)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Words it gets wrong").font(.callout).foregroundStyle(.secondary)
                    ForEach(dictation.fixes) { fix in
                        HStack(spacing: 8) {
                            Text(fix.heard).foregroundStyle(.secondary)
                            Image(systemName: "arrow.right").font(.caption).foregroundStyle(.tertiary)
                            Text(fix.write)
                            Spacer()
                            Button("Remove") { dictation.remove(fix) }.controlSize(.small)
                        }
                        .font(.callout)
                    }
                    HStack(spacing: 8) {
                        TextField("It writes", text: $heard, prompt: Text("cube control"))
                        Image(systemName: "arrow.right").font(.caption).foregroundStyle(.tertiary)
                        TextField("You want", text: $write, prompt: Text("kubectl"))
                        Button("Add", action: add).disabled(WordFix(heard: heard, write: write) == nil)
                    }
                    .textFieldStyle(.roundedBorder).font(.callout).onSubmit(add)
                }
            }
        }
        .onAppear { if dictation.isOn { dictation.check() } }
    }

    private func add() {
        guard let fix = WordFix(heard: heard, write: write) else { return }
        dictation.add(fix)
        heard = ""
        write = ""
    }

    @ViewBuilder private var hint: some View {
        switch dictation.readiness {
        case .checking: EmptyView()
        case .ready: if keyboardKnows == false { note("Update the keyboard on the Firmware page first. Until then its key starts the Mac's own dictation.") }
        case .macTooOld: note("This needs macOS 26 or later.")
        case .unavailable: note("The Mac can't do this language.")
        case .needsDownload: note("macOS doesn't have this language yet.", button: "Download") { dictation.download() }
        case .downloading: note("Downloading the language…")
        case .microphoneNotAsked: note("macOS has to allow the microphone.", button: "Allow…") { dictation.check(ask: true) }
        case .microphoneDenied: note("The microphone is off for this app.", button: "Open System Settings") { DictationModel.openPrivacySettings() }
        }
        if let problem = dictation.problem { note(problem) }
    }

    private func note(_ text: String, button: String? = nil, action: @escaping () -> Void = {}) -> some View {
        HStack {
            Text(text).font(.callout).foregroundStyle(Theme.warning).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let button { Button(button, action: action).controlSize(.small) }
        }
    }
}
