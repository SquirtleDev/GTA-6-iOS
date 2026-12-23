import SwiftUI

/// GTA 6 control-scheme diagram. Only the selected type is shown and its
/// buttons change accordingly. No text list taking up the editing screen.
/// Preview radios: double ring, hollow unselected, pink selected (1:1 ref).
struct ControlSchemeView: View {
    @EnvironmentObject var store: SettingsStore
    @Environment(\.dismiss) var dismiss
    @State private var preview = "On Foot"
    private let previews = ["On Foot", "Aiming", "Melee", "Land / Water", "Aircraft", "Bicycle"]

    var body: some View {
        ZStack {
            Backdrop()
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("CONTROL SCHEME").font(Theme.font(30, .bold)).foregroundStyle(.white)
                    Spacer()
                    FooterPrompt(label: "BACK", symbol: "○") {
                        MenuSounds.shared.play(.backCancel); dismiss()
                    }
                }
                HStack(alignment: .top, spacing: 30) {
                    leftColumn.frame(width: 250)
                    diagram.frame(maxWidth: .infinity)
                }
            }.padding(.horizontal, 36).padding(.vertical, 20)
        }
    }

    private var leftColumn: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("CONTROL TYPE").font(Theme.font(16, .bold)).foregroundStyle(Theme.muted)
            ForEach(ControlType.allCases, id: \.self) { t in
                Text(t.rawValue.uppercased())
                    .font(Theme.font(18, t == store.s.controlType ? .bold : .semibold))
                    .foregroundStyle(t == store.s.controlType ? Theme.pink : .white)
                    .onTapGesture { store.s.controlType = t; MenuSounds.shared.play(.adjust) }
            }
            Text("PREVIEW").font(Theme.font(16, .bold)).foregroundStyle(Theme.muted)
                .padding(.top, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(previews, id: \.self) { p in
                        HStack(spacing: 10) {
                            radio(selected: p == preview)
                            Text(p.uppercased()).font(Theme.font(17))
                                .foregroundStyle(p == preview ? .white : Theme.lavender)
                        }.onTapGesture { preview = p; MenuSounds.shared.play(.moveDown) }
                    }
                }
            }
        }
    }
    private func radio(selected: Bool) -> some View {
        ZStack {
            Circle().stroke(Theme.lavender, lineWidth: 1.5).frame(width: 19, height: 19)
            Circle().stroke(Color.black.opacity(0.6), lineWidth: 1).frame(width: 14, height: 14)
            if selected { Circle().fill(Theme.pink).frame(width: 10, height: 10) }
            // unselected center stays hollow — background shows through
        }
    }

    /// (action, button) pairs per type for GTA 6 On Foot. Other previews
    /// relabel the same diagram; the selected type only is ever shown.
    private var labels: [(String, String)] {
        switch store.s.controlType {
        case .playStation:
            return [("MAP", "TOUCHPAD"), ("WEAPON WHEEL", "L1"), ("AIM", "L2"),
                    ("PHONE", "D-PAD ↑"), ("SPRINT", "L3"), ("MOVE", "L STICK"),
                    ("PAUSE / MAP", "OPTIONS"), ("COVER", "R1"), ("SHOOT", "R2"),
                    ("ENTER / EXIT VEHICLE", "△"), ("CROUCH", "○"),
                    ("JUMP / CLIMB", "✕"), ("RELOAD", "□"), ("LOOK", "R STICK")]
        case .xbox:
            return [("MAP", "VIEW"), ("WEAPON WHEEL", "LB"), ("AIM", "LT"),
                    ("PHONE", "D-PAD ↑"), ("SPRINT", "LS"), ("MOVE", "L STICK"),
                    ("PAUSE / MAP", "MENU"), ("COVER", "RB"), ("SHOOT", "RT"),
                    ("ENTER / EXIT VEHICLE", "Y"), ("CROUCH", "B"),
                    ("JUMP / CLIMB", "A"), ("RELOAD", "X"), ("LOOK", "R STICK")]
        case .keyboardMouse:
            // GTA preset (dashboard v1.27): IJKL look primary, mouse opt-in.
            return [("MOVE", "WASD"), ("LOOK", "IJKL"), ("SPRINT", "SHIFT / DOUBLE-W"),
                    ("JUMP / HANDBRAKE", "SPACE"), ("CROUCH", "CTRL"), ("RELOAD", "R"),
                    ("COVER", "Q"), ("AIM", "Z"), ("SHOOT", "C"), ("PHONE", "↑"),
                    ("PAUSE / MAP", "ESC"), ("MOUSE LOOK (OPT-IN)", "MOUSE"),
                    ("SHOOT", "CLICK"), ("AIM", "RIGHT-CLICK")]
        }
    }

    private var diagram: some View {
        VStack(spacing: 6) {
            Text(preview.uppercased()).font(Theme.font(22, .bold)).foregroundStyle(.white)
            Rectangle().fill(Theme.pink).frame(width: 220, height: 3)
            HStack(alignment: .top, spacing: 24) {
                labelColumn(Array(labels.prefix(7)), alignRight: true)
                deviceGlyph
                labelColumn(Array(labels.suffix(7)), alignRight: false)
            }.padding(.top, 18)
        }
    }
    private func labelColumn(_ items: [(String, String)], alignRight: Bool) -> some View {
        VStack(alignment: alignRight ? .trailing : .leading, spacing: 16) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(spacing: 8) {
                    if alignRight { actionText(item) ; buttonChip(item.1) }
                    else { buttonChip(item.1); actionText(item) }
                }
            }
        }
    }
    private func actionText(_ item: (String, String)) -> some View {
        Text(item.0).font(Theme.font(16)).foregroundStyle(.white)
    }
    private func buttonChip(_ t: String) -> some View {
        Text(t).font(Theme.font(14, .bold)).foregroundStyle(.white)
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(Capsule().fill(Color.black.opacity(0.45)))
            .overlay(Capsule().stroke(Color.white.opacity(0.7), lineWidth: 1.2))
    }
    @ViewBuilder private var deviceGlyph: some View {
        switch store.s.controlType {
        case .playStation:
            Image(systemName: "gamecontroller.fill")
                .font(.system(size: 150)).foregroundStyle(.white.opacity(0.92))
                .frame(width: 300, height: 300)
        case .xbox:
            Image(systemName: "gamecontroller.fill")
                .font(.system(size: 150)).foregroundStyle(Color.black.opacity(0.85))
                .frame(width: 300, height: 300)
        case .keyboardMouse:
            VStack(spacing: 14) {
                Image(systemName: "keyboard").font(.system(size: 110))
                    .foregroundStyle(.white.opacity(0.92))
                Image(systemName: "computermouse.fill").font(.system(size: 64))
                    .foregroundStyle(.white.opacity(0.92))
            }.frame(width: 300, height: 300)
        }
    }
}
