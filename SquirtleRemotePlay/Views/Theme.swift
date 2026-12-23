import SwiftUI

// GTA VI settings style, 1:1 with the approved previews (2340x1316).
enum Theme {
    static let lavender = Color(red: 0.82, green: 0.76, blue: 0.92)
    static let muted = Color(red: 0.72, green: 0.66, blue: 0.84)
    static let pink = Color(red: 1.0, green: 0.53, blue: 0.71)
    static let tabFill = Color.white.opacity(0.28)      // translucent light-mauve, never clear
    static let divider = Color.white.opacity(0.35)
    static let darkText = Color(red: 0.16, green: 0.10, blue: 0.24)
    static func font(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .condensed)
    }
}

struct Backdrop: View {
    var body: some View {
        GeometryReader { g in
            if let url = Bundle.main.url(forResource: "backdrop", withExtension: "jpg"),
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
    var slant: CGFloat = 10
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
    var body: some View {
        Text(label).font(Theme.font(15, .bold)).foregroundStyle(.black)
            .frame(width: 38, height: 26)
            .background(UnevenRoundedRectangle(topLeadingRadius: 2, bottomLeadingRadius: 12,
                                               bottomTrailingRadius: 12, topTrailingRadius: 2)
                .fill(Color.white.opacity(0.9)))
            .overlay(UnevenRoundedRectangle(topLeadingRadius: 2, bottomLeadingRadius: 12,
                                            bottomTrailingRadius: 12, topTrailingRadius: 2)
                .stroke(Color.black, lineWidth: 1.5))
    }
}

/// PlayStation prompt disc. Circle is a clear ring, never black-filled.
struct PromptDisc: View {
    let symbol: String // ✕ ○ △ □
    var body: some View {
        ZStack {
            Circle().stroke(Color.white, lineWidth: 1.6).frame(width: 22, height: 22)
            Text(symbol).font(.system(size: symbol == "○" ? 13 : 12, weight: .bold))
                .foregroundStyle(.white)
        }.frame(width: 24, height: 24)
    }
}

struct FooterPrompt: View {
    let label: String; let symbol: String; var action: () -> Void = {}
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(label).font(Theme.font(15)).foregroundStyle(.white)
                PromptDisc(symbol: symbol)
            }
        }.buttonStyle(.plain)
    }
}

/// Thin-outline toggle (2px at preview scale), pink on / grey off.
struct GTAToggle: View {
    @Binding var isOn: Bool; var onChange: () -> Void = {}
    var body: some View {
        Button { isOn.toggle(); onChange() } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule().fill(isOn ? Theme.pink : Color.white.opacity(0.35))
                    .overlay(Capsule().stroke(Color.black.opacity(0.55), lineWidth: 1))
                Circle().fill(Color.white)
                    .overlay(Circle().stroke(Color.black.opacity(0.55), lineWidth: 1))
                    .frame(width: 16, height: 16).padding(2)
            }.frame(width: 42, height: 20)
        }.buttonStyle(.plain)
    }
}

/// Flat rectangular slider, dark outline, square ends, outlined tick. Never a pill.
struct GTASlider: View {
    @Binding var value: Double; var range: ClosedRange<Double> = 0...10; var onChange: () -> Void = {}
    var body: some View {
        GeometryReader { g in
            let frac = CGFloat((value - range.lowerBound) / (range.upperBound - range.lowerBound))
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.white.opacity(0.35))
                Rectangle().fill(Theme.pink).frame(width: g.size.width * frac)
                Rectangle().stroke(Color.black.opacity(0.6), lineWidth: 1)
                Rectangle().fill(Color.white).frame(width: 5, height: 14)
                    .overlay(Rectangle().stroke(Color.black.opacity(0.6), lineWidth: 1))
                    .offset(x: g.size.width * frac - 2.5)
            }.frame(height: 7)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                let f = min(max(v.location.x / g.size.width, 0), 1)
                value = (range.lowerBound + Double(f) * (range.upperBound - range.lowerBound)).rounded()
                onChange()
            })
        }.frame(width: 150, height: 14)
    }
}
