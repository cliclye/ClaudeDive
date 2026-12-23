import AppKit
import AVFoundation
import ClaudeDiveCore
import CoreMedia
import Speech

/// Listens and turns speech into requests, entirely on this Mac.
@MainActor final class Voice: NSObject, AVSpeechSynthesizerDelegate {
    var onPartial: ((String) -> Void)?
    var onRequest: ((String) -> Void)?
    var onLevel: ((Float) -> Void)?
    var onProblem: ((String) -> Void)?
    var onNotice: ((String) -> Void)?
    /// BCP 47 code, or empty to follow the Mac's language.
    var language = ""
    private(set) var isOn = false

    private let engine = AVAudioEngine()
    private var analyzer: SpeechAnalyzer?
    private var feed: Feed?
    private var reader: Task<Void, Never>?, clock: Task<Void, Never>?
    private var settled = "", loose = ""
    private var changedAt = Date()
    private var gate = SpeechGate()
    private var committing = false
    private let speaker = AVSpeechSynthesizer()

    override init() { super.init(); speaker.delegate = self }

    /// Converts microphone audio to what the recogniser wants. Lives on the audio thread.
    final class Feed: @unchecked Sendable {
        private let out: AsyncStream<AnalyzerInput>.Continuation
        private let target: AVAudioFormat
        private var converter: AVAudioConverter?
        private let lock = NSLock()
        private var muted = false
        init(_ out: AsyncStream<AnalyzerInput>.Continuation, _ target: AVAudioFormat) { self.out = out; self.target = target }
        func mute(_ m: Bool) { lock.withLock { muted = m } }
        func end() { out.finish() }

        func push(_ b: AVAudioPCMBuffer) -> Float {
            if lock.withLock({ muted }) { return 0 }
            if converter == nil || converter!.inputFormat != b.format {
                converter = AVAudioConverter(from: b.format, to: target)
                converter?.primeMethod = .none
            }
            guard let converter,
                  let o = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(Double(b.frameLength) * target.sampleRate / b.format.sampleRate) + 32) else { return 0 }
            var given = false
            converter.convert(to: o, error: nil) { _, status in
                if given { status.pointee = .noDataNow; return nil }
                given = true
                status.pointee = .haveData
                return b
            }
            if o.frameLength > 0 { out.yield(AnalyzerInput(buffer: o)) }
            guard let d = b.floatChannelData?[0], b.frameLength > 0 else { return 0 }
            var sum: Float = 0
            for i in 0..<Int(b.frameLength) { sum += d[i] * d[i] }
            return sqrt(sum / Float(b.frameLength))
        }
    }

    static func languages() async -> [Locale] {
        await DictationTranscriber.supportedLocales.sorted { $0.identifier < $1.identifier }
    }

    func start() async {
        guard !isOn else { return }
        guard await AVCaptureDevice.requestAccess(for: .audio) else { onProblem?("Microphone access is off. You can still type."); return }
        guard await prepare() else { return }
        let input = engine.inputNode, format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, let feed else { onProblem?("No microphone found."); await shut(); return }
        input.removeTap(onBus: 0)
        Self.tap(input, format, feed) { [weak self] v in DispatchQueue.main.async { MainActor.assumeIsolated { self?.hear(v) } } }
        do { engine.prepare(); try engine.start() } catch { onProblem?("Couldn't start the microphone."); await shut(); return }
        isOn = true
    }

    /// Everything except the microphone, so recorded clips can be tested the same way.
    func prepare() async -> Bool {
        let want = Locale(identifier: language.isEmpty ? Locale.preferredLanguages.first ?? "en-US" : language)
        guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: want) else {
            onProblem?("Speech isn't available in that language. Pick another in Settings."); return false
        }
        let t = DictationTranscriber(locale: locale, contentHints: [.shortForm], transcriptionOptions: [.punctuation],
                                     reportingOptions: [.volatileResults, .frequentFinalization], attributeOptions: [])
        do {
            _ = try await AssetInventory.reserve(locale: locale)
            if let need = try await AssetInventory.assetInstallationRequest(supporting: [t]) {
                onNotice?("Getting Apple's speech model for this language…")
                try await need.downloadAndInstall()
                onNotice?("")
            }
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [t]) else { throw DiveError("no format") }
            let a = SpeechAnalyzer(modules: [t], options: .init(priority: .userInitiated, modelRetention: .processLifetime))
            let c = AnalysisContext()
            c.contextualStrings = [.general: Self.vocabulary()]
            try await a.setContext(c)
            try await a.prepareToAnalyze(in: format)
            let (stream, cont) = AsyncStream.makeStream(of: AnalyzerInput.self)
            feed = Feed(cont, format)
            analyzer = a
            settled = ""; loose = ""; gate = SpeechGate(); committing = false
            reader = Task { [weak self] in
                do {
                    for try await r in t.results { self?.got(String(r.text.characters), r.isFinal) }
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.onProblem?("Listening stopped. Press the microphone to start again.")
                    self?.stop()
                }
            }
            try await a.start(inputSequence: stream)
            clock = Task { [weak self] in
                while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)); await self?.tick() }
            }
            return true
        } catch {
            onNotice?("")
            onProblem?("Couldn't start speech recognition. \(error.localizedDescription)")
            await shut()
            return false
        }
    }

    /// Names worth recognising: your apps, plus words people say to a computer.
    static func vocabulary() -> [String] {
        let dirs = ["/Applications", "/System/Applications", NSHomeDirectory() + "/Applications"]
        let apps = dirs.flatMap { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }
            .filter { $0.hasSuffix(".app") }.map { String($0.dropLast(4)) }
        let front = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.localizedName)
        return Array(Set(apps + front + ["ClaudeDive", "Claude", "baseplate", "dark mode", "tab", "scroll down", "System Settings"])).prefix(100).map { $0 }
    }

    func stop() {
        isOn = false
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        onPartial?(""); onLevel?(0)
        Task { await shut() }
    }
    func shut() async {
        clock?.cancel(); reader?.cancel(); feed?.end()
        let a = analyzer
        analyzer = nil; feed = nil; settled = ""; loose = ""
        await a?.cancelAndFinishNow()
    }

    nonisolated private static func tap(_ n: AVAudioInputNode, _ f: AVAudioFormat, _ feed: Feed, _ level: @escaping @Sendable (Float) -> Void) {
        n.installTap(onBus: 0, bufferSize: 1024, format: f) { b, _ in level(feed.push(b)) }
    }
    func pushForTest(_ b: AVAudioPCMBuffer) { hear(feed?.push(b) ?? 0) }

    private func hear(_ rms: Float) {
        gate.feed(rms: rms, at: ProcessInfo.processInfo.systemUptime)
        onLevel?(min(1, rms * 9))
    }

    private func got(_ text: String, _ final: Bool) {
        let before = heard
        if final { settled += text; loose = "" } else { loose = text }
        if Turn.plain(heard) != Turn.plain(before) { changedAt = Date() }
        if !committing { onPartial?(heard) }
    }
    private var heard: String { (settled + loose).trimmingCharacters(in: .whitespacesAndNewlines) }

    private func tick() async {
        guard !committing, !heard.isEmpty, let analyzer else { return }
        let quiet = ProcessInfo.processInfo.systemUptime - gate.lastLoud, steady = Date().timeIntervalSince(changedAt)
        let need = Turn.pause(after: heard)
        // Both the room and the words have gone quiet. In a loud room the words alone decide, after longer.
        guard (quiet >= need && steady >= min(need, 0.3)) || steady >= need + 1 else { return }
        committing = true
        // Ask for the recogniser's best version before sending.
        try? await analyzer.finalize(through: nil)
        try? await Task.sleep(for: .milliseconds(20))
        let t = heard
        settled = ""; loose = ""
        committing = false
        onPartial?("")
        if Turn.isWorthSending(t) { onRequest?(t) }
    }

    // MARK: Speaking

    func say(_ text: String) {
        // Deaf meanwhile, or it would hear itself.
        feed?.mute(true)
        speaker.speak(AVSpeechUtterance(string: text))
    }
    func hush() { speaker.stopSpeaking(at: .immediate) }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { resume() }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) { resume() }
    nonisolated private func resume() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { MainActor.assumeIsolated { self.feed?.mute(false) } }
    }
}
