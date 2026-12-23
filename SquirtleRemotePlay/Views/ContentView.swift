import SwiftUI

enum Tab: String, CaseIterable {
    case guest = "GUEST", video = "VIDEO", controller = "CONTROLLER"
    case audio = "AUDIO", controls = "CONTROLS", host = "HOST" // Guest first, Host last
}

enum Popup: Identifiable {
    case pairing, joinCode, guestRequest, sessionEnded, timesUp
    var id: Int { hashValue }
}

/// Settings shell: exact backdrop, SETTINGS, slanted tabs with L1/R1,
/// left list + right description, page count, PS footer prompts.
/// Finger tap/scroll everywhere; controller L1/R1 switches tabs.
/// Settings persist; last tab is NOT remembered (always starts on Guest).
struct ContentView: View {
    @EnvironmentObject var store: SettingsStore
    @State private var tab: Tab = .guest
    @State private var popup: Popup?
    @State private var showTouchEditor = false
    @State private var showScheme = false

    var body: some View {
        ZStack {
            Backdrop()
            VStack(alignment: .leading, spacing: 10) {
                Text("SETTINGS").font(Theme.font(30, .bold)).foregroundStyle(.white)
                tabBar
                TabContent(tab: tab, popup: $popup,
                           showTouchEditor: $showTouchEditor, showScheme: $showScheme)
                footer
            }.padding(.horizontal, 36).padding(.vertical, 20)
        }
        .fullScreenCover(item: $popup) { p in
            PopupView(kind: p).environmentObject(store)
        }
        .fullScreenCover(isPresented: $showTouchEditor) {
            TouchEditorView().environmentObject(store)
        }
        .fullScreenCover(isPresented: $showScheme) {
            ControlSchemeView().environmentObject(store)
        }
        .onChange(of: store.s.menuSoundVolume) { _, v in MenuSounds.shared.volume = Float(v / 10) }
        .onChange(of: store.s.menuHaptics) { _, v in MenuSounds.shared.hapticsScale = CGFloat(v / 10) }
    }

    private var tabBar: some View {
        HStack(spacing: 6) { // tight gaps, reference fill, never clear
            ShoulderChip(label: "L1").onTapGesture { stepTab(-1) }
            ForEach(Tab.allCases, id: \.self) { t in
                Text(t.rawValue)
                    .font(Theme.font(16, .bold))
                    .foregroundStyle(t == tab ? Theme.darkText : .white)
                    .padding(.horizontal, 22).padding(.vertical, 7)
                    .background(Parallelogram().fill(t == tab ? Color.white : Theme.tabFill))
                    .onTapGesture { if t != tab { tab = t; MenuSounds.shared.play(.tab) } }
            }
            ShoulderChip(label: "R1").onTapGesture { stepTab(1) }
            Spacer()
        }
    }
    private func stepTab(_ d: Int) {
        let all = Tab.allCases
        guard let i = all.firstIndex(of: tab) else { return }
        tab = all[(i + d + all.count) % all.count]
        MenuSounds.shared.play(.tab)
    }
    private var footer: some View {
        HStack {
            Text("\((Tab.allCases.firstIndex(of: tab) ?? 0) + 1)/\(Tab.allCases.count)")
                .font(Theme.font(15)).foregroundStyle(Theme.muted)
            Spacer()
            FooterPrompt(label: "SELECT", symbol: "✕")
            FooterPrompt(label: "BACK", symbol: "○") { MenuSounds.shared.play(.backExit) }
        }
    }
}
