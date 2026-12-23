import SwiftUI

/// One settings row: label left, value right, thin lavender divider.
/// Selected row is a full white bar with dark text.
struct Row<Content: View>: View {
    let label: String; var selected = false; @ViewBuilder var content: () -> Content
    var body: some View {
        HStack {
            Text(label.uppercased()).font(Theme.font(17))
                .foregroundStyle(selected ? Theme.darkText : .white)
            Spacer(); content()
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(selected ? Color.white : Color.clear)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.divider).frame(height: 1) }
    }
}
struct ValueText: View {
    let text: String; var selected = false
    var body: some View {
        Text(text).font(Theme.font(17))
            .foregroundStyle(selected ? Theme.darkText : Theme.lavender)
    }
}
struct CycleValue: View {
    let text: String; var selected = false; var step: (Int) -> Void
    var body: some View {
        HStack(spacing: 8) {
            Text("<").onTapGesture { step(-1) }
            ValueText(text: text, selected: selected)
            Text(">").onTapGesture { step(1) }
        }.font(Theme.font(17)).foregroundStyle(selected ? Theme.darkText : Theme.lavender)
    }
}
struct DescPanel: View {
    let title: String; let bodyText: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased()).font(Theme.font(19, .bold)).foregroundStyle(.white)
            Text(bodyText).font(Theme.font(16, .regular)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
        }.frame(maxWidth: 320, alignment: .leading)
    }
}
struct WiFiIndicator: View { // iPhone-style: 3 arcs + dot
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "wifi").font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
            ValueText(text: "Strong")
        }
    }
}

struct TabContent: View {
    @EnvironmentObject var store: SettingsStore
    let tab: Tab
    @Binding var popup: Popup?
    @Binding var showTouchEditor: Bool
    @Binding var showScheme: Bool
    @State private var selected = 0

    var body: some View {
        HStack(alignment: .top, spacing: 28) {
            ScrollView {
                VStack(spacing: 0) { rows }
            }.frame(maxWidth: 560)
            desc
        }.frame(maxHeight: .infinity)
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
    private func sel(_ i: Int) -> Bool { selected == i }
    private func tap(_ i: Int) { selected = i; MenuSounds.shared.play(.moveDown) }
    private func toggleRow(_ i: Int, _ label: String, _ binding: Binding<Bool>) -> some View {
        Row(label: label, selected: sel(i)) {
            GTAToggle(isOn: binding) { MenuSounds.shared.play(.toggle) }
        }.onTapGesture { tap(i) }
    }
    private func sliderRow(_ i: Int, _ label: String, _ binding: Binding<Double>) -> some View {
        Row(label: label, selected: sel(i)) {
            HStack(spacing: 10) {
                GTASlider(value: binding) { MenuSounds.shared.play(.adjust) }
                ValueText(text: "\(Int(binding.wrappedValue))", selected: sel(i))
                    .frame(width: 28, alignment: .trailing)
            }
        }.onTapGesture { tap(i) }
    }
    private func cycle<T: Equatable>(_ options: [T], _ current: T, _ d: Int, _ set: (T) -> Void) {
        guard let i = options.firstIndex(of: current) else { return }
        set(options[(i + d + options.count) % options.count])
        MenuSounds.shared.play(.adjust)
    }

    // MARK: Guest — join a host playing GTA 6, queue watch while waiting
    @ViewBuilder private var guestRows: some View {
        Row(label: "Join Code", selected: sel(0)) {
            ValueText(text: store.s.joinCode.isEmpty ? "Enter Code" : store.s.joinCode, selected: sel(0))
        }.onTapGesture { tap(0); popup = .joinCode }
        Row(label: "Host") { ValueText(text: "—") }.onTapGesture { tap(1) }
        Row(label: "Connection") { ValueText(text: "Not Connected") }.onTapGesture { tap(2) }
        Row(label: "Request Status") { ValueText(text: "Idle") }.onTapGesture { tap(3) }
        Row(label: "Permission") { ValueText(text: store.s.guestPermission.rawValue) }.onTapGesture { tap(4) }
        toggleRow(5, "Reconnect Auto-Resume", $store.s.reconnectAutoResume)
        Row(label: "WiFi") { WiFiIndicator() }.onTapGesture { tap(6) }
        Row(label: "Join Host — Send Request") { PromptDisc(symbol: "✕") }
            .onTapGesture { tap(7); MenuSounds.shared.play(.select); popup = .joinCode }
        // Queue watch appears ONLY while queued behind someone playing;
        // queue empty = hidden completely. View only, no controls.
    }
    // MARK: Video — GTA 6 stream quality
    @ViewBuilder private var videoRows: some View {
        Row(label: "Quality", selected: sel(0)) {
            CycleValue(text: store.s.quality, selected: sel(0)) {
                cycle(["720p30", "720p60", "1080p30", "1080p60"], store.s.quality, $0) { store.s.quality = $0 }
            }
        }.onTapGesture { tap(0) }
        Row(label: "Upscale") {
            CycleValue(text: store.s.upscale) {
                cycle(["Off", "Bilinear", "Sharp", "FSR-style"], store.s.upscale, $0) { store.s.upscale = $0 }
            }
        }.onTapGesture { tap(1) }
        Row(label: "Frame Gen") {
            CycleValue(text: store.s.frameGen) {
                cycle(["Off", "Blend · 60", "Motion · 60", "Motion · 120"], store.s.frameGen, $0) { store.s.frameGen = $0 }
            }
        }.onTapGesture { tap(2) }
        toggleRow(3, "HDR", $store.s.hdr)
        toggleRow(4, "Stats Overlay", $store.s.statsOverlay)
        toggleRow(5, "Input Delay Compensation", $store.s.inputDelayCompensation)
    }
    // MARK: Controller — no adaptive triggers, ever
    @ViewBuilder private var controllerRows: some View {
        sliderRow(0, "Vibration & Haptics Strength", $store.s.vibrationStrength)
        sliderRow(1, "Deadzone Left", $store.s.deadzoneLeft)
        sliderRow(2, "Deadzone Right", $store.s.deadzoneRight)
        Row(label: "Touch Controls Editor") { ValueText(text: "Open") }
            .onTapGesture { tap(3); showTouchEditor = true }
        Row(label: "Controller Remap") { ValueText(text: "Open") }
            .onTapGesture { tap(4); showScheme = true }
        sliderRow(5, "Menu Haptics Intensity", $store.s.menuHaptics) // 0 = off
    }
    @ViewBuilder private var audioRows: some View {
        toggleRow(0, "Voice Chat", $store.s.voiceChat)
        sliderRow(1, "Game Volume", $store.s.gameVolume)
        Row(label: "Microphone") { ValueText(text: store.s.microphone) }.onTapGesture { tap(2) }
        sliderRow(3, "Mic Volume", $store.s.micVolume)
        sliderRow(4, "Menu Sound Volume", $store.s.menuSoundVolume)
    }
    // MARK: Controls — GTA 6 scheme, PS / Xbox / Keyboard & Mouse (no Switch)
    @ViewBuilder private var controlsRows: some View {
        Row(label: "Control Scheme", selected: sel(0)) {
            ValueText(text: "Open", selected: sel(0))
        }.onTapGesture { tap(0); showScheme = true }
        Row(label: "Controller Type") {
            CycleValue(text: store.s.controlType.rawValue) {
                cycle(ControlType.allCases, store.s.controlType, $0) { store.s.controlType = $0 }
            }
        }.onTapGesture { tap(1) }
        Row(label: "Touch Layout Editor") { ValueText(text: "Open") }
            .onTapGesture { tap(2); showTouchEditor = true }
        sliderRow(3, "Button Size", $store.s.buttonSize)
        sliderRow(4, "Button Opacity", $store.s.buttonOpacity)
        toggleRow(5, "Left-Handed Flip", $store.s.leftHandedFlip)
        Row(label: "Touch Controls") {
            CycleValue(text: store.s.touchVisibility.rawValue) {
                cycle(TouchVisibility.allCases, store.s.touchVisibility, $0) { store.s.touchVisibility = $0 }
            }
        }.onTapGesture { tap(6) }
        Row(label: "Keyboard & Mouse") { ValueText(text: "GTA Preset") }
            .onTapGesture { tap(7); store.s.controlType = .keyboardMouse; showScheme = true }
        Row(label: "Reset Layout") { ValueText(text: "Reset") }
            .onTapGesture { tap(8); store.resetLayout() }
    }
    // MARK: Host — host stays here, GTA 6 on the PS5 TV
    // 15 rows exceed ViewBuilder's 10-child limit, so split into two
    // Groups (transparent in the VStack — UI identical).
    @ViewBuilder private var hostRows: some View {
        Group {
        Row(label: "Pair with PS5", selected: sel(0)) {
            ValueText(text: store.s.paired ? "Paired" : "Pair", selected: sel(0))
        }.onTapGesture { tap(0); popup = .pairing }
        Row(label: "Join Code") {
            HStack(spacing: 10) {
                ValueText(text: store.s.joinCode.isEmpty ? "—" : store.s.joinCode)
                Text("REFRESH").font(Theme.font(14)).foregroundStyle(Theme.pink)
                    .onTapGesture { store.refreshJoinCode(); MenuSounds.shared.play(.select) }
            }
        }.onTapGesture { tap(1); if store.s.joinCode.isEmpty { store.refreshJoinCode() } }
        toggleRow(2, "Guest Input", $store.s.guestInput)
        toggleRow(3, "Pause Input", $store.s.pauseInput)
        Row(label: "Guest Permission") {
            CycleValue(text: store.s.guestPermission.rawValue) {
                cycle(GuestPermission.allCases, store.s.guestPermission, $0) { store.s.guestPermission = $0 }
            }
        }.onTapGesture { tap(4) }
        Row(label: "Session Timer / Auto-Kick") {
            CycleValue(text: "\(store.s.sessionTimerMinutes) min") {
                cycle([15, 30, 60, 120], store.s.sessionTimerMinutes, $0) { store.s.sessionTimerMinutes = $0 }
            }
        }.onTapGesture { tap(5) }
        toggleRow(6, "Host Override", $store.s.hostOverride)
        toggleRow(7, "Auto Next Guest", $store.s.autoNextGuest)
        }
        Group {
        Row(label: "Max Guests Queue") { ValueText(text: "3") }.onTapGesture { tap(8) } // fixed
        toggleRow(9, "Block PlayStation Button", $store.s.blockPSButton)
        toggleRow(10, "Block Options Button", $store.s.blockOptionsButton)
        toggleRow(11, "Block Capture/Create Button", $store.s.blockCaptureButton)
        toggleRow(12, "Background Hosting", $store.s.backgroundHosting)
        toggleRow(13, "Low Latency Mode", $store.s.lowLatencyMode) // Host only
        Row(label: "WiFi") { WiFiIndicator() }.onTapGesture { tap(14) }
        }
    }

    private var desc: some View {
        switch tab {
        case .guest:
            return DescPanel(title: "Play GTA 6 Together",
                bodyText: "Enter the host's 8-digit join code. The host approves your request, then you control their GTA 6 session. One controller only — View or Control, no co-op. While queued behind another guest you can watch, view only.")
        case .video:
            return DescPanel(title: "Video",
                bodyText: "Quality is the stream resolution and frame rate from the PS5. Upscale sharpens GTA 6 to your screen. Frame Gen creates extra frames for smoothness. HDR needs H.265 HDR on at the PS5.")
        case .controller:
            return DescPanel(title: "Controller",
                bodyText: "Vibration relays from the game to your controller or phone. Menu Haptics Intensity at 0 turns menu vibration off. No adaptive triggers — Remote Play doesn't expose real trigger force.")
        case .audio:
            return DescPanel(title: "Audio",
                bodyText: "Voice chat runs between host and guest alongside the game. Menu Sound Volume controls the settings clicks.")
        case .controls:
            return DescPanel(title: "Controls",
                bodyText: "GTA 6 control scheme for PlayStation, Xbox, or Keyboard & Mouse (GTA preset: WASD move, IJKL look, double-tap W sprint). Touch Controls Auto-Hide hides touch buttons when a controller connects; Always Show keeps them; Always Hidden removes them.")
        case .host:
            return DescPanel(title: "Host GTA 6",
                bodyText: "You stay on this tab; the game is on your PS5 TV and your guest controls it. Join codes never expire — refreshing kills the old code. Blocked PS/Options/Capture buttons are hidden from the guest entirely.")
        }
    }
}
