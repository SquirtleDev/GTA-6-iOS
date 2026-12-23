import SwiftUI

/// Touch layout editor: EVERY button is individually draggable —
/// each D-pad direction, face button, stick, L1/R1/L2/R2, CREATE,
/// TOUCHPAD, OPTIONS and PS. Saved positions (TouchLayout) are used
/// exactly by the in-game overlay + touch tracker. Defaults match
/// the old group layout. Host-blocked buttons hidden from guests.
struct TouchEditorView: View {
    @EnvironmentObject var store: SettingsStore
    @Environment(\.dismiss) var dismiss
    @State private var selected: String?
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
                controls(g, s)
                topBar(s)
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
                        Text("Drag any button to move it — every button moves on its own.")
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

    // MARK: every control individually draggable

    private func controls(_ g: GeometryProxy, _ s: S) -> some View {
        let centers = TouchLayout.centers(settings: store.s, size: g.size, xbox: xbox)
        let labels = TouchLayout.pillLabels(xbox: xbox)
        return ZStack {
            // D-pad directions, one by one
            ForEach([TouchControlID.dpadUp, TouchControlID.dpadRight,
                     TouchControlID.dpadDown, TouchControlID.dpadLeft], id: \.self) { id in
                let arrow = [TouchControlID.dpadUp: "▲", TouchControlID.dpadRight: "▶",
                             TouchControlID.dpadDown: "▼", TouchControlID.dpadLeft: "◀"][id]!
                draggable(id, centers, g, s) {
                    Text(arrow).font(.system(size: s.h(24), weight: .bold)).foregroundStyle(.white)
                        .frame(width: s.h(62), height: s.h(62))
                        .background(Circle().fill(Color.black.opacity(0.55)))
                        .overlay(Circle().stroke(Color.white.opacity(0.8), lineWidth: 1.5))
                        .scaleEffect(scale).opacity(opacity)
                }
            }
            // Face buttons, one by one
            ForEach([TouchControlID.triangle, TouchControlID.circle,
                     TouchControlID.cross, TouchControlID.square], id: \.self) { id in
                let label = xbox
                    ? [TouchControlID.triangle: "Y", TouchControlID.circle: "B",
                       TouchControlID.cross: "A", TouchControlID.square: "X"][id]!
                    : [TouchControlID.triangle: "△", TouchControlID.circle: "○",
                       TouchControlID.cross: "✕", TouchControlID.square: "□"][id]!
                draggable(id, centers, g, s) {
                    Text(label).font(.system(size: s.h(28), weight: .bold)).foregroundStyle(.white)
                        .frame(width: s.h(62), height: s.h(62))
                        .background(Circle().fill(Color.black.opacity(0.55)))
                        .overlay(Circle().stroke(Color.white.opacity(0.8), lineWidth: 1.5))
                        .scaleEffect(scale).opacity(opacity)
                }
            }
            // Sticks
            draggable(TouchControlID.leftStick, centers, g, s) { stickVisual(xbox ? "LS" : "L3", s) }
            draggable(TouchControlID.rightStick, centers, g, s) { stickVisual(xbox ? "RS" : "R3", s) }
            // Trigger / system pills, one by one
            ForEach([TouchControlID.l2, TouchControlID.l1, TouchControlID.create,
                     TouchControlID.touchpad, TouchControlID.options,
                     TouchControlID.r1, TouchControlID.r2], id: \.self) { id in
                if !(isGuest && ((id == TouchControlID.create && store.s.blockCaptureButton) ||
                                 (id == TouchControlID.options && store.s.blockOptionsButton))) {
                    draggable(id, centers, g, s) { pill(labels[id]!, s) }
                }
            }
            // PS button
            if !(isGuest && store.s.blockPSButton) {
                draggable(TouchControlID.ps, centers, g, s) { psVisual(s) }
            }
        }
    }

    private func draggable<C: View>(_ id: String, _ centers: [String: CGPoint],
                                    _ g: GeometryProxy, _ s: S,
                                    @ViewBuilder content: () -> C) -> some View {
        content()
            .padding(s.h(6))
            .overlay(
                RoundedRectangle(cornerRadius: s.h(10))
                    .stroke(Theme.pink, style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                    .opacity(selected == id ? 1 : 0)
            )
            .contentShape(Rectangle())
            .position(centers[id] ?? CGPoint(x: g.size.width / 2, y: g.size.height / 2))
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { v in
                    selected = id
                    let origin = g.frame(in: .global).origin
                    var pos = store.s.buttonPositions ?? [:]
                    pos[id] = CGPoint(
                        x: min(0.98, max(0.02, (v.location.x - origin.x) / g.size.width)),
                        y: min(0.98, max(0.02, (v.location.y - origin.y) / g.size.height)))
                    store.s.buttonPositions = pos
                })
    }

    private func pill(_ t: String, _ s: S) -> some View {
        Text(t).font(s.hf(17)).foregroundStyle(.white).noWrap()
            .padding(.horizontal, s.w(22)).frame(height: s.h(30))
            .background(Capsule().fill(Color.black.opacity(0.5)))
            .overlay(Capsule().stroke(Color.white.opacity(0.8), lineWidth: 1.5))
            .opacity(opacity)
    }

    private func stickVisual(_ label: String, _ s: S) -> some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.8), lineWidth: 1.5)
                .frame(width: s.h(112), height: s.h(112))
            Circle().fill(Color.black.opacity(0.5)).frame(width: s.h(62), height: s.h(62))
                .overlay(Circle().stroke(Color.white.opacity(0.8), lineWidth: 1.5))
            Text(label).font(s.hf(17)).foregroundStyle(.white).noWrap()
        }.scaleEffect(scale).opacity(opacity)
    }

    private func psVisual(_ s: S) -> some View {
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
