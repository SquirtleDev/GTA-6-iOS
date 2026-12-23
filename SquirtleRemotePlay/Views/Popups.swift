import SwiftUI

/// Pink-palm popup style, 1:1 with previews: content starts at design
/// x=295, big condensed title with pink divider, body text, 8 code lines
/// (digits on lines, no boxes, pink active line + cursor), prompts
/// bottom-right finger-tappable AND controller-selectable. Popup open
/// is silent. Sizes are design units scaled by S.
struct PopupView: View {
    @EnvironmentObject var store: SettingsStore
    @Environment(\.dismiss) var dismiss
    let kind: Popup
    @State private var code: String
    @FocusState private var codeFocused: Bool

    init(kind: Popup) {
        self.kind = kind
        // Preview example digits for simulator screenshots only.
        _code = State(initialValue: PreviewSeed.enabled ? "482" : "")
    }

    var body: some View {
        GeometryReader { g in
            let s = S(g.size)
            ZStack {
                Backdrop(resource: "popup-backdrop")
                VStack(alignment: .leading, spacing: 0) {
                    Spacer().frame(height: s.h(topSpace))
                    Text(title).font(s.hf(40)).foregroundStyle(.white).noWrap()
                    Rectangle().fill(Theme.pink.opacity(0.8))
                        .frame(width: s.w(420), height: max(1, s.h(1.5)))
                        .padding(.top, s.h(6)).padding(.bottom, s.h(20))
                    if kind == .guestRequest { guestCard(s).padding(.bottom, s.h(28)) }
                    ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, p in
                        Text(p).font(s.f(20, .regular)).foregroundStyle(.white.opacity(0.92))
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(width: s.w(430), alignment: .leading)
                            .padding(.bottom, s.h(22))
                    }
                    if kind == .pairing || kind == .joinCode {
                        codeLines(s).padding(.top, s.h(10))
                        Text("Tap the lines and type the code with your iPhone keyboard.")
                            .font(s.f(16, .regular)).foregroundStyle(Theme.lavender).noWrap()
                            .padding(.top, s.h(18))
                    }
                    Spacer()
                }
                .padding(.leading, s.w(295))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                // Prompts overlay: code popups sit above the number pad
                // (keyboard shrinks the layout, so anchor from the top).
                VStack {
                    if kind == .pairing || kind == .joinCode {
                        HStack(spacing: s.w(36)) { Spacer(); prompts(s) }
                            .padding(.top, s.h(346))
                    }
                    Spacer()
                    if kind != .pairing && kind != .joinCode {
                        HStack(spacing: s.w(36)) { Spacer(); prompts(s) }
                            .padding(.bottom, s.h(20))
                    }
                }
                .padding(.trailing, s.w(24))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .ignoresSafeArea()
        .ignoresSafeArea(.keyboard)
        .onAppear { if kind == .pairing || kind == .joinCode { codeFocused = true } }
    }

    private var topSpace: CGFloat {
        switch kind {
        case .pairing, .joinCode: return 92
        case .guestRequest, .sessionEnded, .timesUp: return 238
        }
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
    private var paragraphs: [String] {
        switch kind {
        case .pairing:
            return ["On your PS5, go to Settings › System › Remote Play › Link Device. Enter the 8-digit code shown there.",
                    "SharePlay must be enabled for your account, and Remote Play must be turned on. Code expires in minutes."]
        case .joinCode:
            // Settled rule overrides stale preview text: join codes never expire.
            return ["Enter the 8-digit join code the host shared with you.",
                    "The host has to approve your request before you can play. Codes never expire — refreshing kills the old code."]
        case .guestRequest:
            return ["GuestPlayer wants to control your PS5.\nApprove to let them play. You can kick them anytime."]
        case .sessionEnded:
            return ["The host ended the session.",
                    "Thanks for playing. Ask the host for a code to join again."]
        case .timesUp:
            return ["u ran outta time.",
                    "Thanks for playing. Ask the host for a code to join again."]
        }
    }

    @ViewBuilder private func prompts(_ s: S) -> some View {
        switch kind {
        case .guestRequest:
            FooterPrompt(label: "APPROVE", symbol: "✕", s: s) { confirm() }
            FooterPrompt(label: "DENY", symbol: "○", s: s) { cancel() }
        case .sessionEnded, .timesUp:
            FooterPrompt(label: "OK", symbol: "✕", s: s) { confirm() }
        case .pairing:
            FooterPrompt(label: "PAIR", symbol: "✕", s: s) { confirm() }
            FooterPrompt(label: "CANCEL", symbol: "○", s: s) { cancel() }
        case .joinCode:
            FooterPrompt(label: "JOIN", symbol: "✕", s: s) { confirm() }
            FooterPrompt(label: "CANCEL", symbol: "○", s: s) { cancel() }
        }
    }

    /// 8 lines, digits sit on top of each line — no boxes. Pink active
    /// line with cursor. iPhone number pad pops up.
    private func codeLines(_ s: S) -> some View {
        ZStack(alignment: .leading) {
            HStack(spacing: s.w(14)) {
                ForEach(0..<8, id: \.self) { i in
                    VStack(spacing: s.h(4)) {
                        ZStack {
                            Text(i < code.count ? String(Array(code)[i]) : " ")
                                .font(s.hf(34)).foregroundStyle(.white)
                            if i == code.count {
                                Rectangle().fill(Theme.pink)
                                    .frame(width: max(1.5, s.w(2.5)), height: s.h(38))
                            }
                        }.frame(width: s.w(42), height: s.h(42))
                        Rectangle()
                            .fill(i == code.count ? Theme.pink : Color.white.opacity(0.75))
                            .frame(width: s.w(42), height: max(1.5, s.h(i == code.count ? 3.5 : 2)))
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

    private func guestCard(_ s: S) -> some View {
        HStack(spacing: s.w(22)) {
            ZStack {
                Circle().stroke(Theme.pink, lineWidth: max(1.5, s.h(2.5)))
                Text("G").font(s.hf(30)).foregroundStyle(.white)
            }.frame(width: s.h(64), height: s.h(64))
            VStack(alignment: .leading, spacing: s.h(4)) {
                Text("GuestPlayer").font(s.f(24, .semibold)).foregroundStyle(.white).noWrap()
                Text("DualSense connected · 84 ms").font(s.f(19, .regular))
                    .foregroundStyle(Theme.lavender).noWrap()
            }
        }
    }

    private func confirm() {
        MenuSounds.shared.play(.popupYes)
        if kind == .pairing, code.count == 8 {
            let pin = code
            Task {
                // Real pairing: discover on LAN, pair with the Link Device
                // PIN. Paired only flips on success (stub/PSN-ID-missing
                // builds honestly stay unpaired).
                if let console = await sharedChiakiBridge.discover().first,
                   (try? await sharedChiakiBridge.pair(console: console, pin: pin)) != nil {
                    await MainActor.run { store.s.paired = true }
                }
            }
        }
        dismiss()
    }
    private func cancel() {
        MenuSounds.shared.play(.backCancel)
        dismiss()
    }
}
