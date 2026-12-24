import SwiftUI
import Network

/// Left settings list + right description panel, 1:1 with the approved
/// previews: section title, title-case rows (never uppercase — that was
/// the MENU SOUND clip), selected row full white bar, thin dividers,
/// scrollbar track, On/Off beside toggles, cycle counts (3 / 4),
/// description title + divider + body. All sizes design units scaled by S.
struct TabContent: View {
    @EnvironmentObject var store: SettingsStore
    @ObservedObject var relay = RelayService.shared
    @ObservedObject var network = NetworkStatus.shared
    let tab: Tab
    let s: S
    @Binding var selected: Int
    @Binding var popup: Popup?
    @Binding var showTouchEditor: Bool
    @Binding var showScheme: Bool
    @Binding var showWatch: Bool
    @Binding var showStream: Bool
    var navBox: MenuNavBox

    private var seed: Bool { PreviewSeed.enabled }
    /// Saved guest code, shown grouped; stored canonical.
    private var savedGuestCodeDisplay: String {
        guard let saved = UserDefaults.standard.string(forKey: "guestJoinCode"),
              let code = JoinCode.canonicalize(saved) else { return "Enter Code" }
        return JoinCode.display(code)
    }
    private func joinSavedGuestCode() {
        if let saved = UserDefaults.standard.string(forKey: "guestJoinCode"),
           let code = JoinCode.canonicalize(saved) {
            UserDefaults.standard.set(code, forKey: "guestJoinCode")
            relay.join(code: code)
        } else { popup = .joinCode }
    }
    private var rowH: CGFloat { (tab == .host || tab == .video) ? 32 : 36 }

    var body: some View {
        let _ = syncNavBox()
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Text(sectionTitle).font(s.hf(20)).foregroundStyle(.white).noWrap()
                    .padding(.top, s.h(34)).padding(.bottom, s.h(12))
                HStack(alignment: .top, spacing: s.w(10)) {
                    VStack(spacing: 0) { rows }.frame(width: s.w(490))
                    scrollbar
                }
                if tab == .controls {
                    Text("Types: PlayStation · Xbox · Keyboard & Mouse")
                        .font(s.f(17)).foregroundStyle(Theme.lavender).noWrap()
                        .padding(.top, s.h(22)).padding(.leading, s.w(12))
                }
                if tab == .guest && (seed || relay.isQueued) { queueWatch }
            }
            descPanel.frame(width: s.w(519), alignment: .leading)
                .padding(.leading, s.w(98)).padding(.top, s.h(80))
            Spacer(minLength: 0)
        }
        .onAppear { selected = defaultSelected }
        .onChange(of: tab) { _, _ in selected = defaultSelected }
    }

    private var sectionTitle: String {
        switch tab {
        case .guest: return "JOIN SESSION"
        case .video: return "VIDEO"
        case .controller: return "DUALSENSE® WIRELESS CONTROLLER FEATURES"
        case .audio: return "AUDIO"
        case .controls: return "CUSTOMIZE CONTROLS"
        case .host: return "HOST SESSION"
        }
    }
    private var defaultSelected: Int {
        switch tab {
        case .controls: return 8
        case .host: return 1
        default: return 0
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
    private var scrollbar: some View {
        let total = CGFloat(rowCount) * rowH
        return ZStack(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.35)).frame(width: max(1, s.w(2)))
            Rectangle().fill(Color.white)
                .frame(width: max(1.5, s.w(3)), height: s.h(tab == .host ? 220 : 150))
        }.frame(height: s.h(total))
    }

    @ViewBuilder private var rows: some View {
        switch tab {
        case .guest: guestRows
        case .video: videoRows
        case .controller: controllerRows
        case .audio: audioRows
        case .controls: controlsRows
        case .host: hostRows
        }
    }

    @ViewBuilder private var guestRows: some View {
        Row(label: "Join Code", index: 0, selected: $selected, s: s, height: rowH) {
            CycleText(text: seed ? JoinCode.display(JoinCode.previewSeed)
                      : savedGuestCodeDisplay,
                      s: s, dark: selected == 0)
        } action: { popup = .joinCode }
        Row(label: "Display Name", index: 1, selected: $selected, s: s, height: rowH) {
            CycleText(text: store.s.displayNameValue, s: s, dark: selected == 1)
        } action: { popup = .displayName }
        infoRow("Host", seed ? "Squirtle's PS5"
                : (relay.guestState == .active || relay.isQueued ? "Connected" : "—"), 2)
        infoRow("Connection", seed ? "84 ms"
                : (relay.guestLatencyMs.map { "\($0) ms" } ?? "Not Connected"), 3)
        infoRow("Request Status", seed ? "Waiting" : relay.guestStatusText, 4)
        infoRow("Permission", relay.guestPermissionGranted.rawValue, 5)
        toggleRow("Reconnect Auto-Resume", $store.s.reconnectAutoResume, 6)
        wifiRow(7)
        Row(label: "Join Host", index: 8, selected: $selected, s: s, height: rowH) {
            CycleText(text: relay.guestState == .idle ? "Send Request" : "Leave",
                      s: s, dark: selected == 8)
        } action: {
            if relay.guestState == .idle { joinSavedGuestCode() }
            else { relay.leaveGuest() }
        }
        openRow("Scan QR Code", 9) { popup = .qrScan }
        Row(label: "Resume Queue Spot", index: 10, selected: $selected, s: s, height: rowH) {
            CycleText(text: relay.savedQueueSpot.map {
                "#\($0.position) · \($0.hostName)"
            } ?? "No Saved Spot", s: s, dark: selected == 10)
        } action: { relay.resumeQueueSpot() }
    }

    @ViewBuilder private var videoRows: some View {
        cycleRow("Quality", $store.s.quality, ["720p30", "720p60", "1080p60", "1080p30"], 0)
        cycleRow("Codec", Binding(get: { store.s.codecName },
                                  set: { store.s.codec = $0 }),
                 ["H.264", "H.265"], 1)
        cycleRow("Upscale", $store.s.upscale, ["Off", "MetalFX", "FSR-style", "Sharp", "Bilinear"], 2)
        cycleRow("Frame Gen", $store.s.frameGen, ["Off", "Blend · 60", "Motion · 120", "Optical Flow · 120"], 3)
        toggleRow("HDR", $store.s.hdr, 4)
        toggleRow("Stream Log", Binding(get: { store.s.streamLogShown },
                                        set: { store.s.streamLog = $0 }), 5)
        toggleRow("Input Delay Compensation", $store.s.inputDelayCompensation, 6)
        cycleRow("Aspect", Binding(get: { store.s.aspectName },
                                  set: { store.s.aspect = $0 }),
                 ["16:9", "Fill", "Stretch"], 7)
        toggleRow("Jitter Buffer", Binding(get: { store.s.jitterBufferOn },
                                           set: { store.s.jitterBuffer = $0 }), 8)
        toggleRow("FEC", Binding(get: { store.s.fecOn },
                                 set: { store.s.fec = $0 }), 9)
        toggleRow("QoS Marking", Binding(get: { store.s.qosMarkingOn },
                                         set: { store.s.qosMarking = $0 }), 10)
        cycleRow("Frame Gen Target", Binding(
            get: { "\(store.s.frameGenTargetValue)" },
            set: { store.s.frameGenTarget = Int($0) ?? 120 }),
                 ["60", "90", "120"], 11)
        toggleRow("Motion Vectors", Binding(get: { store.s.motionVectorsOn },
                                            set: { store.s.motionVectors = $0 }), 12)
        toggleRow("Auto-Disable If Slow", Binding(get: { store.s.autoDisableSlowOn },
                                                  set: { store.s.autoDisableSlow = $0 }), 13)
        toggleRow("Stats Overlay", $store.s.statsOverlay, 14)
        toggleRow("Picture in Picture", Binding(
            get: { store.s.pictureInPictureOn },
            set: { store.s.pictureInPicture = $0 }), 15)
    }

    @ViewBuilder private var controllerRows: some View {
        sliderRow("Vibration & Haptics Strength", $store.s.vibrationStrength, 0)
        sliderRow("Deadzone (Left Stick)", $store.s.deadzoneLeft, 1)
        sliderRow("Deadzone (Right Stick)", $store.s.deadzoneRight, 2)
        openRow("Touch Controls Editor", 3) { showTouchEditor = true }
        openRow("Controller Remap", 4) { showScheme = true }
        sliderRow("Menu Haptics Intensity", $store.s.menuHaptics, 5)
        openRow("Test Vibration", 6) { sharedChiakiBridge.testRumble() }
        toggleRow("Adaptive Triggers (Guest DualSense)", Binding(
            get: { store.s.adaptiveTriggersOn },
            set: { store.s.adaptiveTriggers = $0 }), 16)
        toggleRow("Turbo", Binding(get: { store.s.turboOn },
                                   set: { store.s.turboEnabled = $0 }), 7)
        cycleRow("Turbo Button", Binding(get: { store.s.turboButtonName },
                                         set: { store.s.turboButton = $0 }),
                 InputEffectsConfig.turboButtons, 8)
        cycleRow("Turbo Rate", Binding(
            get: { "\(store.s.turboRateValue)/s" },
            set: { store.s.turboRate = Int($0.dropLast(2)) ?? 10 }),
                 InputEffectsConfig.turboRates.map { "\($0)/s" }, 9)
        toggleRow("Macro", Binding(get: { store.s.macroOn },
                                   set: { store.s.macroEnabled = $0 }), 10)
        cycleRow("Macro Preset", Binding(get: { store.s.macroPresetName },
                                         set: { store.s.macroPreset = $0 }),
                 MacroPresets.names, 11)
    }

    @ViewBuilder private var audioRows: some View {
        toggleRow("Voice Chat", $store.s.voiceChat, 0)
        sliderRow("Game Volume", $store.s.gameVolume, 1)
        cycleRow("Microphone", $store.s.microphone,
                 VoiceChat.availableInputNames, 2)
        toggleRow("Mic Mute", Binding(get: { !store.micEnabled },
                                      set: { store.micEnabled = !$0 }), 3)
        sliderRow("Mic Volume", $store.s.micVolume, 4)
        sliderRow("Menu Sound Volume", $store.s.menuSoundVolume, 5)
    }

    @ViewBuilder private var controlsRows: some View {
        openRow("Touch Layout Editor", 0) { showTouchEditor = true }
        sliderRow("Button Size", $store.s.buttonSize, 1)
        sliderRow("Button Opacity", $store.s.buttonOpacity, 2)
        openRow("Remap Buttons", 3) { showScheme = true }
        toggleRow("Left-Handed Flip", $store.s.leftHandedFlip, 4)
        Row(label: "Reset Layout", index: 5, selected: $selected, s: s, height: rowH) {
            CycleText(text: "Reset", s: s, dark: selected == 5)
        } action: { store.resetLayout() }
        Row(label: "Controller Type", index: 6, selected: $selected, s: s, height: rowH) {
            CycleText(text: store.s.controlType.rawValue, s: s, dark: selected == 6, arrows: .both)
        } action: { cycleControlType() }
        openRow("Keyboard & Mouse", 7) { store.s.controlType = .keyboardMouse; showScheme = true }
        Row(label: "Touch Controls", index: 8, selected: $selected, s: s, height: rowH) {
            CycleText(text: store.s.touchVisibility.rawValue, s: s, dark: selected == 8, arrows: .both)
        } action: { cycleTouchVisibility() }
        toggleRow("Touchpad Swipe", Binding(
            get: { store.s.touchpadSwipeOn },
            set: { store.s.touchpadSwipe = $0 }), 9)
        toggleRow("Mouse Look", Binding(get: { store.s.mouseLookOn },
                                        set: { store.s.mouseLook = $0 }), 10)
    }

    @ViewBuilder private var hostRows: some View {
        Row(label: store.s.paired ? "Connect to PS5" : "Pair with PS5", index: 0, selected: $selected, s: s, height: rowH) {
            CycleText(text: store.s.paired ? "Stream" : "Not Paired", s: s, dark: selected == 0)
        } action: { if store.s.paired { showStream = true } else { popup = .pairing } }
        Row(label: "Join Code", index: 1, selected: $selected, s: s, height: rowH) {
            CycleText(text: store.s.joinCode.isEmpty ? "Generate"
                      : JoinCode.display(store.s.joinCode),
                      s: s, dark: selected == 1)
        } action: { store.refreshJoinCode() }
        toggleRow("Guest Input", $store.s.guestInput, 2)
        toggleRow("Pause Input", $store.s.pauseInput, 3)
        infoRow("Max Guests Queue", "\(store.s.maxGuestsQueue)", 4)
        toggleRow("Block PlayStation Button", $store.s.blockPSButton, 5)
        toggleRow("Block Options Button", $store.s.blockOptionsButton, 6)
        toggleRow("Block Capture/Create Button", $store.s.blockCaptureButton, 7)
        toggleRow("Background Hosting", $store.s.backgroundHosting, 8)
        toggleRow("Low Latency Mode", $store.s.lowLatencyMode, 9)
        Row(label: "Guest Permission", index: 10, selected: $selected, s: s, height: rowH) {
            CycleText(text: store.s.guestPermission.rawValue, s: s, dark: selected == 10)
        } action: {
            store.s.guestPermission = store.s.guestPermission == .control ? .view : .control
        }
        Row(label: "Session Timer / Auto-Kick", index: 11, selected: $selected, s: s, height: rowH) {
            CycleText(text: "\(store.s.sessionTimerMinutes) min", s: s, dark: selected == 11)
        } action: { popup = .sessionTimer }
        toggleRow("Host Override", $store.s.hostOverride, 12)
        toggleRow("Auto Next Guest", $store.s.autoNextGuest, 13)
        wifiRow(14)
        Row(label: "Ban List", index: 15, selected: $selected, s: s, height: rowH) {
            CycleText(text: "\(store.s.bannedGuestList.count) banned",
                      s: s, dark: selected == 15)
        } action: { popup = .banList }
        Row(label: "Discord Stream", index: 16, selected: $selected, s: s, height: rowH) {
            CycleText(text: store.s.discordWatchURL == nil ? "Not Set" : "Set ✓",
                      s: s, dark: selected == 16)
        } action: { popup = .discordStream }
        toggleRow("Host Takeover", Binding(
            get: { store.s.hostTakeoverOn },
            set: { store.s.hostTakeover = $0 }), 17)
        Row(label: "Stream Preset", index: 18, selected: $selected, s: s, height: rowH) {
            CycleText(text: store.s.streamPresetValue.rawValue,
                      s: s, dark: selected == 18, arrows: .both)
        } action: { cycleStreamPreset() }
    }

    private func infoRow(_ label: String, _ value: String, _ i: Int) -> some View {
        Row(label: label, index: i, selected: $selected, s: s, height: rowH) {
            Text(value).font(s.f(19))
                .foregroundStyle(selected == i ? Theme.darkText : Theme.lavender).noWrap()
        }
    }
    private func wifiRow(_ i: Int) -> some View {
        Row(label: "WiFi", index: i, selected: $selected, s: s, height: rowH) {
            HStack(spacing: s.w(10)) {
                WifiIcon(s: s, dark: selected == i)
                Text(network.label).font(s.f(19))
                    .foregroundStyle(selected == i ? Theme.darkText : Theme.lavender).noWrap()
            }
        }
    }
    private func toggleRow(_ label: String, _ binding: Binding<Bool>, _ i: Int) -> some View {
        Row(label: label, index: i, selected: $selected, s: s, height: rowH) {
            HStack(spacing: s.w(12)) {
                Text(binding.wrappedValue ? "On" : "Off").font(s.f(19))
                    .foregroundStyle(selected == i ? Theme.darkText : Theme.lavender).noWrap()
                GTAToggle(isOn: binding, s: s) { MenuSounds.shared.play(.toggle) }
            }
        } action: { binding.wrappedValue.toggle(); MenuSounds.shared.play(.toggle) }
    }
    private func sliderRow(_ label: String, _ binding: Binding<Double>, _ i: Int) -> some View {
        Row(label: label, index: i, selected: $selected, s: s, height: rowH) {
            HStack(spacing: s.w(14)) {
                GTASlider(value: binding, s: s) { MenuSounds.shared.play(.adjust) }
                Text("\(Int(binding.wrappedValue))").font(s.f(19))
                    .foregroundStyle(selected == i ? Theme.darkText : Theme.lavender)
                    .noWrap().frame(width: s.w(26), alignment: .leading)
            }
        }
    }
    private func cycleRow(_ label: String, _ binding: Binding<String>, _ opts: [String], _ i: Int) -> some View {
        Row(label: label, index: i, selected: $selected, s: s, height: rowH) {
            let pos = (opts.firstIndex(of: binding.wrappedValue) ?? 0) + 1
            CycleText(text: "\(binding.wrappedValue)   \(pos) / \(opts.count)", s: s, dark: selected == i)
        } action: {
            let pos = opts.firstIndex(of: binding.wrappedValue) ?? 0
            binding.wrappedValue = opts[(pos + 1) % opts.count]
            MenuSounds.shared.play(.adjust)
        }
    }
    private func openRow(_ label: String, _ i: Int, action: @escaping () -> Void) -> some View {
        Row(label: label, index: i, selected: $selected, s: s, height: rowH) {
            CycleText(text: "Open", s: s, dark: selected == i)
        } action: { MenuSounds.shared.play(.select); action() }
    }
    private func cycleStreamPreset() {
        let all = StreamQualityPreset.allCases
        let i = all.firstIndex(of: store.s.streamPresetValue) ?? 0
        let next = all[(i + 1) % all.count]
        store.s.streamPreset = next.rawValue
        store.s.quality = next.quality
        store.s.codec = next.codec
        MenuSounds.shared.play(.adjust)
    }
    private func cycleControlType() {
        let all = ControlType.allCases
        let i = all.firstIndex(of: store.s.controlType) ?? 0
        store.s.controlType = all[(i + 1) % all.count]
        MenuSounds.shared.play(.adjust)
    }
    private func cycleTouchVisibility() {
        let all = TouchVisibility.allCases
        let i = all.firstIndex(of: store.s.touchVisibility) ?? 0
        store.s.touchVisibility = all[(i + 1) % all.count]
        MenuSounds.shared.play(.adjust)
    }

    // MARK: Controller navigation (finger actions above unchanged)

    private func syncNavBox() {
        navBox.performRow = { intent, row in perform(intent, row: row) }
    }

    private func navCycle(_ get: () -> String, _ set: (String) -> Void,
                          _ opts: [String], _ dir: Int) {
        let i = opts.firstIndex(of: get()) ?? 0
        set(opts[MenuNavLogic.cycledIndex(current: i, delta: dir, count: opts.count)])
        MenuSounds.shared.play(.adjust)
    }
    private func navToggle(_ get: () -> Bool, _ set: (Bool) -> Void,
                           _ intent: MenuIntent) {
        if intent == .cross {
            set(!get()); MenuSounds.shared.play(.toggle)
        } else if let v = MenuNavLogic.toggled(current: get(),
                                               delta: intent == .left ? -1 : 1) {
            set(v); MenuSounds.shared.play(.toggle)
        }
    }
    private func navSlider(_ get: () -> Double, _ set: (Double) -> Void,
                           _ intent: MenuIntent) {
        let v = MenuNavLogic.adjustedSlider(value: get(),
                                            delta: intent == .left ? -1 : 1)
        if v != get() { set(v); MenuSounds.shared.play(.adjust) }
    }

    /// Left/Right adjust, Cross activates — same outcomes as tapping
    /// the row, for every row on every tab. Info rows do nothing.
    private func perform(_ intent: MenuIntent, row: Int) {
        let dir = intent == .left ? -1 : 1
        switch (tab, row) {
        // Guest
        case (.guest, 0): if intent == .cross { MenuSounds.shared.play(.select); popup = .joinCode }
        case (.guest, 1): if intent == .cross { MenuSounds.shared.play(.select); popup = .displayName }
        case (.guest, 6): navToggle({ store.s.reconnectAutoResume },
                                    { store.s.reconnectAutoResume = $0 }, intent)
        case (.guest, 8):
            if intent == .cross {
                MenuSounds.shared.play(.select)
                if relay.guestState == .idle { joinSavedGuestCode() }
                else { relay.leaveGuest() }
            }
        // Video
        case (.video, 0): navCycle({ store.s.quality }, { store.s.quality = $0 },
                                   ["720p30", "720p60", "1080p60", "1080p30"], dir)
        case (.video, 1): navCycle({ store.s.codecName }, { store.s.codec = $0 },
                                   ["H.264", "H.265"], dir)
        case (.video, 2): navCycle({ store.s.upscale }, { store.s.upscale = $0 },
                                   ["Off", "MetalFX", "FSR-style", "Sharp", "Bilinear"], dir)
        case (.video, 3): navCycle({ store.s.frameGen }, { store.s.frameGen = $0 },
                                   ["Off", "Blend · 60", "Motion · 120", "Optical Flow · 120"], dir)
        case (.video, 4): navToggle({ store.s.hdr }, { store.s.hdr = $0 }, intent)
        case (.video, 5): navToggle({ store.s.streamLogShown },
                                    { store.s.streamLog = $0 }, intent)
        case (.video, 6): navToggle({ store.s.inputDelayCompensation },
                                    { store.s.inputDelayCompensation = $0 }, intent)
        case (.video, 7): navCycle({ store.s.aspectName }, { store.s.aspect = $0 },
                                   ["16:9", "Fill", "Stretch"], dir)
        case (.video, 8): navToggle({ store.s.jitterBufferOn },
                                    { store.s.jitterBuffer = $0 }, intent)
        case (.video, 9): navToggle({ store.s.fecOn },
                                    { store.s.fec = $0 }, intent)
        case (.video, 10): navToggle({ store.s.qosMarkingOn },
                                     { store.s.qosMarking = $0 }, intent)
        case (.video, 11): navCycle({ "\(store.s.frameGenTargetValue)" },
                                    { store.s.frameGenTarget = Int($0) ?? 120 },
                                    ["60", "90", "120"], dir)
        case (.video, 12): navToggle({ store.s.motionVectorsOn },
                                     { store.s.motionVectors = $0 }, intent)
        case (.video, 13): navToggle({ store.s.autoDisableSlowOn },
                                     { store.s.autoDisableSlow = $0 }, intent)
        case (.video, 14): navToggle({ store.s.statsOverlay },
                                     { store.s.statsOverlay = $0 }, intent)
        case (.video, 15): navToggle({ store.s.pictureInPictureOn },
                                     { store.s.pictureInPicture = $0 }, intent)
        case (.guest, 9):
            if intent == .cross { MenuSounds.shared.play(.select); popup = .qrScan }
        case (.guest, 10):
            if intent == .cross { MenuSounds.shared.play(.select); relay.resumeQueueSpot() }
        // Controller
        case (.controller, 0): navSlider({ store.s.vibrationStrength },
                                         { store.s.vibrationStrength = $0 }, intent)
        case (.controller, 1): navSlider({ store.s.deadzoneLeft },
                                         { store.s.deadzoneLeft = $0 }, intent)
        case (.controller, 2): navSlider({ store.s.deadzoneRight },
                                         { store.s.deadzoneRight = $0 }, intent)
        case (.controller, 3): if intent == .cross { MenuSounds.shared.play(.select); showTouchEditor = true }
        case (.controller, 4): if intent == .cross { MenuSounds.shared.play(.select); showScheme = true }
        case (.controller, 5): navSlider({ store.s.menuHaptics },
                                         { store.s.menuHaptics = $0 }, intent)
        case (.controller, 6): if intent == .cross { sharedChiakiBridge.testRumble() }
        case (.controller, 7): navToggle({ store.s.turboOn },
                                         { store.s.turboEnabled = $0 }, intent)
        case (.controller, 8): navCycle({ store.s.turboButtonName },
                                        { store.s.turboButton = $0 },
                                        InputEffectsConfig.turboButtons, dir)
        case (.controller, 9): navCycle({ "\(store.s.turboRateValue)/s" },
                                        { store.s.turboRate = Int($0.dropLast(2)) ?? 10 },
                                        InputEffectsConfig.turboRates.map { "\($0)/s" }, dir)
        case (.controller, 10): navToggle({ store.s.macroOn },
                                          { store.s.macroEnabled = $0 }, intent)
        case (.controller, 11): navCycle({ store.s.macroPresetName },
                                         { store.s.macroPreset = $0 },
                                         MacroPresets.names, dir)
        // Audio
        case (.audio, 0): navToggle({ store.s.voiceChat }, { store.s.voiceChat = $0 }, intent)
        case (.audio, 1): navSlider({ store.s.gameVolume }, { store.s.gameVolume = $0 }, intent)
        case (.audio, 2): navCycle({ store.s.microphone },
                                   { store.s.microphone = $0 },
                                   VoiceChat.availableInputNames, dir)
        case (.audio, 3): navToggle({ !store.micEnabled },
                                    { store.micEnabled = !$0 }, intent)
        case (.audio, 4): navSlider({ store.s.micVolume }, { store.s.micVolume = $0 }, intent)
        case (.audio, 5): navSlider({ store.s.menuSoundVolume },
                                    { store.s.menuSoundVolume = $0 }, intent)
        // Controls
        case (.controls, 0): if intent == .cross { MenuSounds.shared.play(.select); showTouchEditor = true }
        case (.controls, 1): navSlider({ store.s.buttonSize }, { store.s.buttonSize = $0 }, intent)
        case (.controls, 2): navSlider({ store.s.buttonOpacity },
                                       { store.s.buttonOpacity = $0 }, intent)
        case (.controls, 3): if intent == .cross { MenuSounds.shared.play(.select); showScheme = true }
        case (.controls, 4): navToggle({ store.s.leftHandedFlip },
                                       { store.s.leftHandedFlip = $0 }, intent)
        case (.controls, 5): if intent == .cross { MenuSounds.shared.play(.select); store.resetLayout() }
        case (.controls, 6):
            let all = ControlType.allCases
            let i = all.firstIndex(of: store.s.controlType) ?? 0
            store.s.controlType = all[MenuNavLogic.cycledIndex(current: i, delta: dir, count: all.count)]
            MenuSounds.shared.play(.adjust)
        case (.controls, 7):
            if intent == .cross {
                MenuSounds.shared.play(.select)
                store.s.controlType = .keyboardMouse; showScheme = true
            }
        case (.controls, 9): navToggle({ store.s.touchpadSwipeOn },
                                       { store.s.touchpadSwipe = $0 }, intent)
        case (.controls, 10): navToggle({ store.s.mouseLookOn },
                                        { store.s.mouseLook = $0 }, intent)
        case (.controls, 8):
            let all = TouchVisibility.allCases
            let i = all.firstIndex(of: store.s.touchVisibility) ?? 0
            store.s.touchVisibility = all[MenuNavLogic.cycledIndex(current: i, delta: dir, count: all.count)]
            MenuSounds.shared.play(.adjust)
        // Host
        case (.host, 0):
            if intent == .cross {
                MenuSounds.shared.play(.select)
                if store.s.paired { showStream = true } else { popup = .pairing }
            }
        case (.host, 1): if intent == .cross { MenuSounds.shared.play(.select); store.refreshJoinCode() }
        case (.host, 2): navToggle({ store.s.guestInput }, { store.s.guestInput = $0 }, intent)
        case (.host, 3): navToggle({ store.s.pauseInput }, { store.s.pauseInput = $0 }, intent)
        case (.host, 5): navToggle({ store.s.blockPSButton }, { store.s.blockPSButton = $0 }, intent)
        case (.host, 6): navToggle({ store.s.blockOptionsButton },
                                   { store.s.blockOptionsButton = $0 }, intent)
        case (.host, 7): navToggle({ store.s.blockCaptureButton },
                                   { store.s.blockCaptureButton = $0 }, intent)
        case (.host, 8): navToggle({ store.s.backgroundHosting },
                                   { store.s.backgroundHosting = $0 }, intent)
        case (.host, 9): navToggle({ store.s.lowLatencyMode },
                                   { store.s.lowLatencyMode = $0 }, intent)
        case (.host, 10):
            store.s.guestPermission = store.s.guestPermission == .control ? .view : .control
            MenuSounds.shared.play(.adjust)
        case (.host, 11):
            if intent == .cross {
                MenuSounds.shared.play(.select); popup = .sessionTimer
            } else {
                let opts = TurnTimer.presets
                let i = opts.firstIndex(of: store.s.sessionTimerMinutes) ?? 2
                store.s.sessionTimerMinutes =
                    opts[MenuNavLogic.cycledIndex(current: i, delta: dir, count: opts.count)]
                MenuSounds.shared.play(.adjust)
            }
        case (.host, 12): navToggle({ store.s.hostOverride }, { store.s.hostOverride = $0 }, intent)
        case (.host, 13): navToggle({ store.s.autoNextGuest }, { store.s.autoNextGuest = $0 }, intent)
        case (.host, 15):
            if intent == .cross { MenuSounds.shared.play(.select); popup = .banList }
        case (.host, 16):
            if intent == .cross { MenuSounds.shared.play(.select); popup = .discordStream }
        case (.host, 17): navToggle({ store.s.hostTakeoverOn },
                                     { store.s.hostTakeover = $0 }, intent)
        case (.host, 18): if intent == .cross || intent == .left || intent == .right {
            cycleStreamPreset()
        }
        default: break // info / WiFi rows: nothing to adjust
        }
    }

    /// Queue watch: only while queued behind someone playing; hidden
    /// completely when the queue is empty. Seed shows the preview state.
    private var queueWatch: some View {
        VStack(alignment: .leading, spacing: s.h(8)) {
            HStack {
                HStack(spacing: s.w(12)) {
                    Text("WATCHING").font(s.hf(20)).foregroundStyle(.white).noWrap()
                    Circle().fill(Theme.pink).frame(width: s.h(11), height: s.h(11))
                    Text("LIVE").font(s.hf(18)).foregroundStyle(Theme.pink).noWrap()
                }
                Spacer()
                Text("VIEW ONLY").font(s.hf(17)).foregroundStyle(.white).noWrap()
            }.frame(width: s.w(490))
            HStack(alignment: .top, spacing: s.w(26)) {
                ZStack(alignment: .bottomLeading) {
                    if let url = Bundle.main.url(forResource: "gameplay", withExtension: "jpg"),
                       let img = UIImage(contentsOfFile: url.path) {
                        Image(uiImage: img).resizable().scaledToFill()
                            .frame(width: s.w(300), height: s.h(150)).clipped()
                    }
                    VStack {
                        HStack {
                            Spacer()
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: s.h(15), weight: .bold)).foregroundStyle(.white)
                                .padding(s.h(6))
                                .background(RoundedRectangle(cornerRadius: s.h(6)).fill(Color.black.opacity(0.55)))
                        }
                        Spacer()
                        HStack {
                            Text("NOW PLAYING").font(s.hf(15, .medium)).foregroundStyle(Theme.lavender).noWrap()
                            Spacer()
                        }
                        .padding(.horizontal, s.w(10)).frame(height: s.h(26))
                        .background(Color.black.opacity(0.75))
                    }.frame(width: s.w(300), height: s.h(150))
                }
                .overlay(Rectangle().stroke(Color.white.opacity(0.5), lineWidth: 1))
                .onTapGesture { showWatch = true }
                VStack(alignment: .leading, spacing: s.h(6)) {
                    Text("QUEUE POSITION").font(s.hf(16)).foregroundStyle(Theme.lavender).noWrap()
                    Text(seed ? "2 OF \(RelayQueue.maxWaiting)" : queuePositionText)
                        .font(s.hf(30)).foregroundStyle(.white).noWrap()
                    Text("Watching while you wait.\nNo controls until\nit's your turn.")
                        .font(s.f(16)).foregroundStyle(Theme.lavender)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: s.w(8)) {
                        Text("FULLSCREEN").font(s.hf(17)).foregroundStyle(.white).noWrap()
                        PromptDisc(symbol: "✕", s: s)
                    }.padding(.top, s.h(8)).onTapGesture { showWatch = true }
                    DiscordWatchButton(url: seed
                                       ? DiscordWatchURL.validated("https://discord.gg/squirtleplay")
                                       : relay.hostDiscordWatchURL, s: s)
                        .padding(.top, s.h(8))
                }
            }
        }.padding(.top, s.h(14))
    }

    private var queuePositionText: String {
        if case .queued(let pos) = relay.guestState { return "#\(pos) IN QUEUE" }
        return "—"
    }

    @ViewBuilder private var descPanel: some View {
        switch tab {
        case .guest: guestDesc
        case .host: hostDesc
        default: standardDesc
        }
    }

    private var standardDesc: some View {
        let d = descText
        return VStack(alignment: .leading, spacing: s.h(14)) {
            Text(d.title).font(s.hf(22)).foregroundStyle(.white).noWrap()
            Rectangle().fill(Theme.divider).frame(height: 1)
            ForEach(Array(d.paragraphs.enumerated()), id: \.offset) { i, p in
                Text(p).font(s.f(18, d.boldSecond && i == 1 ? .semibold : .regular))
                    .foregroundStyle(i == 0 ? Theme.lavender : .white)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var guestDesc: some View {
        VStack(alignment: .leading, spacing: s.h(14)) {
            Text("ENTER JOIN CODE").font(s.hf(22)).foregroundStyle(.white).noWrap()
            Rectangle().fill(Theme.divider).frame(height: 1)
            Text("Enter the code from your host. They approve your request before you can control their PS5.")
                .font(s.f(18)).foregroundStyle(Theme.lavender)
                .fixedSize(horizontal: false, vertical: true)
            Text("Your controller inputs are sent to the host. Video and vibration come back to you.")
                .font(s.f(18, .semibold)).foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            // Guest target code ONLY — never the user's own
            // host code (store.s.joinCode). Showing the host
            // code here desynced the panel from the saved
            // guest code the request actually uses.
            Text(seed ? JoinCode.display(JoinCode.previewSeed)
                 : savedGuestCodeDisplay)
                .font(s.hf(46)).foregroundStyle(.white).noWrap().padding(.top, s.h(18))
            Rectangle().fill(Theme.divider).frame(height: 1)
            Text("REQUEST TO JOIN").font(s.hf(20)).foregroundStyle(.white).noWrap()
            HStack(spacing: s.w(10)) {
                Text("SEND REQUEST").font(s.hf(20)).foregroundStyle(.white).noWrap()
                PromptDisc(symbol: "✕", s: s)
            }.onTapGesture { joinSavedGuestCode() }
            Text(seed ? "Waiting for host approval..." : relay.guestStatusText)
                .font(s.f(17)).foregroundStyle(Theme.muted).noWrap()
            if seed {
                Text("Watch view only shows while you're queued behind someone playing. Queue empty = hidden completely.")
                    .font(s.f(17)).foregroundStyle(Theme.lavender)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, s.h(16))
            }
        }
    }

    private var hostDesc: some View {
        VStack(alignment: .leading, spacing: s.h(6)) {
            Text("JOIN CODE").font(s.hf(22)).foregroundStyle(.white).noWrap()
            Rectangle().fill(Theme.divider).frame(height: 1)
            Text("Share this code with your guest. They enter it on their device to request control of your PS5 from anywhere in the world.")
                .font(s.f(18)).foregroundStyle(Theme.lavender)
                .fixedSize(horizontal: false, vertical: true)
            // Settled rule overrides the stale preview text: codes never expire.
            Text("Codes never expire — refreshing generates a new code and kills the old one. You approve every guest before they can play.")
                .font(s.f(18, .semibold)).foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .center, spacing: s.w(18)) {
                Text(store.s.joinCode.isEmpty ? "—" : JoinCode.display(store.s.joinCode))
                    .font(s.hf(38)).foregroundStyle(.white).noWrap()
                if let qr = JoinQR.image(code: store.s.joinCode) {
                    Image(uiImage: qr).interpolation(.none).resizable()
                        .frame(width: s.h(84), height: s.h(84))
                        .background(Color.white)
                        .overlay(Rectangle().stroke(Theme.pink, lineWidth: 2))
                }
            }.padding(.top, s.h(2))
            Text("Guest scans this QR (Guest tab > Scan QR Code) instead of typing.")
                .font(s.f(15)).foregroundStyle(Theme.muted).noWrap()
            if !seed {
                Text(relay.hostStatusText)
                    .font(s.f(17, .semibold)).foregroundStyle(Theme.pink).noWrap()
                if let a = relay.queue.active {
                    HStack(spacing: s.w(24)) {
                        Text("Playing: \(a.name)\(a.away ? " (away)" : "")").font(s.f(17))
                            .foregroundStyle(Theme.lavender).noWrap()
                        FooterPrompt(label: "KICK", symbol: "△", s: s) { relay.kick(id: a.id) }
                        FooterPrompt(label: "BAN", symbol: "□", s: s) { relay.ban(a) }
                        FooterPrompt(label: "EXTEND +5", symbol: "✕", s: s) {
                            relay.extendTurn(minutes: 5)
                        }
                    }
                    if let ends = relay.hostTurnEndsAt {
                        Text("Turn ends \(ends.formatted(date: .omitted, time: .shortened)) · \(store.s.streamPresetValue.rawValue) (\(store.s.streamPresetValue.summary))\(store.s.hostTakeoverOn ? " · HOST HAS CONTROL" : "")")
                            .font(s.f(15, .semibold)).foregroundStyle(Theme.pink).noWrap()
                    }
                    // Input viewer: mirrored guest input for clean
                    // stream overlay; host tab only, never over gameplay.
                    Text("Guest input: buttons 0x\(String(relay.lastGuestInputState.buttons, radix: 16)) · L(\(relay.lastGuestInputState.leftX),\(relay.lastGuestInputState.leftY)) R(\(relay.lastGuestInputState.rightX),\(relay.lastGuestInputState.rightY)) · L2 \(relay.lastGuestInputState.l2) R2 \(relay.lastGuestInputState.r2)")
                        .font(s.f(14)).foregroundStyle(Theme.muted).noWrap()
                }
                ForEach(Array(relay.queue.waiting.enumerated()), id: \.element.id) { i, g in
                    HStack(spacing: s.w(24)) {
                        Text("Queue #\(i + 1): \(g.name)\(g.away ? " (away)" : i < 3 ? " (watching)" : " (Discord)")")
                            .font(s.f(17)).foregroundStyle(Theme.lavender).noWrap()
                        FooterPrompt(label: "KICK", symbol: "△", s: s) { relay.kick(id: g.id) }
                        FooterPrompt(label: "BAN", symbol: "□", s: s) { relay.ban(g) }
                    }
                }
                if relay.queue.active == nil, !relay.queue.waiting.isEmpty,
                   !store.s.autoNextGuest {
                    FooterPrompt(label: "NEXT GUEST", symbol: "✕", s: s) {
                        relay.promoteNextGuest()
                    }
                }
                Text(store.s.discordWatchURL == nil
                     ? "Discord Stream not set — queued guests get no Watch on Discord button. Set it below (voice channel link)."
                     : "Discord Stream set ✓ — queued guests can Watch on Discord while they wait.")
                    .font(s.f(16, .semibold)).foregroundStyle(Theme.pink)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Guest input drives your PS5 while you stream. First 3 queued watch view-only here; spots 4-10 watch on Discord.")
                    .font(s.f(16)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if seed {
                Rectangle().fill(Theme.divider).frame(height: 1)
                Text("GUEST REQUEST").font(s.hf(20)).foregroundStyle(.white).noWrap()
                Text("GuestPlayer · DualSense connected · 84 ms")
                    .font(s.f(17)).foregroundStyle(Theme.lavender).noWrap()
                HStack(spacing: s.w(90)) {
                    FooterPrompt(label: "APPROVE", symbol: "✕", s: s) { MenuSounds.shared.play(.popupYes) }
                    FooterPrompt(label: "DENY", symbol: "○", s: s) { MenuSounds.shared.play(.backCancel) }
                }
                Rectangle().fill(Theme.divider).frame(height: 1)
                HStack {
                    Text("CONNECTED GUEST").font(s.hf(20)).foregroundStyle(.white).noWrap()
                    Spacer()
                    FooterPrompt(label: "KICK", symbol: "△", s: s) { MenuSounds.shared.play(.select) }
                }
                Text("GuestPlayer · input on").font(s.f(17)).foregroundStyle(Theme.lavender).noWrap()
                Rectangle().fill(Theme.divider).frame(height: 1)
                HStack(spacing: s.w(10)) {
                    Text("END SESSION").font(s.hf(20)).foregroundStyle(.white).noWrap()
                    PromptDisc(symbol: "✕", s: s)
                }
                Text("Blocked buttons are hidden from the guest — touch overlay and guest editor included.")
                    .font(s.f(17)).foregroundStyle(Theme.lavender)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var descText: (title: String, paragraphs: [String], boldSecond: Bool) {
        switch (tab, selected) {
        case (.video, 0):
            return ("QUALITY",
                    ["The stream resolution and frame rate sent from the PS5.",
                     "1080p60 is the highest Remote Play quality. Lower it if the connection stutters."], true)
        case (.video, 1):
            return ("CODEC",
                    ["Host-only: the host device setting controls the stream codec guests receive.",
                     "H.265 is the default: smaller and cleaner at the same quality. H.264 is the fallback. HDR needs H.265."], true)
        case (.video, 2):
            return ("UPSCALE",
                    ["Real GPU upscale: MetalFX = Apple MetalFX spatial scaler + sharpen (default, best quality), FSR-style = same path, stronger sharpen, Sharp = CAS adaptive sharpening, Bilinear = plain smoothing.",
                     "Costs battery. Auto-Disable If Slow falls back if the phone can't keep up."], true)
        case (.video, 3):
            return ("FRAME GEN",
                    ["Real interpolation between decoded frames toward the target rate. Helps most on 30fps streams; adds about half a frame of delay.",
                     "Your panel caps it (iPhone 14 = 60Hz). Optical Flow · 120 = default, always movement-warped; Motion + Motion Vectors toggle does the same."], true)
        case (.video, 4):
            return ("HDR", ["Real HDR: requests the PS5 H.265 HDR stream (BT.2020/PQ), tonemapped correctly on this screen.",
                            "Off by default — it switches the codec to H.265. Needs an HDR game to show a difference."], true)
        case (.video, 14):
            return ("STATS OVERLAY",
                    ["Live fps, bitrate and dropped frames over the stream (host and guest).",
                     "Off by default. Turn it on to check connection quality."], true)
        case (.video, 5):
            return ("STREAM LOG",
                    ["Shows debug network lines over the stream video.",
                     "Off by default. Turn it on only when debugging a bad connection."], true)
        case (.video, 6):
            return ("INPUT DELAY COMPENSATION",
                    ["Keeps buffers as small as possible so inputs feel instant.",
                     "On a weak connection this can cause stutter."], true)
        case (.video, 8):
            return ("JITTER BUFFER",
                    ["Holds guest video briefly to absorb network jitter and reordering.",
                     "On by default. Adds a little delay; turn off for lowest latency."], true)
        case (.video, 9):
            return ("FEC",
                    ["Forward error correction: parity packets repair lost guest-video fragments.",
                     "On by default. Costs a little extra upload bandwidth."], true)
        case (.video, 10):
            return ("QOS MARKING",
                    ["Marks guest video and input packets DSCP EF so routers prioritize them.",
                     "On by default. Some networks ignore or remark it — harmless either way."], true)
        case (.video, 11):
            return ("FRAME GEN TARGET",
                    ["Frame rate frame gen aims for: 60, 90 or 120. Default 120.",
                     "Capped by your screen — 60Hz panels top out at 60."], true)
        case (.video, 12):
            return ("MOTION VECTORS",
                    ["GPU block-matching tracks movement between frames and warps generated frames along it. Off by default.",
                     "Sharper motion, more battery. Only affects Frame Gen."], true)
        case (.video, 13):
            return ("AUTO-DISABLE IF SLOW",
                    ["If upscale/frame gen can't keep up, enhancement turns itself off and the plain stream takes over. On by default.",
                     "Change any Video setting to try again."], true)
        case (.video, 7):
            return ("ASPECT",
                    ["16:9 is the real PS5 picture with black bars on wider screens.",
                     "Fill crops top/bottom to fill the screen. Stretch fills it by stretching the picture."], true)
        case (.controller, 0):
            return ("VIBRATION & HAPTICS STRENGTH",
                    ["The strength of vibration from your controller.",
                     "Set Menu Haptics Intensity to 0 to turn it off."], false)
        case (.controller, 1), (.controller, 2):
            return ("DEADZONE", ["How far the stick moves before it registers.",
                                 "Raise it if your character drifts on its own."], false)
        case (.controller, 6):
            return ("TEST VIBRATION",
                    ["Buzzes this phone hard right now, ignoring the strength slider.",
                     "If you feel nothing, check Settings > Sounds & Haptics > System Haptics on the iPhone."], false)
        case (.controller, 5):
            return ("MENU HAPTICS INTENSITY",
                    ["Vibration strength for menu sounds — every click has a matching buzz.",
                     "Set to 0 to turn menu vibration off."], false)
        case (.audio, 0):
            return ("VOICE CHAT",
                    ["Talk to your guest or host while you play. Your microphone stays off until you turn this on.",
                     "Voice runs on the same connection as the stream — no extra app, no phone call."], true)
        case (.audio, 1):
            return ("GAME VOLUME", ["Volume of the PS5 game audio on this device.",
                                    "Does not change the volume on the host's TV."], false)
        case (.audio, 2):
            return ("MICROPHONE", ["Which microphone voice chat uses — iPhone or a connected headset.",
                                   "Turn Voice Chat on to be heard."], false)
        case (.audio, 3):
            return ("MIC MUTE", ["Mutes your microphone. You still hear the other player.",
                                 "Voice Chat must be on for either direction."], false)
        case (.audio, 4):
            return ("MIC VOLUME", ["How loud your voice is to the other player.",
                                   "Raise it if they can barely hear you."], false)
        case (.audio, 5):
            return ("MENU SOUND VOLUME", ["Volume of the menu clicks and tab sounds.",
                                          "Set to 0 to silence the menus."], false)
        case (.video, 15):
            return ("PICTURE IN PICTURE",
                    ["Stream keeps playing in a floating window when you leave the app. PiP button on the stream screen too.",
                     "On by default. Enhancement pauses while PiP is up (PiP needs the plain video path) and comes back after."], true)
        case (.controller, 7), (.controller, 8), (.controller, 9):
            return ("TURBO",
                    ["Hold the chosen button and it pulses at the chosen rate instead of staying held. Works for touch, controller, KBM and guest input.",
                     "Off by default. Pick the button and rate below it."], true)
        case (.controller, 10), (.controller, 11):
            return ("MACRO",
                    ["MACRO button on the stream/guest screen runs the chosen preset sequence (Sprint Jump, Aim + Shoot, Dodge Roll and more).",
                     "Off by default. Turn it on, pick a preset, tap MACRO in game."], true)
        case (.controls, 9):
            return ("TOUCHPAD SWIPE",
                    ["Drag on empty screen area = DualSense touchpad finger, sent to the PS5 as real touchpad coords. Quick tap = touchpad click.",
                     "Off by default — empty-area drags do nothing until you turn this on."], true)
        case (.controls, 10):
            return ("MOUSE LOOK",
                    ["Keyboard & Mouse: mouse movement aims (right stick). Clicks always work in KBM mode: left = shoot, right = aim, wheel = weapon.",
                     "Off by default. WASD move, IJKL look, Shift/double-W sprint, Space jump."], true)
        case (.controls, 8):
            return ("TOUCH CONTROLS",
                    ["Auto-Hide hides the touch buttons when a controller connects, and brings them back when it disconnects.",
                     "Always Show keeps touch buttons on screen even with a controller connected.",
                     "Always Hidden removes touch buttons entirely, controller or not.",
                     "Push the left stick past its ring to sprint (L3 held). Pull back inside the ring or lift your finger to stop.",
                     "Gameplay stays clean either way."], false)
        case (.controls, 0):
            return ("TOUCH LAYOUT EDITOR",
                    ["Drag buttons where you want them. The D-pad and face buttons move as one group each.",
                     "Host-blocked buttons are hidden from guests entirely."], false)
        case (.controls, 6):
            return ("CONTROLLER TYPE",
                    ["PlayStation, Xbox, or Keyboard & Mouse. Only the selected type is shown.",
                     "Button labels change to match your controller."], false)
        default:
            return (sectionTitle, ["Select a setting to see what it does."], false)
        }
    }
}

/// One settings row: title-case label left, value right, thin divider,
/// selected = full white bar with dark text. Label never wraps/clips.
struct Row<V: View>: View {
    let label: String; let index: Int
    @Binding var selected: Int
    let s: S; let height: CGFloat
    @ViewBuilder var value: () -> V
    var action: () -> Void = {}
    var body: some View {
        HStack(spacing: s.w(16)) {
            Text(label).font(s.f(19))
                .foregroundStyle(selected == index ? Theme.darkText : .white).noWrap()
            Spacer(minLength: s.w(12))
            value()
        }
        .padding(.horizontal, s.w(14))
        .frame(height: s.h(height))
        .background(selected == index ? Theme.selectedBar : Color.clear)
        .overlay(alignment: .bottom) {
            if selected != index { Rectangle().fill(Theme.divider).frame(height: 1) }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            // One tap selects AND activates (double-tap felt dead on device).
            if selected != index { selected = index; MenuSounds.shared.play(.moveDown) }
            action()
        }
    }
}

/// Value with cycle arrows: "1080p60   3 / 4 < >" or "< Auto-Hide >".
struct CycleText: View {
    enum Arrows { case trailing, both }
    let text: String; let s: S; var dark = false; var arrows: Arrows = .trailing
    var body: some View {
        HStack(spacing: s.w(10)) {
            if arrows == .both { arrow("<") }
            Text(text).font(s.f(19, dark ? .semibold : .regular))
                .foregroundStyle(dark ? Theme.darkText : Theme.lavender).noWrap()
            if arrows == .both { arrow(">") } else { arrow("< >") }
        }
    }
    private func arrow(_ t: String) -> some View {
        Text(t).font(s.f(17)).foregroundStyle(dark ? Theme.darkText : Theme.muted).noWrap()
    }
}

/// iPhone-style WiFi: 3 arcs + dot.
struct WifiIcon: View {
    let s: S; var dark = false
    var body: some View {
        ZStack {
            ForEach(0..<3, id: \.self) { i in
                Circle().trim(from: 0.62, to: 0.88)
                    .stroke(dark ? Theme.darkText : Color.white,
                            style: StrokeStyle(lineWidth: max(1.2, s.h(2.2)), lineCap: .round))
                    .frame(width: s.h(CGFloat(10 + i * 9)), height: s.h(CGFloat(10 + i * 9)))
                    .offset(y: s.h(5))
            }
            Circle().fill(dark ? Theme.darkText : Color.white)
                .frame(width: s.h(4), height: s.h(4)).offset(y: s.h(6))
        }.frame(width: s.w(30), height: s.h(20))
    }
}


/// Real connection type for the WiFi row (iOS exposes no signal
/// strength; "Strong" was fake). NWPathMonitor, main-queue.
final class NetworkStatus: ObservableObject {
    static let shared = NetworkStatus()
    @Published var label = "—"
    private let monitor = NWPathMonitor()
    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let text: String
            if path.status != .satisfied { text = "Offline" }
            else if path.usesInterfaceType(.wifi) { text = "Wi-Fi" }
            else if path.usesInterfaceType(.cellular) { text = "Cellular" }
            else if path.usesInterfaceType(.wiredEthernet) { text = "Ethernet" }
            else { text = "Online" }
            DispatchQueue.main.async { self?.label = text }
        }
        monitor.start(queue: DispatchQueue(label: "netstatus"))
    }
}
