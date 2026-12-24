import Foundation
import SwiftUI
import UIKit

enum ControlType: String, Codable, CaseIterable { case playStation = "PlayStation", xbox = "Xbox", keyboardMouse = "Keyboard & Mouse" }
enum TouchVisibility: String, Codable, CaseIterable { case autoHide = "Auto-Hide", alwaysShow = "Always Show", alwaysHidden = "Always Hidden" }
enum GuestPermission: String, Codable, CaseIterable { case view = "View", control = "Control" }

struct AppSettings: Codable, Equatable {
    // Video
    var quality = "1080p60"
    /// Real enhancement (FrameEnhancer). Defaults:
    /// upscale MetalFX (best iOS upscaler, user-set 2026-12-23),
    /// framegen Optical Flow · 120 (best iOS framegen, user-set
    /// 2026-12-23), target 120, motion vectors Off,
    /// auto-disable if slow On.
    var upscale = "MetalFX"; var frameGen = "Optical Flow · 120"
    /// One-time migration marker: saves from before MetalFX became
    /// the default carry upscale="Sharp" (the old default); flip
    /// those to MetalFX once, then respect whatever the user picks.
    var upscaleMetalFXDefault: Bool? = nil
    /// Same for framegen: saves from before Optical Flow became
    /// the default carry frameGen="Off" (or the old placeholder);
    /// flip those to Optical Flow · 120 once.
    var frameGenOpticalDefault: Bool? = nil
    var frameGenTarget: Int? = nil
    var frameGenTargetValue: Int { frameGenTarget ?? 120 }
    var motionVectors: Bool? = nil
    var motionVectorsOn: Bool { motionVectors ?? false }
    var autoDisableSlow: Bool? = nil
    var autoDisableSlowOn: Bool { autoDisableSlow ?? true }
    /// Host-only stream codec. Optional so settings saved before this
    /// row existed still decode (missing key -> default H.265,
    /// user-set 2026-12-23: smaller/cleaner, HDR-capable).
    var codec: String? = "H.265"
    var codecName: String { codec ?? "H.265" }
    /// One-time migration marker: saves from before H.265 became
    /// the default carry codec="H.264" (the old default); flip
    /// those to H.265 once, then respect whatever the user picks.
    var codecH265Default: Bool? = nil
    /// Video aspect: "16:9" (default, black bars) / "Fill" (crop) / "Stretch".
    var aspect: String? = "16:9"
    var aspectName: String { aspect ?? "16:9" }
    /// HDR: real — requests the PS5 H.265 HDR stream (codec 2)
    /// regardless of the Codec row, BT.2020/PQ tagged + tonemapped
    /// in the enhancer. Default OFF (opt in; HDR
    /// tonemapping is separate from the H.265 codec default). Migration flips the old fake-default On.
    var hdr = false; var hdrRealDefault: Bool? = nil
    var statsOverlay = false; var inputDelayCompensation = true
    /// Picture in Picture for the stream/guest video. Optional
    /// nil = ON (including old saves); PiP button + auto-PiP on
    /// backgrounding only when on.
    var pictureInPicture: Bool? = nil
    var pictureInPictureOn: Bool { pictureInPicture ?? true }
    /// Guest display name shown in host request/queue. Empty =
    /// device name.
    var displayName: String? = nil
    var displayNameValue: String {
        let n = (displayName ?? "").trimmingCharacters(in: .whitespaces)
        return n.isEmpty ? UIDevice.current.name : String(n.prefix(24))
    }
    /// Debug stream log over the video (Takion/network lines).
    /// Optional + nil-default = OFF even for settings saved before
    /// this row existed; logs still collect for the connecting/
    /// failed panel. Turn on in Video tab only when debugging.
    var streamLog: Bool? = nil
    var streamLogShown: Bool { streamLog ?? false }
    /// Guest-video jitter buffer (hold/reorder window on the guest)
    /// and FEC parity on forwarded guest video. Optional nil =
    /// ON, including for settings saved before these rows existed.
    var jitterBuffer: Bool? = nil
    var jitterBufferOn: Bool { jitterBuffer ?? true }
    var fec: Bool? = nil
    var fecOn: Bool { fec ?? true }
    /// QoS/DSCP marking (EF) on guest media + input sockets so
    /// routers/WiFi prioritize them. Optional nil = ON.
    var qosMarking: Bool? = nil
    var qosMarkingOn: Bool { qosMarking ?? true }
    // Controller
    var vibrationStrength = 10.0
    /// Adaptive triggers to guest DualSense (default ON).
    var adaptiveTriggers: Bool? = nil
    var adaptiveTriggersOn: Bool { adaptiveTriggers ?? true }
    var deadzoneLeft = 4.0; var deadzoneRight = 4.0; var menuHaptics = 7.0
    // Audio
    var voiceChat = false; var gameVolume = 8.0; var microphone = "iPhone Microphone"
    var micVolume = 7.0; var menuSoundVolume = 8.0
    // Controls
    var controlType: ControlType = .playStation
    var buttonSize = 7.0; var buttonOpacity = 8.0; var leftHandedFlip = false
    var touchVisibility: TouchVisibility = .autoHide
    /// Touchpad swipe: drag on empty screen area = DualSense
    /// touchpad finger (real touch coords to the PS5). OFF by
    /// default (user-set 2026-12-23) — opt in, empty-area drags
    /// otherwise do nothing.
    var touchpadSwipe: Bool? = nil
    var touchpadSwipeOn: Bool { touchpadSwipe ?? false }
    /// Mouse look for Keyboard & Mouse (movement = right stick).
    /// Opt-in, OFF by default; clicks always work in KBM mode.
    var mouseLook: Bool? = nil
    var mouseLookOn: Bool { mouseLook ?? false }
    // Turbo / macros (Controller tab). Both OFF by default.
    var turboEnabled: Bool? = nil
    var turboOn: Bool { turboEnabled ?? false }
    var turboButton: String? = nil
    var turboButtonName: String { turboButton ?? "Cross" }
    var turboRate: Int? = nil
    var turboRateValue: Int { turboRate ?? 10 }
    var macroEnabled: Bool? = nil
    var macroOn: Bool { macroEnabled ?? false }
    var macroPreset: String? = nil
    var macroPresetName: String { macroPreset ?? "Sprint Jump" }
    // Guest
    var reconnectAutoResume = true
    // Host
    var paired = false; var joinCode = ""; var guestInput = true; var pauseInput = false
    var guestPermission: GuestPermission = .control; var sessionTimerMinutes = 60
    var hostOverride = true; var autoNextGuest = true; var maxGuestsQueue = 10 // fixed, not a setting (1 playing + 10 waiting)
    var blockPSButton = true; var blockOptionsButton = true; var blockCaptureButton = true
    var backgroundHosting = true; var lowLatencyMode = true
    /// Discord Stream URL (host): voice-channel link preferred,
    /// invite fallback. Shared to queued guests as Watch on
    /// Discord. Optional so old saves decode; validated on save
    /// and again before sharing (DiscordWatchURL).
    var discordStreamURL: String? = nil
    var discordWatchURL: URL? { DiscordWatchURL.validated(discordStreamURL) }
    /// Host takeover: host grabs control back without kicking
    /// the guest. Guest input is dropped + guest UI shows
    /// "Host has control" until released. Optional, default off.
    var hostTakeover: Bool? = nil
    var hostTakeoverOn: Bool { hostTakeover ?? false }
    /// Stream quality preset label (Player Priority / Balanced /
    /// Discord Quality). Applying sets quality + codec rows.
    var streamPreset: String? = nil
    var streamPresetValue: StreamQualityPreset {
        StreamQualityPreset(rawValue: streamPreset ?? "") ?? .playerPriority
    }
    /// Banned guests (stable guest device id + name at ban time).
    /// Banned requests are denied before the approval popup.
    var bannedGuests: [BannedGuest]? = nil
    var bannedGuestList: [BannedGuest] { bannedGuests ?? [] }
    // Touch layout: legacy group centers seed the defaults; every
    // button is individually movable, saved normalized per control
    // id (see TouchLayout). Optional so old saved settings decode.
    var dpadCenter = CGPoint(x: 0.125, y: 0.44); var faceCenter = CGPoint(x: 0.875, y: 0.44)
    var leftStickCenter = CGPoint(x: 0.18, y: 0.735); var rightStickCenter = CGPoint(x: 0.74, y: 0.735)
    var buttonPositions: [String: CGPoint]? = nil
}

struct BannedGuest: Codable, Equatable, Identifiable {
    var id: String          // stable guest device id (not session id)
    var name: String
    var bannedAt: Date = Date()
}

/// Simulator screenshot seed: `-SRPScreen <name>` launch argument opens a
/// screen with the approved-preview example state (join code 4829-1357,
/// queue watch, guest request, code digits 482) so IPA-Test-Lab can
/// screenshot every tab/popup/editor and compare against the previews.
/// Normal launches never fake a session.
enum PreviewSeed {
    static var screen: String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-SRPScreen"), i + 1 < args.count else { return nil }
        return args[i + 1]
    }
    static var enabled: Bool { screen != nil }
}

@MainActor final class SettingsStore: ObservableObject {
    @Published var s: AppSettings { didSet { save() } }
    @Published var micEnabled: Bool {
        didSet { UserDefaults.standard.set(micEnabled, forKey: "squirtleRemotePlay.micEnabled") }
    }
    private let key = "squirtleRemotePlay.settings.v1"
    init() {
        micEnabled = UserDefaults.standard.object(forKey: "squirtleRemotePlay.micEnabled") as? Bool ?? true
        if PreviewSeed.enabled {
            var v = AppSettings()
            v.paired = true
            v.joinCode = JoinCode.previewSeed
            s = v
        } else if let d = UserDefaults.standard.data(forKey: key),
           var v = try? JSONDecoder().decode(AppSettings.self, from: d) {
            // Pre-real-framegen saves carry the placeholder
            // "Motion · 120" (frameGenTarget still nil); saves
            // from before Optical Flow became the default carry
            // frameGen="Off". Flip both to the new default once,
            // then respect whatever the user picks.
            if v.frameGenOpticalDefault == nil {
                if v.frameGen == "Off" || v.frameGenTarget == nil {
                    v.frameGen = "Optical Flow · 120"
                    if v.frameGenTarget == nil { v.frameGenTarget = 120 }
                }
                v.frameGenOpticalDefault = true
            }
            if v.hdrRealDefault == nil {
                // HDR was a placeholder defaulting On while doing
                // nothing on H.264; real HDR forces H.265, so the
                // old default must not silently switch codecs.
                v.hdr = false
                v.hdrRealDefault = true
            }
            if v.codecH265Default == nil {
                if v.codec == nil || v.codec == "H.264" { v.codec = "H.265" }
                v.codecH265Default = true
            }
            if v.upscaleMetalFXDefault == nil {
                if v.upscale == "Sharp" { v.upscale = "MetalFX" }
                v.upscaleMetalFXDefault = true
            }
            v.maxGuestsQueue = RelayQueue.maxWaiting
            // Numeric join codes: a saved grouped code canonicalizes
            // to the same digits; a legacy SQRT-XXXXXX or invalid
            // host code is regenerated numeric (old code dies).
            // Empty stays empty (Generate flow unchanged).
            if !v.joinCode.isEmpty {
                if let code = JoinCode.canonicalize(v.joinCode),
                   JoinCode.isNumeric(code) {
                    v.joinCode = code
                } else {
                    v.joinCode = JoinCode.generate()
                }
            }
            v.sessionTimerMinutes =
                TurnTimer.validatedMinutes(v.sessionTimerMinutes)
            // Saved guest code: store canonical (legacy kept for
            // transition joins); drop anything unparseable.
            if let saved = UserDefaults.standard.string(forKey: "guestJoinCode") {
                if let code = JoinCode.canonicalize(saved) {
                    UserDefaults.standard.set(code, forKey: "guestJoinCode")
                } else {
                    UserDefaults.standard.removeObject(forKey: "guestJoinCode")
                }
            }
            s = v
        }
        else { s = AppSettings() }
    }
    private func save() {
        if let d = try? JSONEncoder().encode(s) { UserDefaults.standard.set(d, forKey: key) }
    }
    /// Join codes never expire; refreshing instantly invalidates the old code.
    /// New codes are 8 digits (CSPRNG, leading zeros kept), stored
    /// canonical and shown grouped 1234-5678 (see JoinCode).
    func refreshJoinCode() {
        s.joinCode = JoinCode.generate()
    }
    func banGuest(id: String, name: String) {
        var list = s.bannedGuestList
        list.removeAll { $0.id == id }
        list.append(BannedGuest(id: id, name: name))
        s.bannedGuests = list
    }
    func unbanGuest(id: String) {
        s.bannedGuests = s.bannedGuestList.filter { $0.id != id }
    }
    func resetLayout() {
        let d = AppSettings()
        s.dpadCenter = d.dpadCenter; s.faceCenter = d.faceCenter
        s.leftStickCenter = d.leftStickCenter; s.rightStickCenter = d.rightStickCenter
        s.buttonPositions = nil
    }
}
