//
//  WakeListener.swift
//  DevDash
//
//  Background listening for "Hey Jarvis". Apple's on-device speech only, two engines to choose from:
//  classic (SFSpeechRecognizer, takes "Jarvis" as a hint word; default) or new (SpeechAnalyzer with a speech detector). Nothing leaves the Mac and nothing heard is saved or logged,
//  except the words after the wake phrase, which are handed to the conversation.
//  Uses the system's current mic. With Bluetooth earbuds as input they are held in call mode while listening.
//  Paused while a conversation is open (that one has its own mic with echo cancellation).
//

import AVFoundation
import CoreAudio
import Speech
import SwiftUI
import Combine

@MainActor
final class WakeListener: ObservableObject {
    static let shared = WakeListener()

    enum Status: Equatable { case off, needsPermission, preparing, listening, failed(String) }

    @Published private(set) var status: Status = .off {
        didSet { if status != oldValue { JarvisLog.write("wake", "status \(oldValue) → \(status)") } }
    }
    @AppStorage("jarvis.wake.enabled") var enabled = false
    /// "classic" = SFSpeechRecognizer, which takes "Jarvis" as a hint word. "new" = SpeechAnalyzer.
    @AppStorage("jarvis.wake.engine") var engineChoice = "classic"

    /// The mic engine feeding whichever speech engine is in use.
    private var engine: AVAudioEngine?
    private var builtIn: BuiltInMic?
    /// Use the Mac's own mic when headphones or a headset are the system mic. On by default.
    @AppStorage("jarvis.mic.builtin") var preferBuiltIn = true

    /// The mic name for logs and messages.
    var micName: String { builtIn != nil ? "built-in mic (system mic: \(Self.defaultInputName()))" : Self.defaultInputName() }

    /// Starts the mic feeding `sink`: the built-in mic if preferred and the system mic is something else,
    /// otherwise an engine on the system mic.
    private func startMic(_ sink: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        if preferBuiltIn, BuiltInMic.defaultIsOther {
            let mic = BuiltInMic(onBuffer: Self.processor(sink))
            try mic.start()
            builtIn = mic
            return
        }
        let engine = AVAudioEngine()
        Self.installTap(on: engine, sink: sink)
        engine.prepare()
        try engine.start()
        guard engine.isRunning else {
            // Seen with Bluetooth earbud mics: start() returns but the engine never runs.
            engine.inputNode.removeTap(onBus: 0)
            throw NSError(domain: "Jarvis", code: 4, userInfo: [NSLocalizedDescriptionKey: "\(Self.defaultInputName()) would not start."])
        }
        self.engine = engine
    }
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    /// Starts that failed in a row (the mic can be busy for a moment after a conversation closes).
    private var failures = 0
    private var watchingInput = false
    private var watchdog: Task<Void, Never>?
    private var configObserver: (any NSObjectProtocol)?
    private var analyzer: SpeechAnalyzer?
    private var classic: ClassicWake?
    private var resultsTask: Task<Void, Never>?
    private var restartTask: Task<Void, Never>?
    private var paused = false
    private var generation = 0

    /// Restart the analyzer now and then so a long day of listening does not build up memory.
    private static let restartEvery: Duration = .seconds(300)

    // MARK: Control

    /// Call at launch and whenever the setting changes. Never asks for permission by itself at launch.
    func apply() {
        watchDefaultInput()
        guard enabled, !paused else { stopListening(); return }
        guard status != .listening, status != .preparing else { return }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
              SFSpeechRecognizer.authorizationStatus() == .authorized else {
            status = .needsPermission
            return
        }
        Task { await startListening() }
    }

    /// Asks for mic and speech access (from the settings button), then starts.
    func requestPermissionAndStart() {
        Task {
            _ = await Self.askMic()
            _ = await Self.askSpeech()
            status = .off
            apply()
        }
    }

    nonisolated static func askMic() async -> Bool {
        await withCheckedContinuation { c in AVCaptureDevice.requestAccess(for: .audio) { c.resume(returning: $0) } }
    }

    nonisolated static func askSpeech() async -> Bool {
        await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) } }
    }

    /// Runs on the audio thread: boosts quiet input, counts buffers, logs stats, then hands each buffer to `sink`.
    nonisolated static func installTap(on engine: AVAudioEngine, sink: @escaping @Sendable (AVAudioPCMBuffer) -> Void) {
        let process = processor(sink)
        engine.inputNode.installTap(onBus: 0, bufferSize: 4096, format: nil) { @Sendable buffer, _ in process(buffer) }
    }

    /// Gain, counting and stats for each mic buffer, then `sink`. Shared by the engine tap and the built-in mic.
    nonisolated static func processor(_ sink: @escaping @Sendable (AVAudioPCMBuffer) -> Void) -> @Sendable (AVAudioPCMBuffer) -> Void {
        final class Box: @unchecked Sendable {
            var buffers = 0; var peak: Float = 0; var since = Date(); var gain: Float = 1; var from: AVAudioFormat?
        }
        let box = Box()
        return { buffer in
            let src = buffer.format
            if box.from != src {
                box.from = src
                JarvisLog.write("wake", "mic delivers \(src.sampleRate) Hz \(src.channelCount) ch")
            }
            if let data = buffer.floatChannelData {
                // Quiet mics (peak ~0.05) transcribe badly. Boost toward a 0.35 peak, at most 10× (+20 dB), changing slowly.
                let n = Int(buffer.frameLength)
                var bufPeak: Float = 0
                for i in stride(from: 0, to: n, by: 4) { bufPeak = max(bufPeak, abs(data[0][i])) }
                box.peak = max(box.peak, bufPeak)
                if bufPeak > 0.002 {
                    let want = min(10, max(1, 0.35 / bufPeak))
                    box.gain = want < box.gain ? want : box.gain + (want - box.gain) * 0.05
                }
                if box.gain > 1.01 {
                    for c in 0..<Int(src.channelCount) {
                        for i in 0..<n { data[c][i] = max(-1, min(1, data[c][i] * box.gain)) }
                    }
                }
            }
            box.buffers += 1
            buffersSeen.add()
            if Date().timeIntervalSince(box.since) >= 10 {
                JarvisLog.write("wake", "audio: \(box.buffers) buffers in 10 s, peak \(String(format: "%.3f", box.peak)), gain \(String(format: "%.1f", box.gain))×")
                box.buffers = 0; box.peak = 0; box.since = Date()
            }
            sink(buffer)
        }
    }

    /// Sink for the new engine: convert to the analyzer's format and feed it.
    nonisolated static func analyzerSink(format: AVAudioFormat,
                                         into cont: AsyncStream<AnalyzerInput>.Continuation) -> @Sendable (AVAudioPCMBuffer) -> Void {
        final class Conv: @unchecked Sendable { var converter: AVAudioConverter?; var from: AVAudioFormat? }
        let conv = Conv()
        return { buffer in
            let src = buffer.format
            if conv.from != src {
                conv.converter = AVAudioConverter(from: src, to: format)
                if src.channelCount > 1 { conv.converter?.channelMap = [0] }
                conv.from = src
            }
            guard let converter = conv.converter else { return }
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * format.sampleRate / src.sampleRate) + 64
            guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
            var fed = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true
                status.pointee = .haveData
                return buffer
            }
            if let error { JarvisLog.write("wake", "convert failed: \(error.localizedDescription)") }
            if error == nil, out.frameLength > 0 { cont.yield(AnalyzerInput(buffer: out)) }
        }
    }

    func setEnabled(_ on: Bool) {
        enabled = on
        JarvisLog.write("wake", "enabled=\(on)")
        apply()
    }

    /// A conversation is opening: free the mic.
    func pause() {
        paused = true
        stopListening()
    }

    /// The conversation closed: listen again.
    func resume() {
        paused = false
        // Give the conversation's audio engine a moment to let go of the mic.
        Task { try? await Task.sleep(for: .milliseconds(600)); self.apply() }
    }

    // MARK: Listening

    private func startListening() async {
        status = .preparing
        generation += 1
        let gen = generation
        if engineChoice == "classic" { await startClassic(gen); return }
        let locale = Locale(identifier: "en-US")
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                            reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
        let detector = SpeechDetector(detectionOptions: .init(sensitivityLevel: .medium), reportResults: false)
        let modules: [any SpeechModule] = [detector, transcriber]

        do {
            // Apple's own speech model. Downloaded by macOS the first time, signed by Apple.
            if let request = try await AssetInventory.assetInstallationRequest(supporting: modules) {
                JarvisLog.write("wake", "downloading Apple speech model for \(locale.identifier)")
                try await request.downloadAndInstall()
                JarvisLog.write("wake", "Apple speech model installed")
            }
            guard gen == generation, enabled, !paused else { return }

            let context = AnalysisContext()
            context.contextualStrings[.general] = ["Jarvis", "Hey Jarvis"]
            let analyzer = SpeechAnalyzer(modules: modules,
                                          options: .init(priority: .utility, modelRetention: .whileInUse))
            try await analyzer.setContext(context)
            // DevDash's own engine on the system's current mic.
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules, considering: nil) else {
                throw NSError(domain: "Jarvis", code: 2, userInfo: [NSLocalizedDescriptionKey: "No speech audio format."])
            }
            try await analyzer.prepareToAnalyze(in: format)
            let (stream, cont) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(64))
            try startMic(Self.analyzerSink(format: format, into: cont))
            try await analyzer.start(inputSequence: stream)
            self.input = cont
            JarvisLog.write("wake", "mic: \(micName) → \(format.sampleRate) Hz")

            guard gen == generation, enabled, !paused else {
                await analyzer.cancelAndFinishNow()
                stopListening(quiet: true)
                return
            }
            self.analyzer = analyzer
            status = .listening

            resultsTask = Task { [weak self] in
                do {
                    for try await result in transcriber.results {
                        let text = String(result.text.characters)
                        if result.isFinal, !text.trimmingCharacters(in: .whitespaces).isEmpty {
                            JarvisLog.write("wake", "heard: \"\(text)\"")
                        }
                        guard let after = Self.wakeMatch(text) else { continue }
                        // Keep reading until the sentence is final (or 1.5 s) so "Hey Jarvis, open YouTube" is whole.
                        self?.heardWake(text: text, rest: after, final: result.isFinal)
                        if result.isFinal { return }
                    }
                } catch {
                    let e = error as NSError
                    JarvisLog.write("wake", "results ended: \(e.localizedDescription) [\(e.domain) \(e.code)] \(e.userInfo)")
                }
            }
            watchEngine(gen: gen)
        } catch {
            JarvisLog.write("wake", "start failed: \(error.localizedDescription)")
            stopListening()
            retryLater(error.localizedDescription)
        }
    }

    /// Classic engine: SFSpeechRecognizer on device, with "Jarvis" as a hint word.
    private func startClassic(_ gen: Int) async {
        guard let wake = ClassicWake(onText: { [weak self] text, final in
            Task { @MainActor in self?.classicText(text, final: final, gen: gen) }
        }) else {
            status = .failed("Apple's on-device speech is not available for English.")
            return
        }
        do {
            try startMic { wake.append($0) }
            guard gen == generation, enabled, !paused else { stopListening(quiet: true); return }
            self.classic = wake
            status = .listening
            JarvisLog.write("wake", "mic: \(micName), classic engine with hint \"Jarvis\"")
            watchEngine(gen: gen)
        } catch {
            JarvisLog.write("wake", "start failed: \(error.localizedDescription)")
            stopListening()
            retryLater(error.localizedDescription)
        }
    }

    private func classicText(_ text: String, final: Bool, gen: Int) {
        guard gen == generation, status == .listening else { return }
        if final, !text.trimmingCharacters(in: .whitespaces).isEmpty { JarvisLog.write("wake", "heard: \"\(text)\"") }
        guard let after = Self.wakeMatch(text) else { return }
        heardWake(text: text, rest: after, final: final)
    }

    /// The mic did not start or went quiet. Try again after 1 s three times (it is often still being released),
    /// then every 30 s, so the mic light does not flicker. Switching the mic in macOS retries at once.
    private func retryLater(_ why: String) {
        failures += 1
        let quick = failures <= 3
        if !quick { status = .failed("\(why) Trying again every 30 s, or pick another mic.") }
        JarvisLog.write("wake", "retry \(failures) in \(quick ? 1 : 30) s")
        let gen = generation
        Task {
            try? await Task.sleep(for: .seconds(quick ? 1 : 30))
            guard gen == self.generation else { return }   // something else restarted it already
            if case .failed = self.status { self.status = .off }
            self.apply()
        }
    }

    /// Restarts the listener when the Mac's input device changes (AirPods in or out, a mic picked in Control Centre).
    private func watchDefaultInput() {
        guard !watchingInput else { return }
        watchingInput = true
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main) { [weak self] _, _ in
            Task { @MainActor in
                guard let self, self.enabled, !self.paused else { return }
                JarvisLog.write("wake", "Mac input changed to \(Self.defaultInputName()), restarting")
                self.failures = 0
                self.stopListening(quiet: true)
                if case .failed = self.status { self.status = .off }
                self.apply()
            }
        }
    }

    /// Audio can stop at any time: the engine starts but nothing arrives, or macOS switches the mic (AirPods
    /// connect or leave) and the engine stops. Restart in both cases, and every 5 min to keep memory flat.
    private func watchEngine(gen: Int) {
        // Every 3 s: restart if no audio came in.
        watchdog = Task { [weak self] in
            var last = Self.buffersSeen.value
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard let self, gen == self.generation, self.status == .listening, !Task.isCancelled else { return }
                let now = Self.buffersSeen.value
                if now == last {
                    let name = self.micName
                    JarvisLog.write("wake", "no audio for 3 s (mic: \(name))")
                    self.stopListening(quiet: true)
                    self.retryLater("\(name) sends no sound.")
                    return
                }
                last = now
                self.failures = 0   // audio is flowing
            }
        }
        let startedAt = Date()
        if let engine { configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                                                queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, gen == self.generation, Date().timeIntervalSince(startedAt) > 2 else { return }
                JarvisLog.write("wake", "audio device changed (mic now: \(Self.defaultInputName())), restarting")
                self.stopListening(quiet: true)
                self.apply()
            }
        } }
        restartTask = Task { [weak self] in
            try? await Task.sleep(for: Self.restartEvery)
            guard let self, !Task.isCancelled, self.status == .listening else { return }
            self.stopListening(quiet: true)
            self.apply()
        }
    }

    private func stopListening(quiet: Bool = false) {
        generation += 1
        resultsTask?.cancel(); resultsTask = nil
        restartTask?.cancel(); restartTask = nil
        watchdog?.cancel(); watchdog = nil
        if let o = configObserver { NotificationCenter.default.removeObserver(o); configObserver = nil }
        wakeTimer?.cancel(); wakeTimer = nil
        pendingWake = nil
        if let engine { engine.inputNode.removeTap(onBus: 0); engine.stop() }
        engine = nil
        builtIn?.stop(); builtIn = nil
        input?.finish(); input = nil
        if let a = analyzer { Task { await a.cancelAndFinishNow() } }
        analyzer = nil
        classic?.stop(); classic = nil
        if !quiet { JarvisLog.write("wake", "stop") }
        if status != .needsPermission { status = .off }
    }

    private var pendingWake: (heard: String, rest: String)?
    private var wakeTimer: Task<Void, Never>?

    /// The wake phrase is in the latest text. Act on the final text, or after 1.5 s if it never becomes final.
    private func heardWake(text: String, rest: String, final: Bool) {
        let first = pendingWake == nil
        pendingWake = (text, rest)
        if final { fire(); return }
        if first {
            wakeTimer = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(1500))
                if !Task.isCancelled { self?.fire() }
            }
        }
    }

    private func fire() {
        wakeTimer?.cancel(); wakeTimer = nil
        guard let w = pendingWake else { return }
        pendingWake = nil
        woke(heard: w.heard, rest: w.rest)
    }

    /// Heard the wake phrase. Words said straight after it ("Hey Jarvis, what's on today?") go to the conversation.
    private func woke(heard: String, rest: String) {
        JarvisLog.write("wake", "wake phrase heard: \"\(heard)\"")
        let request = rest.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        stopListening()
        paused = true
        if request.split(separator: " ").count >= 2 {
            JarvisLog.write("wake", "request after wake phrase: \"\(request)\"")
            JarvisSession.shared.send(text: request)
        } else {
            JarvisSession.shared.start(greet: true)
        }
    }

    /// Counts audio buffers from any wake tap, to notice a mic that sends nothing.
    nonisolated static let buffersSeen = Counter()
    nonisolated final class Counter: @unchecked Sendable {
        private let lock = NSLock(); private var n = 0
        func add() { lock.withLock { n += 1 } }
        var value: Int { lock.withLock { n } }
    }

    /// Name of macOS's current input device, for the log.
    nonisolated static func defaultInputName() -> String {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr else { return "?" }
        var nameAddr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal,
                                                  mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var nsize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &nameAddr, 0, nil, &nsize, &name) == noErr, let n = name else { return "device \(id)" }
        return n.takeRetainedValue() as String
    }

    // MARK: Matching

    /// Returns the words after the wake phrase when the text contains it, else nil.
    /// A greeting is required ("hey/hi/okay/hello/yo" + name) so the name alone in a sentence does not wake it.
    /// The name is fuzzy: Apple often writes "Jarvis" as "Davis", "Doris", "Travis" or "Harris", so any 4–7 letter word
    /// ending in "s" within 3 edits of "jarvis" counts.
    nonisolated static func wakeMatch(_ text: String) -> String? {
        let tokens = text.split(whereSeparator: { $0 == " " })
        let clean = tokens.map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) }
        guard clean.count >= 2 else { return nil }
        for i in 0..<(clean.count - 1) where greetings.contains(clean[i]) {
            let w = clean[i + 1]
            let original = tokens[i + 1].trimmingCharacters(in: .punctuationCharacters)
            let closeSpelling = w.hasSuffix("s") && editDistance(w, "jarvis") <= 3
            // Apple writes the name as a capitalised name that sounds alike: George, Joyce, Janice, Davis, Doris…
            let soundsAlike = original.first?.isUppercase == true && "jgdc".contains(w.first ?? " ") && !commonWords.contains(w)
            if w.count >= 4, w.count <= 7, closeSpelling || soundsAlike {
                return tokens.dropFirst(i + 2).joined(separator: " ")
                    .trimmingCharacters(in: .whitespaces.union(.punctuationCharacters))
            }
        }
        return nil
    }

    nonisolated private static let greetings: Set<String> = ["hey", "hi", "hay", "ok", "okay", "hello", "yo"]
    /// Capitalised at the start of a sentence but not names.
    nonisolated private static let commonWords: Set<String> = ["guys", "good", "dude", "dear", "don't", "come", "check", "just",
                                                               "give", "great", "going", "could", "can't", "did", "does", "get"]

    nonisolated static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var cur = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return prev[b.count]
    }

}

/// SFSpeechRecognizer fed from the wake tap. A recognition request is replaced after a final result, an error,
/// or 50 s (Apple limits one request to about a minute), only when audio arrives, so it never spins on its own.
nonisolated final class ClassicWake: @unchecked Sendable {
    private let recognizer: SFSpeechRecognizer
    private let onText: @Sendable (String, Bool) -> Void
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var startedAt = Date.distantPast
    private var renew = true
    private var stopped = false

    init?(onText: @escaping @Sendable (String, Bool) -> Void) {
        guard let r = SFSpeechRecognizer(locale: Locale(identifier: "en-US")), r.supportsOnDeviceRecognition else { return nil }
        recognizer = r
        self.onText = onText
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        guard !stopped else { return }
        if renew || Date().timeIntervalSince(startedAt) > 50 { newRequest() }
        request?.append(buffer)
    }

    func stop() {
        lock.lock(); defer { lock.unlock() }
        stopped = true
        request?.endAudio()
        task?.cancel()
        request = nil; task = nil
    }

    /// Called with the lock held.
    private func newRequest() {
        request?.endAudio()
        task?.cancel()
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.requiresOnDeviceRecognition = true      // never sent to Apple's servers
        req.shouldReportPartialResults = true
        req.contextualStrings = ["Jarvis", "Hey Jarvis", "Hi Jarvis", "OK Jarvis"]
        req.addsPunctuation = true
        request = req
        startedAt = Date()
        renew = false
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            guard let self else { return }
            if let result {
                self.onText(result.bestTranscription.formattedString, result.isFinal)
                if result.isFinal { self.lock.withLock { self.renew = true } }
            }
            if let error {
                let e = error as NSError
                if e.code != 1110 && e.code != 216 && e.code != 301 {   // no speech / cancelled / request replaced
                    JarvisLog.write("wake", "classic engine: \(e.localizedDescription) [\(e.domain) \(e.code)]")
                }
                self.lock.withLock { self.renew = true }
            }
        }
    }
}
