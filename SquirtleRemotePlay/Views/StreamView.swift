import SwiftUI
import AVFoundation
import QuartzCore

/// M4 local stream: wake/connect paired PS5, decode layer, audio via
/// bridge, physical controller + touch overlay, rumble.
/// Touch overlay uses the EXACT saved Controls customization layout
/// (same centers/sizes/opacity/labels as TouchEditorView) — never a
/// hardcoded arrangement. Gameplay never obscured: status only while
/// connecting/failed, touch controls translucent + hideable.
struct StreamView: View {
    @EnvironmentObject var store: SettingsStore
    @Environment(\.dismiss) var dismiss
    @State private var status = "Searching for your PS5…"
    @State private var failed = false
    @State private var connected = false
    @State private var showTouch = true
    @State private var touchAutoVisible = true
    @State private var lastTouchAt = Date()
    @State private var touch = ControllerState.idle
    @State private var pressed: Set<UInt32> = []
    @State private var pressedPills: Set<String> = []
    @State private var activeSticks: Set<String> = []
    @State private var loginPIN = ""
    @State private var needsPIN = false
    @State private var logs: [String] = []

    private var xbox: Bool { store.s.controlType == .xbox }
    private var scale: CGFloat { CGFloat(store.s.buttonSize) / 7 }
    private var opacity: Double { store.s.buttonOpacity / 10 }
    private var touchShown: Bool {
        showTouch && connected && store.s.touchVisibility != .alwaysHidden &&
            (store.s.touchVisibility != .autoHide || touchAutoVisible)
    }

    var body: some View {
        GeometryReader { g in
            let s = S(g.size)
            ZStack {
                Color.black.ignoresSafeArea()
                StreamLayerView(aspect: store.s.aspectName).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea()
                if connected && !touchShown && store.s.touchVisibility == .autoHide && showTouch {
                    // Auto-hidden: tap anywhere to bring controls back.
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture { touchActivity() }
                }
                if touchShown {
                    // Visuals only — ALL touch handling is the UIKit
                    // tracker below. SwiftUI DragGestures on the buttons
                    // proved unreliable on device (joystick worked,
                    // buttons dead even with contentShape), so no
                    // SwiftUI gesture is trusted with gameplay input.
                    touchOverlay(g, s).allowsHitTesting(false)
                    TouchTrackerView(config: TouchTrackerConfig(
                        dpadCenter: store.s.dpadCenter, faceCenter: store.s.faceCenter,
                        leftStickCenter: store.s.leftStickCenter,
                        rightStickCenter: store.s.rightStickCenter,
                        buttonScale: scale, xbox: xbox)) { state, bits, pills, sticks in
                        touch = state; pressed = bits
                        pressedPills = pills; activeSticks = sticks
                        touchActivity(); send()
                    }
                }
                VStack {
                    HStack {
                        Button { stop(); dismiss() } label: {
                            HStack(spacing: s.w(8)) {
                                PromptDisc(symbol: "○", s: s)
                                Text("DISCONNECT").font(s.hf(17)).foregroundStyle(.white).noWrap()
                            }.padding(.horizontal, s.w(14)).frame(height: s.h(32))
                            .background(Capsule().fill(Color.black.opacity(0.55)))
                            .overlay(Capsule().stroke(Color.white.opacity(0.7), lineWidth: 1))
                        }.buttonStyle(.plain)
                        Spacer().allowsHitTesting(false)
                        if connected {
                            Text("\(store.s.quality) · \(store.s.codecName)").font(s.hf(16))
                                .foregroundStyle(Theme.pink).noWrap()
                                .padding(.horizontal, s.w(12)).frame(height: s.h(30))
                                .background(Capsule().fill(Color.black.opacity(0.55)))
                                .allowsHitTesting(false)
                        }
                        Button { showTouch.toggle(); touchActivity() } label: {
                            Text(showTouch ? "HIDE TOUCH" : "TOUCH").font(s.hf(16))
                                .foregroundStyle(.white).noWrap()
                                .padding(.horizontal, s.w(12)).frame(height: s.h(30))
                                .background(Capsule().fill(Color.black.opacity(0.55)))
                        }.buttonStyle(.plain)
                    }
                    Spacer().allowsHitTesting(false)
                    if !connected {
                        VStack(spacing: s.h(10)) {
                            Text(failed ? "STREAM FAILED" : "CONNECTING").font(s.hf(26))
                                .foregroundStyle(.white)
                            Text(status).font(s.f(18)).foregroundStyle(Theme.lavender)
                                .multilineTextAlignment(.center).frame(maxWidth: s.w(700))
                            if needsPIN {
                                HStack {
                                    TextField("PS5 login PIN", text: $loginPIN)
                                        .keyboardType(.numberPad).textFieldStyle(.roundedBorder)
                                        .frame(width: s.w(220))
                                    Button("SEND") {
                                        sharedChiakiBridge.setLoginPin(loginPIN); needsPIN = false
                                    }.font(s.hf(18)).foregroundStyle(Theme.pink)
                                }
                            }
                            if failed {
                                Button("RETRY") { Task { await connect() } }
                                    .font(s.hf(20)).foregroundStyle(.black)
                                    .padding(.horizontal, s.w(30)).frame(height: s.h(38))
                                    .background(Rectangle().fill(Theme.pink))
                            }
                            ForEach(logs.suffix(3), id: \.self) {
                                Text($0).font(s.f(13)).foregroundStyle(.white.opacity(0.6)).noWrap()
                            }
                        }.padding(s.w(24)).background(Color.black.opacity(0.65))
                    }
                }.padding(.horizontal, s.w(20)).padding(.vertical, s.h(14))
            }
        }.ignoresSafeArea()
        .task { await connect() }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            if store.s.touchVisibility == .autoHide,
               pressed.isEmpty, pressedPills.isEmpty, activeSticks.isEmpty,
               Date().timeIntervalSince(lastTouchAt) > 5 { touchAutoVisible = false }
        }
        .onChange(of: showTouch) { _, shown in
            if !shown {
                touch = .idle; pressed = []; pressedPills = []; activeSticks = []
                send()
            }
        }
        .onDisappear { stop() }
    }

    private func stop() {
        sharedChiakiBridge.setTouchState(.idle)
        touch = .idle
        sharedChiakiBridge.stopStream()
    }

    private func touchActivity() {
        lastTouchAt = Date()
        touchAutoVisible = true
    }

    private func connect() async {
        failed = false; connected = false; needsPIN = false
        touchActivity()
        guard let paired = PairedHostStore.loadAny() else {
            status = "No paired PS5 saved. Pair first in Host tab."; failed = true; return
        }
        sharedChiakiBridge.configureInput(
            deadzoneLeft: store.s.deadzoneLeft,
            deadzoneRight: store.s.deadzoneRight,
            vibration: store.s.vibrationStrength / 10)
        sharedChiakiBridge.onEvent = { event in
            DispatchQueue.main.async {
                switch event {
                case .connected: connected = true; status = "Connected"
                case .disconnected(let r):
                    if connected || !r.isEmpty {
                        connected = false; failed = true
                        status = r.isEmpty ? "Disconnected" : r
                    }
                case .loginPinRequest: needsPIN = true; status = "Enter your PS5 login PIN"
                case .log(let m): logs.append(m); if logs.count > 20 { logs.removeFirst() }
                default: break
                }
            }
        }
        status = "Searching for \(paired.name)…"
        let found = await sharedChiakiBridge.discover()
        let console = found.first { $0.id == paired.consoleID }
            ?? found.first { $0.host == paired.host }
            ?? PS5Console(id: paired.consoleID, name: paired.name,
                          host: paired.host, isPS5: paired.isPS5)
        if console.state == 2 {
            status = "Waking PS5…"
            sharedChiakiBridge.wake(console: console)
            try? await Task.sleep(nanoseconds: 6_000_000_000)
        }
        status = "Connecting \(store.s.quality)…"
        do {
            try await sharedChiakiBridge.startStream(
                console: console, quality: store.s.quality, hdr: store.s.hdr, codec: store.s.codecName)
            // connected flips on .connected event; video may arrive first
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                if !failed { connected = true }
            }
        } catch {
            failed = true
            status = "Could not start stream (\(error)). Same WiFi, Remote Play on, PS5 awake — retry."
        }
    }

    // MARK: touch overlay — identical geometry to TouchEditorView:
    // same normalized centers from settings, 176pt groups, 62pt
    // buttons offset 54, 112pt sticks, trigger pills at top 108,
    // PS button center-bottom 0.78, buttonSize/7 scale,
    // buttonOpacity/10 opacity, PS/Xbox labels from control type.
    private func send() { sharedChiakiBridge.setTouchState(touch) }

    private func isPressed(_ bit: ChiakiButton) -> Bool { pressed.contains(bit.rawValue) }

    private func touchOverlay(_ g: GeometryProxy, _ s: S) -> some View {
        ZStack {
            triggers(s)
            dpad(s).position(x: store.s.dpadCenter.x * g.size.width,
                             y: store.s.dpadCenter.y * g.size.height)
            faceButtons(s).position(x: store.s.faceCenter.x * g.size.width,
                                    y: store.s.faceCenter.y * g.size.height)
            stick(s, left: true, label: xbox ? "LS" : "L3")
                .position(x: store.s.leftStickCenter.x * g.size.width,
                          y: store.s.leftStickCenter.y * g.size.height)
            stick(s, left: false, label: xbox ? "RS" : "R3")
                .position(x: store.s.rightStickCenter.x * g.size.width,
                          y: store.s.rightStickCenter.y * g.size.height)
            psButton(g, s)
        }
    }

    private func triggers(_ s: S) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: s.w(18)) {
                triggerPill(xbox ? "LT" : "L2", s)
                pill(xbox ? "LB" : "L1", .l1, s)
                Spacer()
                pill(xbox ? "VIEW" : "CREATE", .share, s)
                pill(xbox ? "SHARE" : "TOUCHPAD", .touchpad, s)
                pill(xbox ? "MENU" : "OPTIONS", .options, s)
                Spacer()
                pill(xbox ? "RB" : "R1", .r1, s)
                triggerPill(xbox ? "RT" : "R2", s)
            }.padding(.horizontal, s.w(40)).padding(.top, s.h(108))
            Spacer().allowsHitTesting(false)
        }
    }
    private func pill(_ t: String, _ bit: ChiakiButton, _ s: S) -> some View {
        triggerPill(t, s)
    }
    private func triggerPill(_ t: String, _ s: S) -> some View {
        let down = pressedPills.contains(t)
        return Text(t).font(s.hf(17)).foregroundStyle(down ? .black : .white).noWrap()
            .padding(.horizontal, s.w(22)).frame(height: s.h(30))
            .background(Capsule().fill(down ? Theme.pink : Color.black.opacity(0.5)))
            .overlay(Capsule().stroke(Color.white.opacity(down ? 1 : 0.8), lineWidth: down ? 2.5 : 1.5))
            .scaleEffect(down ? 0.92 : 1)
            .opacity(down ? 1 : opacity)
            .contentShape(Capsule()) // visual only; TouchTrackerView owns touches
    }

    private func roundButton(_ label: String, _ bit: ChiakiButton, _ s: S,
                             fontSize: CGFloat) -> some View {
        let down = isPressed(bit)
        return Text(label).font(.system(size: s.h(fontSize), weight: .bold))
            .foregroundStyle(down ? .black : .white)
            .frame(width: s.h(62), height: s.h(62))
            .background(Circle().fill(down ? Theme.pink : Color.black.opacity(0.55)))
            .overlay(Circle().stroke(Color.white.opacity(down ? 1 : 0.8), lineWidth: down ? 2.5 : 1.5))
            .scaleEffect(down ? 0.9 : 1)
            .contentShape(Circle())
    }

    private func dpad(_ s: S) -> some View {
        let bits: [ChiakiButton] = [.dpadUp, .dpadRight, .dpadDown, .dpadLeft]
        if xbox {
            let arrows = ["▲", "▶", "▼", "◀"]
            return AnyView(ZStack {
                Circle().fill(Color.black.opacity(0.55))
                    .overlay(Circle().stroke(Color.white.opacity(0.8), lineWidth: 1.5))
                    .frame(width: s.h(160), height: s.h(160))
                Rectangle().fill(Color(red: 0.16, green: 0.10, blue: 0.24).opacity(0.85))
                    .frame(width: s.h(52), height: s.h(140))
                    .overlay(Rectangle().stroke(Color.white.opacity(0.7), lineWidth: 1.5))
                Rectangle().fill(Color(red: 0.16, green: 0.10, blue: 0.24).opacity(0.85))
                    .frame(width: s.h(140), height: s.h(52))
                    .overlay(Rectangle().stroke(Color.white.opacity(0.7), lineWidth: 1.5))
                ForEach(0..<4, id: \.self) { i in
                    let a = Double(i) * .pi / 2
                    Text(arrows[i]).font(.system(size: s.h(20), weight: .bold))
                        .foregroundStyle(isPressed(bits[i]) ? .black : .white.opacity(0.85))
                        .frame(width: s.h(52), height: s.h(52))
                        .background(Circle().fill(isPressed(bits[i]) ? Theme.pink : Color.clear))
                        .contentShape(Rectangle())
                        .offset(x: CGFloat(sin(a)) * s.h(54), y: CGFloat(-cos(a)) * s.h(54))
                }
            }.frame(width: s.h(176), height: s.h(176)).scaleEffect(scale).opacity(opacity))
        }
        let arrows = ["▲", "▶", "▼", "◀"]
        return AnyView(ZStack {
            ForEach(0..<4, id: \.self) { i in
                let a = Double(i) * .pi / 2
                roundButton(arrows[i], bits[i], s, fontSize: 24)
                    .offset(x: CGFloat(sin(a)) * s.h(54), y: CGFloat(-cos(a)) * s.h(54))
            }
        }.frame(width: s.h(176), height: s.h(176)).scaleEffect(scale).opacity(opacity))
    }

    private func faceButtons(_ s: S) -> some View {
        let labels = xbox ? ["Y", "B", "A", "X"] : ["△", "○", "✕", "□"]
        let bits: [ChiakiButton] = [.triangle, .circle, .cross, .square]
        return ZStack {
            ForEach(0..<4, id: \.self) { i in
                let a = Double(i) * .pi / 2
                roundButton(labels[i], bits[i], s, fontSize: 28)
                    .offset(x: CGFloat(sin(a)) * s.h(54), y: CGFloat(-cos(a)) * s.h(54))
            }
        }.frame(width: s.h(176), height: s.h(176)).scaleEffect(scale).opacity(opacity)
    }

    private func stick(_ s: S, left: Bool, label: String) -> some View {
        let vx = left ? touch.leftX : touch.rightX
        let vy = left ? touch.leftY : touch.rightY
        return ZStack {
            Circle().stroke(Color.white.opacity(0.8), lineWidth: 1.5)
                .frame(width: s.h(112), height: s.h(112))
            Circle().fill(activeSticks.contains(label) ? Theme.pink.opacity(0.85) : Color.black.opacity(0.5)).frame(width: s.h(62), height: s.h(62))
                .overlay(Circle().stroke(Color.white.opacity(0.8), lineWidth: 1.5))
                .offset(x: CGFloat(vx) / 32767 * s.h(25),
                        y: CGFloat(vy) / 32767 * s.h(25))
            Text(label).font(s.hf(17)).foregroundStyle(.white).noWrap()
        }.scaleEffect(scale).opacity(opacity)
        .contentShape(Circle())
    }

    private func psButton(_ g: GeometryProxy, _ s: S) -> some View {
        Group {
            if !xbox, let url = Bundle.main.url(forResource: "ps-logo", withExtension: "png"),
               let img = UIImage(contentsOfFile: url.path) {
                Image(uiImage: img).resizable().scaledToFit()
                    .frame(width: s.h(40), height: s.h(32))
            } else {
                Text("XBOX").font(s.hf(15)).foregroundStyle(.white).noWrap()
            }
        }
        .frame(width: s.h(62), height: s.h(62))
        .background(Circle().fill(isPressed(.ps) ? Theme.pink : Color.black.opacity(0.55)))
        .overlay(Circle().stroke(Color.white.opacity(isPressed(.ps) ? 1 : 0.8),
                                 lineWidth: isPressed(.ps) ? 2.5 : 1.5))
        .scaleEffect(isPressed(.ps) ? 0.9 : 1)
        .opacity(isPressed(.ps) ? 1 : opacity)
        .contentShape(Circle())
        .position(x: g.size.width / 2, y: g.size.height * 0.78)
    }
}

struct StreamLayerView: UIViewRepresentable {
    var aspect: String = "16:9"
    func makeUIView(context: Context) -> StreamHostView {
        let v = StreamHostView(); v.aspect = aspect; return v
    }
    func updateUIView(_ v: StreamHostView, context: Context) { v.aspect = aspect; v.attach() }
}
final class StreamHostView: UIView {
    var aspect: String = "16:9"
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isOpaque = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layoutSubviews() {
        super.layoutSubviews(); attach()
    }
    func attach() {
        #if CHIAKI_NATIVE_LINKED
        guard let bridge = sharedChiakiBridge as? NativeChiakiBridge else { return }
        let layer = bridge.decoder.displayLayer
        if layer.superlayer !== self.layer { self.layer.addSublayer(layer) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.frame = bounds
        // 16:9 = true picture/black bars, Fill = crop, Stretch = distort
        layer.videoGravity = aspect == "Fill" ? .resizeAspectFill
            : aspect == "Stretch" ? .resize : .resizeAspect
        layer.contentsScale = window?.screen.scale ?? UIScreen.main.scale
        CATransaction.commit()
        #endif
    }
}

// MARK: - UIKit multi-touch tracker (owns ALL gameplay touches)
//
// Why UIKit: on device the SwiftUI DragGesture buttons stayed dead
// (only the joystick registered) even after contentShape fixes —
// hit-testing through positioned/scaled/offset groups + the top bar
// VStack + UIViewRepresentable stream layer was not trustworthy.
// This single full-screen UIView sits above the (hit-test-disabled)
// visual overlay and below the top bar, receives every touch
// directly, and maps locations to control regions computed from the
// EXACT same layout math as the visuals (normalized centers,
// 62pt buttons offset 54, 112pt sticks, pills at top 108,
// PS at 0.78 height, buttonSize/7 scale, S scaling w=W/1170 h=H/658).
// Multi-touch is native: stick + buttons simultaneously, sliding
// between buttons reassigns, stick tap = L3/R3 pulse.

struct TouchTrackerConfig: Equatable {
    var dpadCenter: CGPoint
    var faceCenter: CGPoint
    var leftStickCenter: CGPoint
    var rightStickCenter: CGPoint
    var buttonScale: CGFloat
    var xbox: Bool
}

enum TouchControl: Equatable {
    case button(UInt32, pill: String?)       // ChiakiButton raw value
    case trigger(left: Bool, label: String)  // L2/R2 analog pills
    case stick(left: Bool, label: String)
}

struct TouchTrackerView: UIViewRepresentable {
    var config: TouchTrackerConfig
    var onChange: (ControllerState, Set<UInt32>, Set<String>, Set<String>) -> Void

    func makeUIView(context: Context) -> TouchTrackerUIView {
        let v = TouchTrackerUIView()
        v.config = config
        v.onChange = onChange
        return v
    }
    func updateUIView(_ v: TouchTrackerUIView, context: Context) {
        v.config = config
        v.onChange = onChange
    }
    static func dismantleUIView(_ v: TouchTrackerUIView, coordinator: ()) {
        v.shutdown()
    }
}

final class TouchTrackerUIView: UIView {
    var config = TouchTrackerConfig(
        dpadCenter: CGPoint(x: 0.125, y: 0.44), faceCenter: CGPoint(x: 0.875, y: 0.44),
        leftStickCenter: CGPoint(x: 0.18, y: 0.735), rightStickCenter: CGPoint(x: 0.74, y: 0.735),
        buttonScale: 1, xbox: false)
    var onChange: ((ControllerState, Set<UInt32>, Set<String>, Set<String>) -> Void)?

    private struct Assignment {
        var control: TouchControl
        var start: Date
        var startPoint: CGPoint
        var current: CGPoint
        var maxDisplacement: CGFloat = 0
    }
    private struct Region {
        var control: TouchControl
        var center: CGPoint
        var radius: CGFloat      // circle radius, or pill half-height
        var halfWidth: CGFloat?  // non-nil = pill rect
        var slop: CGFloat
        /// Lower = better hit; nil = miss.
        func score(_ p: CGPoint) -> CGFloat? {
            let dx = abs(p.x - center.x), dy = abs(p.y - center.y)
            if let hw = halfWidth {
                guard dx <= hw + slop, dy <= radius + slop else { return nil }
                return max(dx / max(hw, 1), dy / max(radius, 1))
            }
            let d = (dx * dx + dy * dy).squareRoot()
            guard d <= radius + slop else { return nil }
            return d / max(radius, 1)
        }
    }

    private var assignments: [ObjectIdentifier: Assignment] = [:]
    private var pulseBits: Set<UInt32> = []
    private var alive = true
    private let haptics = UIImpactFeedbackGenerator(style: .light)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isMultipleTouchEnabled = true
        isUserInteractionEnabled = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func shutdown() {
        alive = false
        assignments.removeAll()
        pulseBits.removeAll()
    }

    // Regions mirror the visual overlay geometry exactly.
    private func regions() -> [Region] {
        let W = bounds.width, H = bounds.height
        guard W > 0, H > 0 else { return [] }
        let x = W / 1170, y = H / 658          // S.w / S.h factors
        let sc = config.buttonScale
        var out: [Region] = []

        func group(_ c: CGPoint, _ bits: [ChiakiButton], radius: CGFloat, slop: CGFloat) {
            for (i, bit) in bits.enumerated() {
                let a = Double(i) * .pi / 2    // up, right, down, left
                out.append(Region(
                    control: .button(bit.rawValue, pill: nil),
                    center: CGPoint(x: c.x * W + CGFloat(sin(a)) * 54 * y * sc,
                                    y: c.y * H - CGFloat(cos(a)) * 54 * y * sc),
                    radius: radius * y * sc, halfWidth: nil, slop: slop))
            }
        }
        group(config.dpadCenter, [.dpadUp, .dpadRight, .dpadDown, .dpadLeft],
              radius: config.xbox ? 26 : 31, slop: 12)
        group(config.faceCenter, [.triangle, .circle, .cross, .square],
              radius: 31, slop: 10)
        out.append(Region(control: .stick(left: true, label: config.xbox ? "LS" : "L3"),
                          center: CGPoint(x: config.leftStickCenter.x * W,
                                          y: config.leftStickCenter.y * H),
                          radius: 56 * y * sc, halfWidth: nil, slop: 16))
        out.append(Region(control: .stick(left: false, label: config.xbox ? "RS" : "R3"),
                          center: CGPoint(x: config.rightStickCenter.x * W,
                                          y: config.rightStickCenter.y * H),
                          radius: 56 * y * sc, halfWidth: nil, slop: 16))
        // PS button: 62pt, NOT buttonSize-scaled (matches visual).
        out.append(Region(control: .button(ChiakiButton.ps.rawValue, pill: nil),
                          center: CGPoint(x: W / 2, y: H * 0.78),
                          radius: 31 * y, halfWidth: nil, slop: 10))

        // Trigger pills row: padding s.w(40), top s.h(108), height
        // s.h(30), spacing s.w(18), label + s.w(22) padding per side.
        let pillY = 123 * y, pillHalfH = 15 * y, spacing = 18 * x
        func pillWidth(_ label: String) -> CGFloat {
            var font = UIFont.systemFont(ofSize: 17 * y, weight: .semibold)
            if let d = font.fontDescriptor.withSymbolicTraits(.traitCondensed) {
                font = UIFont(descriptor: d, size: 17 * y)
            }
            return (label as NSString).size(withAttributes: [.font: font]).width + 44 * x
        }
        func pill(_ control: TouchControl, _ label: String, centerX: CGFloat) {
            out.append(Region(control: control, center: CGPoint(x: centerX, y: pillY),
                              radius: pillHalfH, halfWidth: pillWidth(label) / 2, slop: 8))
        }
        let l2 = config.xbox ? "LT" : "L2", l1 = config.xbox ? "LB" : "L1"
        let create = config.xbox ? "VIEW" : "CREATE"
        let pad = config.xbox ? "SHARE" : "TOUCHPAD"
        let options = config.xbox ? "MENU" : "OPTIONS"
        let r1 = config.xbox ? "RB" : "R1", r2 = config.xbox ? "RT" : "R2"
        var cx = 40 * x + pillWidth(l2) / 2
        pill(.trigger(left: true, label: l2), l2, centerX: cx)
        cx += pillWidth(l2) / 2 + spacing + pillWidth(l1) / 2
        pill(.button(ChiakiButton.l1.rawValue, pill: l1), l1, centerX: cx)
        cx = W - 40 * x - pillWidth(r2) / 2
        pill(.trigger(left: false, label: r2), r2, centerX: cx)
        cx -= pillWidth(r2) / 2 + spacing + pillWidth(r1) / 2
        pill(.button(ChiakiButton.r1.rawValue, pill: r1), r1, centerX: cx)
        let centerTotal = pillWidth(create) + pillWidth(pad) + pillWidth(options) + 2 * spacing
        cx = (W - centerTotal) / 2 + pillWidth(create) / 2
        pill(.button(ChiakiButton.share.rawValue, pill: create), create, centerX: cx)
        cx += pillWidth(create) / 2 + spacing + pillWidth(pad) / 2
        pill(.button(ChiakiButton.touchpad.rawValue, pill: pad), pad, centerX: cx)
        cx += pillWidth(pad) / 2 + spacing + pillWidth(options) / 2
        pill(.button(ChiakiButton.options.rawValue, pill: options), options, centerX: cx)
        return out
    }

    private func hit(_ p: CGPoint) -> TouchControl? {
        var best: (TouchControl, CGFloat)?
        for r in regions() {
            if let s = r.score(p), best == nil || s < best!.1 { best = (r.control, s) }
        }
        return best?.0
    }

    private func recompute() {
        guard alive else { return }
        var state = ControllerState.idle
        var bits: Set<UInt32> = pulseBits
        var pills: Set<String> = []
        var sticks: Set<String> = []
        let y = bounds.height / 658
        for a in assignments.values {
            switch a.control {
            case .button(let bit, let pill):
                bits.insert(bit)
                if let pill { pills.insert(pill) }
            case .trigger(let left, let label):
                if left { state.l2 = 255 } else { state.r2 = 255 }
                pills.insert(label)
            case .stick(let left, let label):
                sticks.insert(label)
                let c = left ? config.leftStickCenter : config.rightStickCenter
                let center = CGPoint(x: c.x * bounds.width, y: c.y * bounds.height)
                let r = max(56 * y * config.buttonScale, 1)
                let vx = Int16(clamping: Int(max(-1, min(1, (a.current.x - center.x) / r)) * 32767))
                let vy = Int16(clamping: Int(max(-1, min(1, (a.current.y - center.y) / r)) * 32767))
                if left { state.leftX = vx; state.leftY = vy }
                else { state.rightX = vx; state.rightY = vy }
            }
        }
        state.buttons = bits.reduce(0, |)
        onChange?(state, bits, pills, sticks)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches {
            let p = t.location(in: self)
            guard let control = hit(p) else { continue }
            assignments[ObjectIdentifier(t)] = Assignment(
                control: control, start: Date(), startPoint: p, current: p)
            if case .stick = control {} else { haptics.impactOccurred() }
        }
        recompute()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches {
            let id = ObjectIdentifier(t)
            guard var a = assignments[id] else {
                // Finger slid in from empty space onto a control: grab it.
                let p = t.location(in: self)
                if let control = hit(p) {
                    assignments[id] = Assignment(control: control, start: Date(),
                                                 startPoint: p, current: p)
                    if case .stick = control {} else { haptics.impactOccurred() }
                }
                continue
            }
            a.current = t.location(in: self)
            a.maxDisplacement = max(a.maxDisplacement,
                hypot(a.current.x - a.startPoint.x, a.current.y - a.startPoint.y))
            // Sliding across buttons/triggers switches the held control;
            // sticks stay captured until the finger lifts.
            if case .stick = a.control {} else if let control = hit(a.current),
                      control != a.control {
                if case .stick = control {} else {
                    a.control = control
                    haptics.impactOccurred()
                }
            }
            assignments[id] = a
        }
        recompute()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        finish(touches, cancelled: false)
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        finish(touches, cancelled: true)
    }

    private func finish(_ touches: Set<UITouch>, cancelled: Bool) {
        for t in touches {
            let id = ObjectIdentifier(t)
            guard let a = assignments.removeValue(forKey: id) else { continue }
            // Quick stick tap with no drag = stick click (L3/R3).
            if !cancelled, case .stick(let left, _) = a.control,
               Date().timeIntervalSince(a.start) < 0.3, a.maxDisplacement < 6 {
                let bit = (left ? ChiakiButton.l3 : ChiakiButton.r3).rawValue
                pulseBits.insert(bit)
                haptics.impactOccurred()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                    guard let self, self.alive else { return }
                    self.pulseBits.remove(bit)
                    self.recompute()
                }
            }
        }
        recompute()
    }
}
