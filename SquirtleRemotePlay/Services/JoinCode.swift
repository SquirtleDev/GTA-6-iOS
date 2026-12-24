import Foundation

/// Numeric join codes (canonical spec, shared with the dashboard):
///
/// - New codes are exactly 8 digits, generated with a CSPRNG
///   (SystemRandomNumberGenerator is backed by arc4random on
///   Apple platforms), leading zeros preserved. Stored canonical:
///   digits only, e.g. "01234567".
/// - Display is grouped "0123-4567" everywhere a host code shows.
/// - Canonicalization strips spaces/dashes: "0123-4567",
///   "0123 4567" and "01234567" are the same code for protocol
///   topic/key derivation, storage and the QR payload.
/// - Legacy dashboard/Chromebook codes "SQRT-XXXXXX" (6 chars)
///   are still accepted for guest join during the transition,
///   case-insensitively, canonical form uppercase unchanged —
///   so the relay topic/keys match the old host exactly. Hosts
///   never generate them anymore; a saved legacy host code is
///   migrated to a fresh numeric code on load (SettingsStore).
///
/// Pure Foundation so Tests/join_code_harness.swift runs on Linux.
enum JoinCode {
    /// Preview/screenshot seed code (fake, never a real host code).
    static let previewSeed = "48291357"          // shows 4829-1357

    // MARK: Generation

    /// Fresh 8-digit code. Each digit is drawn independently from
    /// SystemRandomNumberGenerator (CSPRNG), so leading zeros are
    /// as likely as any other digit and are preserved.
    static func generate() -> String {
        var rng = SystemRandomNumberGenerator()
        return String((0..<8).map { _ in
            Character(String(UInt8.random(in: 0...9, using: &rng)))
        })
    }

    // MARK: Shape checks (canonical forms only)

    static func isNumeric(_ code: String) -> Bool {
        code.count == 8 && code.allSatisfy { $0.isASCII && $0.isNumber }
    }

    static func isLegacy(_ code: String) -> Bool {
        guard code.hasPrefix("SQRT-"), code.count == 11 else { return false }
        return code.dropFirst(5).allSatisfy {
            $0.isASCII && ($0.isNumber || ($0.isLetter && $0.isUppercase))
        }
    }

    // MARK: Canonicalization

    /// Any user-typed/pasted/scanned form -> canonical code, or nil
    /// if it is not a join code at all. Accepts grouped/spaced
    /// digits and legacy SQRT-XXXXXX in any case (dash optional
    /// once spaces/dashes are stripped, e.g. "sqrt abc234").
    static func canonicalize(_ raw: String) -> String? {
        let compact = raw.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        if compact.hasPrefix("SQRT") {
            let suffix = compact.dropFirst(4)
            guard suffix.count == 6,
                  suffix.allSatisfy({ $0.isASCII && ($0.isNumber || $0.isLetter) })
            else { return nil }
            return "SQRT-" + suffix
        }
        return isNumeric(compact) ? compact : nil
    }

    /// Grouped display form: "01234567" -> "0123-4567". Legacy
    /// codes display unchanged. Invalid input displays trimmed
    /// as-is (callers validate before showing a real code).
    static func display(_ raw: String) -> String {
        guard let code = canonicalize(raw) else {
            return raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard isNumeric(code) else { return code }
        return String(code.prefix(4)) + "-" + String(code.suffix(4))
    }

    /// Guest entry field sanitizer (number pad + paste): typing
    /// keeps at most 8 digits; pasting grouped/spaced digits, a
    /// legacy SQRT code, or a join deep link lands canonical.
    /// A partial legacy paste is kept (uppercased) so confirm can
    /// report it clearly instead of silently mangling it.
    static func sanitizedEntry(_ raw: String) -> String {
        if let code = canonicalize(raw) { return code }
        if let parsed = parseQRPayload(raw) { return parsed }
        let upper = raw.uppercased()
        if let r = upper.range(of: "SQRT") {
            let tail = upper[r.lowerBound...].filter {
                $0.isASCII && ($0.isNumber || $0.isLetter || $0 == "-")
            }
            return String(tail.prefix(11))
        }
        return String(raw.filter { $0.isASCII && $0.isNumber }.prefix(8))
    }

    // MARK: QR payload

    /// QR / deep-link payload. The code inside is always canonical
    /// digits (or canonical legacy during transition), never grouped.
    static func qrPayload(code: String) -> String {
        "squirtle-remoteplay://join?code=\(canonicalize(code) ?? code)"
    }

    /// Accepts our deep link, a bare/grouped 8-digit code, a legacy
    /// SQRT code, or any text carrying code=<code>. Returns the
    /// canonical code; nil = not a join QR.
    static func parseQRPayload(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let code = canonicalize(trimmed) { return code }
        guard let range = trimmed.range(of: "code=") else { return nil }
        let value = trimmed[range.upperBound...]
            .prefix { !$0.isWhitespace && $0 != "&" && $0 != "#" }
        let decoded = String(value).removingPercentEncoding ?? String(value)
        return canonicalize(decoded)
    }

    // MARK: Protocol derivation inputs
    //
    // The relay topic and both keys are SHA256 of these strings
    // (RelayService MQTTClient, MediaRelay MediaSession). They
    // must stay byte-identical across iOS/dashboard/Chromebook;
    // the harness asserts the 01234567 vectors against hashlib.

    static func relayTopicInput(_ canonical: String) -> String {
        "squirtle-relay-topic:\(canonical)"
    }
    static func relayKeyInput(_ canonical: String) -> String {
        "squirtle-relay-key:\(canonical)"
    }
    static func mediaKeyInput(_ canonical: String) -> String {
        "squirtle-media-key:\(canonical)"
    }
}

/// Guest-side join throttling: repeated failed manual joins
/// (no host answered / host declined) cool down before the next
/// attempt, so guessing codes from the join popup gets slow
/// fast. Reconnects and queue-spot reclaim bypass this in
/// RelayService — only fresh manual attempts are throttled.
/// Pure logic, unit-tested in Tests/join_code_harness.swift.
struct JoinAttemptThrottle: Equatable {
    private(set) var consecutiveFailures = 0
    private(set) var cooldownUntil: Double = 0   // epoch seconds

    /// Seconds left in cooldown at `now` (0 = can try now).
    func remaining(now: Double) -> Int {
        max(0, Int((cooldownUntil - now).rounded(.up)))
    }

    /// Record a failed attempt; returns the cooldown it starts
    /// (0 for the first two failures — typos stay free).
    @discardableResult
    mutating func registerFailure(now: Double) -> Int {
        consecutiveFailures += 1
        let cooldown: Int
        switch consecutiveFailures {
        case ..<3: cooldown = 0
        case 3: cooldown = 15
        case 4: cooldown = 30
        default: cooldown = 60
        }
        if cooldown > 0 { cooldownUntil = now + Double(cooldown) }
        return cooldown
    }

    mutating func registerSuccess() {
        consecutiveFailures = 0
        cooldownUntil = 0
    }
}
