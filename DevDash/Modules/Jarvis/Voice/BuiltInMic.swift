//
//  BuiltInMic.swift
//  DevDash
//
//  Reads the Mac's own microphone even when another mic (earbuds, a headset) is the system default.
//  Uses AVCaptureSession, which can pick a device directly, unlike AVAudioEngine's input.
//  Delivers mono Float32 buffers at 48 kHz. Same Microphone permission as the rest of Jarvis.
//  Why: Bluetooth earbud mics send little or no sound to Mac apps, and opening them drops the earbuds into
//  low-quality call mode. With the built-in mic, the earbuds stay in high-quality playback.
//

import AVFoundation
import CoreAudio

nonisolated final class BuiltInMic: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    static let rate: Double = 48_000
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: BuiltInMic.rate, channels: 1, interleaved: false)!

    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "jarvis.builtin-mic")
    private let onBuffer: @Sendable (AVAudioPCMBuffer) -> Void
    /// Capture delivers ~94 small buffers a second; they are joined into ~85 ms chunks so everything after does
    /// about 8× less work.
    private static let chunk: AVAudioFrameCount = 4096
    private var pending: AVAudioPCMBuffer?

    init(onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void) {
        self.onBuffer = onBuffer
    }

    /// The Mac's own microphone, if it has one. Found through Core Audio: the built-in device that has an input
    /// (the built-in speakers are listed as built-in too, and capture nothing).
    static var device: AVCaptureDevice? {
        guard let uid = builtInInputUID() else { return nil }
        return AVCaptureDevice(uniqueID: uid)
    }

    static func builtInInputUID() -> String? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return nil }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return nil }
        for id in ids {
            var transport: UInt32 = 0
            var tsize = UInt32(MemoryLayout<UInt32>.size)
            var taddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType, mScope: kAudioObjectPropertyScopeGlobal,
                                                   mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectGetPropertyData(id, &taddr, 0, nil, &tsize, &transport) == noErr,
                  transport == kAudioDeviceTransportTypeBuiltIn else { continue }
            // Has input streams?
            var saddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeInput,
                                                   mElement: kAudioObjectPropertyElementMain)
            var ssize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &saddr, 0, nil, &ssize) == noErr, ssize > 0 else { continue }
            var uid: Unmanaged<CFString>?
            var usize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            var uaddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID, mScope: kAudioObjectPropertyScopeGlobal,
                                                   mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectGetPropertyData(id, &uaddr, 0, nil, &usize, &uid) == noErr, let u = uid?.takeRetainedValue() else { continue }
            return u as String
        }
        return nil
    }

    /// True when the system's default input is something other than the built-in mic.
    static var defaultIsOther: Bool {
        guard let builtIn = device, let def = AVCaptureDevice.default(for: .audio) else { return false }
        return def.uniqueID != builtIn.uniqueID
    }

    func start() throws {
        guard let dev = Self.device else {
            throw NSError(domain: "Jarvis", code: 10, userInfo: [NSLocalizedDescriptionKey: "This Mac has no built-in microphone."])
        }
        let input = try AVCaptureDeviceInput(device: dev)
        let output = AVCaptureAudioDataOutput()
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: Self.rate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: true,
        ]
        output.setSampleBufferDelegate(self, queue: queue)
        session.beginConfiguration()
        guard session.canAddInput(input), session.canAddOutput(output) else {
            session.commitConfiguration()
            throw NSError(domain: "Jarvis", code: 11, userInfo: [NSLocalizedDescriptionKey: "Couldn't open the built-in microphone."])
        }
        session.addInput(input)
        session.addOutput(output)
        session.commitConfiguration()
        session.startRunning()
        JarvisLog.write("mic", "built-in mic capture started (\(dev.localizedName))")
    }

    func stop() {
        if session.isRunning { session.stopRunning() }
        for i in session.inputs { session.removeInput(i) }
        for o in session.outputs { session.removeOutput(o) }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sample))
        guard frames > 0, let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return }
        buf.frameLength = frames
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames),
                                                                  into: buf.mutableAudioBufferList)
        guard status == noErr else { return }
        // Called on `queue` only, so `pending` needs no lock.
        if pending == nil { pending = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: Self.chunk + 2048) }
        guard let acc = pending, let src = buf.floatChannelData?[0], let dst = acc.floatChannelData?[0] else { return }
        let n = min(Int(frames), Int(acc.frameCapacity - acc.frameLength))
        (dst + Int(acc.frameLength)).update(from: src, count: n)
        acc.frameLength += AVAudioFrameCount(n)
        if acc.frameLength >= Self.chunk {
            pending = nil
            onBuffer(acc)
        }
    }
}
