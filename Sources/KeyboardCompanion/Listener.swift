import AVFoundation
import Speech

/// Where the sound comes from: the microphone or, in the tests, a file.
protocol SoundSource: AnyObject, Sendable {
    /// Hands over each piece of sound as it comes, on a thread of its own.
    func start(_ heard: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws
    func stop()
}

struct DictationProblem: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// The Mac's current microphone. A new one is made for each dictation, so it is always the one
/// chosen in System Settings at that moment.
final class Microphone: SoundSource, @unchecked Sendable {
    private let engine = AVAudioEngine()

    func start(_ heard: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        // Without a microphone these are 0, and installTap would end the app.
        guard format.sampleRate > 0, format.channelCount > 0 else { throw DictationProblem("No microphone found") }
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in heard(buffer) }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw DictationProblem("The microphone didn't start")
        }
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }
}

/// One dictation, from the talk key going down to the words. Apple's speech engine does the work
/// on this Mac: neither the sound nor the words are sent anywhere, or saved.
@available(macOS 26, *)
final class Listener: @unchecked Sendable {
    /// The last word often ends just as the key comes up.
    static let tail = 0.25
    /// The engine normally needs a fifth of a second. If it hangs, what it had so far is used.
    static let patience = 8.0

    private let source: SoundSource
    /// Two at once: a careful one, whose words are pasted, and a quick one for the popup. The careful
    /// one only reports every four seconds or so; the quick one mishears more. Each has an analyzer of
    /// its own, or both would be quick.
    private let careful: SpeechTranscriber
    private let quick: SpeechTranscriber
    private let analyzer: SpeechAnalyzer
    private let glancer: SpeechAnalyzer
    private let sound = AsyncStream<AVAudioPCMBuffer>.makeStream()
    /// Ends with whether there was any sound.
    private var feeding: Task<Bool, Error>?
    private var reading: Task<Void, Error>?
    private var showing: Task<Void, Error>?
    private let words = Words()
    private let changed: @Sendable (String) -> Void
    private let level: @Sendable (Float) -> Void

    /// What was understood: sentences that are settled, and the one still being worked out.
    private actor Words {
        private var settled = "", open = ""
        var all: String { settled + open }
        func take(_ text: String, final: Bool) -> String {
            if final { settled += text; open = "" } else { open = text }
            return all
        }
    }

    init(locale: Locale, source: SoundSource, changed: @escaping @Sendable (String) -> Void, level: @escaping @Sendable (Float) -> Void) {
        self.source = source
        self.changed = changed
        self.level = level
        careful = Self.engine(for: locale)
        quick = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
        // The models stay in memory: loading them again would make every dictation wait.
        analyzer = SpeechAnalyzer(modules: [careful], options: .init(priority: .userInitiated, modelRetention: .processLifetime))
        glancer = SpeechAnalyzer(modules: [quick], options: .init(priority: .utility, modelRetention: .processLifetime))
    }

    static func engine(for locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults], attributeOptions: [])
    }

    /// Returns once the sound is coming in. It is kept from the first moment, so what is said while
    /// the engine is still getting ready isn't lost.
    func start() throws {
        let sound = sound.continuation, level = level
        try source.start { buffer in
            level(Self.loudness(of: buffer))
            if let copy = Self.copy(buffer) { sound.yield(copy) }
        }
        reading = Task { [careful, words] in
            for try await result in careful.results { _ = await words.take(String(result.text.characters), final: result.isFinal) }
        }
        showing = Task { [quick, changed] in
            let live = Words()
            for try await result in quick.results { changed(await live.take(String(result.text.characters), final: result.isFinal)) }
        }
        feeding = Task { [careful, quick, analyzer, glancer, stream = self.sound.stream] in
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [careful, quick]) else {
                throw DictationProblem("The speech engine isn't available")
            }
            let input = AsyncStream<AnalyzerInput>.makeStream(), glance = AsyncStream<AnalyzerInput>.makeStream()
            try await analyzer.start(inputSequence: input.stream)
            try? await glancer.start(inputSequence: glance.stream)  // the popup can do without
            let converter = Converter(to: format)
            var fed = false
            for await buffer in stream {
                guard let ready = converter.convert(buffer) else { continue }
                fed = true
                input.continuation.yield(AnalyzerInput(buffer: ready))
                glance.continuation.yield(AnalyzerInput(buffer: ready))
            }
            input.continuation.finish()
            glance.continuation.finish()
            await glancer.cancelAndFinishNow()
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            return fed
        }
    }

    /// Stops listening and returns everything that was said.
    func finish() async throws -> String {
        try? await Task.sleep(for: .seconds(Self.tail))
        source.stop()
        sound.continuation.finish()
        let late = Task { [analyzer, reading] in
            try await Task.sleep(for: .seconds(Self.patience))
            await analyzer.cancelAndFinishNow()
            reading?.cancel()
        }
        defer { late.cancel() }
        do {
            // The microphone may not have got going yet. Without any sound the results never end.
            guard try await feeding?.value == true else {
                reading?.cancel()
                return ""
            }
            try await reading?.value
        } catch {
            let soFar = await words.all
            if soFar.isEmpty { throw error }
            return soFar
        }
        return await words.all
    }

    private static func loudness(of buffer: AVAudioPCMBuffer) -> Float {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for at in 0..<Int(buffer.frameLength) { sum += samples[at] * samples[at] }
        // From about -50 dB (a quiet room) to -10 dB (speaking up), as 0 to 1.
        let decibels = 10 * log10(max(sum / Float(buffer.frameLength), 1e-9))
        return min(max((decibels + 50) / 40, 0), 1)
    }

    /// The microphone may use its buffer again once it has been handed over.
    private static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: max(buffer.frameLength, 1)) else { return nil }
        copy.frameLength = buffer.frameLength
        let from = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList), to = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for (a, b) in zip(from, to) {
            if let source = a.mData, let target = b.mData { memcpy(target, source, Int(min(a.mDataByteSize, b.mDataByteSize))) }
        }
        return copy
    }

    /// Turns the microphone's kind of sound into the engine's.
    private final class Converter {
        private let target: AVAudioFormat
        private var converter: AVAudioConverter?

        init(to target: AVAudioFormat) { self.target = target }

        func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
            if buffer.format == target { return buffer }
            if converter?.inputFormat != buffer.format {
                converter = AVAudioConverter(from: buffer.format, to: target)
                converter?.primeMethod = .none  // no silence put in at the start
            }
            let frames = (Double(buffer.frameLength) * target.sampleRate / buffer.format.sampleRate).rounded(.up)
            guard let converter, let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(frames) + 16) else { return nil }
            var given = false
            var problem: NSError?
            converter.convert(to: out, error: &problem) { _, status in
                status.pointee = given ? .noDataNow : .haveData
                defer { given = true }
                return given ? nil : buffer
            }
            return problem == nil && out.frameLength > 0 ? out : nil
        }
    }
}
