import Foundation

/// Persistent queue spot (guest): saved on queue/active so leaving
/// or closing the app doesn't lose your place. Reclaim is keyed by
/// the stable guest device UUID on the host; this record only
/// remembers which host/code to rejoin. Never stores the join
/// code anywhere public — UserDefaults on this device only.
struct GuestQueueSpot: Codable, Equatable {
    var code: String
    var hostName: String
    var displayName: String
    var position: Int          // 0 = was active, 1...10 waiting
    var savedAt: Date = Date()

    /// Spots older than 2 hours are stale (host long gone).
    var isFresh: Bool { Date().timeIntervalSince(savedAt) < 2 * 3600 }
}

/// Host stream quality presets, labels shared with the dashboard.
/// Applying one sets the real Quality + Codec rows; the guest
/// stream follows the host because the host forwards its stream.
enum StreamQualityPreset: String, CaseIterable {
    case playerPriority = "Player Priority"
    case balanced = "Balanced"
    case discordQuality = "Discord Quality"

    var quality: String {
        switch self {
        case .playerPriority: return "1080p60"
        case .balanced: return "1080p30"
        case .discordQuality: return "720p30"
        }
    }
    var codec: String { "H.265" }
    var summary: String {
        switch self {
        case .playerPriority: return "1080p60 · player gets everything"
        case .balanced: return "1080p30 · smoother for queue + Discord"
        case .discordQuality: return "720p30 · lightest, best Discord Go Live"
        }
    }
}

/// Turn timer math (guest countdown + last-minute warning).
enum TurnTimer {
    static func remaining(endsAt: Double?, now: Double) -> Int? {
        guard let endsAt else { return nil }
        return max(0, Int(endsAt - now))
    }
    static func isLastMinute(endsAt: Double?, now: Double) -> Bool {
        guard let r = remaining(endsAt: endsAt, now: now) else { return false }
        return r > 0 && r <= 60
    }
    static func text(endsAt: Double?, now: Double) -> String? {
        guard let r = remaining(endsAt: endsAt, now: now) else { return nil }
        return String(format: "%d:%02d left", r / 60, r % 60)
    }
}
