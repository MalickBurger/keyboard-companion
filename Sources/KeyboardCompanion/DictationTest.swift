import AppKit
import AVFoundation
import CompanionCore
import Speech

/// Plays a sound file as if it were the microphone, at the speed of speaking.
private final class SpokenFile: SoundSource, @unchecked Sendable {
    private let file: URL?
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "spoken-file")

    /// nil: a microphone that hears nothing.
    init(_ file: URL?) { self.file = file }

    func start(_ heard: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        let audio = try file.map { try AVAudioFile(forReading: $0) }
        let format = audio?.processingFormat ?? AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
        let piece = AVAudioFrameCount(format.sampleRate / 10)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 0.1)
        timer.setEventHandler {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: piece) else { return }
            if let audio, audio.framePosition < audio.length { try? audio.read(into: buffer, frameCount: piece) }
            if buffer.frameLength == 0 {
                buffer.frameLength = piece
                for channel in 0..<Int(format.channelCount) { memset(buffer.floatChannelData![channel], 0, Int(piece) * MemoryLayout<Float>.size) }
            }
            heard(buffer)
        }
        self.timer = timer
        timer.resume()
    }

    func stop() { queue.sync { timer?.cancel() } }
}

private final class NoMicrophone: SoundSource, @unchecked Sendable {
    func start(_ heard: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws { throw DictationProblem("No microphone found") }
    func stop() {}
}

/// Has started, but no sound has come in yet, as with a headset that takes a moment. Notes when it started.
private final class SlowMicrophone: SoundSource, @unchecked Sendable {
    private(set) var started: Date?
    func start(_ heard: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws { started = Date() }
    func stop() {}
}

/// Another app's clipboard contents that take a second to hand over.
private final class SlowContents: NSObject, NSPasteboardItemDataProvider {
    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        Thread.sleep(forTimeInterval: 1)
        item.setData(Data([1]), forType: type)
    }
}

/// Plays dictation through, from the talk key to the paste: the Mac's own voice speaks into a file,
/// which takes the place of the microphone, and the clipboard is one of its own.
@MainActor
enum DictationTest {
    static func run() {
        guard #available(macOS 26, *), SpeechTranscriber.isAvailable else { return print("dictation test: skipped, this needs macOS 26") }
        var failed = 0
        func check(_ ok: Bool, _ what: String, _ got: String = "") {
            print("  \(ok ? "PASS" : "FAIL")  \(what)\(ok || got.isEmpty ? "" : ", got: \(got)")")
            if !ok { failed += 1 }
        }
        func spin(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        func wait(_ seconds: Double, until done: () -> Bool) {
            let end = Date().addingTimeInterval(seconds)
            while !done(), Date() < end { spin(0.02) }
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dictation-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func spoken(_ words: String) -> URL {
            let file = folder.appendingPathComponent("\(UUID().uuidString).aiff")
            let say = Process()
            say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            say.arguments = ["-v", "Samantha", "-o", file.path, words]
            try? say.run()
            say.waitUntilExit()
            return file
        }
        func length(_ file: URL) -> Double { (try? AVAudioFile(forReading: file)).map { Double($0.length) / $0.processingFormat.sampleRate } ?? 0 }

        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let clipboard = ClipboardModel(pasteboard: board, on: true)
        var pasted: [String] = [], accepts = true, forgotten = 0, shown = 0
        clipboard.pressPaste = {
            pasted.append(board.string(forType: .string) ?? "-")
            if !accepts { clipboard.refused = true }
        }
        var source: SoundSource = NoMicrophone()
        let dictation = DictationModel(source: { source }, on: true, language: "en-US", fixes: [WordFix(heard: "get push", write: "git push")!], demo: true)
        dictation.paste = { clipboard.pasteDictated($0) }
        dictation.began = { clipboard.rememberBefore() }
        dictation.forgetPaste = { forgotten += 1 }
        dictation.redrawn = { shown += 1 }
        func copy(_ text: String, mark: String? = nil) {
            board.clearContents()
            let item = NSPasteboardItem()
            item.setString(text, forType: .string)
            item.setData(Data("only this app knows".utf8), forType: NSPasteboard.PasteboardType("com.example.own"))
            if let mark { item.setData(Data(), forType: NSPasteboard.PasteboardType(mark)) }
            board.writeObjects([item])
            clipboard.look()
        }
        /// Holds the talk key for as long as the file speaks. Returns how long the words then took.
        @discardableResult func say(_ file: URL, holding extra: Double = 0.1) -> Double {
            let count = pasted.count
            source = SpokenFile(file)
            dictation.talk(true)
            spin(length(file) + extra)
            dictation.talk(false)
            let start = Date()
            wait(10) { pasted.count > count }
            return Date().timeIntervalSince(start)
        }

        copy("copied before")
        let first = spoken("Run get push now, then check the logs on the other machine.")
        dictation.talk(false)
        check(dictation.phase == .idle, "letting go without having talked does nothing")
        var heardEarly = false
        source = SpokenFile(first)
        dictation.talk(true)
        check(dictation.phase == .starting && shown == 1, "the popup is there at once")
        wait(length(first)) { !dictation.heard.isEmpty }
        heardEarly = !dictation.heard.isEmpty
        check(dictation.phase == .listening && heardEarly, "and shows the words while you talk", "\(dictation.phase), \(dictation.heard)")
        check(pasted.isEmpty, "nothing is pasted yet")
        dictation.talk(false)
        wait(10) { !pasted.isEmpty }
        spin(1)
        pasted = []
        let took = say(first)
        check(pasted.first?.lowercased().contains("git push now") == true && pasted.first?.lowercased().contains("other machine") == true, "the words are pasted, first to last, with the correction", pasted.first ?? "nothing")
        print(String(format: "        %.2f s after letting go: %@", took, pasted.first ?? "nothing"))
        check(took < 2.5, "soon after letting go")
        check(dictation.phase == .idle, "and the popup goes")
        spin(0.9)
        check(board.string(forType: .string) == "copied before" && board.data(forType: NSPasteboard.PasteboardType("com.example.own")) != nil, "the clipboard is as it was, whole")
        check(clipboard.history.recent.compactMap(\.text) == ["copied before"], "what was said is not kept as a copy")

        // One straight after the other.
        pasted = []
        let one = spoken("The first sentence is about the kitchen."), two = spoken("The second sentence is about the garden.")
        source = SpokenFile(one)
        dictation.talk(true)
        spin(length(one))
        dictation.talk(false)
        source = SpokenFile(two)
        dictation.talk(true)
        check(dictation.phase == .starting, "the key can be held again at once")
        spin(length(two))
        dictation.talk(false)
        wait(10) { pasted.count == 2 }
        check(pasted.count == 2 && pasted[0].contains("kitchen") && pasted[1].contains("garden"), "both are pasted, in order", "\(pasted)")
        spin(0.9)
        check(board.string(forType: .string) == "copied before", "and the clipboard still comes back")
        say(one)
        say(two)  // the key goes down while the first words are still there to be read
        spin(0.9)
        check(board.string(forType: .string) == "copied before", "also when you go on the moment the words land", board.string(forType: .string) ?? "nothing")

        pasted = []
        source = SpokenFile(nil)
        dictation.talk(true)
        spin(0.6)
        dictation.talk(false)
        wait(10) { forgotten > 0 }
        check(pasted.isEmpty && forgotten == 1, "silence pastes nothing, and the keyboard is told")
        check(dictation.phase == .message("Didn't hear any words"), "and the popup says so")
        source = NoMicrophone()
        dictation.talk(true)
        dictation.talk(false)
        wait(5) { forgotten > 1 }
        check(dictation.phase == .message("No microphone found") && forgotten == 2, "without a microphone the popup says so")
        wait(6) { dictation.phase == .idle }
        check(dictation.phase == .idle, "and goes by itself")

        let slow = SlowMicrophone(), contents = SlowContents(), item = NSPasteboardItem()
        item.setString("cells", forType: .string)
        item.setDataProvider(contents, forTypes: [NSPasteboard.PasteboardType("com.example.slow")])
        board.clearContents()
        board.writeObjects([item])
        source = slow
        let pressed = Date()
        dictation.talk(true)
        wait(3) { slow.started != nil }
        dictation.talk(false)
        check(slow.started.map { $0.timeIntervalSince(pressed) < 0.5 } == true, "a slow clipboard doesn't hold up the microphone")
        wait(4) { forgotten > 2 }
        check(forgotten == 3 && dictation.phase == .message("Didn't hear any words"), "letting go before there was any sound ends it", "\(dictation.phase)")
        pasted = []
        say(two)
        check(pasted.first?.contains("garden") == true, "and what you say next is pasted", "\(pasted)")
        spin(0.9)

        copy("copied before")
        pasted = []
        dictation.paste = {
            board.clearContents()
            board.setString("copied just before the words", forType: .string)
            clipboard.pasteDictated($0)
        }
        say(two)
        dictation.paste = { clipboard.pasteDictated($0) }
        spin(0.9)
        check(board.string(forType: .string) == "copied just before the words" && clipboard.history.recent.first?.text == "copied just before the words", "a copy from just before the words is put back and kept", "\(clipboard.history.recent.prefix(2).map { $0.text ?? "?" })")

        copy("hunter2", mark: "org.nspasteboard.ConcealedType")
        say(two)
        spin(0.9)
        check(board.string(forType: .string)?.contains("garden") == true, "a password isn't put back on the clipboard")
        copy("copied since")
        accepts = false
        say(two)
        spin(0.9)
        check(board.string(forType: .string)?.contains("garden") == true, "if the keyboard didn't paste, the words stay on the clipboard")
        accepts = true
        copy("copied since")
        say(two, holding: 0)
        copy("copied meanwhile")
        spin(0.9)
        check(board.string(forType: .string) == "copied meanwhile", "something you copy meanwhile isn't overwritten")

        // On, but something is still in the way: the key must not start the Mac's own dictation without a word.
        for (readiness, word) in [(DictationModel.Readiness.microphoneDenied, "microphone"), (.microphoneNotAsked, "microphone"), (.needsDownload, "language"), (.downloading, "language")] {
            dictation.pretend(.idle, readiness: readiness)
            pasted = []
            let forgottenBefore = forgotten, shownBefore = shown
            let taken = dictation.takesKey
            dictation.talk(true)
            var text = ""
            if case let .message(said) = dictation.phase { text = said }
            check(taken && text.contains(word) && shown > shownBefore, "\(readiness): the app takes the key and says what is in the way", taken ? "\(dictation.phase)" : "not taken")
            check(forgotten == forgottenBefore, "\(readiness): the keyboard isn't told before the key comes up")
            dictation.talk(false)
            check(forgotten == forgottenBefore + 1 && pasted.isEmpty, "\(readiness): then it is, once, that no paste will come", "\(forgotten - forgottenBefore) times")
        }
        wait(6) { dictation.phase == .idle }
        check(dictation.phase == .idle, "and that goes by itself")
        for readiness in [DictationModel.Readiness.checking, .macTooOld, .unavailable] {
            dictation.pretend(.idle, readiness: readiness)
            check(!dictation.takesKey, "\(readiness): the key stays with the Mac's own dictation")
        }
        dictation.pretend(.idle, readiness: .microphoneDenied, on: false)
        check(!dictation.takesKey, "switched off: so it does then")
        dictation.pretend(.idle)
        pasted = []
        say(two)
        check(pasted.first?.contains("garden") == true, "once it is ready, what you say is pasted again", "\(pasted)")
        print(failed == 0 ? "dictation test: all passed" : "dictation test: \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
