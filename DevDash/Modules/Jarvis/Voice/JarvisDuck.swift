//
//  JarvisDuck.swift
//  DevDash
//
//  Plays a reminder with other apps made quiet (Netflix, music, videos), using macOS's own ducking: the same
//  voice processing Jarvis conversations use. The Mac's volume is not touched, so the reminder plays at full
//  loudness. Voice processing needs the microphone running, so the orange mic dot shows while the reminder
//  speaks. Nothing is recorded or sent: the mic sound is dropped. Other apps come back up when it stops.
//

import AVFoundation

@MainActor
final class JarvisDuck {
    static let shared = JarvisDuck()
    private var engine: AVAudioEngine?
    private var playing = 0

    static let speechFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!

    /// 24 kHz mono float speech, ready to play (see JarvisVoice.prepared).
    static func buffer(_ pcm: Data) -> AVAudioPCMBuffer? {
        let n = pcm.count / 2
        guard n > 0, let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)) else { return nil }
        buffer.frameLength = AVAudioFrameCount(n)
        let out = buffer.floatChannelData![0]
        pcm.withUnsafeBytes { raw in
            let s = raw.bindMemory(to: Int16.self)
            for i in 0..<n { out[i] = Float(Int16(littleEndian: s[i])) / 32768 }
        }
        return buffer
    }

    /// How long other apps stay low after the voice ends.
    static let holdAfter: Duration = .milliseconds(1500)

    /// The engine for the next reminder. Set up only when a reminder plays: turning voice processing on already
    /// lowers other apps, so it is never left on while idle.
    private var warm: (engine: AVAudioEngine, player: AVAudioPlayerNode)?
    private var configWatch: (any NSObjectProtocol)?

    /// Sets up the next engine. Cheap to call again.
    func warmUp() {
        guard warm == nil, engine == nil else { return }
        guard !JarvisSession.shared.isActive else { JarvisLog.write("audio", "warm-up skipped: conversation open"); return }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            JarvisLog.write("audio", "warm-up skipped: no microphone permission"); return
        }
        let t0 = Date()
        let e = AVAudioEngine()
        let input = e.inputNode
        _ = e.outputNode                    // both sides and the mixer must exist before voice processing is turned on
        _ = e.mainMixerNode
        do { try input.setVoiceProcessingEnabled(true) } catch {
            JarvisLog.write("audio", "reminder ducking unavailable: \(error.localizedDescription)")
            return
        }
        // Other apps as quiet as macOS allows, the whole time (not only while someone talks).
        input.voiceProcessingOtherAudioDuckingConfiguration =
            AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .max)
        let hw = input.outputFormat(forBus: 0)
        guard hw.sampleRate > 0 else { JarvisLog.write("audio", "warm-up: no microphone format"); return }
        let player = AVAudioPlayerNode()
        e.attach(player)
        // Speech goes in as 24 kHz mono; the mixer converts it (as in conversations).
        e.connect(player, to: e.mainMixerNode, format: Self.speechFormat)
        input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(hw.sampleRate / 10), format: hw) { _, _ in }   // the mic sound is dropped
        e.prepare()
        warm = (e, player)
        let f = e.mainMixerNode.outputFormat(forBus: 0)
        JarvisLog.write("audio", "warm-up ready in \(Int(Date().timeIntervalSince(t0) * 1000)) ms (output \(Int(f.sampleRate)) Hz, \(f.channelCount) ch)")
        // Speakers changed (headphones in or out): set up again for the new ones.
        if let w = configWatch { NotificationCenter.default.removeObserver(w) }
        configWatch = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: e, queue: .main) { _ in
            MainActor.assumeIsolated {
                let me = JarvisDuck.shared
                JarvisLog.write("audio", "speakers changed (playing: \(me.engine != nil))")
                guard me.engine == nil else { return }
                me.warm?.engine.inputNode.removeTap(onBus: 0)
                me.warm = nil
                me.warmUp()
            }
        }
    }

    /// Lets go of the prepared engine (a conversation is starting).
    func release() {
        stop()
        guard let w = warm else { return }
        w.engine.inputNode.removeTap(onBus: 0)
        try? w.engine.inputNode.setVoiceProcessingEnabled(false)
        warm = nil
        JarvisLog.write("audio", "warm engine released")
    }

    /// Plays prepared speech. Returns false if it could not start (the caller plays it plainly).
    func play(_ speech24k: AVAudioPCMBuffer, volume: Float) -> Bool {
        stop()
        let t0 = Date()
        let wasWarm = warm != nil
        warmUp()
        guard let (e, player) = warm else { JarvisLog.write("audio", "reminder: no ducking engine, playing plainly"); return false }
        warm = nil
        let speech = speech24k
        JarvisLog.write("audio", "reminder: \(wasWarm ? "warm" : "cold") engine, \(String(format: "%.2f", Double(speech.frameLength) / speech.format.sampleRate)) s of speech at \(Int(speech.format.sampleRate)) Hz, \(speech.format.channelCount) ch")
        player.volume = volume
        do { try e.start() } catch {
            JarvisLog.write("audio", "reminder ducking could not start: \((error as NSError).code) \(error.localizedDescription)")
            try? e.inputNode.setVoiceProcessingEnabled(false)   // or other apps stay lowered
            e.inputNode.removeTap(onBus: 0)
            return false
        }
        engine = e
        playing += 1
        let mine = playing
        let started = Date()
        JarvisLog.write("audio", "reminder: other apps lowered (\(Int(started.timeIntervalSince(t0) * 1000)) ms to start)")
        Task { @MainActor [weak self] in
            // A brief moment for the ducking to take hold, then speak.
            try? await Task.sleep(for: .milliseconds(200))
            guard let self, self.playing == mine else { return }
            player.scheduleBuffer(speech, at: nil, options: [], completionCallbackType: .dataPlayedBack) { _ in
                Task { @MainActor [weak self] in
                    JarvisLog.write("audio", "reminder: voice finished \(Int(Date().timeIntervalSince(t0) * 1000)) ms after play; holding others low")
                    try? await Task.sleep(for: Self.holdAfter)
                    guard let self, self.playing == mine else { return }
                    self.stop()
                }
            }
            player.play()
            JarvisLog.write("audio", "reminder: voice started \(Int(Date().timeIntervalSince(t0) * 1000)) ms after play")
        }
        return true
    }

    /// The same speech, slower, same pitch. Rendered offline in one go.
    static func stretched(_ input: AVAudioPCMBuffer, rate: Float) -> AVAudioPCMBuffer? {
        guard rate != 1 else { return input }
        let format = input.format
        let e = AVAudioEngine()
        let player = AVAudioPlayerNode(), pitch = AVAudioUnitTimePitch()
        pitch.rate = rate
        e.attach(player); e.attach(pitch)
        e.connect(player, to: pitch, format: format)
        e.connect(pitch, to: e.mainMixerNode, format: format)
        let total = AVAudioFrameCount(Double(input.frameLength) / Double(rate)) + 4800
        guard (try? e.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)) != nil,
              (try? e.start()) != nil,
              let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: total),
              let chunk = AVAudioPCMBuffer(pcmFormat: e.manualRenderingFormat, frameCapacity: 4096) else { return nil }
        player.scheduleBuffer(input, at: nil)
        player.play()
        while out.frameLength < total {
            let want = min(chunk.frameCapacity, total - out.frameLength)
            guard (try? e.renderOffline(want, to: chunk)) == .success else { break }
            let dst = out.floatChannelData![0] + Int(out.frameLength), src = chunk.floatChannelData![0]
            for i in 0..<Int(chunk.frameLength) { dst[i] = src[i] }
            out.frameLength += chunk.frameLength
        }
        e.stop()
        return out.frameLength > 0 ? out : nil
    }

    /// The buffer in another format (sample rate and channels), converted in one go.
    static func converted(_ input: AVAudioPCMBuffer, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        if input.format == format { return input }
        guard format.sampleRate > 0, let conv = AVAudioConverter(from: input.format, to: format) else { return nil }
        let cap = AVAudioFrameCount(Double(input.frameLength) * format.sampleRate / input.format.sampleRate) + 1024
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: cap) else { return nil }
        var given = false
        var err: NSError?
        let status = conv.convert(to: out, error: &err) { _, state in
            if given { state.pointee = .endOfStream; return nil }
            given = true
            state.pointee = .haveData
            return input
        }
        return status == .error || out.frameLength == 0 ? nil : out
    }

    func stop() {
        guard let e = engine else { return }
        engine = nil
        e.inputNode.removeTap(onBus: 0)
        e.stop()
        try? e.inputNode.setVoiceProcessingEnabled(false)
        JarvisLog.write("audio", "reminder done; other apps back up")
    }
}
