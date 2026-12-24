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
    @State private var psnID = ""
    @State private var ps5IP = UserDefaults.standard.string(forKey: "ps5ManualIP") ?? ""
    @FocusState private var ipFocused: Bool
    @State private var status = ""
    @State private var busy = false
    @State private var kbHeight: CGFloat = 0
    @State private var showPSNWeb = false
    @FocusState private var codeFocused: Bool
    @FocusState private var psnFocused: Bool
    @State private var nameText = ""
    @FocusState private var nameFocused: Bool
    @State private var discordText = ""
    @FocusState private var discordFocused: Bool
    @State private var timerText = ""
    @FocusState private var timerFocused: Bool

    init(kind: Popup) {
        self.kind = kind
        // Preview example digits for simulator screenshots only.
        _code = State(initialValue: PreviewSeed.enabled ? "482" : "")
    }

    var body: some View {
        let _ = syncNavHandler()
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
                        Text(kind == .joinCode
                             ? "Tap the lines and type the 8 digits — or paste a code (1234-5678, old SQRT codes too)."
                             : "Tap the lines and type the code with your iPhone keyboard.")
                            .font(s.f(16, .regular)).foregroundStyle(Theme.lavender).noWrap()
                            .padding(.top, s.h(18))
                    }
                    if kind == .displayName {
                        TextField("Your name", text: $nameText)
                            .font(s.f(20)).foregroundStyle(.white)
                            .autocorrectionDisabled()
                            .focused($nameFocused)
                            .padding(.horizontal, s.w(12))
                            .frame(width: s.w(430), height: s.h(44))
                            .background(Color.black.opacity(0.35))
                            .overlay(Rectangle().stroke(Theme.pink.opacity(0.7), lineWidth: 1))
                            .onChange(of: nameText) { _, v in
                                nameText = String(v.prefix(24))
                            }
                    }
                    if kind == .discordStream {
                        TextField("https://discord.com/channels/…/…", text: $discordText)
                            .font(s.f(17)).foregroundStyle(.white)
                            .autocorrectionDisabled().textInputAutocapitalization(.never)
                            .keyboardType(.URL)
                            .focused($discordFocused)
                            .padding(.horizontal, s.w(12))
                            .frame(width: s.w(560), height: s.h(44))
                            .background(Color.black.opacity(0.35))
                            .overlay(Rectangle().stroke(Theme.pink.opacity(0.7), lineWidth: 1))
                        Text("In Discord: right-click / long-press your voice channel › Copy Link. Invite link (discord.gg/…) works as fallback. Leave blank + SAVE to clear.")
                            .font(s.f(15, .regular)).foregroundStyle(Theme.lavender)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(width: s.w(560), alignment: .leading)
                            .padding(.top, s.h(10))
                    }
                    if kind == .sessionTimer {
                        HStack(spacing: s.w(14)) {
                            TextField("Minutes", text: $timerText)
                                .font(s.hf(34)).foregroundStyle(.white)
                                .keyboardType(.numberPad)
                                .autocorrectionDisabled()
                                .focused($timerFocused)
                                .padding(.horizontal, s.w(14))
                                .frame(width: s.w(190), height: s.h(56))
                                .background(Color.black.opacity(0.35))
                                .overlay(Rectangle().stroke(Theme.pink.opacity(0.7), lineWidth: 1))
                                .onChange(of: timerText) { _, v in
                                    timerText = String(v.filter {
                                        $0.isASCII && $0.isNumber
                                    }.prefix(4))
                                }
                            Text("MINUTES").font(s.hf(22)).foregroundStyle(.white).noWrap()
                        }
                        HStack(spacing: s.w(12)) {
                            ForEach(TurnTimer.presets, id: \.self) { preset in
                                Button {
                                    // Quick pick: applies + closes now.
                                    MenuSounds.shared.play(.popupYes)
                                    timerText = "\(preset)"
                                    store.s.sessionTimerMinutes = preset
                                    dismiss()
                                } label: {
                                    Text("\(preset) MIN").font(s.hf(18))
                                        .foregroundStyle(timerText == "\(preset)"
                                                         ? Color.black : .white).noWrap()
                                        .padding(.horizontal, s.w(16))
                                        .frame(height: s.h(38))
                                        .background(Rectangle().fill(
                                            timerText == "\(preset)"
                                            ? Theme.pink : Color.black.opacity(0.45)))
                                        .overlay(Rectangle().stroke(
                                            Color.white.opacity(0.6), lineWidth: 1))
                                }.buttonStyle(.plain)
                            }
                        }.padding(.top, s.h(16))
                        Text("Type any minutes from 1 to 1440 (24 hours) and SAVE, or tap a preset to use it now. Applies to the current turn right away; with nobody playing it applies to the next turn.")
                            .font(s.f(15, .regular)).foregroundStyle(Theme.lavender)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(width: s.w(560), alignment: .leading)
                            .padding(.top, s.h(12))
                    }
                    if kind == .banList {
                        if store.s.bannedGuestList.isEmpty {
                            Text("Nobody banned. BAN a guest from their request or the Host tab.")
                                .font(s.f(18)).foregroundStyle(Theme.lavender)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(width: s.w(560), alignment: .leading)
                        }
                        ForEach(store.s.bannedGuestList) { banned in
                            HStack(spacing: s.w(18)) {
                                Text(banned.name).font(s.f(20, .semibold))
                                    .foregroundStyle(.white).noWrap()
                                Text(banned.bannedAt.formatted(date: .abbreviated, time: .omitted))
                                    .font(s.f(16)).foregroundStyle(Theme.muted).noWrap()
                                Button {
                                    MenuSounds.shared.play(.popupYes)
                                    store.unbanGuest(id: banned.id)
                                } label: {
                                    Text("UNBAN").font(s.hf(17)).foregroundStyle(.black).noWrap()
                                        .padding(.horizontal, s.w(16)).frame(height: s.h(34))
                                        .background(Rectangle().fill(Theme.pink))
                                }.buttonStyle(.plain)
                            }.padding(.bottom, s.h(12))
                        }
                    }
                    if kind == .pairing {
                        // PS5 registration also needs the PSN account ID
                        // (8 bytes). Without it pairing silently failed.
                        VStack(alignment: .leading, spacing: s.h(6)) {
                            Button { Task { await psnLogin() } } label: {
                                HStack(spacing: s.w(10)) {
                                    Image(systemName: "person.crop.circle.fill")
                                    Text(PairedHostStore.loadPSNAccountID() != nil
                                         ? "PSN SIGNED IN ✓ — TAP TO SWITCH"
                                         : "SIGN IN TO PSN (AUTO ACCOUNT ID)")
                                }
                                .font(s.hf(19)).foregroundStyle(Color(red: 0.13, green: 0.08, blue: 0.20))
                                .padding(.horizontal, s.w(18)).frame(height: s.h(46))
                                .background(Color.white.opacity(0.92))
                            }.buttonStyle(.plain)
                            Text("or paste PSN ACCOUNT ID manually").font(s.hf(17)).foregroundStyle(.white).noWrap()
                            TextField("Paste account ID (base64 or hex)", text: $psnID)
                                .font(s.f(17)).foregroundStyle(.white)
                                .autocorrectionDisabled().textInputAutocapitalization(.never)
                                .focused($psnFocused)
                                .padding(.horizontal, s.w(12)).frame(width: s.w(430), height: s.h(38))
                                .background(Color.black.opacity(0.35))
                                .overlay(Rectangle().stroke(Theme.pink.opacity(0.7), lineWidth: 1))
                            Text(PairedHostStore.loadPSNAccountID() != nil
                                 ? "Saved account ID on this device — leave blank to reuse it."
                                 : "Find it in your PlayStation account settings. Saved only in Keychain.")
                                .font(s.f(15, .regular)).foregroundStyle(Theme.lavender).noWrap()
                        }.padding(.top, s.h(12))
                    }
                    if kind == .pairing {
                        Button { confirm() } label: {
                            Text(busy ? "PAIRING…" : "PAIR  ✕")
                                .font(s.hf(24)).foregroundStyle(.white)
                                .frame(width: s.w(430), height: s.h(56))
                                .background(Theme.pink.opacity(0.85))
                        }
                        .buttonStyle(.plain)
                        .padding(.top, s.h(16))
                        HStack(spacing: s.w(12)) {
                            Text("PS5 IP").font(s.hf(17)).foregroundStyle(.white).noWrap()
                            TextField("optional — 192.168.1.50", text: $ps5IP)
                                .font(s.f(17)).foregroundStyle(.white)
                                .keyboardType(.decimalPad)
                                .autocorrectionDisabled().textInputAutocapitalization(.never)
                                .focused($ipFocused)
                                .padding(.horizontal, s.w(12)).frame(width: s.w(300), height: s.h(38))
                                .background(Color.black.opacity(0.35))
                                .overlay(Rectangle().stroke(Theme.pink.opacity(0.7), lineWidth: 1))
                        }.padding(.top, s.h(14))
                        Text("Only if search finds nothing. PS5: Settings › Network › View Connection Status.")
                            .font(s.f(15, .regular)).foregroundStyle(Theme.lavender).noWrap()
                            .padding(.top, s.h(6))
                    }
                    if !status.isEmpty {
                        HStack(spacing: s.w(12)) {
                            if busy { ProgressView().tint(Theme.pink) }
                            Text(status).font(s.f(18, .semibold)).foregroundStyle(Theme.pink).fixedSize(horizontal: false, vertical: true).frame(width: s.w(560), alignment: .leading)
                        }.padding(.top, s.h(18))
                    }
                    Spacer()
                }
                .padding(.leading, s.w(295))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .offset(y: -min(kbHeight * 0.22, 70))
                // Prompts overlay: code popups sit above the number pad
                // (keyboard shrinks the layout, so anchor from the top).
                // Prompts: bottom-right normally; only lifted while the
                // keyboard is up, and they restore to the bottom as soon
                // as it dismisses (kbHeight back to 0).
                VStack {
                    Spacer()
                    HStack(spacing: s.w(36)) { Spacer(); prompts(s) }
                        .padding(.bottom, kbHeight > 0 ? kbHeight + s.h(16) : s.h(20))
                }
                .padding(.trailing, s.w(24))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .ignoresSafeArea()
        // Keyboard avoidance: whole screen shifts UP so code + fields +
        // prompts stay visible above the keyboard. No text overlay.
        .animation(.easeOut(duration: 0.25), value: kbHeight)
        .onReceive(NotificationCenter.default.publisher(
            for: UIResponder.keyboardWillShowNotification)) { n in
            if let f = n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect {
                kbHeight = f.height
            }
        }
        .onReceive(NotificationCenter.default.publisher(
            for: UIResponder.keyboardWillHideNotification)) { _ in kbHeight = 0 }
        .onAppear {
            MenuControllerNav.shared.start()
            if kind == .pairing || kind == .joinCode { codeFocused = true }
            if kind == .displayName {
                nameText = store.s.displayName ?? ""
                nameFocused = true
            }
            if kind == .discordStream {
                discordText = store.s.discordStreamURL ?? ""
                discordFocused = true
            }
            if kind == .sessionTimer {
                timerText = "\(store.s.sessionTimerMinutes)"
                timerFocused = true
            }
        }
        .onDisappear { MenuControllerNav.shared.popupHandler = nil }
        .fullScreenCover(isPresented: $showPSNWeb) {
            PSNLoginSheet(onCode: { code in Task { await psnCodeReceived(code) } },
                          onCancel: {
                              showPSNWeb = false
                              status = "PSN SIGN-IN CANCELLED — tap SIGN IN TO PSN to try again."
                              MenuSounds.shared.play(.backCancel)
                          })
        }
    }

    private var topSpace: CGFloat {
        switch kind {
        case .pairing: return 30
        case .joinCode, .displayName, .banList, .qrScan, .discordStream, .sessionTimer: return 92
        case .guestRequest, .sessionEnded, .timesUp: return 238
        }
    }
    private var title: String {
        switch kind {
        case .pairing: return "PAIR WITH PS5"
        case .joinCode: return "ENTER JOIN CODE"
        case .displayName: return "DISPLAY NAME"
        case .banList: return "BAN LIST"
        case .discordStream: return "DISCORD STREAM"
        case .sessionTimer: return "SESSION TIMER"
        case .qrScan: return "SCAN QR CODE"
        case .guestRequest: return "GUEST REQUEST"
        case .sessionEnded: return "SESSION ENDED"
        case .timesUp: return "TIME'S UP"
        }
    }
    private var paragraphs: [String] {
        switch kind {
        case .pairing:
            return ["On your PS5: Settings › System › Remote Play › Link Device. Enter the 8-digit code — it expires in minutes."]
        case .joinCode:
            // Settled rule overrides stale preview text: join codes never expire.
            return ["Enter the 8-digit join code the host shared with you (shown as 1234-5678).",
                    "The host has to approve your request before you can play. Codes never expire — refreshing kills the old code. Old SQRT-XXXXXX codes still work: paste one in."]
        case .displayName:
            return ["The name the host sees in your join request and the queue.",
                    "Leave blank to use this iPhone's name."]
        case .banList:
            return ["Banned guests are denied before the approval popup ever shows. Unban to let them request again."]
        case .discordStream:
            return ["Queued guests tap Watch on Discord and land in your voice channel to watch your Go Live while they wait.",
                    "Only discord.com channel links or discord.gg invites. Never put your join code in this link."]
        case .sessionTimer:
            return ["How long each guest gets before auto-kick hands control to the next guest in queue."]
        case .qrScan:
            return ["Point the camera at the host's QR code."]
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
        case .displayName, .discordStream, .sessionTimer:
            FooterPrompt(label: "SAVE", symbol: "✕", s: s) { confirm() }
            FooterPrompt(label: "CANCEL", symbol: "○", s: s) { cancel() }
        case .banList, .qrScan:
            FooterPrompt(label: "BACK", symbol: "○", s: s) { cancel() }
        }
    }

    /// 8 lines, digits sit on top of each line — no boxes. Pink active
    /// line with cursor. iPhone number pad pops up.
    private func codeLines(_ s: S) -> some View {
        ZStack(alignment: .leading) {
            if kind == .joinCode, code.uppercased().hasPrefix("SQRT") {
                // Pasted legacy code: show it whole, not as digits.
                VStack(alignment: .leading, spacing: s.h(4)) {
                    Text(code.uppercased()).font(s.hf(34))
                        .foregroundStyle(.white).noWrap()
                        .frame(height: s.h(42), alignment: .leading)
                    Rectangle().fill(Theme.pink)
                        .frame(width: s.w(340), height: max(1.5, s.h(3.5)))
                }
            } else {
            HStack(spacing: s.w(14)) {
                ForEach(0..<8, id: \.self) { i in
                    if kind == .joinCode, i == 4 {
                        Text("-").font(s.hf(34)).foregroundStyle(Theme.pink)
                            .frame(width: s.w(20), height: s.h(42))
                    }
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
            }
            TextField("", text: $code)
                .keyboardType(.numberPad).focused($codeFocused)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
                .opacity(0.01).frame(width: 10, height: 10)
                .onChange(of: code) { _, v in
                    // Join: digits max 8, grouped display, paste of
                    // grouped/spaced/legacy/deep-link lands canonical.
                    // Pairing: PS5 PIN stays digits-only.
                    code = kind == .joinCode
                        ? JoinCode.sanitizedEntry(v)
                        : String(v.filter { $0.isASCII && $0.isNumber }.prefix(8))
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

    private func fail(_ title: String, _ message: String) {
        busy = false
        status = "\(title) — \(message)"
        MenuSounds.shared.play(.backCancel) // error sound
    }
    /// PSN account ID: accept base64 (12 chars, PlayStation's form) or
    /// 16-char hex; must decode to exactly 8 bytes. Blank = saved one.
    private func parsedPSNID() -> Data? {
        let raw = psnID.trimmingCharacters(in: .whitespaces)
        if raw.isEmpty { return PairedHostStore.loadPSNAccountID() }
        if let d = Data(base64Encoded: raw), d.count == 8 { return d }
        let hex = raw.filter { $0.isHexDigit }
        if hex.count == 16 {
            var bytes = Data(); var i = hex.startIndex
            while i < hex.endIndex {
                let j = hex.index(i, offsetBy: 2)
                if let b = UInt8(hex[i..<j], radix: 16) { bytes.append(b) }
                i = j
            }
            if bytes.count == 8 { return bytes }
        }
        return nil
    }

    private func psnLogin() async {
        guard !busy else { return }
        // Dismiss keyboard first — it was killing the sign-in presentation.
        codeFocused = false; psnFocused = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                        to: nil, from: nil, for: nil)
        try? await Task.sleep(nanoseconds: 350_000_000)
        status = "Opening Sony sign-in…"
        showPSNWeb = true
    }

    private func psnCodeReceived(_ code: String) async {
        showPSNWeb = false
        busy = true; status = "Signed in — getting your Account ID…"
        do {
            let id = try await PSNLogin.shared.fetchAccountID(code: code)
            PairedHostStore.savePSNAccountID(id)
            psnID = id.base64EncodedString()
            status = "PSN signed in ✓ Account ID saved. Enter PS5 code + PAIR."
            MenuSounds.shared.play(.popupYes)
        } catch {
            status = "PSN SIGN-IN FAILED — \(error.localizedDescription)"
            MenuSounds.shared.play(.backCancel)
        }
        busy = false
        if kind == .pairing && code.count == 8 && PairedHostStore.loadPSNAccountID() != nil {
            status = "PSN signed in ✓ — pairing with your PS5…"
            confirm()
        }
    }

    private func confirm() {
        guard !busy else { return }
        switch kind {
        case .pairing:
            guard code.count == 8 else {
                fail("CODE TOO SHORT", "Enter all 8 digits from PS5 Settings › System › Remote Play › Link Device.")
                codeFocused = true; return
            }
            codeFocused = false; psnFocused = false; ipFocused = false
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                            to: nil, from: nil, for: nil)
            MenuSounds.shared.play(.popupYes)
            busy = true
            let pin = code
            let manualIP = ps5IP.trimmingCharacters(in: .whitespaces)
            let ipValid = manualIP.split(separator: ".").count == 4 &&
                manualIP.split(separator: ".").allSatisfy { UInt8($0) != nil }
            if !manualIP.isEmpty && !ipValid {
                fail("BAD IP", "PS5 IP must look like 192.168.1.50 — or clear it to search."); return
            }
            UserDefaults.standard.set(manualIP, forKey: "ps5ManualIP")
            status = ipValid ? "Contacting PS5 at \(manualIP)…" : "Searching for your PS5 (8s)…"
            Task {
                let consoles = ipValid
                    ? [PS5Console(id: manualIP, name: "PS5 (manual IP)", host: manualIP,
                                  isPS5: true, state: 1, requestPort: 9302)]
                    : await sharedChiakiBridge.discover()
                guard let console = consoles.first(where: { $0.isPS5 }) ?? consoles.first else {
                    await MainActor.run {
                        fail("NO PS5 FOUND", "No answer in 8s. Check iPhone Settings › Privacy › Local Network is ON for this app, same WiFi as PS5, Remote Play on — or type the PS5 IP below and PAIR again.")
                    }
                    return
                }
                let accountID = await MainActor.run { parsedPSNID() }
                if console.isPS5 && accountID == nil {
                    // Auto-run in-app PSN sign-in, then retry pairing.
                    await MainActor.run { busy = false }
                    await psnLogin()
                    if await MainActor.run(body: { parsedPSNID() }) != nil {
                        await MainActor.run { confirm() }
                    }
                    return
                }
                await MainActor.run { status = "Pairing with \(console.name)…" }
                do {
                    try await sharedChiakiBridge.pair(console: console, pin: pin,
                                                      psnAccountID: accountID)
                    if let accountID { PairedHostStore.savePSNAccountID(accountID) }
                    await MainActor.run {
                        store.s.paired = true; busy = false
                        status = "PAIRED ✓ \(console.name) — you can host now."
                        MenuSounds.shared.play(.popupYes)
                    }
                    try? await Task.sleep(nanoseconds: 1_600_000_000)
                    await MainActor.run { dismiss() }
                } catch ChiakiError.notLinked {
                    await MainActor.run {
                        fail("NOT IN THIS BUILD", "This IPA has no Chiaki engine linked. Install the Chiaki build to pair.")
                    }
                } catch ChiakiError.needsPSNAccountID {
                    await MainActor.run {
                        fail("PSN ACCOUNT ID NEEDED", "Tap SIGN IN TO PSN above, then PAIR again.")
                    }
                } catch {
                    await MainActor.run {
                        fail("PAIRING FAILED", "The PS5 rejected the code or it expired. Get a fresh Link Device code and try again.")
                    }
                }
            }
        case .joinCode:
            guard let canonical = JoinCode.canonicalize(code) else {
                status = code.uppercased().hasPrefix("SQRT")
                    ? "BAD CODE — old codes look like SQRT-XXXXXX (6 characters after SQRT-). Check it and paste again."
                    : "CODE TOO SHORT — enter the host's full 8-digit join code (1234-5678)."
                MenuSounds.shared.play(.backCancel)
                codeFocused = true; return
            }
            MenuSounds.shared.play(.popupYes)
            // Guest code is separate from your own host code — joining
            // must not overwrite the code you host with. Stored
            // canonical (digits only / legacy uppercase).
            UserDefaults.standard.set(canonical, forKey: "guestJoinCode")
            RelayService.shared.join(code: canonical)
            dismiss()
        case .displayName:
            MenuSounds.shared.play(.popupYes)
            let name = nameText.trimmingCharacters(in: .whitespaces)
            store.s.displayName = name.isEmpty ? nil : name
            dismiss()
        case .discordStream:
            let raw = discordText.trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.isEmpty {
                store.s.discordStreamURL = nil
                RelayService.shared.broadcastHostState()
                MenuSounds.shared.play(.popupYes)
                dismiss()
            } else if let valid = DiscordWatchURL.normalizedString(raw) {
                // Never share a link containing the join code.
                if !store.s.joinCode.isEmpty,
                   valid.contains(store.s.joinCode)
                    || valid.contains(JoinCode.display(store.s.joinCode)) {
                    fail("BAD LINK", "That link contains your join code. Use the voice channel link only.")
                    return
                }
                store.s.discordStreamURL = valid
                RelayService.shared.broadcastHostState()
                MenuSounds.shared.play(.popupYes)
                dismiss()
            } else {
                fail("BAD LINK", "Use https://discord.com/channels/…/… or https://discord.gg/… only.")
                discordFocused = true
            }
        case .sessionTimer:
            guard let minutes = TurnTimer.parseMinutes(timerText) else {
                fail("BAD TIMER", timerText.isEmpty
                     ? "Type the minutes first — 1 to 1440 (24 hours). There's no off; pick a big number for a long turn."
                     : "\(timerText) isn't valid — minutes must be 1 to 1440 (24 hours). There's no off; pick a big number for a long turn.")
                timerFocused = true; return
            }
            MenuSounds.shared.play(.popupYes)
            // Persisted in settings; ContentView applies it to the
            // active turn immediately (guest countdown updates).
            store.s.sessionTimerMinutes = minutes
            dismiss()
        default:
            MenuSounds.shared.play(.popupYes)
            dismiss()
        }
    }
    private func cancel() {
        MenuSounds.shared.play(.backCancel)
        dismiss()
    }

    /// Controller: Cross confirms (PAIR/JOIN/APPROVE/OK), Circle
    /// cancels/denies, Left deletes a code digit. Refreshed every
    /// render so it captures current code/busy state; takes priority
    /// over the menu handler while this popup is open.
    private func syncNavHandler() {
        MenuControllerNav.shared.popupHandler = { intent in
            guard !showPSNWeb else { return }
            switch intent {
            case .cross: confirm()
            case .circle:
                if kind == .sessionEnded || kind == .timesUp { confirm() }
                else { cancel() }
            case .left:
                if (kind == .pairing || kind == .joinCode) && !code.isEmpty {
                    code.removeLast(); MenuSounds.shared.play(.adjust)
                } else if kind == .sessionTimer && !timerText.isEmpty {
                    timerText.removeLast(); MenuSounds.shared.play(.adjust)
                }
            default: break
            }
        }
    }
}
