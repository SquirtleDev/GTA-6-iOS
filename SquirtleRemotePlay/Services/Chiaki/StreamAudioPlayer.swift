import Foundation
import AVFoundation

/// Decoded game audio playback. Chiaki decodes Opus to PCM16LE
/// (opusdecoder.c) and the C seam forwards it; this player converts to
/// Float32 and schedules on AVAudioPlayerNode with a small buffer cap
/// so latency can't grow unbounded if the network bursts.
///
/// Session category is .playAndRecord (voice chat shares it); the host
/// background-audio mode in Info.plist keeps this alive. Volume maps to
/// the Audio tab game-volume setting via `volume` (0...1).
/// Not device-verified yet — see CHIAKI.md.
final class StreamAudioPlayer {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private var format: AVAudioFormat?
    private var channels: Int = 0
    private var queuedBuffers = 0
    private let lock = NSLock()
    var volume: Float = 0.8 { didSet { node.volume = volume } }

    func start() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, mode: .default,
                                 options: [.defaultToSpeaker, .allowBluetooth])
        try? session.setActive(true)
        if !engine.isRunning {
            engine.attach(node)
            try? engine.start()
        }
        node.volume = volume
    }

    func stop() {
        node.stop()
        engine.stop()
        lock.lock(); queuedBuffers = 0; lock.unlock()
        format = nil
        channels = 0
    }

    /// Called from chiaki's audio thread when the stream header arrives.
    func setHeader(channels: Int, sampleRate: Int) {
        guard channels > 0, channels <= 8, sampleRate > 0 else { return }
        if channels == self.channels, format != nil { return }
        self.channels = channels
        format = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                               sampleRate: Double(sampleRate),
                               channels: AVAudioChannelCount(channels),
                               interleaved: false)
        if let format {
            engine.disconnectNodeOutput(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
        }
        if !node.isPlaying { node.play() }
    }

    /// PCM16LE interleaved frames from the C seam (chiaki thread).
    func enqueuePCM16(_ data: Data) {
        guard let format, channels > 0 else { return }
        let frameCount = data.count / (2 * channels)
        guard frameCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format,
                                            frameCapacity: AVAudioFrameCount(frameCount))
        else { return }
        buffer.frameLength = AVAudioFrameCount(frameCount)
        data.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for frame in 0..<frameCount {
                for ch in 0..<channels {
                    let v = Float(Int16(littleEndian: samples[frame * channels + ch])) / 32768.0
                    buffer.floatChannelData?[ch][frame] = v
                }
            }
        }
        lock.lock()
        // Cap queued audio at ~12 buffers (~120 ms at 10 ms frames);
        // dropping beats drifting seconds behind the video.
        let drop = queuedBuffers >= 12
        if !drop { queuedBuffers += 1 }
        lock.unlock()
        if drop { return }
        node.scheduleBuffer(buffer) { [weak self] in
            guard let self else { return }
            self.lock.lock(); self.queuedBuffers -= 1; self.lock.unlock()
        }
        if !node.isPlaying { node.play() }
    }
}
