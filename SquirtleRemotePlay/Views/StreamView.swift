import SwiftUI
import AVFoundation

/// M4 local stream: wake/connect paired PS5, H.265 decode layer,
/// audio via bridge, physical controller + touch overlay, rumble.
/// Gameplay never obscured: status only while connecting/failed,
/// touch controls translucent + hideable.
struct StreamView: View {
    @EnvironmentObject var store: SettingsStore
    @Environment(\.dismiss) var dismiss
    @State private var status = "Searching for your PS5…"
    @State private var failed = false
    @State private var connected = false
    @State private var showTouch = true
    @State private var touch = ControllerState.idle
    @State private var loginPIN = ""
    @State private var needsPIN = false
    @State private var logs: [String] = []

    var body: some View {
        GeometryReader { g in
            let s = S(g.size)
            ZStack {
                Color.black.ignoresSafeArea()
                StreamLayerView().ignoresSafeArea()
                if showTouch && connected { touchOverlay(s) }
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
                        Spacer()
                        if connected {
                            Text("\(store.s.quality) · \(store.s.codecName)").font(s.hf(16))
                                .foregroundStyle(Theme.pink).noWrap()
                                .padding(.horizontal, s.w(12)).frame(height: s.h(30))
                                .background(Capsule().fill(Color.black.opacity(0.55)))
                        }
                        Button { showTouch.toggle() } label: {
                            Text(showTouch ? "HIDE TOUCH" : "TOUCH").font(s.hf(16))
                                .foregroundStyle(.white).noWrap()
                                .padding(.horizontal, s.w(12)).frame(height: s.h(30))
                                .background(Capsule().fill(Color.black.opacity(0.55)))
                        }.buttonStyle(.plain)
                    }
                    Spacer()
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
        .onDisappear { stop() }
    }

    private func stop() { sharedChiakiBridge.stopStream() }

    private func connect() async {
        failed = false; connected = false; needsPIN = false
        guard let paired = PairedHostStore.loadAny() else {
            status = "No paired PS5 saved. Pair first in Host tab."; failed = true; return
        }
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

    // MARK: touch overlay (merged in bridge via sendController;
    // physical controller handled by ControllerInput)
    private func send() { sharedChiakiBridge.sendController(touch) }
    private func btn(_ label: String, _ bit: ChiakiButton, _ s: S) -> some View {
        Text(label).font(s.hf(20)).foregroundStyle(.white)
            .frame(width: s.h(56), height: s.h(56))
            .background(Circle().fill(Color.white.opacity(0.14)))
            .overlay(Circle().stroke(Color.white.opacity(0.5), lineWidth: 1))
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in touch.buttons |= bit.rawValue; send() }
                .onEnded { _ in touch.buttons &= ~bit.rawValue; send() })
    }
    private func touchOverlay(_ s: S) -> some View {
        VStack {
            Spacer()
            HStack(alignment: .bottom) {
                // left stick
                ZStack {
                    Circle().fill(Color.white.opacity(0.10))
                        .overlay(Circle().stroke(Color.white.opacity(0.4), lineWidth: 1))
                    Circle().fill(Color.white.opacity(0.35)).frame(width: s.h(52), height: s.h(52))
                        .offset(x: CGFloat(touch.leftX) / 32767 * s.h(38),
                                y: CGFloat(touch.leftY) / 32767 * s.h(38))
                }.frame(width: s.h(130), height: s.h(130))
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        let r = s.h(65)
                        touch.leftX = Int16(clamping: Int(max(-1, min(1, v.translation.width / r)) * 32767))
                        touch.leftY = Int16(clamping: Int(max(-1, min(1, v.translation.height / r)) * 32767))
                        send()
                    }.onEnded { _ in touch.leftX = 0; touch.leftY = 0; send() })
                Spacer()
                VStack(spacing: s.h(8)) {
                    HStack(spacing: s.w(10)) { btn("L1", .l1, s); btn("R1", .r1, s); btn("≡", .options, s) }
                    HStack(spacing: s.w(10)) { btn("□", .square, s); btn("△", .triangle, s) }
                    HStack(spacing: s.w(10)) { btn("✕", .cross, s); btn("○", .circle, s) }
                }
            }.padding(.horizontal, s.w(28)).padding(.bottom, s.h(24))
        }
    }
}

struct StreamLayerView: UIViewRepresentable {
    func makeUIView(context: Context) -> StreamHostView { StreamHostView() }
    func updateUIView(_ v: StreamHostView, context: Context) { v.attach() }
}
final class StreamHostView: UIView {
    override func layoutSubviews() {
        super.layoutSubviews(); attach()
    }
    func attach() {
        #if CHIAKI_NATIVE_LINKED
        guard let bridge = sharedChiakiBridge as? NativeChiakiBridge else { return }
        let layer = bridge.decoder.displayLayer
        if layer.superlayer !== self.layer { self.layer.addSublayer(layer) }
        layer.frame = bounds
        #endif
    }
}
