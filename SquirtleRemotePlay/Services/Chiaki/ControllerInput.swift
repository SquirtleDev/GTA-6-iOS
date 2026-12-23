import Foundation
#if canImport(GameController)
import GameController
#endif
#if canImport(CoreHaptics)
import CoreHaptics
#endif
import UIKit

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
    }

    var isControllerConnected: Bool {
        #if canImport(GameController)
        return !GCController.controllers().isEmpty
        #else
        return false
        #endif
    }

    private func emit() {
        let merged = physicalState.merged(with: touchState)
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

    /// Chiaki rumble: left = low-frequency motor, right = high-frequency,
    /// 0...255 each. Plays on the connected controller's haptics when
    /// available, else a phone impact scaled by the stronger motor.
    /// Adaptive triggers are NOT relayed (Remote Play exposes no real
    /// trigger force) — vibration only, per the approved design.
    func playRumble(left: UInt8, right: UInt8) {
        let strength = Double(max(left, right)) / 255.0 * vibrationStrength
        guard strength > 0.01 else { return }
        #if canImport(GameController) && canImport(CoreHaptics)
        if let controller = GCController.controllers().first,
           let haptics = controller.haptics,
           let engine = haptics.createEngine(withLocality: .default) {
            do {
                try engine.start()
                let intensity = CHHapticEventParameter(
                    parameterID: .hapticIntensity, value: Float(min(strength, 1)))
                let sharpness = CHHapticEventParameter(
                    parameterID: .hapticSharpness,
                    value: Float(Double(right) / 255.0))
                let event = CHHapticEvent(eventType: .hapticContinuous,
                                          parameters: [intensity, sharpness],
                                          relativeTime: 0, duration: 0.12)
                let pattern = try CHHapticPattern(events: [event], parameters: [])
                let player = try engine.makePlayer(with: pattern)
                try player.start(atTime: CHHapticTimeImmediate)
                return
            } catch {
                // fall through to phone haptics
            }
        }
        #endif
        DispatchQueue.main.async {
            let style: UIImpactFeedbackGenerator.FeedbackStyle =
                strength > 0.66 ? .heavy : (strength > 0.33 ? .medium : .light)
            UIImpactFeedbackGenerator(style: style).impactOccurred(
                intensity: CGFloat(min(strength, 1)))
        }
    }
}
