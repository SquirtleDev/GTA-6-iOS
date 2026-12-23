import Foundation
#if canImport(GameController)
import GameController
#endif

/// Controller menu navigation, GTA-reference style:
///   D-pad / left stick  move selection (hold to repeat)
///   L1 / R1             switch tabs
///   Left / Right        adjust the selected value
///   Cross (A)           select / activate / adjust +
///   Circle (B)          back / cancel
///   Square (X)          footer action (restore default / copy code)
///   Triangle (Y)        footer action (restore all / refresh code)
/// Finger input is untouched — this only adds a parallel path.
/// While streaming, ContentView's handler ignores intents so the pad
/// drives the PS5, not the menu behind it. Popups register a handler
/// that takes priority over the menu handler while open.
enum MenuIntent: Equatable {
    case up, down, left, right, l1, r1, cross, circle, square, triangle
}

/// Pure navigation math, harness-tested on Linux (no GameController).
enum MenuNavLogic {
    /// Row movement wraps top<->bottom like the GTA menus.
    static func movedRow(current: Int, delta: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return ((current + delta) % count + count) % count
    }
    /// Tab movement wraps (matches the existing L1/R1 tap chips).
    static func movedTab(current: Int, delta: Int, count: Int) -> Int {
        movedRow(current: current, delta: delta, count: count)
    }
    /// Cycle options wrap in both directions (left goes backwards,
    /// unlike the old tap-only forward cycle).
    static func cycledIndex(current: Int, delta: Int, count: Int) -> Int {
        movedRow(current: current, delta: delta, count: count)
    }
    /// Sliders are 0...10 in steps of 1, clamped (no wrap).
    static func adjustedSlider(value: Double, delta: Int) -> Double {
        min(10, max(0, value + Double(delta)))
    }
    /// Toggle adjust is directional: Right = On, Left = Off.
    /// Returns nil when already in that state (boundary, no sound).
    static func toggled(current: Bool, delta: Int) -> Bool? {
        let want = delta > 0
        return want == current ? nil : want
    }
    /// Stick -> direction intent. GameController Y is up-positive.
    /// Dominant axis wins; deadzone 0.55 so menu drift never fires.
    static func stickIntent(x: Float, y: Float) -> MenuIntent? {
        let threshold: Float = 0.55
        if abs(y) >= abs(x) {
            if y > threshold { return .up }
            if y < -threshold { return .down }
        } else {
            if x > threshold { return .right }
            if x < -threshold { return .left }
        }
        return nil
    }
    /// Only directional intents auto-repeat while held.
    static func repeats(_ intent: MenuIntent) -> Bool {
        switch intent {
        case .up, .down, .left, .right: return true
        default: return false
        }
    }
}

final class MenuControllerNav {
    static let shared = MenuControllerNav()
    /// Menu handler (ContentView). Popup handler wins while a popup
    /// is open so Cross/Circle hit the popup, not the menu behind it.
    var onIntent: ((MenuIntent) -> Void)?
    var popupHandler: ((MenuIntent) -> Void)?

    private var started = false
    private var heldDirection: MenuIntent?
    private var repeatTimer: Timer?
    private var repeatDelay: TimeInterval = 0.38
    #if canImport(GameController)
    private var observers: [NSObjectProtocol] = []
    private var attached: Set<ObjectIdentifier> = []
    #endif

    func start() {
        guard !started else { return }
        started = true
        #if canImport(GameController)
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] note in
            if let c = note.object as? GCController { self?.attach(c) }
        })
        observers.append(center.addObserver(
            forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] note in
            if let c = note.object as? GCController {
                self?.attached.remove(ObjectIdentifier(c))
            }
            self?.endHold()
        })
        for c in GCController.controllers() { attach(c) }
        #endif
    }

    private func dispatch(_ intent: MenuIntent) {
        if let popupHandler { popupHandler(intent) }
        else { onIntent?(intent) }
    }

    /// Directional press: fire now, then repeat while held
    /// (0.38s initial delay, then every 0.13s — GTA menu feel).
    private func beginHold(_ intent: MenuIntent) {
        guard MenuNavLogic.repeats(intent) else { dispatch(intent); return }
        if heldDirection == intent { return }
        heldDirection = intent
        dispatch(intent)
        repeatTimer?.invalidate()
        repeatDelay = 0.38
        scheduleRepeat()
    }
    private func scheduleRepeat() {
        repeatTimer = Timer.scheduledTimer(withTimeInterval: repeatDelay, repeats: false) { [weak self] _ in
            guard let self, let dir = self.heldDirection else { return }
            self.dispatch(dir)
            self.repeatDelay = 0.13
            self.scheduleRepeat()
        }
    }
    private func endHold(_ intent: MenuIntent? = nil) {
        if let intent, heldDirection != intent { return }
        heldDirection = nil
        repeatTimer?.invalidate()
        repeatTimer = nil
    }

    #if canImport(GameController)
    private func attach(_ controller: GCController) {
        guard let pad = controller.extendedGamepad else { return }
        let id = ObjectIdentifier(controller)
        guard !attached.contains(id) else { return }
        attached.insert(id)
        // Per-button handlers only — pad.valueChangedHandler belongs
        // to ControllerInput (stream input) and is never touched here.
        func button(_ input: GCControllerButtonInput, _ intent: MenuIntent) {
            input.pressedChangedHandler = { [weak self] _, _, pressed in
                guard let self else { return }
                if pressed {
                    if MenuNavLogic.repeats(intent) { self.beginHold(intent) }
                    else { self.dispatch(intent) }
                } else if MenuNavLogic.repeats(intent) {
                    self.endHold(intent)
                }
            }
        }
        button(pad.dpad.up, .up)
        button(pad.dpad.down, .down)
        button(pad.dpad.left, .left)
        button(pad.dpad.right, .right)
        button(pad.leftShoulder, .l1)
        button(pad.rightShoulder, .r1)
        button(pad.buttonA, .cross)
        button(pad.buttonB, .circle)
        button(pad.buttonX, .square)
        button(pad.buttonY, .triangle)
        // Left stick moves selection too. valueChangedHandler on the
        // stick element is separate from the pad-level handler.
        pad.leftThumbstick.valueChangedHandler = { [weak self] stick, x, y in
            guard let self else { return }
            _ = stick
            if let intent = MenuNavLogic.stickIntent(x: x, y: y) {
                self.beginHold(intent)
            } else if let held = self.heldDirection,
                      [.up, .down, .left, .right].contains(held) {
                // Stick back inside deadzone ends the hold. A D-pad
                // hold in the same direction is indistinguishable
                // here; releasing the stick stopping repeat is the
                // safe behavior (next D-pad press re-fires).
                self.endHold(held)
            }
        }
    }
    #endif
}
