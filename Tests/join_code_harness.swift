import Foundation

// Linux harness: numeric join codes (generation, grouping,
// canonicalization, legacy SQRT-XXXXXX transition, QR payload,
// protocol topic/key vectors), join throttling, and typed
// session-timer minutes. Run:
//   cp Tests/join_code_harness.swift /tmp/main.swift
//   swiftc -O SquirtleRemotePlay/Services/JoinCode.swift \
//     SquirtleRemotePlay/Services/QueueSpot.swift \
//     /tmp/main.swift -o /tmp/join_code_harness \
//     && /tmp/join_code_harness
var failures = 0
func check(_ cond: Bool, _ name: String) {
    if cond { print("ok - \(name)") } else { failures += 1; print("FAIL - \(name)") }
}

// MARK: Generation format (CSPRNG, leading zeros preserved)
var sawLeadingZero = false
var generated = Set<String>()
for _ in 0..<2000 {
    let code = JoinCode.generate()
    if !JoinCode.isNumeric(code) { check(false, "generated code is 8 digits: \(code)"); break }
    if code.hasPrefix("0") { sawLeadingZero = true }
    generated.insert(code)
}
check(sawLeadingZero, "leading zeros occur and are preserved")
check(generated.count > 1900, "generated codes are effectively unique (\(generated.count)/2000)")
check(JoinCode.isNumeric("01234567") && !JoinCode.isNumeric("1234567")
      && !JoinCode.isNumeric("123456789") && !JoinCode.isNumeric("1234567a"),
      "isNumeric shape")
check(JoinCode.previewSeed == "48291357"
      && JoinCode.display(JoinCode.previewSeed) == "4829-1357",
      "preview seed displays 4829-1357")

// MARK: Grouping + canonicalization
check(JoinCode.display("01234567") == "0123-4567", "display groups 0123-4567")
check(JoinCode.display("0123-4567") == "0123-4567", "display idempotent on grouped")
for raw in ["01234567", "0123-4567", "0123 4567", " 0123 - 4567 ",
            "0123\t4567", "\n01234567\n"] {
    check(JoinCode.canonicalize(raw) == "01234567",
          "canonicalize \(raw.debugDescription) -> 01234567")
}
for bad in ["", "   ", "1234567", "123456789", "1234-567", "1234-56789",
            "abcdefgh", "1234567a", "SQRT-7K2P", "SQRT-ABC23",
            "SQRT-ABC2345", "SQRT-ABC23!", "XXXX-ABC234", "0123_4567"] {
    check(JoinCode.canonicalize(bad) == nil, "rejected: \(bad.debugDescription)")
}

// MARK: Legacy transition (dashboard/Chromebook SQRT-XXXXXX)
for raw in ["SQRT-ABC234", "sqrt-abc234", "Sqrt-Abc234", "SQRTABC234",
            "sqrt abc234", " SQRT-TEST42 "] {
    let expected = raw.uppercased().contains("TEST42")
        ? "SQRT-TEST42" : "SQRT-ABC234"
    check(JoinCode.canonicalize(raw) == expected,
          "legacy \(raw.debugDescription) -> \(expected)")
}
check(JoinCode.isLegacy("SQRT-ABC234") && !JoinCode.isLegacy("sqrt-abc234")
      && !JoinCode.isLegacy("01234567"), "isLegacy canonical only")
check(JoinCode.display("sqrt-abc234") == "SQRT-ABC234",
      "legacy display unchanged (uppercase canonical)")
// Legacy with digit suffix is legacy, not a numeric code.
check(JoinCode.canonicalize("SQRT-123456") == "SQRT-123456",
      "SQRT-123456 stays legacy")

// MARK: Guest entry sanitizer (typing + paste)
check(JoinCode.sanitizedEntry("4829") == "4829", "typing partial digits")
check(JoinCode.sanitizedEntry("48291357999") == "48291357",
      "typing caps at 8 digits")
check(JoinCode.sanitizedEntry("4829-1357") == "48291357", "paste grouped")
check(JoinCode.sanitizedEntry("4829 1357") == "48291357", "paste spaced")
check(JoinCode.sanitizedEntry("sqrt-abc234") == "SQRT-ABC234", "paste legacy")
check(JoinCode.sanitizedEntry("code is 4829-1357!") == "48291357",
      "paste with surrounding text keeps digits")
check(JoinCode.sanitizedEntry("squirtle-remoteplay://join?code=01234567")
      == "01234567", "paste deep link")
check(JoinCode.sanitizedEntry("SQRT-ABC") == "SQRT-ABC",
      "partial legacy kept for clear error")
check(JoinCode.sanitizedEntry("") == "", "empty entry stays empty")

// MARK: QR payload build/parse (canonical digits inside)
check(JoinCode.qrPayload(code: "01234567")
      == "squirtle-remoteplay://join?code=01234567", "QR payload canonical")
check(JoinCode.qrPayload(code: "0123-4567")
      == "squirtle-remoteplay://join?code=01234567",
      "QR payload from grouped is canonical digits")
check(JoinCode.qrPayload(code: "sqrt-abc234")
      == "squirtle-remoteplay://join?code=SQRT-ABC234", "QR payload legacy")
for (raw, expected) in [
    ("squirtle-remoteplay://join?code=01234567", "01234567"),
    ("squirtle-remoteplay://join?code=0123-4567", "01234567"),
    ("squirtle-remoteplay://join?code=SQRT-ABC234", "SQRT-ABC234"),
    ("squirtle-remoteplay://join?code=sqrt-abc234&x=1", "SQRT-ABC234"),
    ("01234567", "01234567"),
    ("0123-4567", "01234567"),
    ("SQRT-ABC234", "SQRT-ABC234"),
    ("join?code=01234567#frag", "01234567"),
] {
    check(JoinCode.parseQRPayload(raw) == expected, "QR parse \(raw)")
}
for bad in ["", "hello", "squirtle-remoteplay://join?code=123",
            "squirtle-remoteplay://join", "code=abcdefgh"] {
    check(JoinCode.parseQRPayload(bad) == nil, "QR rejected: \(bad.debugDescription)")
}

// MARK: Protocol vectors for 01234567
// Expected digests computed independently with python3 hashlib:
//   sha256(b"squirtle-relay-topic:01234567") etc.
func sha256Hex(_ s: String) -> String {
    SHA256.hash([UInt8](s.utf8)).map { String(format: "%02x", $0) }.joined()
}
check(sha256Hex("") == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
      "harness SHA256 self-check (empty)")
check(JoinCode.relayTopicInput("01234567") == "squirtle-relay-topic:01234567",
      "topic input string")
check(sha256Hex(JoinCode.relayTopicInput("01234567"))
      == "45fc18dbc795ac0f7f1ccf9b4b80e28483899dc6e12fc9201495813fd115031f",
      "relay topic digest vector")
check("srp1/" + String(sha256Hex(JoinCode.relayTopicInput("01234567")).prefix(32))
      == "srp1/45fc18dbc795ac0f7f1ccf9b4b80e284", "relay topic vector")
check(sha256Hex(JoinCode.relayKeyInput("01234567"))
      == "0885120dda4516f727e1efe0d8155b28095ead0fcb4ac49420734dff287fede4",
      "relay key vector")
check(sha256Hex(JoinCode.mediaKeyInput("01234567"))
      == "31122dd1a668e731ff670e553a783f0c09d29fb11147d6599211465a4bc05eb4",
      "media key vector")
// Grouped entry must derive the identical topic/keys as canonical.
let grouped = JoinCode.canonicalize("0123-4567")!
check(sha256Hex(JoinCode.relayTopicInput(grouped))
      == sha256Hex(JoinCode.relayTopicInput("01234567")),
      "grouped and canonical derive same topic")

// MARK: Join throttling
var throttle = JoinAttemptThrottle()
check(throttle.remaining(now: 1000) == 0, "throttle starts open")
check(throttle.registerFailure(now: 1000) == 0, "1st failure free")
check(throttle.registerFailure(now: 1000) == 0, "2nd failure free")
check(throttle.registerFailure(now: 1000) == 15, "3rd failure cools down 15s")
check(throttle.remaining(now: 1000) == 15
      && throttle.remaining(now: 1014.2) == 1
      && throttle.remaining(now: 1015) == 0, "cooldown counts down")
check(throttle.registerFailure(now: 1015) == 30, "4th failure 30s")
check(throttle.registerFailure(now: 1045) == 60, "5th failure 60s")
check(throttle.registerFailure(now: 1105) == 60, "further failures cap 60s")
throttle.registerSuccess()
check(throttle.consecutiveFailures == 0 && throttle.remaining(now: 1105) == 0,
      "success resets throttle")

// MARK: Typed session-timer minutes (1...1440, no 0/off)
check(TurnTimer.presets == [15, 30, 60, 120], "timer presets kept")
for (raw, expected) in [("1", 1), ("15", 15), ("60", 60), ("1440", 1440),
                        (" 90 ", 90), ("060", 60), ("0001", 1)] {
    check(TurnTimer.parseMinutes(raw) == expected, "timer parse \(raw.debugDescription)")
}
for bad in ["", "   ", "0", "0000", "1441", "9999", "-5", "+60", "1.5",
            "60 min", "6 0", "abc", "99999999999999999999999999",
            "18446744073709551616"] {
    check(TurnTimer.parseMinutes(bad) == nil,
          "timer rejected: \(bad.debugDescription)")
}
check(TurnTimer.validatedMinutes(0) == 1
      && TurnTimer.validatedMinutes(-30) == 1
      && TurnTimer.validatedMinutes(99999) == 1440
      && TurnTimer.validatedMinutes(45) == 45,
      "saved minutes clamped to 1...1440")

print(failures == 0 ? "ALL PASS" : "\(failures) FAILURES")
exit(failures == 0 ? 0 : 1)

// MARK: - Minimal SHA256 (harness only; app uses CryptoKit)

enum SHA256 {
    static func hash(_ input: [UInt8]) -> [UInt8] {
        let k: [UInt32] = [
            0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b,
            0x59f111f1, 0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01,
            0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7,
            0xc19bf174, 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc,
            0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da, 0x983e5152,
            0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147,
            0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc,
            0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
            0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819,
            0xd6990624, 0xf40e3585, 0x106aa070, 0x19a4c116, 0x1e376c08,
            0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f,
            0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
            0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2]
        var h: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
                           0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
        var msg = input
        let bitLen = UInt64(input.count) * 8
        msg.append(0x80)
        while msg.count % 64 != 56 { msg.append(0) }
        for i in (0..<8).reversed() { msg.append(UInt8((bitLen >> (i * 8)) & 0xff)) }
        func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }
        for chunkStart in stride(from: 0, to: msg.count, by: 64) {
            var w = [UInt32](repeating: 0, count: 64)
            for i in 0..<16 {
                let j = chunkStart + i * 4
                w[i] = UInt32(msg[j]) << 24 | UInt32(msg[j + 1]) << 16
                    | UInt32(msg[j + 2]) << 8 | UInt32(msg[j + 3])
            }
            for i in 16..<64 {
                let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }
            var (a, b, c, d, e, f, g, hh) =
                (h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7])
            for i in 0..<64 {
                let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
                let ch = (e & f) ^ (~e & g)
                let t1 = hh &+ s1 &+ ch &+ k[i] &+ w[i]
                let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let t2 = s0 &+ maj
                hh = g; g = f; f = e; e = d &+ t1
                d = c; c = b; b = a; a = t1 &+ t2
            }
            h = [h[0] &+ a, h[1] &+ b, h[2] &+ c, h[3] &+ d,
                 h[4] &+ e, h[5] &+ f, h[6] &+ g, h[7] &+ hh]
        }
        return h.flatMap { [UInt8($0 >> 24), UInt8(($0 >> 16) & 0xff),
                            UInt8(($0 >> 8) & 0xff), UInt8($0 & 0xff)] }
    }
}
