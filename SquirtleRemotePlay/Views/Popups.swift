import SwiftUI

/// Pink-palm popup style. PAIR/CANCEL etc. are finger-tappable AND
/// controller-selectable. Popup open is silent.
struct PopupView: View {
    @EnvironmentObject var store: SettingsStore
    @Environment(\.dismiss) var dismiss
    let kind: Popup
    @State private var code = ""
    @FocusState private var codeFocused: Bool

    var body: some View {
        ZStack {
            Backdrop()
            VStack(alignment: .leading, spacing: 14) {
                Spacer()
                Text(title).font(Theme.font(34, .bold)).foregroundStyle(.white)
                Text(bodyText).font(Theme.font(18, .regular)).foregroundStyle(Theme.lavender)
                    .fixedSize(horizontal: false, vertical: true)
                if kind == .pairing || kind == .joinCode { codeLines }
                if kind == .guestRequest { guestCard }
                HStack(spacing: 28) {
                    Spacer()
                    if kind == .guestRequest {
                        FooterPrompt(label: "APPROVE", symbol: "✕") { confirm() }
                        FooterPrompt(label: "DENY", symbol: "○") { cancel() }
                    } else if kind == .sessionEnded || kind == .timesUp {
                        FooterPrompt(label: "OK", symbol: "✕") { confirm() }
                    } else {
                        FooterPrompt(label: kind == .pairing ? "PAIR" : "JOIN", symbol: "✕") { confirm() }
                        FooterPrompt(label: "CANCEL", symbol: "○") { cancel() }
                    }
                }
                Spacer()
            }.padding(.horizontal, 64)
        }
        .onAppear { if kind == .pairing || kind == .joinCode { codeFocused = true } }
    }

    private var title: String {
        switch kind {
        case .pairing: return "PAIR WITH PS5"
        case .joinCode: return "ENTER JOIN CODE"
        case .guestRequest: return "GUEST REQUEST"
        case .sessionEnded: return "SESSION ENDED"
        case .timesUp: return "TIME'S UP"
        }
    }
    private var bodyText: String {
        switch kind {
        case .pairing:
            return "On your PS5: Settings → System → Remote Play → Link Device. SharePlay must be enabled for your account, and Remote Play must be turned on. Code expires in minutes."
        case .joinCode:
            return "Enter the 8-digit join code the host shared with you. The host has to approve your request before you can play GTA 6."
        case .guestRequest:
            return "A guest wants to control your GTA 6 session."
        case .sessionEnded:
            return "Your session has ended."
        case .timesUp:
            return "u ran outta time."
        }
    }
    /// 8 lines, digits sit on top of each line — no boxes. iPhone keyboard pops up.
    private var codeLines: some View {
        ZStack {
            HStack(spacing: 18) {
                ForEach(0..<8, id: \.self) { i in
                    VStack(spacing: 4) {
                        Text(i < code.count ? String(Array(code)[i]) : " ")
                            .font(Theme.font(34, .bold)).foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                        Rectangle()
                            .fill(i == code.count ? Theme.pink : Color.white.opacity(0.6))
                            .frame(width: 44, height: 3)
                    }
                }
            }
            TextField("", text: $code)
                .keyboardType(.numberPad).focused($codeFocused)
                .opacity(0.01).frame(width: 10, height: 10)
                .onChange(of: code) { _, v in
                    code = String(v.filter(\.isNumber).prefix(8))
                }
        }.contentShape(Rectangle()).onTapGesture { codeFocused = true }
    }
    private var guestCard: some View {
        HStack(spacing: 14) {
            Circle().fill(Theme.tabFill).frame(width: 56, height: 56)
                .overlay(Image(systemName: "person.fill").foregroundStyle(.white))
            VStack(alignment: .leading, spacing: 2) {
                Text("GuestPlayer").font(Theme.font(20, .bold)).foregroundStyle(.white)
                Text("DualSense connected · 84 ms").font(Theme.font(16))
                    .foregroundStyle(Theme.muted)
            }
        }
    }
    private func confirm() {
        MenuSounds.shared.play(.popupYes)
        if kind == .pairing, code.count == 8 { store.s.paired = true }
        dismiss()
    }
    private func cancel() {
        MenuSounds.shared.play(.backCancel)
        dismiss()
    }
}
