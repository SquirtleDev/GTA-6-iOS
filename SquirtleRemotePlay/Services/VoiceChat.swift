import Foundation
import AVFoundation

/// Real voice chat: mic capture -> 16 kHz mono PCM16 chunks ->
/// encrypted P2P media datagrams (MediaPacket.voice) -> peer's
/// StreamAudioPlayer. Same path as guest video/audio, both
/// directions (host<->guest). Mic stays OFF until Voice Chat is
/// on AND a guest session exists; mute (micEnabled) stops
/// capture but keeps receiving. Mic Volume is capture gain.
/// Audio failure never crashes the stream: every step guarded.
final class VoiceChat {
    static let shared = VoiceChat()
    private(set) var active = false
    /// PCM16 mono 16 kHz chunk to send to peer(s).
    var onSend: ((Data) -> Void)?
    var gain: Float = 0.7
    var preferredInputName: String?

    private let engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private let player = StreamAudioPlayer()
    private var capturing = false
    private let lock = NSLock()

    private init() {}

    static var availableInputNames: [String] {
        var names = ["iPhone Microphone"]
        for input in AVAudioSession.sharedInstance().availableInputs ?? []
        where !names.contains(input.portName) {
            names.append(input.portName)
        }
        return names
    }

    /// Start receiving (+ capturing unless muted). Requests mic
    /// permission first; denial = receive-only, no crash.
    func start(muted: Bool) {
        lock.lock(); let was = active; active = true; lock.unlock()
        if !was {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playAndRecord, mode: .voiceChat,
                                     options: [.defaultToSpeaker, .mixWithOthers])
            try? session.setActive(true)
            if let name = preferredInputName,
               let input = session.availableInputs?.first(where: { $0.portName == name }) {
                try? session.setPreferredInput(input)
            }
            player.setHeader(channels: 1, sampleRate: 16000)
        }
        if muted { stopCapture() } else { startCapture() }
    }

    func stop() {
        lock.lock(); active = false; lock.unlock()
        stopCapture()
        player.stop()
    }

    private func startCapture() {
        guard !capturing else { return }
        AVAudioSession.sharedInstance().requestRecordPermission { [weak self] granted in
            guard granted, let self, self.active else { return }
            DispatchQueue.main.async { self.beginCapture() }
        }
    }

    private func beginCapture() {
        guard active, !capturing else { return }
        let input = engine.inputNode
        let inFormat = input.outputFormat(forBus: 0)
        // channelCount 0 (no input route yet) makes AVAudioConverter
        // / installTap throw an uncatchable AVFAudio exception.
        guard inFormat.sampleRate > 0, inFormat.channelCount > 0,
              let outFormat = AVAudioFormat(commonFormat: .pcmFormatInt16,
                                            sampleRate: 16000, channels: 1,
                                            interleaved: true),
              let conv = AVAudioConverter(from: inFormat, to: outFormat)
        else { return }
        converter = conv
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: inFormat) { [weak self] buffer, _ in
            self?.convert(buffer, outFormat: outFormat)
        }
        engine.prepare()
        do { try engine.start() } catch { return }
        capturing = true
    }

    private func stopCapture() {
        guard capturing else { return }
        capturing = false
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    private func convert(_ buffer: AVAudioPCMBuffer, outFormat: AVAudioFormat) {
        guard let converter else { return }
        let ratio = 16000.0 / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 16
        guard let out = AVAudioPCMBuffer(pcmFormat: outFormat,
                                         frameCapacity: capacity) else { return }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true; status.pointee = .haveData; return buffer
        }
        guard error == nil, out.frameLength > 0,
              let samples = out.int16ChannelData?[0] else { return }
        var data = Data(count: Int(out.frameLength) * 2)
        data.withUnsafeMutableBytes { raw in
            let dst = raw.bindMemory(to: Int16.self)
            for i in 0..<Int(out.frameLength) {
                let v = Float(samples[i]) * (gain * 1.6)
                dst[i] = Int16(clamping: Int(v)).littleEndian
            }
        }
        onSend?(data)
    }

    /// Peer voice chunk arrived (media queue).
    func receive(_ pcm: Data) {
        guard active else { return }
        player.enqueuePCM16(pcm)
    }
}
