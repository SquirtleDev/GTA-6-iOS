import SwiftUI

/// Guest driving screen (relay phase 1): no video yet — that is the
/// WebRTC phase — but the guest's touch controls are live and relayed
/// to the host's PS5 session. Same layout math + UIKit tracker as the
/// host stream overlay, so buttons press exactly where drawn.
/// Blocked buttons (PS/Options/Create per settings) are hidden.
struct GuestControlView: View {
    @EnvironmentObject var store: SettingsStore
    @ObservedObject var relay = RelayService.shared
    @Environment(\.dismiss) var dismiss
    @State private var pressed: Set<UInt32> = []
    @State private var pressedPills: Set<String> = []

    private var xbox: Bool { store.s.controlType == .xbox }
    private var scale: CGFloat { CGFloat(store.s.buttonSize) / 7 }

    var body: some View {
        GeometryReader { g in
            let s = S(g.size)
            ZStack {
                Backdrop()
                VStack(spacing: s.h(6)) {
                    Text(relay.guestState == .active ? "YOU HAVE CONTROL" : relay.guestStatusText)
                        .font(s.hf(24)).foregroundStyle(.white).noWrap()
                    Text("Video relay is next phase — your inputs drive the host PS5 now")
                        .font(s.f(16)).foregroundStyle(Theme.lavender).noWrap()
                    if let ms = relay.guestLatencyMs {
                        Text("Relay \(ms) ms").font(s.f(15)).foregroundStyle(Theme.pink).noWrap()
                    }
                }.padding(.top, s.h(70)).frame(maxHeight: .infinity, alignment: .top)
                visuals(g, s).allowsHitTesting(false)
                TouchTrackerView(config: TouchTrackerConfig(
                    settings: store.s, buttonScale: scale, xbox: xbox)) { state, bits, pills, _ in
                    pressed = bits; pressedPills = pills
                    relay.sendGuestInput(state.filtering(
                        blockPS: store.s.blockPSButton,
                        blockOptions: store.s.blockOptionsButton,
                        blockShare: store.s.blockCaptureButton))
                }
                VStack {
                    HStack {
                        Button { relay.leaveGuest(); dismiss() } label: {
                            HStack(spacing: s.w(8)) {
                                PromptDisc(symbol: "○", s: s)
                                Text("LEAVE").font(s.hf(17)).foregroundStyle(.white).noWrap()
                            }.padding(.horizontal, s.w(14)).frame(height: s.h(32))
                            .background(Capsule().fill(Color.black.opacity(0.55)))
                            .overlay(Capsule().stroke(Color.white.opacity(0.7), lineWidth: 1))
                        }.buttonStyle(.plain)
                        Spacer()
                    }
                    Spacer()
                }.padding(.horizontal, s.w(20)).padding(.vertical, s.h(14))
            }
        }.ignoresSafeArea()
        .onDisappear { relay.sendGuestInput(.idle) }
    }

    private func hidden(_ id: String) -> Bool {
        switch id {
        case TouchControlID.ps: return store.s.blockPSButton
        case TouchControlID.options: return store.s.blockOptionsButton
        case TouchControlID.create: return store.s.blockCaptureButton
        default: return false
        }
    }

    private func visuals(_ g: GeometryProxy, _ s: S) -> some View {
        let centers = TouchLayout.centers(settings: store.s, size: g.size, xbox: xbox)
        let labels = TouchLayout.pillLabels(xbox: xbox)
        let round: [(String, String, UInt32)] = [
            (TouchControlID.dpadUp, "↑", ChiakiButton.dpadUp.rawValue),
            (TouchControlID.dpadRight, "→", ChiakiButton.dpadRight.rawValue),
            (TouchControlID.dpadDown, "↓", ChiakiButton.dpadDown.rawValue),
            (TouchControlID.dpadLeft, "←", ChiakiButton.dpadLeft.rawValue),
            (TouchControlID.triangle, xbox ? "Y" : "△", ChiakiButton.triangle.rawValue),
            (TouchControlID.circle, xbox ? "B" : "○", ChiakiButton.circle.rawValue),
            (TouchControlID.cross, xbox ? "A" : "✕", ChiakiButton.cross.rawValue),
            (TouchControlID.square, xbox ? "X" : "□", ChiakiButton.square.rawValue),
            (TouchControlID.ps, "PS", ChiakiButton.ps.rawValue),
        ]
        return ZStack {
            ForEach(round, id: \.0) { id, label, bit in
                if !hidden(id), let c = centers[id] {
                    Text(label).font(s.hf(20))
                        .foregroundStyle(pressed.contains(bit) ? .black : .white)
                        .frame(width: s.h(62 * scale), height: s.h(62 * scale))
                        .background(Circle().fill(pressed.contains(bit)
                            ? Theme.pink : Color.black.opacity(0.45)))
                        .overlay(Circle().stroke(Color.white.opacity(0.8), lineWidth: 1.5))
                        .position(c)
                }
            }
            ForEach([TouchControlID.l2, TouchControlID.l1, TouchControlID.create,
                     TouchControlID.touchpad, TouchControlID.options,
                     TouchControlID.r1, TouchControlID.r2], id: \.self) { id in
                if !hidden(id), let c = centers[id], let label = labels[id] {
                    Text(label).font(s.hf(16))
                        .foregroundStyle(pressedPills.contains(label) ? .black : .white)
                        .padding(.horizontal, s.w(22)).frame(height: s.h(36 * scale))
                        .background(Capsule().fill(pressedPills.contains(label)
                            ? Theme.pink : Color.black.opacity(0.45)))
                        .overlay(Capsule().stroke(Color.white.opacity(0.8), lineWidth: 1.5))
                        .position(c)
                }
            }
            ForEach([TouchControlID.leftStick, TouchControlID.rightStick], id: \.self) { id in
                if let c = centers[id] {
                    Circle().stroke(Color.white.opacity(0.8), lineWidth: 1.5)
                        .background(Circle().fill(Color.black.opacity(0.35)))
                        .frame(width: s.h(112 * scale), height: s.h(112 * scale))
                        .overlay(Text(id == TouchControlID.leftStick ? "L3" : "R3")
                            .font(s.hf(16)).foregroundStyle(.white))
                        .position(c)
                }
            }
        }
    }
}
