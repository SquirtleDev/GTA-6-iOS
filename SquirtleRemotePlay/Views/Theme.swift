import SwiftUI

// GTA VI settings style, 1:1 with the approved previews.
// Previews are a 1170x658 design canvas (2340x1316 @2x). Every size below
// is in design units; `S` scales x by width/1170 and y/fonts by
// height/658, so proportions match the previews on any landscape phone
// and tab/row labels can never wrap or clip (the old fixed-pt layout
// rendered ~2x too big: CONTROLLER/CONTROLS wrapped, MENU SOUND clipped).
struct S {
    let x: CGFloat
    let y: CGFloat
    /// Dynamic Island / notch inset: content scales to the safe width
    /// and shifts right by this, so left labels are never covered.
    let safeLeading: CGFloat
    init(_ size: CGSize, safeLeading: CGFloat = 0) {
        x = size.width / 1170
        y = size.height / 658
        self.safeLeading = safeLeading
    }
    init(_ g: GeometryProxy) {
        self.init(CGSize(width: g.size.width - g.safeAreaInsets.leading
                             - g.safeAreaInsets.trailing,
                         height: g.size.height),
                  safeLeading: g.safeAreaInsets.leading)
    }
    func w(_ d: CGFloat) -> CGFloat { d * x }
    func h(_ d: CGFloat) -> CGFloat { d * y }
    /// Body/row/description text: preview is normal-width SF, regular.
    func f(_ d: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        Theme.font(d * y, weight)
    }
    /// Headings/tabs/footer prompts only: condensed semibold (never bold).
    func hf(_ d: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        Theme.headFont(d * y, weight)
    }
}

enum Theme {
    static let lavender = Color(red: 0.82, green: 0.76, blue: 0.92)
    static let muted = Color(red: 0.72, green: 0.66, blue: 0.84)
    static let pink = Color(red: 1.0, green: 0.53, blue: 0.71)
    static let selectedBar = Color(red: 0.96, green: 0.93, blue: 0.98) // preview lavender-white, not pure white
    static let tabFill = Color.white.opacity(0.28)      // translucent light-mauve, never clear
    static let divider = Color.white.opacity(0.35)
    static let darkText = Color(red: 0.16, green: 0.10, blue: 0.24)
    static func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }
    static func headFont(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight).width(.condensed)
    }
}

extension View {
    /// One line, never wraps, never truncates — preview labels are exact.
    func noWrap() -> some View {
        lineLimit(1).fixedSize(horizontal: true, vertical: false)
    }
}

struct Backdrop: View {
    var resource = "backdrop"
    var body: some View {
        GeometryReader { g in
            if let url = Bundle.main.url(forResource: resource, withExtension: "jpg"),
               let img = UIImage(contentsOfFile: url.path) {
                Image(uiImage: img).resizable().scaledToFill()
                    .frame(width: g.size.width, height: g.size.height).clipped()
            } else {
                LinearGradient(colors: [Color(red: 0.35, green: 0.22, blue: 0.48),
                                        Color(red: 0.55, green: 0.36, blue: 0.62)],
                               startPoint: .top, endPoint: .bottom)
            }
        }.ignoresSafeArea()
    }
}

/// Slanted tab like the references.
struct Parallelogram: Shape {
    var slant: CGFloat = 6
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX + slant, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - slant, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        p.closeSubpath(); return p
    }
}

/// L1 / R1 chip: flat top, vertical sides, U-rounded bottom, black outline.
struct ShoulderChip: View {
    let label: String
    var s: S
    var body: some View {
        Text(label).font(s.hf(13)).foregroundStyle(.black).noWrap()
            .frame(width: s.h(24), height: s.h(18))
            .background(UnevenRoundedRectangle(topLeadingRadius: s.h(2), bottomLeadingRadius: s.h(7),
                                               bottomTrailingRadius: s.h(7), topTrailingRadius: s.h(2))
                .fill(Color.white.opacity(0.95)))
            .overlay(UnevenRoundedRectangle(topLeadingRadius: s.h(2), bottomLeadingRadius: s.h(7),
                                            bottomTrailingRadius: s.h(7), topTrailingRadius: s.h(2))
                .stroke(Color.black, lineWidth: max(1, s.h(1.2))))
    }
}

/// PlayStation prompt disc: white disc, dark symbol (preview footer style).
/// Circle is a clear ring inside the disc, never black-filled.
struct PromptDisc: View {
    let symbol: String // ✕ ○ △ □
    var s: S
    var body: some View {
        ZStack {
            Circle().fill(Color.white)
            if symbol == "○" {
                Circle().stroke(Theme.darkText, lineWidth: max(1.2, s.h(2)))
                    .frame(width: s.h(9), height: s.h(9))
            } else {
                Text(symbol).font(.system(size: s.h(11), weight: .bold))
                    .foregroundStyle(Theme.darkText)
            }
        }.frame(width: s.h(18), height: s.h(18))
    }
}

struct FooterPrompt: View {
    let label: String; let symbol: String; var s: S; var action: () -> Void = {}
    var body: some View {
        Button(action: action) {
            HStack(spacing: s.w(7)) {
                Text(label).font(s.hf(16)).foregroundStyle(.white).noWrap()
                PromptDisc(symbol: symbol, s: s)
            }
        }.buttonStyle(.plain)
    }
}

/// Thin-outline toggle, pink on / grey off (preview: 35x18 design).
struct GTAToggle: View {
    @Binding var isOn: Bool; var s: S; var onChange: () -> Void = {}
    var body: some View {
        Button { isOn.toggle(); onChange() } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule().fill(isOn ? Theme.pink : Color.white.opacity(0.35))
                    .overlay(Capsule().stroke(Color.black.opacity(0.55), lineWidth: 1))
                Circle().fill(Color.white)
                    .overlay(Circle().stroke(Color.black.opacity(0.55), lineWidth: 1))
                    .frame(width: s.h(16), height: s.h(16)).padding(s.h(2))
            }.frame(width: s.h(38), height: s.h(20))
        }.buttonStyle(.plain)
    }
}

/// Flat rectangular slider, dark outline, square ends, outlined tick. Never a pill.
/// Preview width 110 design, bar height 5, tick 4x12.
struct GTASlider: View {
    @Binding var value: Double; var s: S
    var range: ClosedRange<Double> = 0...10; var width: CGFloat = 110
    var onChange: () -> Void = {}
    var body: some View {
        GeometryReader { g in
            let frac = CGFloat((value - range.lowerBound) / (range.upperBound - range.lowerBound))
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.white.opacity(0.35))
                Rectangle().fill(Theme.pink).frame(width: g.size.width * frac)
                Rectangle().stroke(Color.black.opacity(0.6), lineWidth: 1)
                Rectangle().fill(Color.white).frame(width: max(2, s.w(3)), height: s.h(10))
                    .overlay(Rectangle().stroke(Color.black.opacity(0.6), lineWidth: 1))
                    .offset(x: g.size.width * frac - s.w(2))
            }.frame(height: s.h(3.5))
            .frame(maxHeight: .infinity, alignment: .center)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                let f = min(max(v.location.x / g.size.width, 0), 1)
                value = (range.lowerBound + Double(f) * (range.upperBound - range.lowerBound)).rounded()
                onChange()
            })
        }.frame(width: s.w(width), height: s.h(18))
    }
}
