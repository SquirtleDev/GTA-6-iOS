import SwiftUI

/// GTA VI-style notification: dark navy panel, thin pink top border,
/// small square icon left, bold condensed title, description below.
/// Sits middle-left, auto-dismisses. Errors play the error (back-cancel)
/// menu sound; success plays popup-yes.
struct GTAToast: Equatable {
    var title: String
    var subtitle: String? = nil
    var message: String
    var isError: Bool = true
}

struct GTAToastView: View {
    let toast: GTAToast
    let s: S
    var body: some View {
        HStack(alignment: .top, spacing: s.w(16)) {
            ZStack {
                Rectangle().fill(Color(red: 0.10, green: 0.08, blue: 0.22))
                if let url = Bundle.main.url(forResource: "ps-logo", withExtension: "png"),
                   let img = UIImage(contentsOfFile: url.path) {
                    Image(uiImage: img).resizable().scaledToFit()
                        .padding(s.h(8))
                } else {
                    Text(toast.isError ? "!" : "✓").font(s.hf(30)).foregroundStyle(.white)
                }
            }
            .frame(width: s.h(64), height: s.h(64))
            .overlay(Rectangle().stroke(Theme.pink, lineWidth: max(1.5, s.h(2))))
            VStack(alignment: .leading, spacing: s.h(4)) {
                Text(toast.title).font(s.hf(30)).foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                if let sub = toast.subtitle {
                    HStack(spacing: s.w(6)) {
                        Text("+").font(s.f(18, .semibold)).foregroundStyle(Theme.pink)
                        Text("♥").font(s.f(16)).foregroundStyle(Theme.pink)
                        Text(sub).font(s.f(18)).foregroundStyle(.white.opacity(0.9)).noWrap()
                    }
                }
                Text(toast.message).font(s.f(19)).foregroundStyle(.white.opacity(0.92))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, s.w(20)).padding(.vertical, s.h(16))
        .frame(width: s.w(560), alignment: .leading)
        .background(Color(red: 0.07, green: 0.08, blue: 0.20).opacity(0.97))
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.pink).frame(height: max(2, s.h(3)))
        }
        .shadow(color: .black.opacity(0.45), radius: s.h(12), y: s.h(4))
    }
}

/// Middle-left placement + auto-dismiss + sound, shared by screens.
struct ToastOverlay: View {
    @Binding var toast: GTAToast?
    let s: S
    var body: some View {
        VStack {
            Spacer()
            HStack {
                if let toast {
                    GTAToastView(toast: toast, s: s)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
                Spacer()
            }
            Spacer()
        }
        .padding(.leading, s.w(28) + s.safeLeading)
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.25), value: toast)
        .onChange(of: toast) { _, t in
            guard let t else { return }
            MenuSounds.shared.play(t.isError ? .backCancel : .popupYes)
            Task {
                try? await Task.sleep(nanoseconds: 4_500_000_000)
                if toast == t { toast = nil }
            }
        }
    }
}
