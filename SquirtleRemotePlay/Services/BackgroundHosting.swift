import Foundation
import UIKit
import AVFoundation

/// Background Hosting (Host tab): while the app is backgrounded
/// with hosting on, keep the relay/media sockets alive using the
/// audio background mode (silent loop) + a background task.
/// iOS still decides: this extends hosting in background, it is
/// not an infinite guarantee if the system kills the app.
///
/// Crash fix: the player was connected with format:nil (which
/// adopts the main mixer's stereo format) and then scheduled a
/// MONO 44.1kHz buffer — AVFAudio throws an uncatchable
/// channelCount-mismatch exception for that. The connection
/// format and the scheduled buffer format are now the exact
/// same AVAudioFormat object, the connection is made once, and
/// nothing is scheduled unless the engine actually started.
final class BackgroundHosting {
    static let shared = BackgroundHosting()
    private var task: UIBackgroundTaskIdentifier = .invalid
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var attached = false
    private var connected = false
    /// Single source of truth for node connection + buffer.
    private var format: AVAudioFormat?
    private init() {}

    func start() {
        guard task == .invalid else { return }
        task = UIApplication.shared.beginBackgroundTask(withName: "hosting") { [weak self] in
            self?.stop()
        }
        let session = AVAudioSession.sharedInstance()
        do {
            // Voice chat owns .playAndRecord while active; do not
            // stomp it back to .playback (mic dies / route flips
            // under the engine = format mismatch territory).
            if !VoiceChat.shared.active {
                try session.setCategory(.playback, mode: .default,
                                        options: [.mixWithOthers])
            }
            try session.setActive(true)
        } catch {
            fail()
            return
        }
        // Match the hardware route: session sample rate, stereo
        // (or whatever the output actually has, clamped 1...2).
        let rate = session.sampleRate > 0 ? session.sampleRate : 44100
        let channels = AVAudioChannelCount(max(1, min(2, session.outputNumberOfChannels)))
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                         sampleRate: rate, channels: channels,
                                         interleaved: false) else {
            fail()
            return
        }
        if !attached { engine.attach(player); attached = true }
        if !connected || self.format != format {
            // Reconnecting a running engine / scheduling against a
            // stale connection format is the crash: stop first,
            // disconnect, then connect with the buffer's format.
            player.stop()
            if engine.isRunning { engine.stop() }
            if connected { engine.disconnectNodeOutput(player) }
            engine.connect(player, to: engine.mainMixerNode, format: format)
            connected = true
            self.format = format
        }
        player.volume = 0
        engine.prepare()
        do {
            if !engine.isRunning { try engine.start() }
        } catch {
            fail()
            return
        }
        guard engine.isRunning else { fail(); return }
        // Silent looping buffer keeps the audio background mode.
        // Buffer format == connection format, always.
        let frames = AVAudioFrameCount(rate)
        guard frames > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format,
                                            frameCapacity: frames) else {
            fail()
            return
        }
        buffer.frameLength = frames
        player.stop()  // clear any previously scheduled loop
        player.scheduleBuffer(buffer, at: nil, options: .loops)
        player.play()
    }

    /// Audio failed: release the background task so a later
    /// backgrounding can retry, never crash the host session.
    private func fail() {
        if attached { player.stop() }
        if engine.isRunning { engine.stop() }
        if task != .invalid {
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
    }

    func stop() {
        if attached { player.stop() }
        if engine.isRunning { engine.stop() }
        if task != .invalid {
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
    }
}
