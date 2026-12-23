import SwiftUI

/// GTA 6 control-scheme diagram, 1:1 with previews: settings shell
/// (SETTINGS + tabs, CONTROLS selected), CONTROL SCHEME type row
/// (1 / 3 < >), PREVIEW list with hollow double-ring radios (pink
/// selected center, unselected hollow), ON FOOT title with pink line,
/// action labels in side columns, only the selected type shown.
/// No text list taking up the editing screen.
struct ControlSchemeView: View {
    @EnvironmentObject var store: SettingsStore
    @Environment(\.dismiss) var dismiss
    @State private var preview = "On Foot"
    private let previews = ["On Foot", "Aiming", "Melee", "Land / Water Vehicles", "Aircraft", "Bicycle"]

    var body: some View {
        GeometryReader { g in
            let s = S(g)
            ZStack {
                Backdrop()
                VStack(alignment: .leading, spacing: 0) {
                    Text("SETTINGS").font(s.hf(27)).foregroundStyle(.white).noWrap()
                        .padding(.top, s.h(14))
                    tabBar(s).padding(.top, s.h(7))
                    HStack(alignment: .top, spacing: 0) {
                        leftColumn(s)
                        diagram(s)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, s.w(21) + s.safeLeading)
                footer(s)
            }
        }
        .onAppear {
            if PreviewSeed.screen == "scheme-xbox" { store.s.controlType = .xbox }
            if PreviewSeed.screen == "scheme-kbm" { store.s.controlType = .keyboardMouse }
        }
    }

    private func tabBar(_ s: S) -> some View {
        HStack(spacing: s.w(3)) {
            ShoulderChip(label: "L1", s: s)
            ForEach(Tab.allCases, id: \.self) { t in
                Text(t.rawValue).font(s.hf(15))
                    .foregroundStyle(t == .controls ? Theme.darkText : .white).noWrap()
                    .padding(.horizontal, s.w(11)).frame(height: s.h(18))
                    .background(Parallelogram(slant: s.w(6))
                        .fill(t == .controls ? Theme.selectedBar : Theme.tabFill))
                    .overlay(Parallelogram(slant: s.w(6))
                        .stroke(t == .controls ? Color.clear : Color.white.opacity(0.55), lineWidth: 1))
                    .onTapGesture { if t != .controls { dismiss() } }
            }
            ShoulderChip(label: "R1", s: s)
            Spacer()
        }
    }

    private func footer(_ s: S) -> some View {
        VStack {
            Spacer()
            HStack(alignment: .bottom) {
                Text("\((previews.firstIndex(of: preview) ?? 0) + 1) / \(previews.count)").font(s.f(16)).foregroundStyle(Theme.lavender).noWrap()
                Spacer()
                HStack(spacing: s.w(28)) {
                    FooterPrompt(label: "RESTORE ALL", symbol: "△", s: s) {
                        store.s.controlType = .playStation; preview = "On Foot"
                        store.resetLayout(); MenuSounds.shared.play(.select)
                    }
                    FooterPrompt(label: "RESTORE DEFAULT", symbol: "□", s: s) {
                        preview = "On Foot"; MenuSounds.shared.play(.select)
                    }
                    FooterPrompt(label: "BACK", symbol: "○", s: s) {
                        MenuSounds.shared.play(.backCancel); dismiss()
                    }
                }
            }
            .padding(.leading, s.w(21) + s.safeLeading)
            .padding(.trailing, s.w(21) + s.safeLeading).padding(.bottom, s.h(14))
        }
    }

    private func leftColumn(_ s: S) -> some View {
        let typeIndex = (ControlType.allCases.firstIndex(of: store.s.controlType) ?? 0) + 1
        return HStack(alignment: .top, spacing: s.w(14)) {
            VStack(alignment: .leading, spacing: 0) {
                Text("CONTROL SCHEME").font(s.hf(24)).foregroundStyle(.white).noWrap()
                    .padding(.top, s.h(44)).padding(.bottom, s.h(8))
                HStack {
                    Text(store.s.controlType.rawValue).font(s.hf(20))
                        .foregroundStyle(Theme.darkText).noWrap()
                    Spacer()
                    Text("\(typeIndex) / 3  < >").font(s.hf(20, .medium))
                        .foregroundStyle(Theme.darkText).noWrap()
                }
                .padding(.horizontal, s.w(14)).frame(height: s.h(36))
                .background(Theme.selectedBar)
                .contentShape(Rectangle())
                .onTapGesture { cycleType() }
                Text("PREVIEW").font(s.hf(22)).foregroundStyle(.white).noWrap()
                    .padding(.top, s.h(30)).padding(.bottom, s.h(8))
                ForEach(previews, id: \.self) { p in
                    HStack {
                        Text(p).font(s.f(19, p == preview ? .semibold : .regular))
                            .foregroundStyle(p == preview ? Theme.darkText : Theme.lavender).noWrap()
                        Spacer()
                        radio(selected: p == preview, s: s)
                    }
                    .padding(.horizontal, s.w(14)).frame(height: s.h(42))
                    .background(p == preview ? Theme.selectedBar : Color.clear)
                    .overlay(alignment: .bottom) {
                        if p != preview { Rectangle().fill(Theme.divider).frame(height: 1) }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { preview = p; MenuSounds.shared.play(.moveDown) }
                }
            }.frame(width: s.w(360))
            ZStack(alignment: .top) {
                Rectangle().fill(Color.white.opacity(0.35)).frame(width: max(1, s.w(2)))
                Rectangle().fill(Color.white).frame(width: max(1.5, s.w(3)), height: s.h(210))
            }.frame(height: s.h(410)).padding(.top, s.h(44))
        }
    }
    private func cycleType() {
        let all = ControlType.allCases
        let i = all.firstIndex(of: store.s.controlType) ?? 0
        store.s.controlType = all[(i + 1) % all.count]
        MenuSounds.shared.play(.adjust)
    }
    private func radio(selected: Bool, s: S) -> some View {
        ZStack {
            Circle().stroke(selected ? Theme.darkText.opacity(0.5) : Theme.muted, lineWidth: 1.5)
                .frame(width: s.h(19), height: s.h(19))
            Circle().stroke(Color.black.opacity(0.6), lineWidth: 1)
                .frame(width: s.h(14), height: s.h(14))
            if selected { Circle().fill(Theme.pink).frame(width: s.h(10), height: s.h(10)) }
        }
    }

    private var leftLabels: [(String, String)] {
        switch store.s.controlType {
        case .playStation:
            return [("MAP", "▭"), ("WEAPON", "L1"), ("AIM", "L2"),
                    ("PHONE", "D-PAD ↑"), ("SPRINT", "L3"), ("MOVE", "L")]
        case .xbox:
            return [("MAP", "VIEW"), ("WEAPON", "LB"), ("AIM", "LT"),
                    ("PHONE", "D-PAD ↑"), ("SPRINT", "LS"), ("MOVE", "L")]
        case .keyboardMouse:
            return [("MOVE", "WASD"), ("SPRINT", "SHIFT"), ("DOUBLE-W", "W x2"),
                    ("CROUCH", "CTRL"), ("PHONE", "↑"), ("PAUSE / MAP", "ESC")]
        }
    }
    private var rightLabels: [(String, String)] {
        switch store.s.controlType {
        case .playStation:
            return [("PAUSE", "≡"), ("COVER", "R1"), ("SHOOT", "R2"),
                    ("ENTER / EXIT", "△"), ("CROUCH", "○"), ("JUMP / CLIMB", "✕"),
                    ("RELOAD", "□"), ("LOOK", "R")]
        case .xbox:
            return [("PAUSE", "≡"), ("COVER", "RB"), ("SHOOT", "RT"),
                    ("ENTER / EXIT", "Y"), ("CROUCH", "B"), ("JUMP / CLIMB", "A"),
                    ("RELOAD", "X"), ("LOOK", "R")]
        case .keyboardMouse:
            return [("LOOK", "IJKL"), ("JUMP", "SPACE"), ("RELOAD", "R"),
                    ("COVER", "Q"), ("AIM", "Z"), ("SHOOT", "C"), ("MOUSE", "OPT-IN")]
        }
    }

    private func diagram(_ s: S) -> some View {
        VStack(spacing: 0) {
            Text(preview.uppercased()).font(s.hf(24)).foregroundStyle(.white).noWrap()
                .padding(.top, s.h(30))
            Rectangle().fill(Theme.pink).frame(width: max(1.5, s.w(2)), height: s.h(54))
                .padding(.top, s.h(8))
            HStack(alignment: .top, spacing: s.w(18)) {
                labelColumn(leftLabels, alignRight: true, s: s)
                    .frame(width: s.w(150), alignment: .trailing)
                deviceGlyph(s)
                labelColumn(rightLabels, alignRight: false, s: s)
                    .frame(width: s.w(170), alignment: .leading)
            }.padding(.top, s.h(6))
            if store.s.controlType == .keyboardMouse {
                Text("CLICK = R2 · RIGHT-CLICK = L2").font(s.hf(16))
                    .foregroundStyle(.white).noWrap().padding(.top, s.h(8))
            }
        }
        .frame(maxWidth: .infinity)
    }
    private func labelColumn(_ items: [(String, String)], alignRight: Bool, s: S) -> some View {
        VStack(alignment: alignRight ? .trailing : .leading, spacing: s.h(22)) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(spacing: s.w(12)) {
                    if alignRight {
                        Text(item.0).font(s.f(18)).foregroundStyle(.white).noWrap()
                        chip(item.1, s)
                    } else {
                        chip(item.1, s)
                        Text(item.0).font(s.f(18)).foregroundStyle(.white).noWrap()
                    }
                }
            }
        }.padding(.top, s.h(18))
    }
    private func chip(_ t: String, _ s: S) -> some View {
        Text(t).font(s.hf(14)).foregroundStyle(Theme.darkText).noWrap()
            .padding(.horizontal, s.w(7)).frame(minWidth: s.h(24), minHeight: s.h(24))
            .background(RoundedRectangle(cornerRadius: s.h(6)).fill(Color.white))
            .overlay(RoundedRectangle(cornerRadius: s.h(6)).stroke(Color.black.opacity(0.6), lineWidth: 1))
    }

    @ViewBuilder private func deviceGlyph(_ s: S) -> some View {
        switch store.s.controlType {
        case .playStation, .xbox:
            // Real DualSense / Xbox controller extracted from the approved
            // mocks — correct sticks, D-pad, face buttons, logos.
            let name = store.s.controlType == .playStation ? "dualsense" : "xbox-controller"
            if let url = Bundle.main.url(forResource: name, withExtension: "png"),
               let img = UIImage(contentsOfFile: url.path) {
                Image(uiImage: img).resizable().scaledToFit()
                    .frame(width: s.w(380), height: s.h(280))
            } else {
                Image(systemName: "gamecontroller.fill")
                    .font(.system(size: s.h(230))).foregroundStyle(.white)
                    .frame(width: s.w(380), height: s.h(280))
            }
        case .keyboardMouse:
            HStack(alignment: .top, spacing: s.w(20)) {
                keyboard(s)
                mouse(s)
            }.frame(width: s.w(430), height: s.h(280), alignment: .top)
        }
    }

    /// Accurate QWERTY: number row, QWERTYUIOP, ASDFGHJKL, ZXCVBNM —
    /// every letter in its real row/place, wide TAB/CAPS/SHIFT/ENTER,
    /// spacebar + arrow cluster. WASD + IJKL + ↑ highlighted (bindings).
    private func keyboard(_ s: S) -> some View {
        let rows: [[(String, Bool, CGFloat)]] = [
            [("`", false, 1), ("1", false, 1), ("2", false, 1), ("3", false, 1),
             ("4", false, 1), ("5", false, 1), ("6", false, 1), ("7", false, 1),
             ("8", false, 1), ("9", false, 1), ("0", false, 1), ("-", false, 1),
             ("=", false, 1), ("⌫", false, 1.6)],
            [("TAB", false, 1.5), ("Q", false, 1), ("W", true, 1), ("E", false, 1),
             ("R", false, 1), ("T", false, 1), ("Y", false, 1), ("U", false, 1),
             ("I", true, 1), ("O", false, 1), ("P", false, 1), ("[", false, 1),
             ("]", false, 1), ("\\", false, 1.5)],
            [("CAPS", false, 1.8), ("A", true, 1), ("S", true, 1), ("D", true, 1),
             ("F", false, 1), ("G", false, 1), ("H", false, 1), ("J", true, 1),
             ("K", true, 1), ("L", true, 1), (";", false, 1), ("'", false, 1),
             ("⏎", false, 2.2)],
            [("SHIFT", false, 2.3), ("Z", false, 1), ("X", false, 1), ("C", false, 1),
             ("V", false, 1), ("B", false, 1), ("N", false, 1), ("M", false, 1),
             (",", false, 1), (".", false, 1), ("/", false, 1), ("↑", true, 1),
             ("SHIFT", false, 1.7)],
            [("CTRL", false, 1.5), ("ALT", false, 1.25), ("SPACE", false, 5.5),
             ("ALT", false, 1.25), ("←", false, 1), ("↓", false, 1), ("→", false, 1)],
        ]
        return VStack(spacing: s.h(4)) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: s.w(3)) {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, key in
                        Text(key.0).font(s.hf(11))
                            .foregroundStyle(key.1 ? Theme.darkText : .white).noWrap()
                            .frame(width: s.w(21.5 * key.2), height: s.h(30))
                            .background(RoundedRectangle(cornerRadius: s.h(5))
                                .fill(key.1 ? Theme.pink : Color(red: 0.13, green: 0.10, blue: 0.20)))
                    }
                }
            }
        }
        .padding(s.h(8))
        .background(RoundedRectangle(cornerRadius: s.h(12)).fill(Color.white.opacity(0.92)))
    }
    private func mouse(_ s: S) -> some View {
        // Real mouse: left/right click split, pink scroll wheel between.
        ZStack(alignment: .top) {
            Capsule().fill(Color.white.opacity(0.95))
                .overlay(Capsule().stroke(Color.black.opacity(0.5), lineWidth: 1.5))
            Rectangle().fill(Color.black.opacity(0.55))
                .frame(width: max(1, s.w(1.5)), height: s.h(64))
            Rectangle().fill(Color.black.opacity(0.35))
                .frame(width: s.w(64), height: max(1, s.h(1.5)))
                .offset(y: s.h(64))
            Capsule().fill(Theme.pink).frame(width: s.w(11), height: s.h(34))
                .overlay(Capsule().stroke(Color.black.opacity(0.5), lineWidth: 1))
                .padding(.top, s.h(14))
        }.frame(width: s.w(66), height: s.h(180))
    }
}
