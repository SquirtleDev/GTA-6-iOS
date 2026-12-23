import Foundation
import UIKit
import AVFoundation

/// Background Hosting (Host tab): while the app is backgrounded
/// with hosting on, keep the relay/media sockets alive using the
/// audio background mode (silent loop) + a background task.
/// iOS still decides: this extends hosting in background, it is
/// not an infinite guarantee if the system kills the app.
final class BackgroundHosting {
    static let shared = BackgroundHosting()
    private var task: UIBackgroundTaskIdentifier = .invalid
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var attached = false
    private init() {}

    func start() {
        guard task == .invalid else { return }
        task = UIApplication.shared.beginBackgroundTask(withName: "hosting") { [weak self] in
            self?.stop()
        }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)
        if !attached { engine.attach(player); attached = true }
        engine.connect(player, to: engine.mainMixerNode, format: nil)
        player.volume = 0
        engine.prepare()
        try? engine.start()
        // Silent looping buffer keeps the audio background mode.
        if let format = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                      sampleRate: 44100, channels: 1,
                                      interleaved: false),
           let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100) {
            buffer.frameLength = 44100
            player.scheduleBuffer(buffer, at: nil, options: .loops)
            player.play()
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
