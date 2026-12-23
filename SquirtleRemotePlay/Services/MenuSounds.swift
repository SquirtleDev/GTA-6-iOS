import AVFoundation
import UIKit

/// Correct reference menu sounds (see MENU-SOUNDS.md). Samples keep relative
/// levels — do not normalize individually. Silent actions stay silent
/// (popup open, slider past min/max) and get no vibration.
enum MenuSound: String {
    case moveDown = "move-down", moveUp = "move-up", adjust = "adjust-left-right"
    case tab = "tab-l1-r1", select = "plain-select", popupYes = "popup-yes"
    case backCancel = "back-cancel", toggle = "toggle-on", backExit = "back-exit-menu"
    /// Haptic intensity inferred from audio peak (not measured), per spec.
    var haptic: CGFloat {
        switch self {
        case .tab: return 1.0
        case .moveDown: return 0.75
        case .select, .popupYes: return 0.70
        case .moveUp, .backExit: return 0.50
        case .backCancel: return 0.38
        case .toggle, .adjust: return 0.32
        }
    }
}

@MainActor final class MenuSounds {
    static let shared = MenuSounds()
    private var players: [String: AVAudioPlayer] = [:]
    var volume: Float = 0.8        // Audio tab Menu Sound Volume / 10
    var hapticsScale: CGFloat = 0.7 // Controller Menu Haptics Intensity / 10; 0 = off

    func play(_ sound: MenuSound) {
        if volume > 0, let url = Bundle.main.url(forResource: sound.rawValue, withExtension: "wav", subdirectory: "Sounds")
                ?? Bundle.main.url(forResource: sound.rawValue, withExtension: "wav") {
            let p = players[sound.rawValue] ?? (try? AVAudioPlayer(contentsOf: url))
            if let p { players[sound.rawValue] = p; p.volume = volume; p.currentTime = 0; p.play() }
        }
        let intensity = sound.haptic * hapticsScale
        if intensity > 0 {
            UIImpactFeedbackGenerator(style: intensity > 0.6 ? .medium : .light)
                .impactOccurred(intensity: intensity)
        }
    }
}
