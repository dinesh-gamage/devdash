//
//  JarvisAudio.swift
//  DevDash
//
//  One audio engine for a Jarvis conversation. Mic in: 16 kHz mono 16-bit PCM chunks (what Gemini Live takes).
//  Speaker out: 24 kHz mono 16-bit PCM from Gemini, queued on a player node.
//  Apple voice processing is on, so Jarvis's own voice is cancelled from the mic (needed for talking over it).
//  Runs only while a conversation is open. Nothing is written to disk.
//

import AVFoundation
import CoreAudio

nonisolated final class JarvisAudio: @unchecked Sendable {
    static let inputRate: Double = 16_000
    static let outputRate: Double = 24_000

    private var engine = AVAudioEngine()
    private var player = AVAudioPlayerNode()
    private let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: outputRate, channels: 1, interleaved: false)!
    private let lock = NSLock()
    private var queued = 0
    private var generation = 0

    /// Mic chunk (16 kHz Int16 little-endian) and its level 0…1.
    var onMic: (@Sendable (Data, Float) -> Void)?
    /// Level 0…1 of the audio being played.
    var onSpeakerLevel: (@Sendable (Float) -> Void)?
    /// Called when the last queued reply audio has finished playing.
    var onPlaybackDrained: (@Sendable () -> Void)?

    var isPlaying: Bool { lock.withLock { queued > 0 } }
    /// macOS changed the audio device (AirPods in or out); the engine has stopped and must be started again.
    var onDeviceChange: (@Sendable () -> Void)?
    private var configObserver: (any NSObjectProtocol)?

    /// True when Apple echo cancellation is running. Without it, the mic must be muted while Jarvis speaks.
    private(set) var echoCancel = false

    private var builtIn: BuiltInMic?
    /// True while the Mac's own mic is used because the system mic is a headset.
    private(set) var usingBuiltIn = false

    /// Tries with echo cancellation first, then without (some device mixes refuse it, error -10875).
    /// With headphones on (system mic is not the built-in one) and the setting on: the Mac's own mic for input,
    /// the engine for playback only.
    func start(preferBuiltIn: Bool = false) throws {
        if preferBuiltIn, BuiltInMic.defaultIsOther {
            try startEngine(voiceProcessing: false, micTap: false)
            let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Self.inputRate, channels: 1, interleaved: true)!
            let mic = BuiltInMic { [weak self] buf in self?.send(mono: buf, to: target) }
            converter = AVAudioConverter(from: mic.format, to: target)
            try mic.start()
            builtIn = mic
            usingBuiltIn = true
            // Jarvis plays into the headphones, so the built-in mic does not hear it: no need to mute while it talks.
            echoCancel = !Self.outputIsBuiltIn()
            JarvisLog.write("audio", "using the built-in mic; output \(echoCancel ? "is not the Mac speakers" : "is the Mac speakers, mic muted while speaking")")
            return
        }
        usingBuiltIn = false
        do {
            try startEngine(voiceProcessing: true)
            echoCancel = true
        } catch {
            JarvisLog.write("audio", "start with echo cancellation failed: \((error as NSError).code). Retrying without it")
            teardownEngine()
            try startEngine(voiceProcessing: false)
            echoCancel = false
        }
    }

    private var converter: AVAudioConverter?
    private var hasInput = false

    /// One mono Float32 buffer → 16 kHz Int16 chunk → onMic.
    private func send(mono: AVAudioPCMBuffer, to target: AVAudioFormat) {
        guard let converter else { return }
        let capacity = AVAudioFrameCount(Double(mono.frameLength) * Self.inputRate / mono.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return mono
        }
        guard error == nil, out.frameLength > 0, let ch = out.int16ChannelData?[0] else { return }
        let n = Int(out.frameLength)
        var sum: Float = 0
        for i in 0..<n { let s = Float(ch[i]) / 32768; sum += s * s }
        onMic?(Data(bytes: ch, count: n * 2), min(1, sqrt(sum / Float(n)) * 6))
    }

    /// True when the system's default output is the Mac's own speakers.
    static func outputIsBuiltIn() -> Bool {
        var id = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr else { return true }
        var transport = UInt32(0)
        size = UInt32(MemoryLayout<UInt32>.size)
        addr.mSelector = kAudioDevicePropertyTransportType
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &transport) == noErr else { return true }
        return transport == kAudioDeviceTransportTypeBuiltIn
    }

    private func startEngine(voiceProcessing: Bool, micTap: Bool = true) throws {
        engine = AVAudioEngine()
        player = AVAudioPlayerNode()
        hasInput = micTap
        // Playback only: never touch inputNode, or macOS opens the system mic (and earbuds drop to call mode).
        if !micTap {
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: outFormat)
            engine.prepare()
            try engine.start()
            player.play()
            let startedAt = Date()
            configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                                                    queue: nil) { [weak self] _ in
                guard Date().timeIntervalSince(startedAt) > 2 else { return }
                JarvisLog.write("audio", "audio device changed")
                self?.onDeviceChange?()
            }
            JarvisLog.write("audio", "engine started for playback only")
            return
        }
        let input = engine.inputNode
        _ = engine.outputNode          // the output side must exist before voice processing is turned on
        _ = engine.mainMixerNode
        if voiceProcessing {
            try input.setVoiceProcessingEnabled(true)
            // Other apps' sound (a video in the browser) stays as it is until Jarvis speaks (see setDucking).
            input.voiceProcessingOtherAudioDuckingConfiguration =
                AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
            JarvisLog.write("audio", "voice processing on (in=\(input.isVoiceProcessingEnabled) out=\(engine.outputNode.isVoiceProcessingEnabled))")
        }
        let hw = input.outputFormat(forBus: 0)
        JarvisLog.write("audio", "mic format \(hw.sampleRate) Hz, \(hw.channelCount) ch, voiceProcessing=\(voiceProcessing)")
        guard hw.sampleRate > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Self.inputRate, channels: 1, interleaved: true),
              let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: hw.sampleRate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: mono, to: target) else {
            throw NSError(domain: "Jarvis", code: 1, userInfo: [NSLocalizedDescriptionKey: "No microphone is available."])
        }

        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: outFormat)

        // Voice processing gives several channels and the default down-mix came out silent. Pick the loudest channel
        // ourselves (measured over the first second, then kept), copy it to mono, then convert to 16 kHz.
        final class Pick: @unchecked Sendable { var energy: [Float] = []; var buffers = 0; var chosen: Int?; var logged = false }
        let pick = Pick()
        input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(hw.sampleRate / 10), format: hw) { [weak self] buffer, _ in
            guard let self, let chans = buffer.floatChannelData else { return }
            let count = Int(buffer.format.channelCount)
            let frames = Int(buffer.frameLength)
            guard frames > 0 else { return }
            if pick.energy.count != count { pick.energy = Array(repeating: 0, count: count) }
            if pick.chosen == nil {
                for c in 0..<count {
                    var e: Float = 0
                    for i in stride(from: 0, to: frames, by: 4) { e += chans[c][i] * chans[c][i] }
                    pick.energy[c] += e
                }
                pick.buffers += 1
                if pick.buffers >= 10 {
                    let best = pick.energy.indices.max { pick.energy[$0] < pick.energy[$1] } ?? 0
                    pick.chosen = best
                    let levels = pick.energy.map { String(format: "%.4f", sqrt($0 / Float(frames * 10 / 4))) }.joined(separator: " ")
                    JarvisLog.write("audio", "channel levels [\(levels)], using channel \(best)")
                }
            }
            let c = min(pick.chosen ?? 0, count - 1)
            guard let monoBuf = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(frames)),
                  let dst = monoBuf.floatChannelData?[0] else { return }
            monoBuf.frameLength = AVAudioFrameCount(frames)
            dst.update(from: chans[c], count: frames)

            let capacity = AVAudioFrameCount(Double(frames) * Self.inputRate / hw.sampleRate) + 64
            guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
            var fed = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true
                status.pointee = .haveData
                return monoBuf
            }
            guard error == nil, out.frameLength > 0, let ch = out.int16ChannelData?[0] else { return }
            let n = Int(out.frameLength)
            let data = Data(bytes: ch, count: n * 2)
            var sum: Float = 0
            for i in 0..<n { let s = Float(ch[i]) / 32768; sum += s * s }
            self.onMic?(data, min(1, sqrt(sum / Float(n)) * 6))
        }

        engine.prepare()
        do { try engine.start() } catch {
            JarvisLog.write("audio", "engine start failed: \(error.localizedDescription)")
            throw error
        }
        player.play()
        let startedAt = Date()
        configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                                                queue: nil) { [weak self] _ in
            // Turning voice processing on fires this too; only act on changes after start-up.
            guard Date().timeIntervalSince(startedAt) > 2 else { JarvisLog.write("audio", "config change during start, ignored"); return }
            JarvisLog.write("audio", "audio device changed")
            self?.onDeviceChange?()
        }
        JarvisLog.write("audio", "engine started, output \(engine.outputNode.outputFormat(forBus: 0).sampleRate) Hz, echoCancel=\(voiceProcessing)")
    }

    private func teardownEngine() {
        builtIn?.stop(); builtIn = nil
        if let o = configObserver { NotificationCenter.default.removeObserver(o); configObserver = nil }
        if hasInput { engine.inputNode.removeTap(onBus: 0) }
        player.stop()
        engine.stop()
        if hasInput, engine.inputNode.isVoiceProcessingEnabled { try? engine.inputNode.setVoiceProcessingEnabled(false) }
    }

    /// Other apps quiet (Jarvis is speaking) or back to normal. Only with voice processing on.
    func setDucking(_ on: Bool) {
        guard engine.inputNode.isVoiceProcessingEnabled else { return }
        engine.inputNode.voiceProcessingOtherAudioDuckingConfiguration =
            AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: on ? .max : .min)
        JarvisLog.write("audio", on ? "other apps lowered: Jarvis speaking" : "other apps back up")
    }

    func stop() {
        JarvisLog.write("audio", "stop")
        teardownEngine()
        lock.withLock { queued = 0; generation += 1 }
    }

    /// Queues one chunk of Gemini's reply (24 kHz Int16 little-endian).
    func play(_ pcm: Data) {
        let frames = pcm.count / 2
        guard frames > 0, let buf = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: AVAudioFrameCount(frames)),
              let dst = buf.floatChannelData?[0] else { return }
        buf.frameLength = AVAudioFrameCount(frames)
        var sum: Float = 0
        pcm.withUnsafeBytes { raw in
            let src = raw.bindMemory(to: Int16.self)
            for i in 0..<frames {
                let s = Float(Int16(littleEndian: src[i])) / 32768
                dst[i] = s
                sum += s * s
            }
        }
        let level = min(1, sqrt(sum / Float(frames)) * 5)
        let gen = lock.withLock { queued += 1; return generation }
        onSpeakerLevel?(level)
        player.scheduleBuffer(buf, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            guard let self else { return }
            let drained = self.lock.withLock { () -> Bool in
                guard gen == self.generation else { return false }
                self.queued = max(0, self.queued - 1)
                return self.queued == 0
            }
            if drained { self.onSpeakerLevel?(0); self.onPlaybackDrained?() }
        }
    }

    /// Drops everything still queued (the user talked over Jarvis).
    func flush() {
        JarvisLog.write("audio", "flush (interrupted), \(lock.withLock { queued }) chunks dropped")
        lock.withLock { queued = 0; generation += 1 }
        player.stop()
        player.play()
        onSpeakerLevel?(0)
    }
}
