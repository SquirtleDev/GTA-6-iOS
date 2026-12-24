import Foundation

// Linux harness for MediaProtocol: STUN/TURN codecs, MD5/SHA1/HMAC
// vectors, AU fragmentation/reassembly under loss+reorder+dupes,
// candidate coding, audio downmix. Run:
//   swiftc -O Services/MediaProtocol.swift Tests/media_harness.swift -o /tmp/media_harness && /tmp/media_harness
var failures = 0
func check(_ cond: Bool, _ name: String) {
    if cond { print("ok - \(name)") } else { failures += 1; print("FAIL - \(name)") }
}
func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }

// Crypto vectors (RFC 1321 / FIPS 180 / RFC 2202)
check(hex(MD5.hash(Data())) == "d41d8cd98f00b204e9800998ecf8427e", "md5 empty")
check(hex(MD5.hash(Data("abc".utf8))) == "900150983cd24fb0d6963f7d28e17f72", "md5 abc")
check(hex(MD5.hash(Data("The quick brown fox jumps over the lazy dog".utf8)))
      == "9e107d9d372bb6826bd81d3542a419d6", "md5 fox")
check(hex(SHA1.hash(Data("abc".utf8))) == "a9993e364706816aba3e25717850c26c9cd0d89d", "sha1 abc")
check(hex(SHA1.hash(Data())) == "da39a3ee5e6b4b0d3255bfef95601890afd80709", "sha1 empty")
check(hex(HMACSHA1.mac(key: Data(repeating: 0x0b, count: 20), message: Data("Hi There".utf8)))
      == "b617318655057264e28bc0b6fb378c8ef146be00", "hmac-sha1 rfc2202 case1")
check(hex(HMACSHA1.mac(key: Data("Jefe".utf8),
                        message: Data("what do ya want for nothing?".utf8)))
      == "effcdf6ae5eb2fa2d27416d5f184df9c259a7c79", "hmac-sha1 rfc2202 case2")

// STUN binding request/response roundtrip
let txn: [UInt8] = (0..<12).map { UInt8($0 * 7 + 1) }
let req = STUN.build(type: STUN.bindingRequest, transactionID: txn)
check(req.count == 20 && STUN.isSTUN(req), "stun binding request shape")
check(STUN.parse(req)?.type == STUN.bindingRequest, "stun parse type")
// Craft a success response with XOR-MAPPED-ADDRESS 203.0.113.7:54321
let xorVal = STUN.xorAddressValue(ip: "203.0.113.7", port: 54321)!
let resp = STUN.build(type: STUN.bindingSuccess, transactionID: txn,
                      attributes: [(0x0020, xorVal)])
let parsed = STUN.parse(resp)!
let mapped = STUN.xorAddress(parsed.attr(0x0020)!, transactionID: txn)!
check(mapped.ip == "203.0.113.7" && mapped.port == 54321, "xor-mapped-address roundtrip")
check(!STUN.isSTUN(Data([1, 2, 3])), "non-stun rejected")

// TURN allocate with long-term auth: structure + MI placement
let alloc = STUN.allocateRequest(transactionID: txn, username: "openrelayproject",
                                 realm: "openrelay.metered.ca", nonce: "abc123",
                                 password: "openrelayproject")
let allocParsed = STUN.parse(alloc)!
check(allocParsed.type == STUN.allocateRequest, "turn allocate type")
check(allocParsed.attr(0x0019) == Data([17, 0, 0, 0]), "turn requested-transport udp")
check(allocParsed.attr(0x0008)?.count == 20, "turn message-integrity present")
check(allocParsed.attr(0x0006).map { String(data: $0, encoding: .utf8) } == "openrelayproject",
      "turn username")
// Verify MI: HMAC over message with length including MI attr, key MD5(u:r:p)
let key = STUN.longTermKey(username: "openrelayproject",
                           realm: "openrelay.metered.ca", password: "openrelayproject")
let miInput = alloc.prefix(alloc.count - 24)
check(HMACSHA1.mac(key: key, message: Data(miInput)) == allocParsed.attr(0x0008)!,
      "turn MI verifies")
// Unauthenticated first allocate has no MI
let alloc1 = STUN.allocateRequest(transactionID: txn, username: nil, realm: nil,
                                  nonce: nil, password: "x")
check(STUN.parse(alloc1)?.attr(0x0008) == nil, "turn first allocate unauthenticated")
// Send/Data indication roundtrip
let payload = Data((0..<500).map { UInt8($0 & 0xff) })
let send = STUN.sendIndication(transactionID: txn, peerIP: "198.51.100.9",
                               peerPort: 49152, payload: payload)!
let dataMsg = STUN.build(type: STUN.dataIndication, transactionID: txn,
                         attributes: STUN.parse(send)!.attributes)
let unwrapped = STUN.parseDataIndication(STUN.parse(dataMsg)!)!
check(unwrapped.ip == "198.51.100.9" && unwrapped.port == 49152
      && unwrapped.payload == payload, "turn send/data indication roundtrip")

// Candidates
let cands = [MediaCandidate(kind: .host, ip: "192.168.1.5", port: 5000),
             MediaCandidate(kind: .srflx, ip: "203.0.113.7", port: 54321),
             MediaCandidate(kind: .relay, ip: "198.51.100.9", port: 49152)]
check(MediaCandidate.decodeList(MediaCandidate.encodeList(cands)) == cands,
      "candidate list roundtrip")
check(MediaCandidate(encoded: "bogus") == nil, "candidate garbage rejected")

// Keyframe detection
let h264IDR = Data([0, 0, 0, 1, 0x67, 0x42, 0, 0, 0, 1, 0x68, 0xce, 0, 0, 0, 1, 0x65, 0x88])
let h264P = Data([0, 0, 0, 1, 0x41, 0x9a])
check(MediaPacket.isKeyframe(annexB: h264IDR, codec: 0), "h264 idr detected")
check(!MediaPacket.isKeyframe(annexB: h264P, codec: 0), "h264 p-frame not keyframe")
let hevcIDR = Data([0, 0, 0, 1, 0x40, 0x01, 0, 0, 0, 1, 0x26, 0x01])  // VPS + IDR_W_RADL(19)
check(MediaPacket.isKeyframe(annexB: hevcIDR, codec: 1), "hevc idr detected")

// Fragment + reassemble: in-order, shuffled, duplicated
func makeAU(_ seed: UInt8, size: Int) -> Data {
    Data((0..<size).map { UInt8((Int(seed) + $0 * 31) & 0xff) })
}
let au1 = makeAU(3, size: 45000)   // keyframe, 45 frags
let au2 = makeAU(9, size: 8000)
let au3 = makeAU(17, size: 1200)
var frags: [MediaPacket.VideoFragment] = []
for (id, au, key) in [(UInt32(10), au1, true), (11, au2, false), (12, au3, false)] {
    frags += MediaPacket.fragmentVideo(au: au, codec: 0, keyframe: key,
                                       frameID: id, ptsMs: id * 16)
        .compactMap { MediaPacket.parseVideo($0) }
}
check(frags.allSatisfy { $0.payload.count <= MediaPacket.fragmentPayload },
      "fragments within mtu budget")
let reasm = AUReassembler()
var released: [AUReassembler.Frame] = []
// Deterministic shuffle + duplicate every 7th packet
var shuffled = frags.enumerated().sorted { ($0.offset * 2654435761) % 97 < ($1.offset * 2654435761) % 97 }
    .map(\.element)
shuffled += Array(frags.prefix(7))
var t = 1000.0
for f in shuffled { released += reasm.feed(f, now: t); t += 0.001 }
check(released.map(\.frameID) == [10, 11, 12], "reorder+dup releases in order")
check(released.first?.au == au1 && released.last?.au == au3, "reassembled bytes exact")
check(!reasm.needsKeyframe, "no keyframe needed after clean run")

// Loss: frame 11 loses a fragment -> skipped after timeout, 12 (P)
// dropped awaiting keyframe, 13 keyframe releases.
let reasm2 = AUReassembler()
var out2: [AUReassembler.Frame] = []
let au13 = makeAU(23, size: 3000)
var packets: [MediaPacket.VideoFragment] = []
packets += MediaPacket.fragmentVideo(au: au1, codec: 0, keyframe: true, frameID: 10, ptsMs: 0)
    .compactMap { MediaPacket.parseVideo($0) }
var f11 = MediaPacket.fragmentVideo(au: au2, codec: 0, keyframe: false, frameID: 11, ptsMs: 0)
    .compactMap { MediaPacket.parseVideo($0) }
f11.remove(at: 3)  // lost fragment
packets += f11
packets += MediaPacket.fragmentVideo(au: au3, codec: 0, keyframe: false, frameID: 12, ptsMs: 0)
    .compactMap { MediaPacket.parseVideo($0) }
t = 2000.0
for f in packets { out2 += reasm2.feed(f, now: t); t += 0.001 }
out2 += reasm2.tick(now: t + 0.4)   // head expires (jitter wait 0.35)
check(out2.map(\.frameID) == [10], "lost frame skipped, dependent P dropped")
check(reasm2.needsKeyframe, "needs keyframe after loss")
out2 += MediaPacket.fragmentVideo(au: au13, codec: 0, keyframe: true, frameID: 13, ptsMs: 0)
    .compactMap { MediaPacket.parseVideo($0) }
    .flatMap { reasm2.feed($0, now: t + 0.45) }
check(out2.map(\.frameID) == [10, 13], "keyframe recovers stream")

// Audio downmix: stereo 48k -> mono 24k, values averaged
var pcm = Data()
for i in 0..<480 {  // 10 ms stereo 48k
    var l = Int16(i * 10).littleEndian, r = Int16(i * 10 + 100).littleEndian
    withUnsafeBytes(of: &l) { pcm.append(contentsOf: $0) }
    withUnsafeBytes(of: &r) { pcm.append(contentsOf: $0) }
}
let (mono, rate) = MediaPacket.downmixMono(pcm: pcm, channels: 2, sampleRate: 48000)
check(rate == 24000 && mono.count == 240 * 2, "downmix shape 48k stereo -> 24k mono")
let firstSample = mono.withUnsafeBytes { Int16(littleEndian: $0.bindMemory(to: Int16.self)[0]) }
check(firstSample == 55, "downmix averages channels+pair")  // (0+100+10+110)/4
let (mono2, rate2) = MediaPacket.downmixMono(pcm: pcm, channels: 2, sampleRate: 44100)
check(rate2 == 44100 && mono2.count == 480 * 2, "non-divisible rate kept native")

// Audio packet roundtrip
let ap = MediaPacket.audioPacket(seq: 42, sampleRate: 24000, pcmMono16: mono)
let apParsed = MediaPacket.parseAudio(ap)!
check(apParsed.seq == 42 && apParsed.sampleRate == 24000 && apParsed.pcm == mono,
      "audio packet roundtrip")


// FEC: drop one fragment per group, parity recovers the frame
let fecAU = makeAU(31, size: 20000)
let fecPackets = MediaPacket.fragmentVideo(au: fecAU, codec: 0, keyframe: true,
                                           frameID: 40, ptsMs: 0, fecEnabled: true)
let fecReasm = AUReassembler()
var fecOut: [AUReassembler.Frame] = []
var droppedData = 0
for packet in fecPackets {
    if let f = MediaPacket.parseVideo(packet) {
        if f.index % 8 == 3 { droppedData += 1; continue }  // lose 1/group
        fecOut += fecReasm.feed(f, now: 3000)
    } else if let f = MediaPacket.parseFEC(packet) {
        fecOut += fecReasm.feedFEC(f, now: 3000)
    }
}
check(droppedData > 0 && fecOut.count == 1 && fecOut.first?.au == fecAU,
      "fec recovers one lost fragment per group")

// Rumble packet roundtrip (guest vibration forwarding)
let rp = MediaPacket.rumblePacket(seq: 77, left: 200, right: 90)
let rpParsed = MediaPacket.parseRumble(rp)!
check(rpParsed.seq == 77 && rpParsed.left == 200 && rpParsed.right == 90,
      "rumble packet roundtrip")
check(MediaPacket.parseRumble(Data([8, 0, 1])) == nil, "short rumble rejected")
check(MediaPacket.parseRumble(ap) == nil, "audio packet not rumble")


// v1.45 diag/reset golden packets + fragment variants +
// reassembler tick expiry / keyframe jump / params cache.
let diag = MediaPacket.diagPacket(
    stage: 2, codec: 1, hasFirstFrame: false,
    decoderRejected: true, fragments: 100, released: 3,
    decoded: 0, partials: 1, missing: 40, paramsMask: 7,
    enhancerActive: true, lastError: 1)
check(diag.count == 25 && diag[0] == 9, "diag packet shape")
let diagParsed = MediaPacket.parseDiag(diag)!
check(diagParsed.fragments == 100 && diagParsed.released == 3
      && diagParsed.decoded == 0 && diagParsed.missing == 40
      && diagParsed.paramsMask == 7 && !diagParsed.hasFirstFrame,
      "diag packet roundtrip")
check(MediaPacket.resetPacket() == Data([10, 1]),
      "reset packet golden")
for payload in [1000, 700, 500] {
    let au = makeAU(19, size: 5000)
    let packets = MediaPacket.fragmentVideo(
        au: au, codec: 1, keyframe: true, frameID: 9,
        ptsMs: 1, fecEnabled: true, payloadSize: payload)
    let r = AUReassembler()
    var out: [AUReassembler.Frame] = []
    for packet in packets.reversed() {
        if let f = MediaPacket.parseVideo(packet) {
            check(f.payload.count <= payload,
                  "fragment payload \(payload)")
            out += r.feed(f, now: 4000)
        } else if let f = MediaPacket.parseFEC(packet) {
            out += r.feedFEC(f, now: 4000)
        }
    }
    check(out.count == 1 && out.first?.au == au,
          "reassemble payload \(payload) reversed")
}
// Incomplete head expires on tick even with no later
// complete frame; then a keyframe releases.
let tickR = AUReassembler()
var paramsSeen = 0
tickR.onCompleteAU = { _, _ in paramsSeen += 1 }
let headPackets = MediaPacket.fragmentVideo(
    au: makeAU(1, size: 3000), codec: 1, keyframe: false,
    frameID: 1, ptsMs: 0, fecEnabled: false)
_ = tickR.feed(MediaPacket.parseVideo(headPackets[0])!, now: 0)
_ = tickR.tick(now: 10)
check(tickR.partialCount == 0, "incomplete head tick-expires")
let kfPackets = MediaPacket.fragmentVideo(
    au: makeAU(19, size: 2000), codec: 1, keyframe: true,
    frameID: 2, ptsMs: 0, fecEnabled: false)
var kfOut: [AUReassembler.Frame] = []
for packet in kfPackets {
    kfOut += tickR.feed(MediaPacket.parseVideo(packet)!, now: 11)
}
check(kfOut.count == 1 && paramsSeen >= 1,
      "keyframe after expiry + params callback")
// ACK golden: decoded count, not released.
let ack = MediaPacket.ackPacket(lastFrame: 9, framesReceived: 0)
check(ack == Data([4, 0, 0, 0, 9, 0, 0, 0, 0]),
      "ack golden decoded-zero")

let trig = MediaPacket.triggerPacket(
    seq: 5, typeLeft: 1, typeRight: 2, intensity: 1,
    left: [0, 10, 20, 30, 40, 50, 60, 70, 80, 255],
    right: [255, 80, 70, 60, 50, 40, 30, 20, 10, 0])
check(trig.count == 28 && trig[0] == 11, "trigger packet shape")
let trigParsed = MediaPacket.parseTrigger(trig)!
check(trigParsed.seq == 5 && trigParsed.typeLeft == 1
      && trigParsed.typeRight == 2
      && trigParsed.left[9] == 255
      && trigParsed.right[0] == 255 && !trigParsed.isOff,
      "trigger packet roundtrip")
check(MediaPacket.parseTrigger(Data([11, 0])) == nil,
      "short trigger rejected")

print(failures == 0 ? "ALL PASS" : "\(failures) FAILURES")
exit(failures == 0 ? 0 : 1)
