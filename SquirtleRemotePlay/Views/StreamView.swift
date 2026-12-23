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
    @State private var stickTapStart: [String: Date] = [:]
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
                if touchShown { touchOverlay(g, s) }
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
               Date().timeIntervalSince(lastTouchAt) > 5 { touchAutoVisible = false }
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

    private func press(_ bit: ChiakiButton, _ down: Bool) {
        if down { touch.buttons |= bit.rawValue; pressed.insert(bit.rawValue) }
        else { touch.buttons &= ~bit.rawValue; pressed.remove(bit.rawValue) }
        send()
    }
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
                triggerPill(xbox ? "LT" : "L2", s) { down in touch.l2 = down ? 255 : 0; send() }
                pill(xbox ? "LB" : "L1", .l1, s)
                Spacer()
                pill(xbox ? "VIEW" : "CREATE", .share, s)
                pill(xbox ? "SHARE" : "TOUCHPAD", .touchpad, s)
                pill(xbox ? "MENU" : "OPTIONS", .options, s)
                Spacer()
                pill(xbox ? "RB" : "R1", .r1, s)
                triggerPill(xbox ? "RT" : "R2", s) { down in touch.r2 = down ? 255 : 0; send() }
            }.padding(.horizontal, s.w(40)).padding(.top, s.h(108))
            Spacer().allowsHitTesting(false)
        }
    }
    private func pill(_ t: String, _ bit: ChiakiButton, _ s: S) -> some View {
        triggerPill(t, s) { down in press(bit, down) }
    }
    private func triggerPill(_ t: String, _ s: S, _ action: @escaping (Bool) -> Void) -> some View {
        let down = pressedPills.contains(t)
        return Text(t).font(s.hf(17)).foregroundStyle(down ? .black : .white).noWrap()
            .padding(.horizontal, s.w(22)).frame(height: s.h(30))
            .background(Capsule().fill(down ? Theme.pink : Color.black.opacity(0.5)))
            .overlay(Capsule().stroke(Color.white.opacity(down ? 1 : 0.8), lineWidth: down ? 2.5 : 1.5))
            .scaleEffect(down ? 0.92 : 1)
            .opacity(down ? 1 : opacity)
            // contentShape: without it only the text glyph is tappable
            // (the stick worked only because it had one) — buttons were dead.
            .contentShape(Capsule())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in touchActivity(); pressedPills.insert(t); action(true) }
                .onEnded { _ in pressedPills.remove(t); action(false) })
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
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in touchActivity(); press(bit, true) }
                .onEnded { _ in press(bit, false) })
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
                        .gesture(DragGesture(minimumDistance: 0)
                            .onChanged { _ in touchActivity(); press(bits[i], true) }
                            .onEnded { _ in press(bits[i], false) })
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
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { v in
                touchActivity(); activeSticks.insert(label)
                if stickTapStart[label] == nil { stickTapStart[label] = Date() }
                let r = s.h(56) * scale
                let x = Int16(clamping: Int(max(-1, min(1, v.translation.width / r)) * 32767))
                let y = Int16(clamping: Int(max(-1, min(1, v.translation.height / r)) * 32767))
                if left { touch.leftX = x; touch.leftY = y }
                else { touch.rightX = x; touch.rightY = y }
                send()
            }.onEnded { v in
                activeSticks.remove(label)
                let started = stickTapStart[label] ?? Date()
                stickTapStart[label] = nil
                if left { touch.leftX = 0; touch.leftY = 0 }
                else { touch.rightX = 0; touch.rightY = 0 }
                send()
                // Quick tap with no drag = stick click (L3/R3).
                if Date().timeIntervalSince(started) < 0.3,
                   abs(v.translation.width) < 6, abs(v.translation.height) < 6 {
                    let bit: ChiakiButton = left ? .l3 : .r3
                    press(bit, true)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { press(bit, false) }
                }
            })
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
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in touchActivity(); press(.ps, true) }
            .onEnded { _ in press(.ps, false) })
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
