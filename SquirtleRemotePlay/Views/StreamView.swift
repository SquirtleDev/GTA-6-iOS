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
    @ObservedObject var relay = RelayService.shared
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
    @State private var testBuzzSent = false
    @State private var loginPIN = ""
    @State private var needsPIN = false
    @State private var logs: [String] = []
    @State private var lastLogAppendAt = Date.distantPast
    @State private var statsText = ""
    @State private var reconnectAttempts = 0
    @StateObject private var pip = PictureInPictureManager()
    @State private var macro = MacroRunner()
    @State private var macroState = ControllerState.idle
    @State private var shotStatus = ""
    @Environment(\.scenePhase) private var scenePhase
    @State private var manualStop = false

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
                        settings: store.s, buttonScale: scale, xbox: xbox)) { state, bits, pills, sticks in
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
                            Text("\(store.s.quality) · \(store.s.hdr ? "H.265 HDR" : store.s.codecName)").font(s.hf(16))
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
                        if connected {
                            topPill("📷", s) { screenshot() }
                            if store.s.pictureInPictureOn {
                                topPill(pip.isActive ? "PiP ■" : "PiP", s) {
                                    configurePiP(); pip.toggle()
                                }
                            }
                            if store.s.macroOn {
                                topPill("MACRO", s) {
                                    macro.run(preset: store.s.macroPresetName)
                                }
                            }
                        }
                    }
                    if connected, store.s.statsOverlay, !statsText.isEmpty {
                        Text(statsText).font(s.f(14, .semibold))
                            .foregroundStyle(.white).noWrap()
                            .padding(.horizontal, s.w(12)).frame(height: s.h(26))
                            .background(Capsule().fill(Color.black.opacity(0.55)))
                            .allowsHitTesting(false)
                    }
                    if connected, !shotStatus.isEmpty {
                        Text(shotStatus).font(s.f(14, .semibold))
                            .foregroundStyle(Theme.pink).noWrap()
                            .padding(.horizontal, s.w(12)).frame(height: s.h(26))
                            .background(Capsule().fill(Color.black.opacity(0.55)))
                            .allowsHitTesting(false)
                    }
                    if connected, store.s.streamLogShown, let last = logs.last {
                        Text(last).font(s.f(13)).foregroundStyle(.white.opacity(0.55))
                            .noWrap().allowsHitTesting(false)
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
                if let guest = relay.pendingGuest {
                    guestApprovalBanner(guest, s)
                }
            }
        }.ignoresSafeArea()
        .task { await connect() }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            if store.s.statsOverlay {
                statsText = (sharedChiakiBridge as? NativeChiakiBridge)?
                    .decoder.statsText ?? ""
            }
            if store.s.touchVisibility == .autoHide,
               pressed.isEmpty, pressedPills.isEmpty, activeSticks.isEmpty,
               Date().timeIntervalSince(lastTouchAt) > 5 { touchAutoVisible = false }
        }
        .onChange(of: store.s.gameVolume) { _, v in
            (sharedChiakiBridge as? NativeChiakiBridge)?.audioPlayer.volume = Float(v / 10)
            MediaRelay.shared.guestVolume = Float(v / 10)
        }
        .onChange(of: showTouch) { _, shown in
            if !shown {
                touch = .idle; pressed = []; pressedPills = []; activeSticks = []
                send()
            }
        }
        .onAppear {
            macro.onState = { state in macroState = state; send() }
            pip.onLog = { message in logs.append(message) }
            configurePiP()
        }
        .onChange(of: scenePhase) { _, phase in
            // Auto PiP when leaving the app mid-stream.
            if phase == .background, connected, store.s.pictureInPictureOn {
                configurePiP(); pip.start()
            }
        }
        .onDisappear { pip.stop(); macro.stop(); stop() }
    }

    /// Guest request while already streaming: approve/deny without
    /// leaving the stream (settings overlay can't show over this).
    private func guestApprovalBanner(_ guest: RelayGuest, _ s: S) -> some View {
        HStack(spacing: s.w(14)) {
            Text("\(guest.name) wants control").font(s.hf(18))
                .foregroundStyle(.white).noWrap()
            Button { MenuSounds.shared.play(.popupYes); relay.approve(guest) } label: {
                Text("APPROVE").font(s.hf(17)).foregroundStyle(.black).noWrap()
                    .padding(.horizontal, s.w(16)).frame(height: s.h(34))
                    .background(Rectangle().fill(Theme.pink))
            }.buttonStyle(.plain)
            Button { MenuSounds.shared.play(.backCancel); relay.deny(guest) } label: {
                Text("DENY").font(s.hf(17)).foregroundStyle(.white).noWrap()
                    .padding(.horizontal, s.w(16)).frame(height: s.h(34))
                    .background(Rectangle().fill(Color.black.opacity(0.6)))
                    .overlay(Rectangle().stroke(Color.white.opacity(0.7), lineWidth: 1))
            }.buttonStyle(.plain)
            Button { MenuSounds.shared.play(.backCancel); relay.ban(guest) } label: {
                Text("BAN").font(s.hf(17)).foregroundStyle(.white).noWrap()
                    .padding(.horizontal, s.w(16)).frame(height: s.h(34))
                    .background(Rectangle().fill(Color.red.opacity(0.75)))
            }.buttonStyle(.plain)
        }
        .padding(s.w(14)).background(Color.black.opacity(0.85))
        .overlay(Rectangle().stroke(Theme.pink, lineWidth: 2))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, s.h(64))
    }

    private func topPill(_ label: String, _ s: S,
                         action: @escaping () -> Void) -> some View {
        Button { touchActivity(); action() } label: {
            Text(label).font(s.hf(16)).foregroundStyle(.white).noWrap()
                .padding(.horizontal, s.w(12)).frame(height: s.h(30))
                .background(Capsule().fill(Color.black.opacity(0.55)))
                .overlay(Capsule().stroke(Color.white.opacity(0.7), lineWidth: 1))
        }.buttonStyle(.plain)
    }
    private func configurePiP() {
        if let bridge = sharedChiakiBridge as? NativeChiakiBridge {
            pip.configure(decoder: bridge.decoder)
        }
    }
    private func screenshot() {
        guard let bridge = sharedChiakiBridge as? NativeChiakiBridge else {
            shotStatus = "No stream to screenshot"; return
        }
        shotStatus = "Capturing…"
        bridge.decoder.captureScreenshot(
            requestIDR: { sharedChiakiBridge.requestIDR() }) { image in
            guard let image else {
                shotStatus = "Screenshot failed — no frame yet"; return
            }
            VideoSampleDecoder.saveToPhotos(image) { _, message in
                shotStatus = message
                logs.append(message)
            }
        }
    }
    private func stop() {
        manualStop = true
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
        (sharedChiakiBridge as? NativeChiakiBridge)?.audioPlayer.volume =
            Float(store.s.gameVolume / 10)
        sharedChiakiBridge.configureInput(
            deadzoneLeft: store.s.deadzoneLeft,
            deadzoneRight: store.s.deadzoneRight,
            vibration: store.s.vibrationStrength / 10)
        sharedChiakiBridge.onEvent = { event in
            DispatchQueue.main.async {
                switch event {
                case .connected:
                    connected = true; status = "Connected"
                    reconnectAttempts = 0
                    // Prove the vibration path immediately; game rumble
                    // events are logged below as they arrive.
                    if !testBuzzSent {
                        testBuzzSent = true
                        sharedChiakiBridge.testRumble()
                        logs.append("connected — test vibration sent (strength \(Int(store.s.vibrationStrength))/10)")
                    }
                case .disconnected(let r):
                    if connected || !r.isEmpty {
                        connected = false; failed = true
                        status = r.isEmpty ? "Disconnected" : r
                        // Reconnect Auto-Resume: dropped stream
                        // retries itself (max 5, backoff) unless
                        // the user disconnected manually.
                        if store.s.reconnectAutoResume, !manualStop,
                           reconnectAttempts < 5 {
                            reconnectAttempts += 1
                            let delay = Double(min(30, 3 << reconnectAttempts))
                            status = "Connection lost — reconnecting in \(Int(delay))s (\(reconnectAttempts)/5)…"
                            Task {
                                try? await Task.sleep(
                                    nanoseconds: UInt64(delay * 1_000_000_000))
                                if !manualStop, !connected { await connect() }
                            }
                        }
                    }
                case .loginPinRequest: needsPIN = true; status = "Enter your PS5 login PIN"
                case .log(let m):
                    // No log spam: dedupe + max 2 appends/s, so a
                    // burst of network lines can't re-render the
                    // whole stream view (touch overlay included)
                    // dozens of times a second and steal frame time.
                    if m != logs.last,
                       Date().timeIntervalSince(lastLogAppendAt) > 0.5 {
                        lastLogAppendAt = Date()
                        logs.append(m); if logs.count > 20 { logs.removeFirst() }
                    }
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
            // connected flips on .connected event; video may arrive first.
            // The fallback path must ALSO send the test buzz — if the
            // native connected event never lands, this is the only
            // connect signal, and skipping it meant no buzz at all.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                if !failed {
                    connected = true
                    if !testBuzzSent {
                        testBuzzSent = true
                        sharedChiakiBridge.testRumble()
                        logs.append("connected (fallback) — test vibration sent (strength \(Int(store.s.vibrationStrength))/10)")
                    }
                }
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
    private func send() {
        sharedChiakiBridge.setTouchState(touch.merged(with: macroState))
    }

    private func isPressed(_ bit: ChiakiButton) -> Bool { pressed.contains(bit.rawValue) }

    private func touchOverlay(_ g: GeometryProxy, _ s: S) -> some View {
        // Every control at its individually saved position (TouchLayout
        // defaults = old group layout until dragged in the editor).
        let centers = TouchLayout.centers(settings: store.s, size: g.size, xbox: xbox)
        let labels = TouchLayout.pillLabels(xbox: xbox)
        func at(_ id: String) -> CGPoint { centers[id] ?? .zero }
        return ZStack {
            ForEach([TouchControlID.l2, TouchControlID.l1, TouchControlID.create,
                     TouchControlID.touchpad, TouchControlID.options,
                     TouchControlID.r1, TouchControlID.r2], id: \.self) { id in
                triggerPill(labels[id]!, s).position(at(id))
            }
            ForEach(Array(zip([TouchControlID.dpadUp, TouchControlID.dpadRight,
                               TouchControlID.dpadDown, TouchControlID.dpadLeft],
                              [ChiakiButton.dpadUp, .dpadRight, .dpadDown, .dpadLeft])), id: \.0) { id, bit in
                let arrow = [TouchControlID.dpadUp: "▲", TouchControlID.dpadRight: "▶",
                             TouchControlID.dpadDown: "▼", TouchControlID.dpadLeft: "◀"][id]!
                roundButton(arrow, bit, s, fontSize: 24)
                    .scaleEffect(scale).opacity(isPressed(bit) ? 1 : opacity)
                    .position(at(id))
            }
            ForEach(Array(zip([TouchControlID.triangle, TouchControlID.circle,
                               TouchControlID.cross, TouchControlID.square],
                              [ChiakiButton.triangle, .circle, .cross, .square])), id: \.0) { id, bit in
                let label = xbox
                    ? [TouchControlID.triangle: "Y", TouchControlID.circle: "B",
                       TouchControlID.cross: "A", TouchControlID.square: "X"][id]!
                    : [TouchControlID.triangle: "△", TouchControlID.circle: "○",
                       TouchControlID.cross: "✕", TouchControlID.square: "□"][id]!
                roundButton(label, bit, s, fontSize: 28)
                    .scaleEffect(scale).opacity(isPressed(bit) ? 1 : opacity)
                    .position(at(id))
            }
            stick(s, left: true, label: xbox ? "LS" : "L3").position(at(TouchControlID.leftStick))
            stick(s, left: false, label: xbox ? "RS" : "R3").position(at(TouchControlID.rightStick))
            psButton(s).position(at(TouchControlID.ps))
        }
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

    private func stick(_ s: S, left: Bool, label: String) -> some View {
        let vx = left ? touch.leftX : touch.rightX
        let vy = left ? touch.leftY : touch.rightY
        // Left stick pushed past its ring = sprint (L3 held);
        // ring lights up + label flips so it's obvious it's on.
        let sprinting = left && activeSticks.contains("SPRINT")
        return ZStack {
            Circle().stroke(sprinting ? Theme.pink : Color.white.opacity(0.8),
                            lineWidth: sprinting ? 3 : 1.5)
                .frame(width: s.h(112), height: s.h(112))
            Circle().fill(activeSticks.contains(label) ? Theme.pink.opacity(0.85) : Color.black.opacity(0.5)).frame(width: s.h(62), height: s.h(62))
                .overlay(Circle().stroke(Color.white.opacity(0.8), lineWidth: 1.5))
                .offset(x: CGFloat(vx) / 32767 * s.h(25),
                        y: CGFloat(vy) / 32767 * s.h(25))
            Text(sprinting ? "SPRINT" : label).font(s.hf(17)).foregroundStyle(.white).noWrap()
        }.scaleEffect(scale).opacity(sprinting ? 1 : opacity)
        .contentShape(Circle())
    }

    private func psButton(_ s: S) -> some View {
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
        bridge.decoder.attach(to: self, aspect: aspect)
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
// between buttons reassigns, stick tap = L3/R3 pulse. Left stick
// pushed PAST its outer ring holds L3 (sprint) until the finger
// pulls back inside the ring or lifts — host and guest share this
// tracker, so both get it (guest L3 rides the normal input relay;
// host filtering never blocks L3).

struct TouchTrackerConfig: Equatable {
    var settings: AppSettings
    var buttonScale: CGFloat
    var xbox: Bool
    /// Controls removed from hit-testing entirely (guest blocked
    /// buttons: hidden visually, must not steal taps invisibly).
    var hiddenIDs: Set<String> = []
}

enum TouchControl: Equatable {
    case button(UInt32, pill: String?)       // ChiakiButton raw value
    case trigger(left: Bool, label: String)  // L2/R2 analog pills
    case stick(left: Bool, label: String)
    /// Empty-area drag = DualSense touchpad finger. Only when
    /// Touchpad Swipe setting is ON (off by default).
    case touchpadSwipe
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
    var config = TouchTrackerConfig(settings: AppSettings(), buttonScale: 1, xbox: false)
    var onChange: ((ControllerState, Set<UInt32>, Set<String>, Set<String>) -> Void)?

    private struct Assignment {
        var control: TouchControl
        var start: Date
        var startPoint: CGPoint
        var current: CGPoint
        var maxDisplacement: CGFloat = 0
        /// Left stick past the ring: L3 held (sprint). Hysteresis
        /// state — engages past the ring, releases only once the
        /// finger is clearly back inside, so hovering on the edge
        /// can't flicker L3 on/off every touch sample.
        var sprinting = false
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

    // Regions mirror the visual overlay geometry exactly: centers
    // come from TouchLayout, so individually dragged buttons are
    // pressed exactly where they are drawn.
    private func regions() -> [Region] {
        let W = bounds.width, H = bounds.height
        guard W > 0, H > 0 else { return [] }
        let y = H / 658
        let sc = config.buttonScale
        let centers = TouchLayout.centers(settings: config.settings, size: bounds.size, xbox: config.xbox)
        let labels = TouchLayout.pillLabels(xbox: config.xbox)
        var out: [Region] = []
        func add(_ id: String, _ control: TouchControl, radius: CGFloat,
                 halfWidth: CGFloat? = nil, slop: CGFloat) {
            guard !config.hiddenIDs.contains(id), let c = centers[id] else { return }
            out.append(Region(control: control, center: c, radius: radius,
                              halfWidth: halfWidth, slop: slop))
        }
        for (id, bit) in [(TouchControlID.dpadUp, ChiakiButton.dpadUp),
                          (TouchControlID.dpadRight, .dpadRight),
                          (TouchControlID.dpadDown, .dpadDown),
                          (TouchControlID.dpadLeft, .dpadLeft),
                          (TouchControlID.triangle, .triangle),
                          (TouchControlID.circle, .circle),
                          (TouchControlID.cross, .cross),
                          (TouchControlID.square, .square)] {
            add(id, .button(bit.rawValue, pill: nil), radius: 31 * y * sc, slop: 10)
        }
        add(TouchControlID.leftStick, .stick(left: true, label: config.xbox ? "LS" : "L3"),
            radius: 56 * y * sc, slop: 16)
        add(TouchControlID.rightStick, .stick(left: false, label: config.xbox ? "RS" : "R3"),
            radius: 56 * y * sc, slop: 16)
        // PS button: 62pt, NOT buttonSize-scaled (matches visual).
        add(TouchControlID.ps, .button(ChiakiButton.ps.rawValue, pill: nil),
            radius: 31 * y, slop: 10)
        for (id, control) in [(TouchControlID.l2, TouchControl.trigger(left: true, label: labels[TouchControlID.l2]!)),
                              (TouchControlID.r2, .trigger(left: false, label: labels[TouchControlID.r2]!)),
                              (TouchControlID.l1, .button(ChiakiButton.l1.rawValue, pill: labels[TouchControlID.l1]!)),
                              (TouchControlID.r1, .button(ChiakiButton.r1.rawValue, pill: labels[TouchControlID.r1]!)),
                              (TouchControlID.create, .button(ChiakiButton.share.rawValue, pill: labels[TouchControlID.create]!)),
                              (TouchControlID.touchpad, .button(ChiakiButton.touchpad.rawValue, pill: labels[TouchControlID.touchpad]!)),
                              (TouchControlID.options, .button(ChiakiButton.options.rawValue, pill: labels[TouchControlID.options]!))] {
            add(id, control, radius: 15 * y,
                halfWidth: TouchLayout.pillWidth(labels[id]!, size: bounds.size) / 2, slop: 8)
        }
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
        for id in Array(assignments.keys) {
            guard var a = assignments[id] else { continue }
            switch a.control {
            case .button(let bit, let pill):
                bits.insert(bit)
                if let pill { pills.insert(pill) }
            case .trigger(let left, let label):
                if left { state.l2 = 255 } else { state.r2 = 255 }
                pills.insert(label)
            case .touchpadSwipe:
                // Screen position -> touchpad coords, normalized
                // -1000...1000 (native maps to 1920x1080).
                state.touchpadActive = true
                let nx = bounds.width > 0 ? a.current.x / bounds.width * 2 - 1 : 0
                let ny = bounds.height > 0 ? a.current.y / bounds.height * 2 - 1 : 0
                state.touchpadX = Int16(clamping: Int(max(-1, min(1, nx)) * 1000))
                state.touchpadY = Int16(clamping: Int(max(-1, min(1, ny)) * 1000))
            case .stick(let left, let label):
                sticks.insert(label)
                let centers = TouchLayout.centers(settings: config.settings,
                                                  size: bounds.size, xbox: config.xbox)
                let center = centers[left ? TouchControlID.leftStick
                                          : TouchControlID.rightStick] ?? .zero
                // r = outer ring radius, exactly the drawn ring
                // (112 design units * y * buttonScale / 2).
                let r = max(56 * y * config.buttonScale, 1)
                let dx = a.current.x - center.x
                let dy = a.current.y - center.y
                let dist = hypot(dx, dy)
                // Radial clamp (circular gate like a real stick):
                // past the ring the direction stays true at full
                // deflection instead of squaring off per-axis.
                var nx = dx / r, ny = dy / r
                let mag = hypot(nx, ny)
                if mag > 1 { nx /= mag; ny /= mag }
                let vx = Int16(clamping: Int(nx * 32767))
                let vy = Int16(clamping: Int(ny * 32767))
                if left {
                    state.leftX = vx; state.leftY = vy
                    // Past the ring = sprint: hold L3. Engage the
                    // moment the finger crosses the ring, release
                    // only below 90% of the ring (hysteresis), and
                    // lifting the finger drops the assignment, so
                    // L3 can never stick on.
                    let wasSprinting = a.sprinting
                    if dist > r { a.sprinting = true }
                    else if dist < r * 0.9 { a.sprinting = false }
                    assignments[id] = a
                    if a.sprinting {
                        bits.insert(ChiakiButton.l3.rawValue)
                        sticks.insert("SPRINT")
                        if !wasSprinting { haptics.impactOccurred() }
                    }
                } else { state.rightX = vx; state.rightY = vy }
            }
        }
        state.buttons = bits.reduce(0, |)
        onChange?(state, bits, pills, sticks)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches {
            let p = t.location(in: self)
            // No control hit + Touchpad Swipe on = touchpad finger.
            let control = hit(p) ?? (config.settings.touchpadSwipeOn
                                     ? TouchControl.touchpadSwipe : nil)
            guard let control else { continue }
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
            // sticks + touchpad swipe stay captured until lift.
            if case .stick = a.control {} else if case .touchpadSwipe = a.control {}
            else if let control = hit(a.current),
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
            // Quick empty-area tap (swipe mode) = touchpad click.
            if !cancelled, case .touchpadSwipe = a.control,
               Date().timeIntervalSince(a.start) < 0.3, a.maxDisplacement < 6 {
                let bit = ChiakiButton.touchpad.rawValue
                pulseBits.insert(bit)
                haptics.impactOccurred()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                    guard let self, self.alive else { return }
                    self.pulseBits.remove(bit)
                    self.recompute()
                }
            }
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
