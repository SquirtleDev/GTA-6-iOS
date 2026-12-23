import Foundation
import AVFoundation
import AVKit
import CoreMedia
import UIKit

/// Real Picture in Picture for the live stream / guest video.
///
/// AVPictureInPictureController with a sample-buffer content
/// source over the decoder's AVSampleBufferDisplayLayer. The
/// Metal enhancer layer cannot go PiP, so starting PiP flips
/// the decoder to the plain display-layer path (setPiPActive)
/// and stopping restores enhancement. Live stream: infinite
/// time range, never paused from our side.
final class PictureInPictureManager: NSObject, ObservableObject {
    @Published private(set) var isActive = false
    @Published private(set) var isPossible = false
    var onLog: ((String) -> Void)?

    private var controller: AVPictureInPictureController?
    private weak var decoder: VideoSampleDecoder?
    private var possibleObservation: NSKeyValueObservation?

    static var supported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    /// Bind to a decoder (host stream or guest). Rebinding to a
    /// different decoder rebuilds the controller.
    func configure(decoder: VideoSampleDecoder) {
        guard self.decoder !== decoder else { return }
        stop()
        self.decoder = decoder
        guard Self.supported else {
            onLog?("PiP not supported on this device")
            return
        }
        // PiP needs an active playback audio session.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: decoder.displayLayer,
            playbackDelegate: self)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        self.controller = controller
        possibleObservation = controller.observe(
            \.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] c, _ in
            DispatchQueue.main.async { self?.isPossible = c.isPictureInPicturePossible }
        }
    }

    func toggle() { isActive ? stop() : start() }

    func start() {
        guard let controller, let decoder else {
            onLog?("PiP: no video yet")
            return
        }
        guard controller.isPictureInPicturePossible else {
            onLog?("PiP not possible yet — wait for video, then retry")
            return
        }
        // Plain path first so the PiP window gets frames.
        decoder.setPiPActive(true)
        controller.startPictureInPicture()
    }

    func stop() {
        controller?.stopPictureInPicture()
        decoder?.setPiPActive(false)
        isActive = false
    }
}

extension PictureInPictureManager: AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerWillStartPictureInPicture(
        _ controller: AVPictureInPictureController) {
        decoder?.setPiPActive(true)
    }
    func pictureInPictureControllerDidStartPictureInPicture(
        _ controller: AVPictureInPictureController) {
        DispatchQueue.main.async { self.isActive = true }
        onLog?("PiP started")
    }
    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error) {
        decoder?.setPiPActive(false)
        DispatchQueue.main.async { self.isActive = false }
        onLog?("PiP failed: \(error.localizedDescription)")
    }
    func pictureInPictureControllerDidStopPictureInPicture(
        _ controller: AVPictureInPictureController) {
        decoder?.setPiPActive(false)
        DispatchQueue.main.async { self.isActive = false }
        onLog?("PiP stopped")
    }
    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler
        completionHandler: @escaping (Bool) -> Void) {
        completionHandler(true)
    }
}

extension PictureInPictureManager: AVPictureInPictureSampleBufferPlaybackDelegate {
    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        setPlaying playing: Bool) {
        // Live stream: there is no pause; ignore and keep playing.
    }
    func pictureInPictureControllerTimeRangeForPlayback(
        _ controller: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }
    func pictureInPictureControllerIsPlaybackPaused(
        _ controller: AVPictureInPictureController) -> Bool { false }
    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}
    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        skipByInterval skipInterval: CMTime,
        completion completionHandler: @escaping () -> Void) {
        completionHandler()  // live: nothing to skip
    }
}
