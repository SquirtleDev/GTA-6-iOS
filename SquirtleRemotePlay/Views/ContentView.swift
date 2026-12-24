import SwiftUI
import UIKit

enum Tab: String, CaseIterable {
    case guest = "GUEST", video = "VIDEO", controller = "CONTROLLER"
    case audio = "AUDIO", controls = "CONTROLS", host = "HOST" // Guest first, Host last
}

enum Popup: Identifiable {
    case pairing, joinCode, guestRequest, sessionEnded, timesUp, displayName, qrScan, banList, discordStream, sessionTimer
    var id: Int { hashValue }
}

/// Settings shell, 1:1 with the approved previews (1170x658 design canvas,
/// scaled by `S`): exact backdrop, SETTINGS, slanted tabs with L1/R1,
/// section title, left list + scrollbar, right description panel, page
/// count bottom-left, per-tab PS footer prompts bottom-right.
/// Finger tap/scroll everywhere; controller navigates like the GTA
/// references (D-pad/stick move, L1/R1 tabs, left/right adjust,
/// Cross select, Circle back, Square/Triangle footer actions).
/// Settings persist; last tab is NOT remembered (always starts on Guest).

/// Reference box so the long-lived controller handler always calls
/// closures capturing the CURRENT view state (refreshed every render).
final class MenuNavBox {
    var handle: ((MenuIntent) -> Void)?
    var performRow: ((MenuIntent, Int) -> Void)?
}
struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject var store: SettingsStore
    @ObservedObject var relay = RelayService.shared
    @State private var showGuestControl = false
    @State private var tab: Tab
    @State private var popup: Popup?
    @State private var showTouchEditor: Bool
    @State private var showScheme: Bool
    @State private var showWatch: Bool
    @State private var showStream = false
    @State private var selectedRow = 0
    @State private var toast: GTAToast?
    @State private var navBox = MenuNavBox()

    init() {
        // Preview-seed screens for simulator screenshots (see PreviewSeed).
        switch PreviewSeed.screen {
        case "video": _tab = State(initialValue: .video)
        case "controller": _tab = State(initialValue: .controller)
        case "audio": _tab = State(initialValue: .audio)
        case "controls", "scheme", "scheme-xbox", "scheme-kbm":
            _tab = State(initialValue: .controls)
        case "host": _tab = State(initialValue: .host)
        default: _tab = State(initialValue: .guest)
        }
        switch PreviewSeed.screen {
        case "pairing": _popup = State(initialValue: .pairing)
        case "join-code": _popup = State(initialValue: .joinCode)
        case "guest-request": _popup = State(initialValue: .guestRequest)
        case "session-ended": _popup = State(initialValue: .sessionEnded)
        case "times-up": _popup = State(initialValue: .timesUp)
        case "session-timer": _popup = State(initialValue: .sessionTimer)
        default: _popup = State(initialValue: nil)
        }
        _showTouchEditor = State(initialValue:
            PreviewSeed.screen == "touch-editor" || PreviewSeed.screen == "touch-editor-xbox")
        _showScheme = State(initialValue:
            PreviewSeed.screen?.hasPrefix("scheme") == true)
        _showWatch = State(initialValue: PreviewSeed.screen == "watch")
        _toast = State(initialValue: PreviewSeed.screen == "toast"
            ? GTAToast(title: "NO PS5 FOUND", subtitle: "Pairing failed",
                       message: "No console answered on this WiFi. Same network as the PS5, Remote Play on, then try again.")
            : nil)
    }

    var body: some View {
        GeometryReader { g in
            let s = S(g)
            let _ = syncNavBox()
            mainStack(s)
        }
        .modifier(LifecycleModifier(
            showGuestControl: $showGuestControl,
            popup: $popup, tab: $tab,
            showTouchEditor: $showTouchEditor,
            showScheme: $showScheme, showWatch: $showWatch,
            showStream: $showStream, store: store,
            relay: relay, navBox: navBox,
            scenePhase: scenePhase))
    }


    @ViewBuilder private func mainStack(_ s: S) -> some View {
            ZStack {
                Backdrop()
                VStack(alignment: .leading, spacing: 0) {
                    Text("SETTINGS").font(s.hf(27)).foregroundStyle(.white).noWrap()
                        .padding(.top, s.h(14))
                    tabBar(s).padding(.top, s.h(7))
                    TabContent(tab: tab, s: s, selected: $selectedRow, popup: $popup,
                               showTouchEditor: $showTouchEditor, showScheme: $showScheme,
                               showWatch: $showWatch, showStream: $showStream,
                               navBox: navBox)
                    Spacer(minLength: 0)
                }
                .padding(.leading, s.w(21) + s.safeLeading)
                footer(s)
                ToastOverlay(toast: $toast, s: s)
                if let guest = relay.pendingGuest {
                    guestApprovalOverlay(guest, s)
                }
            }
    }

    /// Real guest request: host approves/denies. GTA popup style,
    /// top-leading, never blocks gameplay already in progress (it
    /// only appears in settings; stream screen is separate).
    private func guestApprovalOverlay(_ guest: RelayGuest, _ s: S) -> some View {
        VStack(alignment: .leading, spacing: s.h(10)) {
            Text("GUEST REQUEST").font(s.hf(22)).foregroundStyle(.white).noWrap()
            Text("\(guest.name) wants to control your PS5.")
                .font(s.f(18)).foregroundStyle(Theme.lavender).noWrap()
            HStack(spacing: s.w(16)) {
                Button {
                    MenuSounds.shared.play(.popupYes); relay.approve(guest)
                } label: {
                    HStack(spacing: s.w(8)) {
                        PromptDisc(symbol: "✕", s: s)
                        Text("APPROVE").font(s.hf(18)).foregroundStyle(.white).noWrap()
                    }.padding(.horizontal, s.w(16)).frame(height: s.h(36))
                    .background(Rectangle().fill(Theme.pink))
                }.buttonStyle(.plain)
                Button {
                    MenuSounds.shared.play(.backCancel); relay.deny(guest)
                } label: {
                    HStack(spacing: s.w(8)) {
                        PromptDisc(symbol: "○", s: s)
                        Text("DENY").font(s.hf(18)).foregroundStyle(.white).noWrap()
                    }.padding(.horizontal, s.w(16)).frame(height: s.h(36))
                    .background(Rectangle().fill(Color.black.opacity(0.6)))
                    .overlay(Rectangle().stroke(Color.white.opacity(0.7), lineWidth: 1))
                }.buttonStyle(.plain)
                Button {
                    MenuSounds.shared.play(.backCancel); relay.ban(guest)
                } label: {
                    Text("BAN").font(s.hf(18)).foregroundStyle(.white).noWrap()
                        .padding(.horizontal, s.w(16)).frame(height: s.h(36))
                        .background(Rectangle().fill(Color.red.opacity(0.75)))
                }.buttonStyle(.plain)
            }
        }
        .padding(s.w(20))
        .background(Color.black.opacity(0.82))
        .overlay(Rectangle().stroke(Theme.pink, lineWidth: 2))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.leading, s.w(21) + s.safeLeading).padding(.top, s.h(90))
    }

    private func tabBar(_ s: S) -> some View {
        HStack(spacing: 0) { // contiguous slanted tabs like preview, never clear
            ShoulderChip(label: "L1", s: s).onTapGesture { stepTab(-1) }
            ForEach(Tab.allCases, id: \.self) { t in
                Text(t.rawValue)
                    .font(s.hf(15))
                    .foregroundStyle(t == tab ? Theme.darkText : .white)
                    .noWrap()
                    .padding(.horizontal, s.w(9))
                    .frame(height: s.h(18))
                    .background(Parallelogram(slant: s.w(6))
                        .fill(t == tab ? Theme.selectedBar : Theme.tabFill))
                    .overlay(Parallelogram(slant: s.w(6))
                        .stroke(t == tab ? Color.clear : Color.white.opacity(0.55), lineWidth: 1))
                    .onTapGesture { if t != tab { tab = t; MenuSounds.shared.play(.tab) } }
            }
            ShoulderChip(label: "R1", s: s).onTapGesture { stepTab(1) }
            Spacer()
        }
    }
    private func stepTab(_ d: Int) {
        let all = Tab.allCases
        guard let i = all.firstIndex(of: tab) else { return }
        tab = all[MenuNavLogic.movedTab(current: i, delta: d, count: all.count)]
        MenuSounds.shared.play(.tab)
    }

    /// Refresh the controller handler with current state every render.
    private func syncNavBox() {
        navBox.handle = { intent in handleMenuIntent(intent) }
    }

    private func handleMenuIntent(_ intent: MenuIntent) {
        // Guest approval popup owns Cross/Circle while it's up.
        if let guest = relay.pendingGuest {
            switch intent {
            case .cross: MenuSounds.shared.play(.popupYes); relay.approve(guest)
            case .circle: MenuSounds.shared.play(.backCancel); relay.deny(guest)
            default: break
            }
            return
        }
        // Streaming / guest control: pad drives the PS5, never the menu.
        if showStream || showGuestControl { return }
        if showWatch {
            if intent == .circle || intent == .cross {
                MenuSounds.shared.play(.backCancel); showWatch = false
            }
            return
        }
        if showScheme || showTouchEditor {
            if intent == .circle {
                MenuSounds.shared.play(.backCancel)
                showScheme = false; showTouchEditor = false
            }
            return
        }
        if popup != nil { return } // popup handler owns intents
        switch intent {
        case .up:
            selectedRow = MenuNavLogic.movedRow(current: selectedRow, delta: -1, count: rowCount)
            MenuSounds.shared.play(.moveUp)
        case .down:
            selectedRow = MenuNavLogic.movedRow(current: selectedRow, delta: 1, count: rowCount)
            MenuSounds.shared.play(.moveDown)
        case .left, .right, .cross:
            navBox.performRow?(intent, selectedRow)
        case .l1: stepTab(-1)
        case .r1: stepTab(1)
        case .circle: back()
        case .square: squareAction()
        case .triangle: triangleAction()
        }
    }

    /// Square/Triangle mirror the footer prompts of the current tab.
    private func squareAction() {
        switch tab {
        case .video, .audio, .controller, .controls: restoreDefault()
        case .host:
            let code: String = store.s.joinCode
            let text: String = JoinCode.display(code)
            UIPasteboard.general.string = text
            MenuSounds.shared.play(.select)
        case .guest: break
        }
    }
    private func triangleAction() {
        switch tab {
        case .controller, .controls: restoreAll()
        case .host: store.refreshJoinCode(); MenuSounds.shared.play(.select)
        case .guest, .video, .audio: break
        }
    }

    private func footer(_ s: S) -> some View {
        VStack {
            Spacer()
            HStack(alignment: .bottom) {
                // Bottom-left = selected item position within this tab's
                // list (1/8, 2/8... as you move down), NOT the tab number.
                Text("\(selectedRow + 1) / \(rowCount)")
                    .font(s.f(16)).foregroundStyle(Theme.lavender).noWrap()
                Spacer()
                HStack(spacing: s.w(28)) { footerPrompts(s) }
            }
            .padding(.leading, s.w(21) + s.safeLeading).padding(.trailing, s.w(21) + s.safeLeading)
            .padding(.bottom, s.h(14))
        }
    }

    private var rowCount: Int {
        switch tab {
        case .guest: return 11
        case .video: return 16
        case .controller: return 12
        case .audio: return 6
        case .controls: return 11
        case .host: return 19
        }
    }
    private func back() {
        if tab != .guest { tab = .guest; MenuSounds.shared.play(.backCancel) }
        else {
            toast = GTAToast(title: "ALREADY HOME",
                             message: "You're on the first tab. L1 / R1 switch tabs.")
        }
    }
    @ViewBuilder private func footerPrompts(_ s: S) -> some View {
        switch tab {
        case .guest:
            FooterPrompt(label: "JOIN", symbol: "✕", s: s) {
                MenuSounds.shared.play(.select); popup = .joinCode
            }
            FooterPrompt(label: "BACK", symbol: "○", s: s) { back() }
        case .video, .audio:
            FooterPrompt(label: "RESTORE DEFAULT", symbol: "□", s: s) { restoreDefault() }
            FooterPrompt(label: "BACK", symbol: "○", s: s) { back() }
        case .controller, .controls:
            FooterPrompt(label: "RESTORE ALL", symbol: "△", s: s) { restoreAll() }
            FooterPrompt(label: "RESTORE DEFAULT", symbol: "□", s: s) { restoreDefault() }
            FooterPrompt(label: "BACK", symbol: "○", s: s) { back() }
        case .host:
            FooterPrompt(label: "REFRESH CODE", symbol: "△", s: s) {
                store.refreshJoinCode(); MenuSounds.shared.play(.select)
            }
            FooterPrompt(label: "COPY CODE", symbol: "□", s: s) {
                let code: String = store.s.joinCode
                let text: String = JoinCode.display(code)
                UIPasteboard.general.string = text
                MenuSounds.shared.play(.select)
            }
            FooterPrompt(label: "BACK", symbol: "○", s: s) { back() }
        }
    }

    private func restoreDefault() {
        // Current tab's settings back to preview defaults; pairing/code/layout kept.
        let d = AppSettings()
        switch tab {
        case .video:
            store.s.quality = d.quality; store.s.codec = d.codec; store.s.upscale = d.upscale
            store.s.frameGen = d.frameGen; store.s.hdr = d.hdr
            store.s.statsOverlay = d.statsOverlay; store.s.streamLog = d.streamLog
            store.s.inputDelayCompensation = d.inputDelayCompensation; store.s.aspect = d.aspect
            store.s.jitterBuffer = d.jitterBuffer; store.s.fec = d.fec; store.s.qosMarking = d.qosMarking
            store.s.frameGenTarget = d.frameGenTarget; store.s.motionVectors = d.motionVectors
            store.s.autoDisableSlow = d.autoDisableSlow
            store.s.pictureInPicture = d.pictureInPicture
        case .audio:
            store.s.voiceChat = d.voiceChat; store.s.gameVolume = d.gameVolume
            store.micEnabled = true; store.s.micVolume = d.micVolume
            store.s.menuSoundVolume = d.menuSoundVolume
        case .controller:
            store.s.vibrationStrength = d.vibrationStrength
            store.s.deadzoneLeft = d.deadzoneLeft; store.s.deadzoneRight = d.deadzoneRight
            store.s.menuHaptics = d.menuHaptics
            store.s.turboEnabled = d.turboEnabled; store.s.turboButton = d.turboButton
            store.s.turboRate = d.turboRate
            store.s.macroEnabled = d.macroEnabled; store.s.macroPreset = d.macroPreset
        case .controls:
            store.s.buttonSize = d.buttonSize; store.s.buttonOpacity = d.buttonOpacity
            store.s.leftHandedFlip = d.leftHandedFlip
            store.s.touchVisibility = d.touchVisibility
            store.s.touchpadSwipe = d.touchpadSwipe  // back to OFF
            store.s.mouseLook = d.mouseLook
        case .guest, .host:
            break
        }
        MenuSounds.shared.play(.select)
    }
    private func restoreAll() {
        let keep = store.s
        var d = AppSettings()
        d.paired = keep.paired; d.joinCode = keep.joinCode
        d.bannedGuests = keep.bannedGuests  // bans survive restore
        d.discordStreamURL = keep.discordStreamURL
        d.displayName = keep.displayName
        d.dpadCenter = keep.dpadCenter; d.faceCenter = keep.faceCenter
        d.leftStickCenter = keep.leftStickCenter; d.rightStickCenter = keep.rightStickCenter
        d.buttonPositions = keep.buttonPositions
        store.s = d
        store.micEnabled = true
        MenuSounds.shared.play(.select)
    }
}

/// Fullscreen queue watch (view only). Gameplay is never obscured while
/// actually playing — this is only the queued/watching state.
struct WatchFullscreenView: View {
    @Environment(\.dismiss) var dismiss
    @ObservedObject var relay = RelayService.shared
    private var queuePosition: Int? {
        if case .queued(let pos) = relay.guestState { return pos }
        return nil
    }
    var body: some View {
        GeometryReader { g in
            let s = S(g.size)
            ZStack {
                Backdrop(resource: PreviewSeed.enabled ? "gameplay" : "backdrop")
                VStack {
                    HStack(alignment: .top) {
                        Button { MenuSounds.shared.play(.backCancel); dismiss() } label: {
                            HStack(spacing: s.w(10)) {
                                PromptDisc(symbol: "○", s: s)
                                Text("BACK").font(s.hf(20)).foregroundStyle(.white).noWrap()
                            }
                            .padding(.horizontal, s.w(16)).frame(height: s.h(36))
                            .background(Capsule().fill(Color.black.opacity(0.55)))
                            .overlay(Capsule().stroke(Color.white.opacity(0.8), lineWidth: 1.5))
                        }.buttonStyle(.plain)
                        Spacer()
                        VStack(alignment: .trailing, spacing: s.h(2)) {
                            Text("WATCHING").font(s.hf(20)).foregroundStyle(.white).noWrap()
                            HStack(spacing: s.w(6)) {
                                Circle().fill(Theme.pink).frame(width: s.h(10), height: s.h(10))
                                Text("LIVE  ·  VIEW ONLY").font(s.hf(17)).foregroundStyle(Theme.pink).noWrap()
                            }
                        }
                    }
                    Spacer()
                    HStack(alignment: .bottom) {
                        VStack(alignment: .leading, spacing: s.h(6)) {
                            Text("QUEUE POSITION").font(s.hf(16, .medium)).foregroundStyle(Theme.lavender).noWrap()
                            Text(PreviewSeed.enabled ? "2 OF \(RelayQueue.maxWaiting)"
                                 : queuePosition.map { "#\($0) OF \(RelayQueue.maxWaiting)" } ?? "—")
                                .font(s.hf(28)).foregroundStyle(.white).noWrap()
                            if !PreviewSeed.enabled {
                                QueueSnapshotText(position: nil,
                                                  activeName: relay.queueActiveName,
                                                  waitingNames: relay.queueWaitingNames, s: s)
                            }
                            DiscordWatchButton(url: PreviewSeed.enabled
                                               ? DiscordWatchURL.validated("https://discord.gg/squirtleplay") // seed only
                                               : relay.hostDiscordWatchURL, s: s)
                        }
                        Spacer()
                        Text("No controls until it's your turn")
                            .font(s.f(16)).foregroundStyle(Theme.lavender).noWrap()
                    }
                }
                .padding(.horizontal, s.w(24)).padding(.top, s.h(18)).padding(.bottom, s.h(36))
            }
        }.ignoresSafeArea()
    }
}

/// Covers split out of ContentView.body: the long modifier
/// chain exceeded the local Swift type-checker budget.
private struct CoversModifier: ViewModifier {
    @Binding var showGuestControl: Bool
    @Binding var popup: Popup?
    @Binding var tab: Tab
    @Binding var showTouchEditor: Bool
    @Binding var showScheme: Bool
    @Binding var showWatch: Bool
    @Binding var showStream: Bool
    var store: SettingsStore
    var relay: RelayService
    func body(content: Content) -> some View {
        covers2(covers1(content))
    }
    private func covers1(_ content: Content) -> some View {
        content
        .fullScreenCover(isPresented: $showGuestControl) {
            GuestControlView().environmentObject(store)
        }
        .fullScreenCover(item: $popup) { p in
            if p == .qrScan {
                QRScannerView { code in
                    UserDefaults.standard.set(code, forKey: "guestJoinCode")
                    relay.join(code: code)
                }
            } else {
                PopupView(kind: p).environmentObject(store)
            }
        }
        .onOpenURL { url in
            // squirtle-remoteplay://join?code=12345678 (QR via Camera)
            if let code = JoinQR.parse(url.absoluteString) {
                UserDefaults.standard.set(code, forKey: "guestJoinCode")
                tab = .guest
                relay.join(code: code)
            }
        }
    }
    private func covers2(_ content: some View) -> some View {
        content
        .fullScreenCover(isPresented: $showTouchEditor) {
            TouchEditorView().environmentObject(store)
        }
        .fullScreenCover(isPresented: $showScheme) {
            ControlSchemeView().environmentObject(store)
        }
        .fullScreenCover(isPresented: $showWatch) {
            WatchFullscreenView()
        }
        .fullScreenCover(isPresented: $showStream) {
            StreamView().environmentObject(store)
        }
    }
}

private struct LifecycleModifier: ViewModifier {
    @Binding var showGuestControl: Bool
    @Binding var popup: Popup?
    @Binding var tab: Tab
    @Binding var showTouchEditor: Bool
    @Binding var showScheme: Bool
    @Binding var showWatch: Bool
    @Binding var showStream: Bool
    var store: SettingsStore
    var relay: RelayService
    var navBox: MenuNavBox
    var scenePhase: ScenePhase
    func body(content: Content) -> some View {
        content
        .onAppear {
            MenuControllerNav.shared.start()
            let box = navBox
            MenuControllerNav.shared.onIntent = { intent in box.handle?(intent) }
        }
        .task {
            if PairedHostStore.loadAny() != nil { store.s.paired = true }
            // Relay: host listens whenever a join code exists, so a
            // guest entering the code actually reaches this phone.
            relay.settingsProvider = { [weak store] in store?.s ?? AppSettings() }
            relay.onGuestInput = { state in sharedChiakiBridge.setGuestState(state) }
            relay.onBanGuest = { [weak store] id, name in
                store?.banGuest(id: id, name: name)
            }
            relay.onHostLog = { message in
                sharedChiakiBridge.onEvent?(.log(message))
            }
            // Guest media: host forwards raw stream frames/audio to
            // the approved guest (MediaRelay); guest IDR requests
            // come back through onIDRRequest.
            sharedChiakiBridge.onFrameTap = { data, codec in
                MediaRelay.shared.hostVideoFrame(data, codec: codec)
            }
            sharedChiakiBridge.onAudioTap = { data, channels, rate in
                MediaRelay.shared.hostAudioFrame(data, channels: channels,
                                                 sampleRate: rate)
            }
            sharedChiakiBridge.onRumbleTap = { left, right in
                MediaRelay.shared.hostRumble(left: left, right: right)
            }
            sharedChiakiBridge.onTriggerTap = { tl, tr, l, r, intensity in
                MediaRelay.shared.hostTrigger(
                    typeLeft: tl, typeRight: tr, left: l,
                    right: r, intensity: intensity)
            }
            MediaRelay.shared.onIDRRequest = {
                sharedChiakiBridge.requestIDR()
            }
            MediaRelay.shared.onStreamRestart = { h264 in
                sharedChiakiBridge.restartStream(
                    h264Fallback: h264)
            }
            MediaRelay.shared.parameterSetProvider = { codec in
                (sharedChiakiBridge as? NativeChiakiBridge)?
                    .decoder.parameterSetData(codec: codec)
            }
            MediaRelay.shared.guestVolume = Float(store.s.gameVolume / 10)
            if !store.s.joinCode.isEmpty { relay.startHosting(code: store.s.joinCode) }
            // Persistent queue spot: auto-rejoin same host when
            // Reconnect Auto-Resume is on; Guest tab also offers
            // a manual Resume row either way.
            if store.s.reconnectAutoResume, relay.savedQueueSpot != nil,
               relay.guestState == .idle {
                relay.resumeQueueSpot()
            }
            _ = await sharedChiakiBridge.discover()
        }
        .modifier(ChangesModifier(
            showGuestControl: $showGuestControl,
            popup: $popup, tab: $tab,
            showTouchEditor: $showTouchEditor,
            showScheme: $showScheme, showWatch: $showWatch,
            showStream: $showStream, store: store,
            relay: relay, scenePhase: scenePhase))
    }
}

private struct ChangesModifier: ViewModifier {
    @Binding var showGuestControl: Bool
    @Binding var popup: Popup?
    @Binding var tab: Tab
    @Binding var showTouchEditor: Bool
    @Binding var showScheme: Bool
    @Binding var showWatch: Bool
    @Binding var showStream: Bool
    var store: SettingsStore
    var relay: RelayService
    var scenePhase: ScenePhase
    func body(content: Content) -> some View {
        changes1c(changes1b(changes1a(changes2b(changes2a(content)))))
    }
    private func changes2a(_ content: Content) -> some View {
        content
        .onChange(of: store.s.joinCode) { _, code in
            if !code.isEmpty { relay.startHosting(code: code) }
        }
        .onChange(of: store.s.hostTakeover) { _, takeover in
            relay.broadcastHostState()
            if takeover == true {
                MediaRelay.shared.hostTrigger(
                    typeLeft: 0, typeRight: 0,
                    left: [UInt8](repeating: 0, count: 10),
                    right: [UInt8](repeating: 0, count: 10),
                    intensity: 0)
                MediaRelay.shared.clearGuestTriggers()
            }
        }
    }
    private func changes2b(_ content: some View) -> some View {
        content
        // Typed/preset session timer applies to the active turn
        // immediately (guest countdown updates via turnEndsAt).
        .onChange(of: store.s.sessionTimerMinutes) { _, _ in
            relay.applySessionTimerChange()
        }
        .onChange(of: store.s.streamPreset) { _, _ in relay.broadcastHostState() }
        .onChange(of: relay.guestState) { _, state in
            // Active = control screen; queued = same screen in
            // queue-watch view-only mode.
            if state == .active || state == .readyCheck || relay.isQueued {
                showGuestControl = true
            }
        }
    }
    private func changes1a(_ content: some View) -> some View {
        content
        .onChange(of: store.s.voiceChat) { _, _ in MediaRelay.shared.refreshVoice() }
        .onChange(of: store.micEnabled) { _, _ in MediaRelay.shared.refreshVoice() }
        .onChange(of: store.s.micVolume) { _, _ in MediaRelay.shared.refreshVoice() }
        .onChange(of: store.s.microphone) { _, _ in MediaRelay.shared.refreshVoice() }
    }
    private func changes1b(_ content: some View) -> some View {
        content
        .onChange(of: scenePhase) { _, phase in
            // Background Hosting: keep relay/media alive in
            // background (audio background mode + bg task).
            if phase == .background, store.s.backgroundHosting,
               !store.s.joinCode.isEmpty {
                BackgroundHosting.shared.start()
            } else if phase == .active {
                BackgroundHosting.shared.stop()
            }
        }
        .onChange(of: relay.queue.active?.id) { old, new in
            // Guest approved/promoted on THIS phone (host): start the
            // PS5 stream automatically if paired and not already in
            // it — guest input reaches the console only through a
            // live session. Only on a new active guest, so manually
            // disconnecting afterwards doesn't bounce straight back.
            if new != nil, new != old, !showStream, !showGuestControl,
               PairedHostStore.loadAny() != nil {
                showStream = true
            }
        }
    }
    private func changes1c(_ content: some View) -> some View {
        content
        .modifier(CoversModifier(
            showGuestControl: $showGuestControl,
            popup: $popup, tab: $tab,
            showTouchEditor: $showTouchEditor,
            showScheme: $showScheme, showWatch: $showWatch,
            showStream: $showStream, store: store,
            relay: relay))
        .onChange(of: store.s.menuSoundVolume) { _, v in MenuSounds.shared.volume = Float(v / 10) }
        .onChange(of: store.s.menuHaptics) { _, v in MenuSounds.shared.hapticsScale = CGFloat(v / 10) }
    }
}
