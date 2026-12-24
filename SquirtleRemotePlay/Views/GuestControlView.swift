import SwiftUI
import QuartzCore

/// Guest driving screen: live host video (MediaRelay P2P) under
/// the controls once frames land; touch controls are relayed
/// to the host's PS5 session. Visuals are IDENTICAL to the host stream
/// overlay (StreamView.touchOverlay): same TouchLayout centers from
/// the saved customization, 62pt round buttons, 112pt sticks with
/// moving knob, 30pt pills, buttonSize/7 scale, buttonOpacity/10
/// opacity, PS/Xbox labels. Blocked buttons (PS/Options/Create per
/// settings) are hidden AND removed from the touch tracker, so an
/// invisible button can never steal a tap. Status pill NEVER blocks
/// gameplay: full pill only while connecting/waiting/error and for
/// 4s after a state change once video is live, then it collapses to
/// a tiny dot at the bottom edge (stats overlay = one tiny line).
struct GuestControlView: View {
    @EnvironmentObject var store: SettingsStore
    @ObservedObject var relay = RelayService.shared
    @ObservedObject var media = MediaRelay.shared
    @Environment(\.dismiss) var dismiss
    @State private var touch = ControllerState.idle
    @State private var pressed: Set<UInt32> = []
    @State private var pressedPills: Set<String> = []
    @State private var activeSticks: Set<String> = []
    @State private var pillExpanded = true
    @State private var pillHideTask: Task<Void, Never>?
    @StateObject private var pip = PictureInPictureManager()
    @State private var macro = MacroRunner()
    @State private var macroState = ControllerState.idle
    /// Physical controller + real KBM for the guest (merged
    /// with touch before relay; turbo applies in RelayService).
    @State private var external = ControllerInput()
    @State private var externalState = ControllerState.idle
    @State private var shotStatus = ""
    @Environment(\.scenePhase) private var scenePhase

    /// Control only when active AND host granted Control.
    /// Queued / View permission = queue-watch view-only:
    /// video+audio live, no touch controls shown or sent.
    private var canControl: Bool {
        relay.guestState == .active
            && relay.guestPermissionGranted == .control
            && !relay.hostTakeoverActive
    }
    private var queuePosition: Int? {
        if case .queued(let pos) = relay.guestState { return pos }
        return nil
    }
    private var xbox: Bool { store.s.controlType == .xbox }
    private var scale: CGFloat { CGFloat(store.s.buttonSize) / 7 }
    private var opacity: Double { store.s.buttonOpacity / 10 }
    private var hiddenIDs: Set<String> {
        var ids: Set<String> = []
        if store.s.blockPSButton { ids.insert(TouchControlID.ps) }
        if store.s.blockOptionsButton { ids.insert(TouchControlID.options) }
        if store.s.blockCaptureButton { ids.insert(TouchControlID.create) }
        return ids
    }

    var body: some View {
        GeometryReader { g in
            let s = S(g.size)
            ZStack {
                // Live host video under the controls once frames land;
                // backdrop only while connecting (never obscures play).
                if media.guestVideoLive {
                    Color.black.ignoresSafeArea()
                    GuestVideoLayerView(aspect: store.s.aspectName)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                } else {
                    Backdrop()
                }
                if canControl {
                    visuals(g, s).allowsHitTesting(false)
                }
                if canControl {
                TouchTrackerView(config: TouchTrackerConfig(
                    settings: store.s, buttonScale: scale, xbox: xbox,
                    hiddenIDs: hiddenIDs)) { state, bits, pills, sticks in
                    touch = state; pressed = bits
                    pressedPills = pills; activeSticks = sticks
                    sendInput()
                }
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
                        if media.guestVideoLive {
                            topPill("📷", s) { screenshot() }
                            if store.s.pictureInPictureOn {
                                topPill(pip.isActive ? "PiP ■" : "PiP", s) {
                                    pip.configure(decoder: media.guestDecoder)
                                    pip.toggle()
                                }
                            }
                            if canControl, store.s.macroOn {
                                topPill("MACRO", s) {
                                    macro.run(preset: store.s.macroPresetName)
                                }
                            }
                        }
                    }
                    if !shotStatus.isEmpty {
                        Text(shotStatus).font(s.f(14, .semibold))
                            .foregroundStyle(Theme.pink).noWrap()
                            .padding(.horizontal, s.w(12)).frame(height: s.h(26))
                            .background(Capsule().fill(Color.black.opacity(0.55)))
                            .allowsHitTesting(false)
                    }
                    if relay.guestState == .readyCheck {
                        // Ready-check: claim control within 60 s.
                        VStack(spacing: s.h(8)) {
                            Text("YOUR TURN!").font(s.hf(30))
                                .foregroundStyle(.white).noWrap()
                            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                                Text(relay.readyBy.map {
                                    "Tap Ready within \(max(0, Int($0 - ctx.date.timeIntervalSince1970)))s or you go back to #1 in queue"
                                } ?? "Tap Ready to claim control")
                                    .font(s.f(16, .semibold))
                                    .foregroundStyle(Theme.lavender).noWrap()
                            }
                            Button {
                                MenuSounds.shared.play(.popupYes)
                                relay.confirmReady()
                            } label: {
                                Text("READY  ✕").font(s.hf(24))
                                    .foregroundStyle(.white).noWrap()
                                    .padding(.horizontal, s.w(36))
                                    .frame(height: s.h(48))
                                    .background(Capsule().fill(Theme.pink))
                                    .overlay(Capsule().stroke(Color.white, lineWidth: 2))
                            }.buttonStyle(.plain)
                        }
                        .padding(.horizontal, s.w(28)).padding(.vertical, s.h(18))
                        .background(RoundedRectangle(cornerRadius: s.h(16))
                            .fill(Color.black.opacity(0.78)))
                        .overlay(RoundedRectangle(cornerRadius: s.h(16))
                            .stroke(Theme.pink, lineWidth: 2))
                        .padding(.top, s.h(30))
                    }
                    if relay.hostTakeoverActive,
                       relay.guestState == .active || relay.isQueued {
                        Text("HOST HAS CONTROL — your input is paused")
                            .font(s.hf(18)).foregroundStyle(.white).noWrap()
                            .padding(.horizontal, s.w(18)).frame(height: s.h(36))
                            .background(Capsule().fill(Color.black.opacity(0.72)))
                            .overlay(Capsule().stroke(Theme.pink, lineWidth: 1.5))
                            .padding(.top, s.h(10))
                            .allowsHitTesting(false)
                    }
                    if let notice = relay.hostNotice, relay.isQueued {
                        Text(notice).font(s.f(15, .semibold))
                            .foregroundStyle(Theme.pink).noWrap()
                            .padding(.horizontal, s.w(14)).frame(height: s.h(30))
                            .background(Capsule().fill(Color.black.opacity(0.65)))
                            .padding(.top, s.h(8))
                            .allowsHitTesting(false)
                    }
                    Spacer()
                    if relay.isQueued {
                        // Queue only — never on the active player's
                        // screen. Watch the host's Discord Go Live
                        // while waiting; position stays put.
                        VStack(alignment: .leading, spacing: s.h(8)) {
                            QueueSnapshotText(
                                position: queuePosition,
                                activeName: relay.queueActiveName,
                                waitingNames: relay.queueWaitingNames,
                                awayFlags: relay.queueAwayFlags, s: s)
                            turnTimerLine(s)
                            DiscordWatchButton(url: relay.hostDiscordWatchURL, s: s)
                        }
                        .padding(.horizontal, s.w(18)).padding(.vertical, s.h(12))
                        .background(RoundedRectangle(cornerRadius: s.h(14))
                            .fill(Color.black.opacity(0.62)))
                        .overlay(RoundedRectangle(cornerRadius: s.h(14))
                            .stroke(Color.white.opacity(0.4), lineWidth: 1))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.bottom, s.h(10))
                    }
                    if relay.guestState == .active {
                        turnTimerLine(s)
                            .padding(.horizontal, s.w(12)).frame(height: s.h(24))
                            .background(Capsule().fill(Color.black.opacity(0.45)))
                            .allowsHitTesting(false)
                            .padding(.bottom, s.h(6))
                    }
                    statusPill(s)
                        .animation(.easeInOut(duration: 0.3), value: pillExpanded)
                }.padding(.horizontal, s.w(20)).padding(.vertical, s.h(14))
            }
        }.ignoresSafeArea()
        .onAppear {
            schedulePillHide()
            macro.onState = { state in macroState = state; sendInput() }
            external.onState = { state in externalState = state; sendInput() }
            external.deadzoneLeftPercent = store.s.deadzoneLeft
            external.deadzoneRightPercent = store.s.deadzoneRight
            external.start()
            pip.configure(decoder: media.guestDecoder)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background, media.guestVideoLive,
               store.s.pictureInPictureOn {
                pip.configure(decoder: media.guestDecoder)
                pip.start()
            }
            // Back from Discord: refresh queue position/state
            // immediately; session was never left.
            if phase == .active { relay.resyncGuest() }
        }
        .onChange(of: pillStateKey) { _, _ in
            pillExpanded = true
            schedulePillHide()
        }
        .onDisappear {
            pillHideTask?.cancel()
            pip.stop(); macro.stop(); external.stop()
            relay.sendGuestInput(.idle)
        }
    }

    /// State identity for pill re-expansion. Deliberately excludes
    /// fps/sent counters, which change constantly and would keep
    /// the pill on screen forever.
    private var pillStateKey: String {
        "\(relay.guestState)-\(canControl)-\(media.guestVideoLive)-\(relay.isQueued)"
    }

    private func schedulePillHide() {
        pillHideTask?.cancel()
        // Only auto-hide once video is live; connecting / waiting /
        // error states keep the full pill so the guest knows why
        // there is no picture yet.
        guard media.guestVideoLive else { pillExpanded = true; return }
        pillHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if !Task.isCancelled { pillExpanded = false }
        }
    }

    /// Status pill: full while connecting or just after a state
    /// change, then minimized so it never blocks gameplay — a tiny
    /// dot at the bottom edge, or one small stats line when the
    /// Stats Overlay setting is on. Hit-testing always off.
    private func statusPill(_ s: S) -> some View {
        let active = relay.guestState == .active
        let title = relay.guestState == .readyCheck ? "YOUR TURN — TAP READY"
            : relay.hostTakeoverActive && active ? "HOST HAS CONTROL"
            : canControl ? "YOU HAVE CONTROL"
            : relay.isQueued ? "QUEUED\(queuePosition.map { " #\($0) OF \(RelayQueue.maxWaiting)" } ?? "") — VIEW ONLY"
            : active ? "WATCHING — VIEW ONLY"
            : relay.guestStatusText.uppercased()
        var sub = media.guestVideoState
        if store.s.statsOverlay {
            sub += " · " + media.guestDecoder.statsText
        }
        if let ms = relay.guestLatencyMs { sub += " · relay \(ms) ms" }
        if active { sub += " · sent \(relay.guestInputsSent)" }
        if let preset = relay.streamPresetLabel { sub += " · \(preset)" }
        if relay.hostTakeoverActive { sub += " · HOST HAS CONTROL" }
        return Group {
            if pillExpanded || !media.guestVideoLive {
                VStack(spacing: s.h(2)) {
                    Text(title).font(s.hf(20))
                        .foregroundStyle(active ? Theme.pink : .white).noWrap()
                    Text(sub).font(s.f(14)).foregroundStyle(Theme.lavender).noWrap()
                }
                .padding(.horizontal, s.w(22)).padding(.vertical, s.h(8))
                .background(Capsule().fill(Color.black.opacity(0.6)))
                .overlay(Capsule().stroke(Color.white.opacity(0.5), lineWidth: 1))
            } else if store.s.statsOverlay {
                Text(sub).font(s.f(10)).foregroundStyle(.white.opacity(0.75)).noWrap()
                    .padding(.horizontal, s.w(10)).padding(.vertical, s.h(2))
                    .background(Capsule().fill(Color.black.opacity(0.35)))
            } else {
                Circle().fill(Theme.pink.opacity(0.55))
                    .frame(width: s.h(6), height: s.h(6))
            }
        }
        .allowsHitTesting(false)
    }

    /// Turn countdown (active + queued see active player's time).
    /// Small line, never blocks gameplay; last minute turns pink.
    private func turnTimerLine(_ s: S) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let now = ctx.date.timeIntervalSince1970
            if let text = TurnTimer.text(endsAt: relay.turnEndsAt, now: now) {
                Text(TurnTimer.isLastMinute(endsAt: relay.turnEndsAt, now: now)
                     ? "⚠ LAST MINUTE — \(text)" : "Turn: \(text)")
                    .font(s.f(15, .semibold))
                    .foregroundStyle(TurnTimer.isLastMinute(
                        endsAt: relay.turnEndsAt, now: now)
                        ? Theme.pink : Theme.lavender)
                    .noWrap()
            }
        }
    }

    private func sendInput() {
        guard canControl else { return }
        relay.sendGuestInput(touch.merged(with: externalState)
            .merged(with: macroState)
            .filtering(blockPS: store.s.blockPSButton,
                       blockOptions: store.s.blockOptionsButton,
                       blockShare: store.s.blockCaptureButton))
    }
    private func topPill(_ label: String, _ s: S,
                         action: @escaping () -> Void) -> some View {
        Button { action() } label: {
            Text(label).font(s.hf(16)).foregroundStyle(.white).noWrap()
                .padding(.horizontal, s.w(12)).frame(height: s.h(30))
                .background(Capsule().fill(Color.black.opacity(0.55)))
                .overlay(Capsule().stroke(Color.white.opacity(0.7), lineWidth: 1))
        }.buttonStyle(.plain)
    }
    private func screenshot() {
        shotStatus = "Capturing…"
        media.guestDecoder.captureScreenshot(
            requestIDR: { MediaRelay.shared.requestGuestIDR() }) { image in
            guard let image else {
                shotStatus = "Screenshot failed — no frame yet"; return
            }
            VideoSampleDecoder.saveToPhotos(image) { _, message in
                shotStatus = message
            }
        }
    }
    private func isPressed(_ bit: ChiakiButton) -> Bool { pressed.contains(bit.rawValue) }

    // Identical geometry/labels to StreamView.touchOverlay.
    private func visuals(_ g: GeometryProxy, _ s: S) -> some View {
        let centers = TouchLayout.centers(settings: store.s, size: g.size, xbox: xbox)
        let labels = TouchLayout.pillLabels(xbox: xbox)
        func at(_ id: String) -> CGPoint { centers[id] ?? .zero }
        return ZStack {
            ForEach([TouchControlID.l2, TouchControlID.l1, TouchControlID.create,
                     TouchControlID.touchpad, TouchControlID.options,
                     TouchControlID.r1, TouchControlID.r2], id: \.self) { id in
                if !hiddenIDs.contains(id) {
                    triggerPill(labels[id]!, s).position(at(id))
                }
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
            if !hiddenIDs.contains(TouchControlID.ps) {
                psButton(s).position(at(TouchControlID.ps))
            }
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
    }

    private func stick(_ s: S, left: Bool, label: String) -> some View {
        let vx = left ? touch.leftX : touch.rightX
        let vy = left ? touch.leftY : touch.rightY
        // Left stick pushed past its ring = sprint (L3 held),
        // identical to the host overlay.
        let sprinting = left && activeSticks.contains("SPRINT")
        return ZStack {
            Circle().stroke(sprinting ? Theme.pink : Color.white.opacity(0.8),
                            lineWidth: sprinting ? 3 : 1.5)
                .frame(width: s.h(112), height: s.h(112))
            Circle().fill(activeSticks.contains(label) ? Theme.pink.opacity(0.85) : Color.black.opacity(0.5))
                .frame(width: s.h(62), height: s.h(62))
                .overlay(Circle().stroke(Color.white.opacity(0.8), lineWidth: 1.5))
                .offset(x: CGFloat(vx) / 32767 * s.h(25),
                        y: CGFloat(vy) / 32767 * s.h(25))
            Text(sprinting ? "SPRINT" : label).font(s.hf(17)).foregroundStyle(.white).noWrap()
        }.scaleEffect(scale).opacity(sprinting ? 1 : opacity)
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
    }
}

/// Guest decode layer (MediaRelay.guestDecoder), same attach logic
/// as the host StreamHostView, aspect setting honored.
struct GuestVideoLayerView: UIViewRepresentable {
    var aspect: String = "16:9"
    func makeUIView(context: Context) -> GuestVideoHostView {
        let v = GuestVideoHostView(); v.aspect = aspect; return v
    }
    func updateUIView(_ v: GuestVideoHostView, context: Context) {
        v.aspect = aspect; v.attach()
    }
}
final class GuestVideoHostView: UIView {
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
        MediaRelay.shared.guestDecoder.attach(to: self, aspect: aspect)
    }
}
