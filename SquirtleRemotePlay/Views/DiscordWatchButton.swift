import SwiftUI
import UIKit

/// Watch on Discord button for the queue/watch screens ONLY —
/// never on the active player's screen, so gameplay is never
/// blocked. Opens the host's Discord voice channel/stream in the
/// Discord app (deep link first, https universal link fallback =
/// app if installed, Safari otherwise). Leaving for Discord does
/// not leave the queue; RelayService.resyncGuest() refreshes
/// position on return. No URL = honest disabled state.
struct DiscordWatchButton: View {
    let url: URL?
    let s: S

    var body: some View {
        if let url {
            Button {
                MenuSounds.shared.play(.select)
                Self.open(url)
            } label: {
                HStack(spacing: s.w(10)) {
                    Image(systemName: "play.rectangle.fill")
                        .font(.system(size: s.h(17), weight: .bold))
                    Text("WATCH ON DISCORD").font(s.hf(19)).noWrap()
                }
                .foregroundStyle(.white)
                .padding(.horizontal, s.w(20)).frame(height: s.h(40))
                .background(Capsule().fill(Color(red: 0.35, green: 0.40, blue: 0.95)))
                .overlay(Capsule().stroke(Color.white.opacity(0.85), lineWidth: 1.5))
            }.buttonStyle(.plain)
        } else {
            HStack(spacing: s.w(10)) {
                Image(systemName: "play.rectangle")
                    .font(.system(size: s.h(16), weight: .bold))
                Text("HOST HASN'T SET DISCORD STREAM").font(s.hf(16)).noWrap()
            }
            .foregroundStyle(Theme.muted)
            .padding(.horizontal, s.w(18)).frame(height: s.h(40))
            .background(Capsule().fill(Color.black.opacity(0.55)))
            .overlay(Capsule().stroke(Color.white.opacity(0.35), lineWidth: 1))
        }
    }

    static func open(_ url: URL) {
        guard let valid = DiscordWatchURL.validated(url.absoluteString) else { return }
        if let deep = DiscordWatchURL.appDeepLink(for: valid) {
            UIApplication.shared.open(deep, options: [:]) { ok in
                if !ok { UIApplication.shared.open(valid) }
            }
        } else {
            UIApplication.shared.open(valid)
        }
    }
}

/// Queue snapshot line shared by queue screens: position, who is
/// playing, and the waiting names in order (max 10).
struct QueueSnapshotText: View {
    let position: Int?
    let activeName: String?
    let waitingNames: [String]
    var awayFlags: [Bool] = []
    let s: S

    var body: some View {
        VStack(alignment: .leading, spacing: s.h(3)) {
            HStack(spacing: s.w(14)) {
                Text(position.map { "QUEUE #\($0) OF \(RelayQueue.maxWaiting)" }
                     ?? "IN QUEUE")
                    .font(s.hf(20)).foregroundStyle(.white).noWrap()
                if let activeName, !activeName.isEmpty {
                    Text("Playing: \(activeName)").font(s.f(16, .semibold))
                        .foregroundStyle(Theme.pink).noWrap()
                }
            }
            if !waitingNames.isEmpty {
                Text(waitingNames.enumerated()
                        .map { i, name in
                            "#\(i + 1) \(name)\(i < awayFlags.count && awayFlags[i] ? " (away)" : "")"
                        }
                        .joined(separator: "  ·  "))
                    .font(s.f(15)).foregroundStyle(Theme.lavender)
                    .lineLimit(2)
            }
        }
    }
}
