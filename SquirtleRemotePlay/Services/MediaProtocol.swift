import Foundation

// MARK: - Guest media protocol (pure logic, Linux-tested)
//
// WebRTC-style P2P media plane without a WebRTC stack (iOS ships
// none, and vendoring Google's xcframework would bloat the IPA and
// break the local xtool build): signaling rides the existing MQTT
// brokers, NAT traversal is ICE-lite — host candidates + STUN
// srflx (free public STUN) + UDP hole-punch probes, with a free
// OpenRelay TURN allocation as fallback for symmetric NAT/CGNAT.
// Media is the host's raw Chiaki access units (H.264/H.265 Annex-B,
// no decode/re-encode on the host) fragmented into ~1 KB UDP
// datagrams, ChaChaPoly-encrypted with a join-code-derived key
// (see MediaRelay). Guest reassembles and feeds the same
// VideoSampleDecoder the host stream uses. Audio is PCM16 downmixed
// to mono <=24 kHz. Everything in this file is pure bytes/logic and
// unit-tested on Linux (Tests/media_harness.swift).

struct MediaCandidate: Equatable, Hashable {
    enum Kind: String { case host, srflx, relay }
    var kind: Kind
    var ip: String
    var port: UInt16

    var encoded: String { "\(kind.rawValue):\(ip):\(port)" }
    init(kind: Kind, ip: String, port: UInt16) {
        self.kind = kind; self.ip = ip; self.port = port
    }
    init?(encoded: String) {
        let parts = encoded.split(separator: ":")
        guard parts.count == 3, let kind = Kind(rawValue: String(parts[0])),
              let port = UInt16(parts[2]), !parts[1].isEmpty else { return nil }
        self.kind = kind; self.ip = String(parts[1]); self.port = port
    }
    static func encodeList(_ list: [MediaCandidate]) -> String {
        list.map(\.encoded).joined(separator: ",")
    }
    static func decodeList(_ s: String) -> [MediaCandidate] {
        s.split(separator: ",").compactMap { MediaCandidate(encoded: String($0)) }
    }
}

// MARK: Media datagram (plaintext; encrypted before send)

enum MediaPacket {
    static let hello: UInt8 = 1
    static let video: UInt8 = 2
    static let audio: UInt8 = 3
    static let ack: UInt8 = 4
    static let idrRequest: UInt8 = 5
    static let fec: UInt8 = 6
    static let voice: UInt8 = 7  // PCM16 mono 16k, both directions
    static let rumble: UInt8 = 8  // host -> guest game vibration L/R 0...255
    static let diag: UInt8 = 9    // guest -> host first-frame diagnostics
    static let reset: UInt8 = 10  // host -> guest decoder reset/plain path
    static let trigger: UInt8 = 11 // host -> guest adaptive triggers
    /// FEC group: 1 XOR parity packet per 8 data fragments
    /// (~12.5% overhead, recovers any single loss per group —
    /// a lost fragment otherwise kills the whole frame, and a
    /// lost keyframe fragment left the guest black).
    static let fecGroupSize = 8
    /// Fragment payload size: stays under typical 1280+ path MTU with
    /// IP/UDP + ChaChaPoly overhead (28 B) + TURN indication wrap.
    static let fragmentPayload = 1000

    static func helloPacket(role: UInt8, token: UInt64) -> Data {
        var d = Data([hello, role])
        d.appendBE(token)
        return d
    }
    static func ackPacket(lastFrame: UInt32, framesReceived: UInt32) -> Data {
        var d = Data([ack])
        d.appendBE(lastFrame); d.appendBE(framesReceived)
        return d
    }
    static func idrPacket() -> Data { Data([idrRequest]) }
    static func resetPacket() -> Data { Data([reset, 1]) }

    /// Adaptive trigger effect (Chiaki trigger_effects):
    /// type, seq BE32, typeLeft, typeRight, intensity
    /// (0 off, 1 strong, 2 medium, 3 weak), left[10],
    /// right[10] positional strengths.
    struct TriggerEffect: Equatable {
        var seq: UInt32; var typeLeft: Int; var typeRight: Int
        var intensity: Int; var left: [UInt8]; var right: [UInt8]
        var isOff: Bool {
            typeLeft == 0 && typeRight == 0
        }
    }
    static func triggerPacket(seq: UInt32, typeLeft: Int,
                              typeRight: Int, intensity: Int,
                              left: [UInt8],
                              right: [UInt8]) -> Data {
        var d = Data([trigger])
        d.appendBE(seq)
        d.append(UInt8(clamping: typeLeft))
        d.append(UInt8(clamping: typeRight))
        d.append(UInt8(clamping: intensity))
        d.append(contentsOf: Array(left.prefix(10))
            + [UInt8](repeating: 0,
                      count: max(0, 10 - left.count)))
        d.append(contentsOf: Array(right.prefix(10))
            + [UInt8](repeating: 0,
                      count: max(0, 10 - right.count)))
        return d
    }
    static func parseTrigger(_ d: Data) -> TriggerEffect? {
        guard d.count >= 28, d[d.startIndex] == trigger
        else { return nil }
        let b = [UInt8](d)
        return TriggerEffect(
            seq: readBE32(b, 1), typeLeft: Int(b[5]),
            typeRight: Int(b[6]), intensity: Int(b[7]),
            left: Array(b[8..<18]), right: Array(b[18..<28]))
    }

    /// First-frame diagnostics, guest -> host (v1.45).
    /// Layout mirrors dashboard FirstFrameLadder.parseDiag:
    /// type, version, stage, codec, flags, fragments BE32,
    /// released BE32, decoded BE32, partials BE16,
    /// missing BE16, paramsMask, enhancerActive,
    /// lastError BE16. Old hosts ignore unknown types.
    static func diagPacket(stage: Int, codec: Int,
                           hasFirstFrame: Bool,
                           decoderRejected: Bool,
                           fragments: Int, released: Int,
                           decoded: Int, partials: Int,
                           missing: Int, paramsMask: Int,
                           enhancerActive: Bool,
                           lastError: Int) -> Data {
        var d = Data([diag, 1, UInt8(clamping: stage),
                      UInt8(clamping: codec),
                      (hasFirstFrame ? 1 : 0)
                          | (decoderRejected ? 2 : 0)])
        d.appendBE(UInt32(clamping: fragments))
        d.appendBE(UInt32(clamping: released))
        d.appendBE(UInt32(clamping: decoded))
        d.appendBE(UInt16(clamping: partials))
        d.appendBE(UInt16(clamping: missing))
        d.append(UInt8(clamping: paramsMask))
        d.append(enhancerActive ? 1 : 0)
        d.appendBE(UInt16(clamping: lastError))
        return d
    }
    struct DiagPacket: Equatable {
        var stage: Int; var codec: Int; var flags: Int
        var fragments: Int; var released: Int; var decoded: Int
        var partials: Int; var missing: Int
        var paramsMask: Int; var enhancerActive: Bool
        var lastError: Int
        var hasFirstFrame: Bool { flags & 1 != 0 }
    }
    static func parseDiag(_ d: Data) -> DiagPacket? {
        guard d.count >= 25, d[d.startIndex] == diag else { return nil }
        let b = [UInt8](d)
        return DiagPacket(
            stage: Int(b[2]), codec: Int(b[3]), flags: Int(b[4]),
            fragments: Int(readBE32(b, 5)),
            released: Int(readBE32(b, 9)),
            decoded: Int(readBE32(b, 13)),
            partials: Int(readBE16(b, 17)),
            missing: Int(readBE16(b, 19)),
            paramsMask: Int(b[21]),
            enhancerActive: b[22] != 0,
            lastError: Int(readBE16(b, 23)))
    }

    /// Split one Annex-B access unit into video datagrams.
    static func fragmentVideo(au: Data, codec: Int, keyframe: Bool,
                              frameID: UInt32, ptsMs: UInt32,
                              fecEnabled: Bool = false,
                              payloadSize: Int = fragmentPayload) -> [Data] {
        let payloadSize = max(200, min(fragmentPayload, payloadSize))
        let count = max(1, (au.count + payloadSize - 1) / payloadSize)
        var out: [Data] = []
        out.reserveCapacity(count + (fecEnabled ? count / fecGroupSize + 1 : 0))
        func payload(_ i: Int) -> Data {
            let start = au.startIndex + i * payloadSize
            let end = min(au.endIndex, start + payloadSize)
            return end > start ? au[start..<end] : Data()
        }
        for i in 0..<count {
            var d = Data()
            d.reserveCapacity(15 + payloadSize)
            d.append(video)
            d.append(UInt8(clamping: codec))
            d.append(keyframe ? 1 : 0)
            d.appendBE(frameID)
            d.appendBE(UInt16(i))
            d.appendBE(UInt16(count))
            d.appendBE(ptsMs)
            d.append(payload(i))
            out.append(d)
            // Parity right after its group completes (or frame ends).
            if fecEnabled, (i + 1) % fecGroupSize == 0 || i == count - 1 {
                let groupStart = i - (i % fecGroupSize)
                let groupCount = i - groupStart + 1
                if groupCount > 1 {
                    out.append(fecPacket(
                        au: au, codec: codec, keyframe: keyframe,
                        frameID: frameID, ptsMs: ptsMs, totalCount: count,
                        groupIndex: groupStart / fecGroupSize,
                        groupStart: groupStart, groupCount: groupCount,
                        payload: payload))
                }
            }
        }
        return out
    }

    struct FECPacket: Equatable {
        var codec: Int; var keyframe: Bool; var frameID: UInt32
        var groupIndex: Int; var totalCount: Int; var groupCount: Int
        var ptsMs: UInt32; var lengths: [Int]; var parity: Data
    }

    private static func fecPacket(au: Data, codec: Int, keyframe: Bool,
                                  frameID: UInt32, ptsMs: UInt32,
                                  totalCount: Int, groupIndex: Int,
                                  groupStart: Int, groupCount: Int,
                                  payload: (Int) -> Data) -> Data {
        let payloads = (0..<groupCount).map { payload(groupStart + $0) }
        let maxLen = payloads.map(\.count).max() ?? 0
        var parity = [UInt8](repeating: 0, count: maxLen)
        for p in payloads {
            p.withUnsafeBytes { raw in
                let b = raw.bindMemory(to: UInt8.self)
                for j in 0..<b.count { parity[j] ^= b[j] }
            }
        }
        var d = Data()
        d.reserveCapacity(16 + groupCount * 2 + maxLen)
        d.append(fec)
        d.append(UInt8(clamping: codec))
        d.append(keyframe ? 1 : 0)
        d.appendBE(frameID)
        d.appendBE(UInt16(groupIndex))
        d.appendBE(UInt16(totalCount))
        d.append(UInt8(groupCount))
        d.appendBE(ptsMs)
        for p in payloads { d.appendBE(UInt16(p.count)) }
        d.append(contentsOf: parity)
        return d
    }

    static func parseFEC(_ d: Data) -> FECPacket? {
        guard d.count >= 16, d[d.startIndex] == fec else { return nil }
        let b = [UInt8](d.prefix(16))
        let groupCount = Int(b[11])
        guard groupCount > 1, groupCount <= fecGroupSize,
              d.count >= 16 + groupCount * 2 else { return nil }
        let header = [UInt8](d.prefix(16 + groupCount * 2))
        let lengths = (0..<groupCount).map { readBE16(header, 16 + $0 * 2) }.map(Int.init)
        return FECPacket(
            codec: Int(b[1]), keyframe: b[2] & 1 != 0,
            frameID: readBE32(b, 3), groupIndex: Int(readBE16(b, 7)),
            totalCount: Int(readBE16(b, 9)), groupCount: groupCount,
            ptsMs: readBE32(b, 12), lengths: lengths,
            parity: Data(d.dropFirst(16 + groupCount * 2)))
    }

    struct VideoFragment: Equatable {
        var codec: Int; var keyframe: Bool; var frameID: UInt32
        var index: Int; var count: Int; var ptsMs: UInt32; var payload: Data
    }
    static func parseVideo(_ d: Data) -> VideoFragment? {
        guard d.count >= 15, d[d.startIndex] == video else { return nil }
        let b = [UInt8](d)
        return VideoFragment(
            codec: Int(b[1]), keyframe: b[2] & 1 != 0,
            frameID: readBE32(b, 3), index: Int(readBE16(b, 7)),
            count: Int(readBE16(b, 9)), ptsMs: readBE32(b, 11),
            payload: Data(b[15...]))
    }

    static func audioPacket(seq: UInt32, sampleRate: Int, pcmMono16: Data) -> Data {
        var d = Data([audio])
        d.appendBE(seq)
        d.appendBE(UInt32(clamping: sampleRate))
        d.append(pcmMono16)
        return d
    }
    static func voicePacket(seq: UInt32, pcmMono16: Data) -> Data {
        var d = Data([voice])
        d.appendBE(seq)
        d.appendBE(UInt32(16000))
        d.append(pcmMono16)
        return d
    }
    /// Game rumble forwarded to the guest: seq + left/right motor
    /// levels (0...255). Tiny + latest-wins on the guest (stale
    /// seq dropped), so UDP loss just skips a level update.
    static func rumblePacket(seq: UInt32, left: UInt8, right: UInt8) -> Data {
        var d = Data([rumble])
        d.appendBE(seq)
        d.append(left); d.append(right)
        return d
    }
    static func parseRumble(_ d: Data) -> (seq: UInt32, left: UInt8, right: UInt8)? {
        guard d.count >= 7, d[d.startIndex] == rumble else { return nil }
        let b = [UInt8](d)
        return (readBE32(b, 1), b[5], b[6])
    }
    static func parseAudio(_ d: Data) -> (seq: UInt32, sampleRate: Int, pcm: Data)? {
        guard d.count >= 9, d[d.startIndex] == audio || d[d.startIndex] == voice else { return nil }
        let b = [UInt8](d)
        return (readBE32(b, 1), Int(readBE32(b, 5)), Data(b[9...]))
    }

    static func readBE16(_ b: [UInt8], _ o: Int) -> UInt16 {
        UInt16(b[o]) << 8 | UInt16(b[o + 1])
    }
    static func readBE64(_ b: [UInt8], _ o: Int) -> UInt64 {
        (UInt64(readBE32(b, o)) << 32) | UInt64(readBE32(b, o + 4))
    }
    static func readBE32(_ b: [UInt8], _ o: Int) -> UInt32 {
        UInt32(b[o]) << 24 | UInt32(b[o + 1]) << 16 | UInt32(b[o + 2]) << 8 | UInt32(b[o + 3])
    }

    /// Keyframe detection in an Annex-B AU: H.264 IDR (type 5) or
    /// HEVC IDR/CRA (types 19/20/21).
    static func isKeyframe(annexB: Data, codec: Int) -> Bool {
        annexB.withUnsafeBytes { raw in
            let b = raw.bindMemory(to: UInt8.self)
            var i = 0
            while i + 3 < b.count {
                if b[i] == 0, b[i + 1] == 0, b[i + 2] == 1 {
                    let nal = b[i + 3]
                    if codec == 0 {
                        if nal & 0x1f == 5 { return true }
                    } else {
                        let t = (nal >> 1) & 0x3f
                        if t == 19 || t == 20 || t == 21 { return true }
                    }
                    i += 4
                } else { i += 1 }
            }
            return false
        }
    }

    /// PCM16 interleaved -> mono, decimated toward <=24 kHz when the
    /// rate divides cleanly (48 kHz -> 24 kHz, pair-averaged as a
    /// crude lowpass). Returns (pcm, outRate).
    static func downmixMono(pcm: Data, channels: Int, sampleRate: Int) -> (Data, Int) {
        guard channels >= 1, sampleRate > 0 else { return (Data(), sampleRate) }
        let frameBytes = 2 * channels
        let frames = pcm.count / frameBytes
        guard frames > 0 else { return (Data(), sampleRate) }
        let decimate = (sampleRate % 24000 == 0) ? max(1, sampleRate / 24000) : 1
        let outRate = sampleRate / decimate
        let outFrames = frames / decimate
        var out = Data(capacity: outFrames * 2)
        pcm.withUnsafeBytes { raw in
            let s = raw.bindMemory(to: Int16.self)
            for f in 0..<outFrames {
                var sum = 0
                for d in 0..<decimate {
                    for ch in 0..<channels {
                        sum += Int(Int16(littleEndian: s[(f * decimate + d) * channels + ch]))
                    }
                }
                let v = Int16(clamping: sum / (decimate * channels))
                var le = v.littleEndian
                withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
            }
        }
        return (out, outRate)
    }
}

extension Data {
    mutating func appendBE(_ v: UInt16) {
        append(UInt8(v >> 8)); append(UInt8(v & 0xff))
    }
    mutating func appendBE(_ v: UInt32) {
        append(UInt8(v >> 24)); append(UInt8((v >> 16) & 0xff))
        append(UInt8((v >> 8) & 0xff)); append(UInt8(v & 0xff))
    }
    mutating func appendBE(_ v: UInt64) {
        appendBE(UInt32(v >> 32)); appendBE(UInt32(v & 0xffffffff))
    }
}

// MARK: AU reassembler (guest)
//
// UDP: fragments reorder/duplicate/drop. Completed AUs are released
// in frameID order; a missing frame is waited on briefly, then
// skipped and non-keyframes are dropped until the next keyframe
// (P-frames referencing a lost frame only smear). Caller requests
// an IDR whenever `needsKeyframe` flips true.

final class AUReassembler {
    struct Frame: Equatable { var au: Data; var codec: Int; var keyframe: Bool; var frameID: UInt32 }
    private struct Partial {
        var codec: Int; var keyframe: Bool; var count: Int
        var parts: [Int: Data] = [:]; var firstSeen: Double
        var parity: [Int: MediaPacket.FECPacket] = [:]  // groupIndex -> packet
        var complete: Bool { parts.count == count }
        var assembled: Data { (0..<count).reduce(into: Data()) { $0.append(parts[$1] ?? Data()) } }
    }
    /// Jitter buffer: wait longer for late/reordered fragments
    /// before skipping the head frame (guest setting, default on).
    var jitterBuffer = true
    /// Called for every complete AU, even one dropped while
    /// awaiting a keyframe, so the decoder can cache any
    /// parameter sets it carries (v1.45 audit P0).
    var onCompleteAU: ((Data, Int) -> Void)?
    private var headWait: Double { jitterBuffer ? 0.35 : 0.12 }
    private var partials: [UInt32: Partial] = [:]
    private var nextExpected: UInt32?     // next frameID to release
    private var awaitingKeyframe = true
    private(set) var framesReleased = 0
    private(set) var framesDropped = 0
    private(set) var fragmentsReceived = 0
    private(set) var fecReceived = 0
    private(set) var lastFrameID: UInt32 = 0
    private(set) var lastCodec = -1
    var needsKeyframe: Bool { awaitingKeyframe }
    var partialCount: Int { partials.count }
    var missingHeadFragments: Int {
        guard let next = nextExpected,
              let p = partials[next] else { return 0 }
        return max(0, p.count - p.parts.count)
    }
    var diagnosticStage: Int {
        if framesReleased > 0 { return 4 }
        if partials.isEmpty { return fragmentsReceived == 0 ? 0 : 1 }
        return missingHeadFragments > 0 ? 2 : 3
    }

    func reset() {
        partials = [:]; nextExpected = nil; awaitingKeyframe = true
        framesReleased = 0; framesDropped = 0
        fragmentsReceived = 0; fecReceived = 0
        lastFrameID = 0; lastCodec = -1
    }
    /// Decoder rejected what we released (e.g. no parameter sets):
    /// drop P-frames and keep asking for a keyframe again.
    func invalidate() { awaitingKeyframe = true }

    /// Feed one fragment; returns AUs ready to decode, in order.
    func feed(_ f: MediaPacket.VideoFragment, now: Double) -> [Frame] {
        fragmentsReceived += 1
        lastFrameID = f.frameID; lastCodec = f.codec
        if nextExpected == nil { nextExpected = f.frameID }
        // Too old (already released/skipped): ignore.
        if let next = nextExpected, f.frameID < next { return [] }
        guard f.count > 0, f.count <= 4096, f.index >= 0,
              f.index < f.count, f.codec >= 0, f.codec <= 2,
              f.payload.count <= MediaPacket.fragmentPayload else { return [] }
        var p = partials[f.frameID] ?? Partial(codec: f.codec, keyframe: f.keyframe,
                                               count: f.count, firstSeen: now)
        if p.count == f.count, p.codec == f.codec,
           p.keyframe == f.keyframe {
            p.parts[f.index] = f.payload
        }
        partials[f.frameID] = p
        recover(frameID: f.frameID)
        return drain(now: now)
    }

    /// Feed one FEC parity packet; reconstructs a single missing
    /// fragment in its group when possible.
    func feedFEC(_ f: MediaPacket.FECPacket, now: Double) -> [Frame] {
        fecReceived += 1
        lastFrameID = f.frameID; lastCodec = f.codec
        if nextExpected == nil { nextExpected = f.frameID }
        if let next = nextExpected, f.frameID < next { return [] }
        guard f.totalCount > 0, f.totalCount <= 4096,
              f.groupCount > 0,
              f.groupCount <= MediaPacket.fecGroupSize,
              f.lengths.count == f.groupCount,
              f.parity.count <= MediaPacket.fragmentPayload else { return [] }
        var p = partials[f.frameID] ?? Partial(codec: f.codec, keyframe: f.keyframe,
                                               count: f.totalCount, firstSeen: now)
        if p.count == f.totalCount, p.codec == f.codec,
           p.keyframe == f.keyframe {
            p.parity[f.groupIndex] = f
        }
        partials[f.frameID] = p
        recover(frameID: f.frameID)
        return drain(now: now)
    }

    private func recover(frameID: UInt32) {
        guard var p = partials[frameID], !p.complete else { return }
        for (group, packet) in p.parity {
            let start = group * MediaPacket.fecGroupSize
            let indices = (0..<packet.groupCount).map { start + $0 }
                .filter { $0 < p.count }
            let missing = indices.filter { p.parts[$0] == nil }
            guard missing.count == 1, let miss = missing.first else { continue }
            var recovered = [UInt8](packet.parity)
            for index in indices where index != miss {
                p.parts[index]?.withUnsafeBytes { raw in
                    let b = raw.bindMemory(to: UInt8.self)
                    for j in 0..<min(b.count, recovered.count) { recovered[j] ^= b[j] }
                }
            }
            let length = packet.lengths[miss - start]
            p.parts[miss] = Data(recovered.prefix(length))
        }
        partials[frameID] = p
    }

    /// Periodic tick: expire stale partials so a lost fragment can't
    /// stall the stream forever.
    func tick(now: Double) -> [Frame] { drain(now: now) }

    private func drain(now: Double) -> [Frame] {
        var out: [Frame] = []
        guard var next = nextExpected else { return out }
        while true {
            if let p = partials[next], p.complete {
                partials[next] = nil
                next &+= 1
                onCompleteAU?(p.assembled, p.codec)
                if awaitingKeyframe, !p.keyframe {
                    framesDropped += 1
                    continue
                }
                awaitingKeyframe = false
                framesReleased += 1
                out.append(Frame(au: p.assembled, codec: p.codec,
                                 keyframe: p.keyframe, frameID: next &- 1))
                continue
            }
            // Head frame incomplete/missing. Skip it if a later frame
            // is complete and the head is stale (>120 ms), or if the
            // buffer is growing unboundedly behind it.
            let laterComplete = partials.contains { $0.key > next && $0.value.complete }
            let headStale = partials[next].map { now - $0.firstSeen > headWait } ?? laterComplete
            // Jump straight to the newest complete keyframe
            // already buffered instead of walking P-frames.
            if awaitingKeyframe, headStale,
               let kf = partials.filter({ $0.key > next
                       && $0.value.complete && $0.value.keyframe })
                   .keys.max() {
                for id in partials.keys where id < kf {
                    if let p = partials[id], p.complete {
                        onCompleteAU?(p.assembled, p.codec)
                    }
                    partials[id] = nil
                    framesDropped += 1
                }
                next = kf
                continue
            }
            if (laterComplete && headStale) || partials.count > 24
                || (headStale && partials[next] != nil
                    && now - (partials[next]?.firstSeen ?? now)
                        > max(headWait * 4, 1.0)) {
                // Tick-expire an incomplete head even when no
                // later frame is complete (v1.45 audit P0).
                partials[next] = nil
                framesDropped += 1
                awaitingKeyframe = true
                next &+= 1
                continue
            }
            break
        }
        // Bound memory: drop far-future partials if host restarted IDs.
        if partials.count > 64 {
            let keep = partials.keys.sorted().suffix(32)
            partials = partials.filter { keep.contains($0.key) }
            if let minKeep = keep.first, minKeep > next {
                next = minKeep; awaitingKeyframe = true
            }
        }
        nextExpected = next
        return out
    }
}

// MARK: - STUN / TURN codec (RFC 5389 / 5766, UDP, IPv4)

enum STUN {
    static let cookie: UInt32 = 0x2112A442
    static let bindingRequest: UInt16 = 0x0001
    static let bindingSuccess: UInt16 = 0x0101
    static let allocateRequest: UInt16 = 0x0003
    static let allocateSuccess: UInt16 = 0x0103
    static let allocateError: UInt16 = 0x0113
    static let refreshRequest: UInt16 = 0x0004
    static let refreshSuccess: UInt16 = 0x0104
    static let createPermissionRequest: UInt16 = 0x0008
    static let createPermissionSuccess: UInt16 = 0x0108
    static let sendIndication: UInt16 = 0x0016
    static let dataIndication: UInt16 = 0x0017

    struct Message {
        var type: UInt16
        var transactionID: [UInt8]   // 12 bytes
        var attributes: [(type: UInt16, value: Data)]
        func attr(_ t: UInt16) -> Data? { attributes.first { $0.type == t }?.value }
    }

    static func isSTUN(_ d: Data) -> Bool {
        guard d.count >= 20 else { return false }
        let b = [UInt8](d.prefix(20))
        return b[0] & 0xc0 == 0
            && MediaPacket.readBE32(b, 4) == cookie
            && Int(MediaPacket.readBE16(b, 2)) == d.count - 20
    }

    static func build(type: UInt16, transactionID: [UInt8],
                      attributes: [(UInt16, Data)] = [],
                      integrityKey: Data? = nil) -> Data {
        var body = Data()
        for (t, v) in attributes {
            body.appendBE(t)
            body.appendBE(UInt16(v.count))
            body.append(v)
            while body.count % 4 != 0 { body.append(0) }
        }
        var length = body.count
        if integrityKey != nil { length += 24 }  // MI attr header + 20
        var msg = Data()
        msg.appendBE(type)
        msg.appendBE(UInt16(length))
        msg.appendBE(cookie)
        msg.append(contentsOf: transactionID.prefix(12))
        msg.append(body)
        if let key = integrityKey {
            let mac = HMACSHA1.mac(key: key, message: msg)
            msg.appendBE(UInt16(0x0008))
            msg.appendBE(UInt16(20))
            msg.append(mac)
        }
        return msg
    }

    static func parse(_ d: Data) -> Message? {
        guard isSTUN(d) else { return nil }
        let b = [UInt8](d)
        var attrs: [(UInt16, Data)] = []
        var o = 20
        while o + 4 <= b.count {
            let t = MediaPacket.readBE16(b, o)
            let len = Int(MediaPacket.readBE16(b, o + 2))
            guard o + 4 + len <= b.count else { break }
            attrs.append((t, Data(b[(o + 4)..<(o + 4 + len)])))
            o += 4 + ((len + 3) / 4) * 4
        }
        return Message(type: MediaPacket.readBE16(b, 0),
                       transactionID: Array(b[8..<20]), attributes: attrs)
    }

    /// XOR-*-ADDRESS (family IPv4): port ^ cookie>>16, addr ^ cookie.
    static func xorAddress(_ value: Data, transactionID: [UInt8]) -> (ip: String, port: UInt16)? {
        let b = [UInt8](value)
        guard b.count >= 8, b[1] == 0x01 else { return nil }
        let port = MediaPacket.readBE16(b, 2) ^ UInt16(cookie >> 16)
        let addr = MediaPacket.readBE32(b, 4) ^ cookie
        return (ipv4String(addr), port)
    }
    static func mappedAddress(_ value: Data) -> (ip: String, port: UInt16)? {
        let b = [UInt8](value)
        guard b.count >= 8, b[1] == 0x01 else { return nil }
        return (ipv4String(MediaPacket.readBE32(b, 4)), MediaPacket.readBE16(b, 2))
    }
    static func xorAddressValue(ip: String, port: UInt16) -> Data? {
        guard let addr = ipv4Value(ip) else { return nil }
        var d = Data([0, 0x01])
        d.appendBE(port ^ UInt16(cookie >> 16))
        d.appendBE(addr ^ cookie)
        return d
    }
    static func ipv4String(_ v: UInt32) -> String {
        "\(v >> 24).\((v >> 16) & 0xff).\((v >> 8) & 0xff).\(v & 0xff)"
    }
    static func ipv4Value(_ s: String) -> UInt32? {
        let parts = s.split(separator: ".")
        guard parts.count == 4 else { return nil }
        var v: UInt32 = 0
        for p in parts {
            guard let n = UInt32(p), n <= 255 else { return nil }
            v = (v << 8) | n
        }
        return v
    }

    /// Long-term credential key: MD5(username:realm:password).
    static func longTermKey(username: String, realm: String, password: String) -> Data {
        MD5.hash(Data("\(username):\(realm):\(password)".utf8))
    }

    static func allocateRequest(transactionID: [UInt8], username: String?,
                                realm: String?, nonce: String?,
                                password: String) -> Data {
        var attrs: [(UInt16, Data)] = [(0x0019, Data([17, 0, 0, 0]))]  // UDP
        var key: Data?
        if let username, let realm, let nonce {
            attrs.append((0x0006, Data(username.utf8)))
            attrs.append((0x0014, Data(realm.utf8)))
            attrs.append((0x0015, Data(nonce.utf8)))
            key = longTermKey(username: username, realm: realm, password: password)
        }
        return build(type: allocateRequest, transactionID: transactionID,
                     attributes: attrs, integrityKey: key)
    }

    static func refreshRequest(transactionID: [UInt8], username: String,
                               realm: String, nonce: String, password: String,
                               lifetime: UInt32 = 600) -> Data {
        var life = Data(); life.appendBE(lifetime)
        return build(type: refreshRequest, transactionID: transactionID,
                     attributes: [(0x000D, life), (0x0006, Data(username.utf8)),
                                  (0x0014, Data(realm.utf8)), (0x0015, Data(nonce.utf8))],
                     integrityKey: longTermKey(username: username, realm: realm, password: password))
    }

    static func createPermissionRequest(transactionID: [UInt8], peerIP: String,
                                        peerPort: UInt16, username: String,
                                        realm: String, nonce: String,
                                        password: String) -> Data? {
        guard let peer = xorAddressValue(ip: peerIP, port: peerPort) else { return nil }
        return build(type: createPermissionRequest, transactionID: transactionID,
                     attributes: [(0x0012, peer), (0x0006, Data(username.utf8)),
                                  (0x0014, Data(realm.utf8)), (0x0015, Data(nonce.utf8))],
                     integrityKey: longTermKey(username: username, realm: realm, password: password))
    }

    static func sendIndication(transactionID: [UInt8], peerIP: String,
                               peerPort: UInt16, payload: Data) -> Data? {
        guard let peer = xorAddressValue(ip: peerIP, port: peerPort) else { return nil }
        return build(type: sendIndication, transactionID: transactionID,
                     attributes: [(0x0012, peer), (0x0013, payload)])
    }

    /// Data indication -> (peer, payload).
    static func parseDataIndication(_ msg: Message) -> (ip: String, port: UInt16, payload: Data)? {
        guard msg.type == dataIndication,
              let peerAttr = msg.attr(0x0012),
              let peer = xorAddress(peerAttr, transactionID: msg.transactionID),
              let payload = msg.attr(0x0013) else { return nil }
        return (peer.ip, peer.port, payload)
    }
}

// MARK: - MD5 / SHA1 / HMAC-SHA1 (pure; TURN long-term auth only)
//
// CryptoKit has these on iOS but not on Linux, where the harness
// runs; small verified implementations keep one code path.

enum MD5 {
    static func hash(_ data: Data) -> Data {
        let s: [UInt32] = [7,12,17,22,7,12,17,22,7,12,17,22,7,12,17,22,
                           5,9,14,20,5,9,14,20,5,9,14,20,5,9,14,20,
                           4,11,16,23,4,11,16,23,4,11,16,23,4,11,16,23,
                           6,10,15,21,6,10,15,21,6,10,15,21,6,10,15,21]
        let k: [UInt32] = (0..<64).map {
            UInt32(floor(abs(sin(Double($0 + 1))) * 4294967296.0))
        }
        var a0: UInt32 = 0x67452301, b0: UInt32 = 0xefcdab89
        var c0: UInt32 = 0x98badcfe, d0: UInt32 = 0x10325476
        var msg = [UInt8](data)
        let bitLen = UInt64(msg.count) * 8
        msg.append(0x80)
        while msg.count % 64 != 56 { msg.append(0) }
        for i in 0..<8 { msg.append(UInt8((bitLen >> (8 * i)) & 0xff)) }
        for chunk in stride(from: 0, to: msg.count, by: 64) {
            var m = [UInt32](repeating: 0, count: 16)
            for i in 0..<16 {
                let o = chunk + i * 4
                m[i] = UInt32(msg[o]) | UInt32(msg[o + 1]) << 8
                    | UInt32(msg[o + 2]) << 16 | UInt32(msg[o + 3]) << 24
            }
            var (a, b, c, d) = (a0, b0, c0, d0)
            for i in 0..<64 {
                let f: UInt32, g: Int
                switch i / 16 {
                case 0: f = (b & c) | (~b & d); g = i
                case 1: f = (d & b) | (~d & c); g = (5 * i + 1) % 16
                case 2: f = b ^ c ^ d; g = (3 * i + 5) % 16
                default: f = c ^ (b | ~d); g = (7 * i) % 16
                }
                let tmp = f &+ a &+ k[i] &+ m[g]
                a = d; d = c; c = b
                b = b &+ ((tmp << s[i]) | (tmp >> (32 - s[i])))
            }
            a0 &+= a; b0 &+= b; c0 &+= c; d0 &+= d
        }
        var out = Data()
        for v in [a0, b0, c0, d0] {
            for i in 0..<4 { out.append(UInt8((v >> (8 * i)) & 0xff)) }
        }
        return out
    }
}

enum SHA1 {
    static func hash(_ data: Data) -> Data {
        var h: [UInt32] = [0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0]
        var msg = [UInt8](data)
        let bitLen = UInt64(msg.count) * 8
        msg.append(0x80)
        while msg.count % 64 != 56 { msg.append(0) }
        for i in (0..<8).reversed() { msg.append(UInt8((bitLen >> (8 * i)) & 0xff)) }
        for chunk in stride(from: 0, to: msg.count, by: 64) {
            var w = [UInt32](repeating: 0, count: 80)
            for i in 0..<16 {
                let o = chunk + i * 4
                w[i] = UInt32(msg[o]) << 24 | UInt32(msg[o + 1]) << 16
                    | UInt32(msg[o + 2]) << 8 | UInt32(msg[o + 3])
            }
            for i in 16..<80 {
                let x = w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16]
                w[i] = (x << 1) | (x >> 31)
            }
            var (a, b, c, d, e) = (h[0], h[1], h[2], h[3], h[4])
            for i in 0..<80 {
                let f: UInt32, k: UInt32
                switch i {
                case 0..<20: f = (b & c) | (~b & d); k = 0x5A827999
                case 20..<40: f = b ^ c ^ d; k = 0x6ED9EBA1
                case 40..<60: f = (b & c) | (b & d) | (c & d); k = 0x8F1BBCDC
                default: f = b ^ c ^ d; k = 0xCA62C1D6
                }
                let tmp = ((a << 5) | (a >> 27)) &+ f &+ e &+ k &+ w[i]
                e = d; d = c
                c = (b << 30) | (b >> 2)
                b = a; a = tmp
            }
            h[0] &+= a; h[1] &+= b; h[2] &+= c; h[3] &+= d; h[4] &+= e
        }
        var out = Data()
        for v in h { out.appendBE(v) }
        return out
    }
}

enum HMACSHA1 {
    static func mac(key: Data, message: Data) -> Data {
        var k = [UInt8](key)
        if k.count > 64 { k = [UInt8](SHA1.hash(Data(k))) }
        while k.count < 64 { k.append(0) }
        let inner = Data(k.map { $0 ^ 0x36 }) + message
        let outer = Data(k.map { $0 ^ 0x5c }) + SHA1.hash(inner)
        return SHA1.hash(outer)
    }
}
