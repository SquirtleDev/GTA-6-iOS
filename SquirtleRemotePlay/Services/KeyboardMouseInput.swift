import Foundation
#if canImport(GameController)
import GameController
#endif

/// Real Keyboard & Mouse input (was diagram-only): hardware
/// keyboard + mouse via GameController, mapped to the GTA preset
/// from the control-scheme screen / Squirtle Dashboard:
///   WASD move · IJKL look · Shift sprint · double-tap W sprint
///   Space/Enter Cross (jump) · Ctrl Circle (crouch)
///   R Square (reload) · E Triangle (enter/exit) · Q R1 (cover)
///   Z L2 (aim) · C R2 (shoot) · arrows D-pad (phone etc.)
///   Backspace/Delete Circle · Esc Options · Tab Touchpad
///   Mouse: left click R2, right click L2, middle R3,
///   movement = right stick ONLY when Mouse Look is on
///   (opt-in, off by default), wheel = L1/R1 weapon pulses.
/// Only active while Control Type = Keyboard & Mouse; checked
/// per event so switching type mid-stream takes effect at once.
final class KeyboardMouseInput {
    var onState: ((ControllerState) -> Void)?
    private var pressed: Set<GCKeyCode> = []
    private var mouseButtons: UInt32 = 0
    private var mouseL2 = false
    private var mouseR2 = false
    private var lookX: Float = 0
    private var lookY: Float = 0
    private var decayTimer: Timer?
    private var wheelPulse: UInt32 = 0
    private var lastWTapAt = Date.distantPast
    private var doubleWSprint = false
    private var observers: [NSObjectProtocol] = []
    private var running = false

    func start() {
        guard !running else { return }
        running = true
        #if canImport(GameController)
        attachKeyboard()
        attachMouse()
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: .GCKeyboardDidConnect, object: nil, queue: .main) { [weak self] _ in
            self?.attachKeyboard()
        })
        observers.append(center.addObserver(
            forName: .GCMouseDidConnect, object: nil, queue: .main) { [weak self] _ in
            self?.attachMouse()
        })
        observers.append(center.addObserver(
            forName: .GCMouseDidBecomeCurrent, object: nil, queue: .main) { [weak self] _ in
            self?.attachMouse()
        })
        #endif
    }

    func stop() {
        running = false
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        decayTimer?.invalidate(); decayTimer = nil
        pressed = []; mouseButtons = 0; mouseL2 = false; mouseR2 = false
        lookX = 0; lookY = 0; wheelPulse = 0; doubleWSprint = false
        #if canImport(GameController)
        GCKeyboard.coalesced?.keyboardInput?.keyChangedHandler = nil
        GCMouse.current?.mouseInput?.mouseMovedHandler = nil
        #endif
        onState?(.idle)
    }

    #if canImport(GameController)
    private func attachKeyboard() {
        guard running, let input = GCKeyboard.coalesced?.keyboardInput else { return }
        input.keyChangedHandler = { [weak self] _, _, keyCode, pressed in
            guard let self, self.running else { return }
            if pressed {
                if keyCode == .keyW, !self.pressed.contains(.keyW) {
                    // Double-tap W = sprint while W stays held.
                    self.doubleWSprint =
                        Date().timeIntervalSince(self.lastWTapAt) < 0.35
                    self.lastWTapAt = Date()
                }
                self.pressed.insert(keyCode)
            } else {
                self.pressed.remove(keyCode)
                if keyCode == .keyW { self.doubleWSprint = false }
            }
            self.emit()
        }
    }

    private func attachMouse() {
        guard running, let input = GCMouse.current?.mouseInput else { return }
        input.leftButton.pressedChangedHandler = { [weak self] _, _, pressed in
            self?.mouseR2 = pressed; self?.emit()
        }
        input.rightButton?.pressedChangedHandler = { [weak self] _, _, pressed in
            self?.mouseL2 = pressed; self?.emit()
        }
        input.middleButton?.pressedChangedHandler = { [weak self] _, _, pressed in
            guard let self else { return }
            if pressed { self.mouseButtons |= ChiakiButton.r3.rawValue }
            else { self.mouseButtons &= ~ChiakiButton.r3.rawValue }
            self.emit()
        }
        input.mouseMovedHandler = { [weak self] _, deltaX, deltaY in
            guard let self, self.running,
                  InputEffectsConfig.current().mouseLookOn else { return }
            // Raw deltas -> right-stick deflection, decayed by
            // timer so stopping the mouse centers the stick.
            self.lookX = max(-1, min(1, self.lookX + deltaX * 0.02))
            self.lookY = max(-1, min(1, self.lookY + deltaY * 0.02))
            self.emit()
            self.startDecay()
        }
        input.scroll.valueChangedHandler = { [weak self] _, xValue, yValue in
            guard let self, abs(yValue) > 0.5 else { return }
            // Wheel up/down = weapon next/prev (R1/L1 pulse).
            self.wheelPulse = (yValue > 0 ? ChiakiButton.r1 : ChiakiButton.l1).rawValue
            self.emit()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                self?.wheelPulse = 0
                self?.emit()
            }
            _ = xValue
        }
    }
    #endif

    private func startDecay() {
        guard decayTimer == nil else { return }
        decayTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60,
                                          repeats: true) { [weak self] _ in
            guard let self else { return }
            self.lookX *= 0.72
            self.lookY *= 0.72
            if abs(self.lookX) < 0.02 { self.lookX = 0 }
            if abs(self.lookY) < 0.02 { self.lookY = 0 }
            self.emit()
            if self.lookX == 0, self.lookY == 0 {
                self.decayTimer?.invalidate(); self.decayTimer = nil
            }
        }
    }

    private func emit() {
        guard running else { return }
        guard InputEffectsConfig.current().kbmSelected else {
            onState?(.idle)
            return
        }
        onState?(Self.state(pressed: pressed, mouseButtons: mouseButtons | wheelPulse,
                            mouseL2: mouseL2, mouseR2: mouseR2,
                            lookX: lookX, lookY: lookY,
                            doubleWSprint: doubleWSprint))
    }

    /// Pure mapping, unit-testable without hardware.
    static func state(pressed: Set<GCKeyCode>, mouseButtons: UInt32 = 0,
                      mouseL2: Bool = false, mouseR2: Bool = false,
                      lookX: Float = 0, lookY: Float = 0,
                      doubleWSprint: Bool = false) -> ControllerState {
        func down(_ codes: GCKeyCode...) -> Bool {
            codes.contains { pressed.contains($0) }
        }
        var buttons: UInt32 = mouseButtons
        func press(_ held: Bool, _ button: ChiakiButton) {
            if held { buttons |= button.rawValue }
        }
        press(down(.spacebar, .returnOrEnter), .cross)
        press(down(.leftControl, .rightControl, .deleteOrBackspace), .circle)
        press(down(.keyR), .square)
        press(down(.keyE), .triangle)
        press(down(.keyQ), .r1)
        press(down(.keyF), .l1)
        press(down(.leftShift, .rightShift) || doubleWSprint, .l3)
        press(down(.upArrow), .dpadUp)
        press(down(.downArrow), .dpadDown)
        press(down(.leftArrow), .dpadLeft)
        press(down(.rightArrow), .dpadRight)
        press(down(.escape), .options)
        press(down(.tab), .touchpad)
        func axis(_ negative: Bool, _ positive: Bool) -> Int16 {
            negative == positive ? 0 : (positive ? 32767 : -32767)
        }
        // IJKL look adds to mouse look, clamped.
        var rx = lookX, ry = lookY
        if down(.keyJ) { rx -= 1 }
        if down(.keyL) { rx += 1 }
        if down(.keyI) { ry -= 1 }
        if down(.keyK) { ry += 1 }
        rx = max(-1, min(1, rx)); ry = max(-1, min(1, ry))
        return ControllerState(
            buttons: buttons,
            leftX: axis(down(.keyA), down(.keyD)),
            leftY: axis(down(.keyW), down(.keyS)),
            rightX: Int16(clamping: Int(rx * 32767)),
            rightY: Int16(clamping: Int(ry * 32767)),
            l2: (down(.keyZ) || mouseL2) ? 255 : 0,
            r2: (down(.keyC) || mouseR2) ? 255 : 0)
    }
}
