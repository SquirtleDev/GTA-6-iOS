import SwiftUI

/// Touch layout editor. D-pad and face buttons keep their positions and move
/// as ONE group each. Blocked PS/Options/Capture buttons are hidden from the
/// guest entirely. Sliders are the exact settings sliders.
struct TouchEditorView: View {
    @EnvironmentObject var store: SettingsStore
    @Environment(\.dismiss) var dismiss
    var isGuest = false

    private var xbox: Bool { store.s.controlType == .xbox }
    private var scale: CGFloat { CGFloat(store.s.buttonSize) / 7 }
    private var opacity: Double { store.s.buttonOpacity / 10 }

    var body: some View {
        GeometryReader { g in
            ZStack {
                Backdrop().opacity(0.85)
                topBar
                triggers(g)
                group(center: $store.s.dpadCenter, in: g, label: "D-PAD · DRAG TO MOVE") { dpad }
                group(center: $store.s.faceCenter, in: g, label: "BUTTONS · DRAG TO MOVE") { faceButtons }
                stick(center: $store.s.leftStickCenter, in: g, label: xbox ? "LS" : "L3")
                stick(center: $store.s.rightStickCenter, in: g, label: xbox ? "RS" : "R3")
                if !(isGuest && store.s.blockPSButton) {
                    // Real PlayStation logo button, center bottom (exact white
                    // logo asset, decoded from AssetsEncoded in CI — never
                    // redrawn, never the letters "PS").
                    Group {
                        if !xbox, let url = Bundle.main.url(forResource: "ps-logo", withExtension: "png"),
                           let img = UIImage(contentsOfFile: url.path) {
                            Image(uiImage: img).resizable().scaledToFit()
                                .frame(width: 30, height: 24)
                        } else {
                            Text("XBOX").font(Theme.font(13, .bold)).foregroundStyle(.white)
                        }
                    }
                    .frame(width: 54, height: 54)
                    .background(Circle().fill(Color.black.opacity(0.45)))
                    .overlay(Circle().stroke(Color.white.opacity(0.7), lineWidth: 1.5))
                    .position(x: g.size.width / 2, y: g.size.height * 0.80)
                }
                sliderPanel.position(x: g.size.width / 2, y: g.size.height - 52)
            }.opacity(1)
        }.ignoresSafeArea()
    }

    private var topBar: some View {
        VStack {
            HStack {
                Text("TOUCH CONTROLS").font(Theme.font(24, .bold)).foregroundStyle(.white)
                Spacer()
                FooterPrompt(label: "RESET", symbol: xbox ? "Y" : "△") { store.resetLayout() }
                FooterPrompt(label: "DONE", symbol: xbox ? "A" : "✕") {
                    MenuSounds.shared.play(.select); dismiss()
                }
            }.padding(.horizontal, 32).padding(.top, 18)
            Spacer()
        }
    }
    private func triggers(_ g: GeometryProxy) -> some View {
        VStack {
            HStack {
                pill(xbox ? "LT" : "L2"); pill(xbox ? "LB" : "L1")
                Spacer()
                if !(isGuest && store.s.blockCaptureButton) { pill(xbox ? "VIEW" : "CREATE") }
                pill(xbox ? "SHARE" : "TOUCHPAD")
                if !(isGuest && store.s.blockOptionsButton) { pill(xbox ? "MENU" : "OPTIONS") }
                Spacer()
                pill(xbox ? "RB" : "R1"); pill(xbox ? "RT" : "R2")
            }.padding(.horizontal, 28).padding(.top, 64)
            Spacer()
        }
    }
    private func pill(_ t: String) -> some View {
        Text(t).font(Theme.font(15, .bold)).foregroundStyle(.white)
            .padding(.horizontal, 16).padding(.vertical, 9)
            .background(Capsule().fill(Color.black.opacity(0.45)))
            .overlay(Capsule().stroke(Color.white.opacity(0.7), lineWidth: 1.5))
            .opacity(opacity)
    }
    private var dpad: some View {
        // PS separated petals / Xbox dish — one group either way.
        ZStack {
            ForEach(0..<4, id: \.self) { i in
                let a = Double(i) * .pi / 2
                RoundedRectangle(cornerRadius: xbox ? 16 : 6)
                    .fill(Color.black.opacity(0.5))
                    .overlay(RoundedRectangle(cornerRadius: xbox ? 16 : 6)
                        .stroke(Color.white.opacity(0.7), lineWidth: 1.5))
                    .frame(width: 44, height: 44)
                    .offset(x: CGFloat(sin(a)) * 42, y: CGFloat(-cos(a)) * 42)
            }
        }.frame(width: 132, height: 132).scaleEffect(scale).opacity(opacity)
    }
    private var faceButtons: some View {
        let labels = xbox ? ["Y", "B", "A", "X"] : ["△", "○", "✕", "□"]
        return ZStack {
            ForEach(0..<4, id: \.self) { i in
                let a = Double(i) * .pi / 2
                Text(labels[i]).font(.system(size: 22, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 58, height: 58)
                    .background(Circle().fill(Color.black.opacity(0.5)))
                    .overlay(Circle().stroke(Color.white.opacity(0.7), lineWidth: 1.5))
                    .offset(x: CGFloat(sin(a)) * 58, y: CGFloat(-cos(a)) * 58)
            }
        }.frame(width: 180, height: 180).scaleEffect(scale).opacity(opacity)
    }
    private func group<C: View>(center: Binding<CGPoint>, in g: GeometryProxy,
                                 label: String, @ViewBuilder content: () -> C) -> some View {
        VStack(spacing: 4) {
            content()
            Text(label).font(Theme.font(13)).foregroundStyle(Theme.pink)
        }
        .padding(8)
        .overlay(RoundedRectangle(cornerRadius: 10)
            .stroke(Theme.pink, style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])))
        .position(x: center.wrappedValue.x * g.size.width,
                  y: center.wrappedValue.y * g.size.height)
        .gesture(DragGesture().onChanged { v in
            center.wrappedValue = CGPoint(x: v.location.x / g.size.width,
                                          y: v.location.y / g.size.height)
        })
    }
    private func stick(center: Binding<CGPoint>, in g: GeometryProxy, label: String) -> some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.7), lineWidth: 1.5).frame(width: 104, height: 104)
            Circle().fill(Color.black.opacity(0.5)).frame(width: 62, height: 62)
            Text(label).font(Theme.font(15, .bold)).foregroundStyle(.white)
        }.scaleEffect(scale).opacity(opacity)
        .position(x: center.wrappedValue.x * g.size.width,
                  y: center.wrappedValue.y * g.size.height)
        .gesture(DragGesture().onChanged { v in
            center.wrappedValue = CGPoint(x: v.location.x / g.size.width,
                                          y: v.location.y / g.size.height)
        })
    }
    private var sliderPanel: some View {
        HStack(spacing: 28) {
            HStack(spacing: 10) {
                Text("BUTTON SIZE").font(Theme.font(15)).foregroundStyle(.white)
                GTASlider(value: $store.s.buttonSize)
                ValueText(text: "\(Int(store.s.buttonSize))")
            }
            HStack(spacing: 10) {
                Text("BUTTON OPACITY").font(Theme.font(15)).foregroundStyle(.white)
                GTASlider(value: $store.s.buttonOpacity)
                ValueText(text: "\(Int(store.s.buttonOpacity))")
            }
        }.padding(.horizontal, 20).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.4)))
    }
}
