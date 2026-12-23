import Foundation
#if canImport(GameController)
import GameController
#endif
#if canImport(CoreHaptics)
import CoreHaptics
#endif
import UIKit
import AudioToolbox

/// Physical controller (GameController) + touch overlay -> ControllerState,
/// and rumble back out (controller haptics, phone haptics fallback).
///
/// Mapping (DualSense / Xbox / MFi extended gamepad):
///   A/Cross->Cross  B/Circle->Circle  X/Square->Square  Y/Triangle->Triangle
///   dpad, shoulders L1/R1, thumbstick clicks L3/R3,
///   buttonOptions (Share/Create) -> Share, buttonMenu -> Options,
///   buttonHome -> PS. Triggers are analog; the C seam adds the L2/R2
///   analog button bits when value > 0.
/// Sticks: GameController Y is up-positive, chiaki Y is down-positive,
/// so Y is inverted here. Deadzones come from settings and are applied
/// to the merged state before sending.
///
/// Touch overlay writes `touchState`; every change re-emits the merged
/// state. Not device-verified yet — see CHIAKI.md.
final class ControllerInput {
    var onState: ((ControllerState) -> Void)?
    var deadzoneLeftPercent: Double = 4
    var deadzoneRightPercent: Double = 4
    /// 0...1, from the Controller tab vibration strength.
    var vibrationStrength: Double = 1.0

    var touchState: ControllerState = .idle {
        didSet { emit() }
    }
    /// Approved guest's relayed input (host side), merged third.
    var guestState: ControllerState = .idle {
        didSet { emit() }
    }
    private var physicalState: ControllerState = .idle

    #if canImport(GameController)
    private var observers: [NSObjectProtocol] = []
    #endif

    func start() {
        #if canImport(GameController)
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] note in
            if let controller = note.object as? GCController { self?.attach(controller) }
        })
        observers.append(center.addObserver(
            forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] _ in
            self?.physicalState = .idle
            self?.emit()
        })
        for controller in GCController.controllers() { attach(controller) }
        #endif
    }

    func stop() {
        #if canImport(GameController)
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        #endif
        physicalState = .idle
        touchState = .idle
        stopRumble()
    }

    var isControllerConnected: Bool {
        #if canImport(GameController)
        return !GCController.controllers().isEmpty
        #else
        return false
        #endif
    }

    private func emit() {
        let merged = physicalState.merged(with: touchState).merged(with: guestState)
            .applyingDeadzone(leftPercent: deadzoneLeftPercent,
                              rightPercent: deadzoneRightPercent)
        onState?(merged)
    }

    #if canImport(GameController)
    private func attach(_ controller: GCController) {
        guard let pad = controller.extendedGamepad else { return }
        pad.valueChangedHandler = { [weak self] pad, _ in
            guard let self else { return }
            self.physicalState = Self.state(from: pad)
            self.emit()
        }
        physicalState = Self.state(from: pad)
        emit()
    }

    static func state(from pad: GCExtendedGamepad) -> ControllerState {
        var buttons: UInt32 = 0
        func press(_ pressed: Bool, _ button: ChiakiButton) {
            if pressed { buttons |= button.rawValue }
        }
        press(pad.buttonA.isPressed, .cross)
        press(pad.buttonB.isPressed, .circle)
        press(pad.buttonX.isPressed, .square)
        press(pad.buttonY.isPressed, .triangle)
        press(pad.dpad.left.isPressed, .dpadLeft)
        press(pad.dpad.right.isPressed, .dpadRight)
        press(pad.dpad.up.isPressed, .dpadUp)
        press(pad.dpad.down.isPressed, .dpadDown)
        press(pad.leftShoulder.isPressed, .l1)
        press(pad.rightShoulder.isPressed, .r1)
        press(pad.leftThumbstickButton?.isPressed ?? false, .l3)
        press(pad.rightThumbstickButton?.isPressed ?? false, .r3)
        press(pad.buttonOptions?.isPressed ?? false, .share)
        press(pad.buttonMenu.isPressed, .options)
        press(pad.buttonHome?.isPressed ?? false, .ps)
        func axis(_ v: Float) -> Int16 {
            Int16(clamping: Int((max(-1, min(1, v)) * 32767).rounded()))
        }
        func trigger(_ v: Float) -> UInt8 {
            UInt8(clamping: Int((max(0, min(1, v)) * 255).rounded()))
        }
        return ControllerState(
            buttons: buttons,
            leftX: axis(pad.leftThumbstick.xAxis.value),
            leftY: axis(-pad.leftThumbstick.yAxis.value),
            rightX: axis(pad.rightThumbstick.xAxis.value),
            rightY: axis(-pad.rightThumbstick.yAxis.value),
            l2: trigger(pad.leftTrigger.value),
            r2: trigger(pad.rightTrigger.value))
    }
    #endif

    // MARK: Rumble out

    // Retained haptics state. The old code created a CHHapticEngine as a
    // local per rumble event and let it deallocate on return, killing
    // playback instantly (no vibration on device). Engine + player now
    // live here; one continuous event whose intensity/sharpness are
    // updated per chiaki rumble event, stopped when motors hit zero.
    #if canImport(CoreHaptics)
    private var hapticEngine: CHHapticEngine?
    private var hapticPlayer: CHHapticAdvancedPatternPlayer?
    private var hapticOnController = false
    #endif
    private var fallbackTimer: Timer?
    private var fallbackGenerator: UIImpactFeedbackGenerator?
    private var fallbackStrength: Double = 0

    /// Chiaki rumble: left = low-frequency motor, right = high-frequency,
    /// 0...255 each. Plays on the connected controller's haptics when
    /// available, else the phone's. Adaptive triggers are NOT relayed
    /// (Remote Play exposes no real trigger force) — vibration only.
    /// Diagnostics: throttled log line per rumble burst (stream log).
    var onRumbleLog: ((String) -> Void)?
    private var lastRumbleLog = Date.distantPast
    private var rumbleEventCount = 0
    private var rumbleGeneration = 0

    func playRumble(left: UInt8, right: UInt8) {
        rumbleEventCount += 1
        let raw = Double(max(left, right)) / 255.0
        // Game motors are often small values (30/255); sqrt curve +
        // floor so a real rumble is actually felt on the phone.
        let strength = raw <= 0 ? 0
            : min(1, max(0.35, raw.squareRoot())) * vibrationStrength
        if Date().timeIntervalSince(lastRumbleLog) > 2 {
            lastRumbleLog = Date()
            onRumbleLog?("rumble L\(left) R\(right) -> \(String(format: "%.2f", strength)) (events \(rumbleEventCount))")
        }
        if strength <= 0.01 { DispatchQueue.main.async { [weak self] in self?.stopRumble() }; return }
        let sharpness = Double(right) / 255.0
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.updateRumble(strength: min(strength, 1), sharpness: sharpness)
            // DualSense haptics silence is never transmitted (no
            // zero packet when the effect ends), so without this
            // watchdog the impact timer would buzz forever after
            // the last nonzero frame. Haptics frames land ~100/s
            // while active; 0.35s of silence = effect over.
            self.rumbleGeneration += 1
            let gen = self.rumbleGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                if self?.rumbleGeneration == gen { self?.stopRumble() }
            }
        }
    }

    // Retained generators/engine for the test buzz. A local generator
    // can deallocate before its delayed impacts fire, and a lone
    // impact path can be silenced by system haptics settings, so the
    // test fires EVERY path at once: classic system vibrate,
    // notification generator, retained heavy impacts, and a retained
    // CoreHaptics engine with playsHapticsOnly (no audio-session
    // dependency — the stream's .playback session must not gate it).
    private var testImpact: UIImpactFeedbackGenerator?
    private var testNotify: UINotificationFeedbackGenerator?
    #if canImport(CoreHaptics)
    private var testEngine: CHHapticEngine?
    #endif

    /// One unmistakable buzz: proves the phone haptics path on connect
    /// even if the game never sends rumble. Ignores vibrationStrength
    /// on purpose — if this is not felt, it is not the slider.
    func testRumble() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            #if canImport(CoreHaptics)
            let caps = CHHapticEngine.capabilitiesForHardware()
            self.onRumbleLog?("test vibration (strength setting \(String(format: "%.2f", self.vibrationStrength)), haptics supported \(caps.supportsHaptics))")
            #else
            self.onRumbleLog?("test vibration (strength setting \(String(format: "%.2f", self.vibrationStrength)))")
            #endif
            AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
            let notify = UINotificationFeedbackGenerator()
            notify.prepare()
            notify.notificationOccurred(.error)
            self.testNotify = notify
            let impact = UIImpactFeedbackGenerator(style: .heavy)
            impact.prepare()
            self.testImpact = impact
            for i in 0..<5 {
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.22) { [weak self] in
                    self?.testImpact?.impactOccurred(intensity: 1.0)
                    self?.testImpact?.prepare()
                    if i == 2 { AudioServicesPlaySystemSound(kSystemSoundID_Vibrate) }
                }
            }
            #if canImport(CoreHaptics)
            do {
                if self.testEngine == nil {
                    let engine = try CHHapticEngine()
                    engine.playsHapticsOnly = true
                    engine.isAutoShutdownEnabled = false
                    self.testEngine = engine
                }
                try self.testEngine?.start()
                let events = (0..<3).map { i in
                    CHHapticEvent(eventType: .hapticContinuous,
                                  parameters: [
                                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 1.0),
                                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.4),
                                  ],
                                  relativeTime: Double(i) * 0.3, duration: 0.22)
                }
                let pattern = try CHHapticPattern(events: events, parameters: [])
                let player = try self.testEngine?.makePlayer(with: pattern)
                try player?.start(atTime: CHHapticTimeImmediate)
            } catch {
                self.onRumbleLog?("test vibration CoreHaptics failed: \(error.localizedDescription)")
            }
            #endif
        }
    }

    private func updateRumble(strength: Double, sharpness: Double) {
        // Physical controller connected: CoreHaptics on its motors.
        // Phone-only: repeated heavy impact generator — the same path
        // as the touch-button ticks that ARE felt on device. The old
        // phone CoreHaptics continuous player was silent on device
        // (audio-session/silent-switch interaction), so it is no
        // longer the phone path.
        #if canImport(CoreHaptics) && canImport(GameController)
        if GCController.controllers().first?.haptics != nil {
            do {
                try ensureHapticEngine()
                if let player = hapticPlayer {
                    try player.sendParameters([
                        CHHapticDynamicParameter(parameterID: .hapticIntensityControl,
                                                 value: Float(strength), relativeTime: 0),
                        CHHapticDynamicParameter(parameterID: .hapticSharpnessControl,
                                                 value: Float(sharpness), relativeTime: 0),
                    ], atTime: CHHapticTimeImmediate)
                    // No return: phone impacts below ALSO fire, so a
                    // connected-but-silent controller can't swallow
                    // all vibration.
                }
            } catch {
                // fall through to impact generator
            }
        }
        #endif
        fallbackStrength = strength
        if fallbackTimer == nil {
            let generator = UIImpactFeedbackGenerator(style: .heavy)
            generator.prepare()
            generator.impactOccurred(intensity: CGFloat(strength))
            fallbackGenerator = generator
            fallbackTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
                guard let self, self.fallbackStrength > 0.01 else { return }
                self.fallbackGenerator?.impactOccurred(intensity: CGFloat(self.fallbackStrength))
                self.fallbackGenerator?.prepare()
            }
        }
    }

    #if canImport(CoreHaptics)
    private func ensureHapticEngine() throws {
        // Prefer the physical controller's motors; recreate if the
        // controller appeared/disappeared since the engine was made.
        var wantController = false
        var controllerEngine: CHHapticEngine?
        #if canImport(GameController)
        if let controller = GCController.controllers().first, let haptics = controller.haptics {
            wantController = true
            if hapticEngine == nil || !hapticOnController {
                controllerEngine = haptics.createEngine(withLocality: .default)
            }
        }
        #endif
        if hapticEngine != nil && hapticOnController == wantController && hapticPlayer != nil {
            try hapticEngine?.start()
            return
        }
        stopRumble()
        let engine = try controllerEngine ?? CHHapticEngine()
        // Haptics must not depend on the audio session: the stream
        // runs .playback, and a session-gated engine stays silent.
        engine.playsHapticsOnly = true
        engine.isAutoShutdownEnabled = false
        engine.resetHandler = { [weak self] in
            try? self?.hapticEngine?.start()
            try? self?.hapticPlayer?.start(atTime: CHHapticTimeImmediate)
        }
        try engine.start()
        let event = CHHapticEvent(
            eventType: .hapticContinuous,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.5),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.5),
            ],
            relativeTime: 0, duration: 3600)
        let pattern = try CHHapticPattern(events: [event], parameters: [])
        let player = try engine.makeAdvancedPlayer(with: pattern)
        player.loopEnabled = true
        try player.start(atTime: CHHapticTimeImmediate)
        hapticEngine = engine
        hapticPlayer = player
        hapticOnController = wantController
    }
    #endif

    func stopRumble() {
        #if canImport(CoreHaptics)
        try? hapticPlayer?.stop(atTime: CHHapticTimeImmediate)
        hapticPlayer = nil
        hapticEngine?.stop()
        hapticEngine = nil
        hapticOnController = false
        #endif
        fallbackTimer?.invalidate()
        fallbackTimer = nil
        fallbackGenerator = nil
        fallbackStrength = 0
    }
}
