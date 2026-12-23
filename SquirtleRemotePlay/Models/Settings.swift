import Foundation
import SwiftUI

enum ControlType: String, Codable, CaseIterable { case playStation = "PlayStation", xbox = "Xbox", keyboardMouse = "Keyboard & Mouse" }
enum TouchVisibility: String, Codable, CaseIterable { case autoHide = "Auto-Hide", alwaysShow = "Always Show", alwaysHidden = "Always Hidden" }
enum GuestPermission: String, Codable, CaseIterable { case view = "View", control = "Control" }

struct AppSettings: Codable, Equatable {
    // Video
    var quality = "1080p60"; var upscale = "FSR-style"; var frameGen = "Motion · 120"
    var hdr = true; var statsOverlay = false; var inputDelayCompensation = false
    // Controller
    var vibrationStrength = 10.0; var deadzoneLeft = 4.0; var deadzoneRight = 4.0; var menuHaptics = 7.0
    // Audio
    var voiceChat = false; var gameVolume = 8.0; var microphone = "iPhone Microphone"
    var micVolume = 7.0; var menuSoundVolume = 8.0
    // Controls
    var controlType: ControlType = .playStation
    var buttonSize = 7.0; var buttonOpacity = 8.0; var leftHandedFlip = false
    var touchVisibility: TouchVisibility = .autoHide
    // Guest
    var reconnectAutoResume = true
    // Host
    var paired = false; var joinCode = ""; var guestInput = true; var pauseInput = false
    var guestPermission: GuestPermission = .control; var sessionTimerMinutes = 60
    var hostOverride = true; var autoNextGuest = true; var maxGuestsQueue = 3 // fixed, not a setting
    var blockPSButton = true; var blockOptionsButton = true; var blockCaptureButton = true
    var backgroundHosting = true; var lowLatencyMode = true
    // Touch layout (normalized 0...1 centers; D-pad and face buttons move as ONE group each)
    var dpadCenter = CGPoint(x: 0.14, y: 0.62); var faceCenter = CGPoint(x: 0.86, y: 0.62)
    var leftStickCenter = CGPoint(x: 0.30, y: 0.78); var rightStickCenter = CGPoint(x: 0.70, y: 0.78)
}

@MainActor final class SettingsStore: ObservableObject {
    @Published var s: AppSettings { didSet { save() } }
    private let key = "squirtleRemotePlay.settings.v1"
    init() {
        if let d = UserDefaults.standard.data(forKey: key),
           let v = try? JSONDecoder().decode(AppSettings.self, from: d) { s = v }
        else { s = AppSettings() }
    }
    private func save() {
        if let d = try? JSONEncoder().encode(s) { UserDefaults.standard.set(d, forKey: key) }
    }
    /// Join codes never expire; refreshing instantly invalidates the old code.
    func refreshJoinCode() {
        s.joinCode = String((0..<8).map { _ in Character(String(Int.random(in: 0...9))) })
    }
    func resetLayout() {
        let d = AppSettings()
        s.dpadCenter = d.dpadCenter; s.faceCenter = d.faceCenter
        s.leftStickCenter = d.leftStickCenter; s.rightStickCenter = d.rightStickCenter
    }
}
