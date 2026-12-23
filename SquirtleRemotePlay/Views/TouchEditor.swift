import SwiftUI

/// Touch layout editor, 1:1 with previews: dimmed gameplay (preview seed)
/// / backdrop, TOUCH LAYOUT EDITOR title + subtitle + pink note, trigger
/// pills, D-pad and face buttons keep exact positions and move as ONE
/// group each (pink dashed outline + corner squares + label pill),
/// sticks, real PlayStation logo button center-bottom, settings-style
/// slider panel. Host-blocked buttons hidden from the guest entirely.
struct TouchEditorView: View {
    @EnvironmentObject var store: SettingsStore
    @Environment(\.dismiss) var dismiss
    var isGuest = false

    private var xbox: Bool {
        PreviewSeed.screen == "touch-editor-xbox" || store.s.controlType == .xbox
    }
    private var scale: CGFloat { CGFloat(store.s.buttonSize) / 7 }
    private var opacity: Double { store.s.buttonOpacity / 10 }

    var body: some View {
        GeometryReader { g in
            let s = S(g.size)
            ZStack {
                Backdrop(resource: PreviewSeed.enabled ? "gameplay" : "backdrop")
                Color(red: 0.23, green: 0.16, blue: 0.36).opacity(0.38).ignoresSafeArea()
                topBar(s)
                triggers(s)
                group(center: $store.s.dpadCenter, in: g, s: s, label: "D-PAD · DRAG TO MOVE") { dpad(s) }
                group(center: $store.s.faceCenter, in: g, s: s, label: "BUTTONS · DRAG TO MOVE") { faceButtons(s) }
                stick(center: $store.s.leftStickCenter, in: g, s: s, label: xbox ? "LS" : "L3")
                stick(center: $store.s.rightStickCenter, in: g, s: s, label: xbox ? "RS" : "R3")
                if !(isGuest && store.s.blockPSButton) { psButton(g, s) }
                sliderPanel(s).position(x: g.size.width / 2, y: g.size.height - s.h(48))
            }
        }.ignoresSafeArea()
    }

    private func topBar(_ s: S) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: s.h(3)) {
                    Text("TOUCH LAYOUT EDITOR").font(s.hf(28)).foregroundStyle(.white).noWrap()
                    HStack(spacing: s.w(36)) {
                        Text("Drag buttons to move them. Tap a button to select it.")
                            .font(s.f(16, .regular)).foregroundStyle(Theme.lavender).noWrap()
                        Text("Host-blocked buttons are hidden for guests.")
                            .font(s.f(16, .regular)).foregroundStyle(Theme.pink).noWrap()
                    }
                }
                Spacer()
                HStack(spacing: s.w(28)) {
                    FooterPrompt(label: "RESET", symbol: xbox ? "Y" : "△", s: s) { store.resetLayout() }
                    FooterPrompt(label: "DONE", symbol: xbox ? "A" : "✕", s: s) {
                        MenuSounds.shared.play(.select); dismiss()
                    }
                }
            }
            .padding(.horizontal, s.w(24)).padding(.top, s.h(20))
            .padding(.bottom, s.h(12))
            .background(Color.black.opacity(0.35))
            Spacer()
        }
    }

    private func triggers(_ s: S) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: s.w(18)) {
                pill(xbox ? "LT" : "L2", s); pill(xbox ? "LB" : "L1", s)
                Spacer()
                if !(isGuest && store.s.blockCaptureButton) { pill(xbox ? "VIEW" : "CREATE", s) }
                pill(xbox ? "SHARE" : "TOUCHPAD", s)
                if !(isGuest && store.s.blockOptionsButton) { pill(xbox ? "MENU" : "OPTIONS", s) }
                Spacer()
                pill(xbox ? "RB" : "R1", s); pill(xbox ? "RT" : "R2", s)
            }.padding(.horizontal, s.w(40)).padding(.top, s.h(108))
            Spacer()
        }
    }
    private func pill(_ t: String, _ s: S) -> some View {
        Text(t).font(s.hf(17)).foregroundStyle(.white).noWrap()
            .padding(.horizontal, s.w(22)).frame(height: s.h(30))
            .background(Capsule().fill(Color.black.opacity(0.5)))
            .overlay(Capsule().stroke(Color.white.opacity(0.8), lineWidth: 1.5))
            .opacity(opacity)
    }

    private func dpad(_ s: S) -> some View {
        // PS separated petals / Xbox dish cross (preview) — one group.
        if xbox {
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
            }.frame(width: s.h(176), height: s.h(176)).scaleEffect(scale).opacity(opacity))
        }
        let arrows = ["▲", "▶", "▼", "◀"]
        return AnyView(ZStack {
            ForEach(0..<4, id: \.self) { i in
                let a = Double(i) * .pi / 2
                Text(arrows[i]).font(.system(size: s.h(24), weight: .bold)).foregroundStyle(.white)
                    .frame(width: s.h(62), height: s.h(62))
                    .background(Circle().fill(Color.black.opacity(0.55)))
                    .overlay(Circle().stroke(Color.white.opacity(0.8), lineWidth: 1.5))
                    .offset(x: CGFloat(sin(a)) * s.h(54), y: CGFloat(-cos(a)) * s.h(54))
            }
        }.frame(width: s.h(176), height: s.h(176)).scaleEffect(scale).opacity(opacity))
    }
    private func faceButtons(_ s: S) -> some View {
        let labels = xbox ? ["Y", "B", "A", "X"] : ["△", "○", "✕", "□"]
        return ZStack {
            ForEach(0..<4, id: \.self) { i in
                let a = Double(i) * .pi / 2
                Text(labels[i]).font(.system(size: s.h(28), weight: .bold)).foregroundStyle(.white)
                    .frame(width: s.h(62), height: s.h(62))
                    .background(Circle().fill(Color.black.opacity(0.55)))
                    .overlay(Circle().stroke(Color.white.opacity(0.8), lineWidth: 1.5))
                    .offset(x: CGFloat(sin(a)) * s.h(54), y: CGFloat(-cos(a)) * s.h(54))
            }
        }.frame(width: s.h(176), height: s.h(176)).scaleEffect(scale).opacity(opacity)
    }

    private func group<C: View>(center: Binding<CGPoint>, in g: GeometryProxy, s: S,
                                 label: String, @ViewBuilder content: () -> C) -> some View {
        VStack(spacing: s.h(8)) {
            content()
                .padding(s.h(10))
                .overlay(
                    ZStack {
                        RoundedRectangle(cornerRadius: s.h(12))
                            .stroke(Theme.pink, style: StrokeStyle(lineWidth: 1.5, dash: [7, 6]))
                        ForEach(0..<4, id: \.self) { i in
                            Rectangle().fill(Theme.pink)
                                .frame(width: s.h(11), height: s.h(11))
                                .position(x: i % 2 == 0 ? 0 : s.h(196),
                                          y: i < 2 ? 0 : s.h(196))
                        }
                    }
                )
            Text(label).font(s.hf(16)).foregroundStyle(Theme.pink).noWrap()
                .padding(.horizontal, s.w(14)).frame(height: s.h(26))
                .background(RoundedRectangle(cornerRadius: s.h(7)).fill(Color.black.opacity(0.65)))
        }
        .position(x: center.wrappedValue.x * g.size.width,
                  y: center.wrappedValue.y * g.size.height)
        .gesture(DragGesture().onChanged { v in
            center.wrappedValue = CGPoint(x: v.location.x / g.size.width,
                                          y: v.location.y / g.size.height)
        })
    }

    private func stick(center: Binding<CGPoint>, in g: GeometryProxy, s: S, label: String) -> some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.8), lineWidth: 1.5)
                .frame(width: s.h(112), height: s.h(112))
            Circle().fill(Color.black.opacity(0.5)).frame(width: s.h(62), height: s.h(62))
                .overlay(Circle().stroke(Color.white.opacity(0.8), lineWidth: 1.5))
            Text(label).font(s.hf(17)).foregroundStyle(.white).noWrap()
        }.scaleEffect(scale).opacity(opacity)
        .position(x: center.wrappedValue.x * g.size.width,
                  y: center.wrappedValue.y * g.size.height)
        .gesture(DragGesture().onChanged { v in
            center.wrappedValue = CGPoint(x: v.location.x / g.size.width,
                                          y: v.location.y / g.size.height)
        })
    }

    private func psButton(_ g: GeometryProxy, _ s: S) -> some View {
        // Real PlayStation logo, exact white asset — never redrawn, no box.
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
        .background(Circle().fill(Color.black.opacity(0.55)))
        .overlay(Circle().stroke(Color.white.opacity(0.8), lineWidth: 1.5))
        .opacity(opacity)
        .position(x: g.size.width / 2, y: g.size.height * 0.78)
    }

    private func sliderPanel(_ s: S) -> some View {
        VStack(alignment: .leading, spacing: s.h(14)) {
            sliderRow("Button Size", $store.s.buttonSize, s)
            sliderRow("Button Opacity", $store.s.buttonOpacity, s)
        }
        .padding(.horizontal, s.w(110)).padding(.vertical, s.h(18))
        .background(RoundedRectangle(cornerRadius: s.h(14)).fill(Color(red: 0.13, green: 0.07, blue: 0.22).opacity(0.72)))
    }
    private func sliderRow(_ label: String, _ binding: Binding<Double>, _ s: S) -> some View {
        HStack(spacing: s.w(28)) {
            Text(label).font(s.f(18)).foregroundStyle(.white).noWrap()
                .frame(width: s.w(130), alignment: .leading)
            GTASlider(value: binding, s: s, width: 220) { MenuSounds.shared.play(.adjust) }
            Text("\(Int(binding.wrappedValue))").font(s.f(18)).foregroundStyle(.white).noWrap()
        }
    }
}
