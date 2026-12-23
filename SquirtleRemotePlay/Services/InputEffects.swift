import Foundation

// MARK: - Turbo + macros (real, OFF by default)
//
// Turbo: while the chosen button is held (touch, pad, KBM or
// guest), it pulses at the chosen rate instead of staying held.
// Applied in ControllerInput.emit (host) and RelayService input
// publish (guest), so every source gets it. A timer re-emits
// while the button is held — without it a steady hold would
// never toggle.
//
// Macros: preset button/stick sequences run through the same
// ControllerState path as real input (host: merged in
// StreamView, guest: merged before relay). Triggered by the
// MACRO pill on the stream/guest screens when Macro is on.

/// Settings snapshot read straight from persisted JSON, like
/// EnhanceConfig.current — input paths have no settings plumbing.
struct InputEffectsConfig: Equatable {
    var turboOn = false
    var turboButton = "Cross"
    var turboRate = 10          // pulses per second
    var macroOn = false
    var macroPreset = "Sprint Jump"
    var touchpadSwipeOn = false // OFF by default, user-set
    var mouseLookOn = false
    var kbmSelected = false

    static func current() -> InputEffectsConfig {
        var c = InputEffectsConfig()
        guard let d = UserDefaults.standard.data(forKey: "squirtleRemotePlay.settings.v1"),
              let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
        else { return c }
        if let v = obj["turboEnabled"] as? NSNumber { c.turboOn = v.boolValue }
        if let v = obj["turboButton"] as? String { c.turboButton = v }
        if let v = obj["turboRate"] as? NSNumber { c.turboRate = v.intValue }
        if let v = obj["macroEnabled"] as? NSNumber { c.macroOn = v.boolValue }
        if let v = obj["macroPreset"] as? String { c.macroPreset = v }
        if let v = obj["touchpadSwipe"] as? NSNumber { c.touchpadSwipeOn = v.boolValue }
        if let v = obj["mouseLook"] as? NSNumber { c.mouseLookOn = v.boolValue }
        if let v = obj["controlType"] as? String {
            c.kbmSelected = v == ControlType.keyboardMouse.rawValue
        }
        return c
    }

    var turboBit: UInt32 {
        switch turboButton {
        case "Circle": return ChiakiButton.circle.rawValue
        case "Square": return ChiakiButton.square.rawValue
        case "Triangle": return ChiakiButton.triangle.rawValue
        case "L1": return ChiakiButton.l1.rawValue
        case "R1": return ChiakiButton.r1.rawValue
        default: return ChiakiButton.cross.rawValue
        }
    }
    static let turboButtons = ["Cross", "Circle", "Square", "Triangle", "L1", "R1"]
    static let turboRates = [5, 10, 15, 20]
}

/// Pure turbo transform: phase from wall time so host/guest and
/// heartbeat resends all pulse consistently. Held trigger turbo
/// (L2/R2 names are not offered) — buttons only.
enum Turbo {
    static func apply(_ state: ControllerState, config: InputEffectsConfig,
                      now: Double = Date().timeIntervalSince1970) -> ControllerState {
        guard config.turboOn else { return state }
        let bit = config.turboBit
        guard state.buttons & bit != 0 else { return state }
        let rate = Double(max(1, min(30, config.turboRate)))
        // 50% duty: on for half the period, off for half.
        let phase = (now * rate).truncatingRemainder(dividingBy: 1)
        var out = state
        if phase >= 0.5 { out.buttons &= ~bit }
        return out
    }
    static func isHeld(_ state: ControllerState, config: InputEffectsConfig) -> Bool {
        config.turboOn && state.buttons & config.turboBit != 0
    }
}

struct MacroStep: Equatable {
    var buttons: UInt32 = 0
    var leftX: Int16 = 0; var leftY: Int16 = 0
    var rightX: Int16 = 0; var rightY: Int16 = 0
    var l2: UInt8 = 0; var r2: UInt8 = 0
    var seconds: Double
    var state: ControllerState {
        ControllerState(buttons: buttons, leftX: leftX, leftY: leftY,
                        rightX: rightX, rightY: rightY, l2: l2, r2: r2)
    }
}

enum MacroPresets {
    static let names = ["Sprint Jump", "Aim + Shoot", "Dodge Roll",
                        "Weapon Wheel", "Phone", "Crouch Spam"]
    static func steps(for name: String) -> [MacroStep] {
        let b = { (button: ChiakiButton) in button.rawValue }
        switch name {
        case "Aim + Shoot":
            return [MacroStep(l2: 255, seconds: 0.25),
                    MacroStep(l2: 255, r2: 255, seconds: 0.35),
                    MacroStep(seconds: 0.05)]
        case "Dodge Roll":
            return [MacroStep(buttons: b(.circle), leftX: -32767, seconds: 0.3),
                    MacroStep(seconds: 0.05)]
        case "Weapon Wheel":
            return [MacroStep(buttons: b(.l1), seconds: 0.8),
                    MacroStep(seconds: 0.05)]
        case "Phone":
            return [MacroStep(buttons: b(.dpadUp), seconds: 0.15),
                    MacroStep(seconds: 0.05)]
        case "Crouch Spam":
            return (0..<4).flatMap { _ in
                [MacroStep(buttons: b(.circle), seconds: 0.12),
                 MacroStep(seconds: 0.12)]
            }
        default: // Sprint Jump
            return [MacroStep(buttons: b(.l3), leftY: -32767, seconds: 0.3),
                    MacroStep(buttons: b(.l3) | b(.cross), leftY: -32767, seconds: 0.2),
                    MacroStep(seconds: 0.05)]
        }
    }
}

/// Runs a macro sequence, emitting merged-ready states.
/// Main-queue timers; stop() always emits idle so nothing sticks.
final class MacroRunner {
    var onState: ((ControllerState) -> Void)?
    private(set) var running = false
    private var task: Task<Void, Never>?

    func run(preset: String) {
        stop(emitIdle: false)
        running = true
        let steps = MacroPresets.steps(for: preset)
        task = Task { @MainActor [weak self] in
            for step in steps {
                guard let self, !Task.isCancelled else { return }
                self.onState?(step.state)
                try? await Task.sleep(
                    nanoseconds: UInt64(step.seconds * 1_000_000_000))
            }
            guard let self, !Task.isCancelled else { return }
            self.running = false
            self.onState?(.idle)
        }
    }
    func stop(emitIdle: Bool = true) {
        task?.cancel(); task = nil
        if running, emitIdle { onState?(.idle) }
        running = false
    }
}
