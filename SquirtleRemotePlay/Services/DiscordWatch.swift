import Foundation

/// Watch on Discord: queued guests watch the host's Discord Go Live
/// (clean stream view) while they wait. Discord has no embeddable
/// Go Live feed, so the queue screen opens the host's voice
/// channel / invite link in the Discord app instead. Pure logic,
/// Linux-tested (Tests/discord_watch_harness.swift).
enum DiscordWatchURL {
    /// Validate + normalize a host-provided Discord watch link.
    /// Only https discord.com / www.discord.com / discord.gg, only
    /// channel or invite paths, no credentials, no custom port.
    /// Query + fragment are stripped so a join code (or anything
    /// else) can never ride along in the shared URL.
    static func validated(_ raw: String?) -> URL? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 300,
              var c = URLComponents(string: trimmed),
              c.scheme?.lowercased() == "https",
              c.user == nil, c.password == nil,
              c.port == nil || c.port == 443,
              let host = c.host?.lowercased() else { return nil }
        let parts = c.path.split(separator: "/").map(String.init)
        switch host {
        case "discord.gg":
            // Invite fallback: discord.gg/<code>
            guard parts.count == 1, isInviteCode(parts[0]) else { return nil }
        case "discord.com", "www.discord.com":
            if parts.count == 2, parts[0] == "invite" {
                guard isInviteCode(parts[1]) else { return nil }
            } else if parts.count >= 3, parts[0] == "channels" {
                // Voice/text channel link (preferred):
                // discord.com/channels/<guild>/<channel>[/<message>]
                guard parts.count <= 4,
                      parts.dropFirst().allSatisfy(isSnowflake) else { return nil }
            } else { return nil }
        default:
            return nil
        }
        c.scheme = "https"
        c.host = host
        c.query = nil
        c.fragment = nil
        return c.url
    }

    static func normalizedString(_ raw: String?) -> String? {
        validated(raw)?.absoluteString
    }

    /// Discord app deep link for a validated URL. Opening this
    /// first lands in the app; if it fails (app not installed),
    /// the caller falls back to the https universal link, which
    /// opens the app when present and Safari otherwise.
    static func appDeepLink(for url: URL) -> URL? {
        guard validated(url.absoluteString) != nil,
              var c = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }
        c.scheme = "discord"
        return c.url
    }

    private static func isInviteCode(_ s: String) -> Bool {
        (2...32).contains(s.count) && s.allSatisfy {
            $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_"
        }
    }

    private static func isSnowflake(_ s: String) -> Bool {
        s == "@me" || ((5...25).contains(s.count) && s.allSatisfy(\.isNumber))
    }
}
