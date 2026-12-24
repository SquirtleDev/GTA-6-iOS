import Foundation

// MARK: - Guest relay protocol (M5 phase 1)
//
// Free infrastructure only, no paid VPS: signaling + guest input ride a
// public MQTT brokers over secure WebSocket (Mosquitto, HiveMQ and
// EMQX free public brokers), all hooked up simultaneously and raced:
// every message is published to all connected brokers and whichever
// delivers first wins, duplicates dropped by message id. (Racing to a
// single broker per phone would break rendezvous — host and guest
// could pick different brokers and never meet.) The topic is a hash
// of the join code and every payload is
// ChaChaPoly-encrypted with a code-derived key (see RelayService), so
// the broker only ever sees ciphertext on an unguessable topic. Anyone
// WITH the code can join the topic — that's the point of the code —
// but input is only accepted from the one guest the host approved.
//
// Scope: join code -> host approval popup -> queue (max 10 waiting) ->
// guest controller input injected into the host's Chiaki session.
// Phase 2 adds video+audio: media candidates/IDR requests ride this
// signaling, the media itself is P2P UDP (MediaRelay/MediaProtocol).
// Voice chat is still not relayed.

/// One relay message (JSON, then encrypted before publish).
struct RelayMessage: Codable, Equatable {
    var v: Int = 1
    var type: String            // host-hello, guest-request, approve, deny,
                                // input, host-state, leave, bye, ping, pong
    var from: String            // sender session id
    var to: String? = nil       // target session id when directed
    var name: String? = nil     // display name (guest request / host hello)
    var position: Int? = nil    // queue position (0 = active player)
    var buttons: UInt32? = nil  // input: ControllerState fields
    var lx: Int16? = nil; var ly: Int16? = nil
    var rx: Int16? = nil; var ry: Int16? = nil
    var l2: UInt8? = nil; var r2: UInt8? = nil
    var tpx: Int16? = nil; var tpy: Int16? = nil  // touchpad finger
    var tpa: Bool? = nil
    var gid: String? = nil     // stable guest device id (ban list)
    var ts: Double = Date().timeIntervalSince1970
    var mid: String? = nil      // per-message id, dedupes broker race
    var cand: String? = nil     // media-candidates: encoded ICE-lite list
    var perm: String? = nil     // approve: "View"/"Control"
    var lowLat: Bool? = nil     // approve: host Low Latency Mode
    // Watch on Discord + queue snapshot (approve/host-hello).
    // All optional: old hosts omit them, old guests ignore them.
    // discordURL is "" when the host cleared it, nil from old
    // hosts. Never carries the join code (see DiscordWatchURL).
    var discordURL: String? = nil
    var activeName: String? = nil        // who is playing now
    var queueNames: [String]? = nil      // waiting names, in order
    var queueAway: [Bool]? = nil         // parallel to queueNames
    var turnEndsAt: Double? = nil        // active turn deadline (epoch)
    var takeover: Bool? = nil            // host has control right now
    var streamPreset: String? = nil      // host quality preset label
    var readyBy: Double? = nil           // ready-check deadline (epoch)
    var notice: String? = nil            // e.g. skipped/away explanation
}

struct RelayGuest: Identifiable, Equatable {
    var id: String
    var name: String
    var away: Bool = false
    /// Stable device id across launches (session id rotates);
    /// ban list keys on this. Falls back to session id for
    /// old builds that don't send it.
    var deviceID: String = ""
    var requestedAt: Date = Date()
}

/// Host-side queue: one active player + up to 10 waiting. Pure logic,
/// unit-tested on Linux (Tests/relay_harness.swift).
struct RelayQueue: Equatable {
    static let maxWaiting = 10
    private(set) var active: RelayGuest?
    private(set) var waiting: [RelayGuest] = []
    private(set) var pending: [RelayGuest] = []   // awaiting host decision

    var isFull: Bool { waiting.count >= Self.maxWaiting && active != nil }

    /// New request. Returns false if already known or queue full.
    mutating func request(_ guest: RelayGuest) -> Bool {
        if active?.id == guest.id || waiting.contains(where: { $0.id == guest.id })
            || pending.contains(where: { $0.id == guest.id }) { return false }
        if isFull { return false }
        pending.append(guest)
        return true
    }

    /// Host approved: becomes active if free, else queues.
    /// Returns queue position (0 = active, 1...10 waiting) or nil.
    mutating func approve(id: String) -> Int? {
        guard let i = pending.firstIndex(where: { $0.id == id }) else { return nil }
        let guest = pending.remove(at: i)
        if active == nil { active = guest; return 0 }
        if waiting.count < Self.maxWaiting { waiting.append(guest); return waiting.count }
        return nil
    }

    mutating func deny(id: String) { pending.removeAll { $0.id == id } }

    /// Remove a guest anywhere; promotes next waiting to active.
    /// Returns the newly promoted guest, if any.
    @discardableResult
    mutating func remove(id: String, autoPromote: Bool = true) -> RelayGuest? {
        pending.removeAll { $0.id == id }
        waiting.removeAll { $0.id == id }
        if active?.id == id {
            active = (autoPromote && !waiting.isEmpty) ? waiting.removeFirst() : nil
            return active
        }
        return nil
    }

    /// Manual promotion (Auto Next Guest off): next waiting
    /// becomes active. Returns them, if any.
    mutating func promoteNext() -> RelayGuest? {
        guard active == nil, !waiting.isEmpty else { return nil }
        active = waiting.removeFirst()
        return active
    }

    func isPending(id: String) -> Bool { pending.contains { $0.id == id } }

    /// Persistent spot reclaim: same stable device id, new session
    /// id (app relaunched). Swaps the session id in place, keeps
    /// the exact position, clears away. Returns position or nil.
    mutating func reclaim(deviceID: String, newID: String, name: String) -> Int? {
        guard !deviceID.isEmpty else { return nil }
        if active?.deviceID == deviceID {
            active?.id = newID; active?.name = name; active?.away = false
            return 0
        }
        if let i = waiting.firstIndex(where: { $0.deviceID == deviceID }) {
            waiting[i].id = newID; waiting[i].name = name
            waiting[i].away = false
            return i + 1
        }
        if let i = pending.firstIndex(where: { $0.deviceID == deviceID }) {
            pending[i].id = newID; pending[i].name = name
            return nil   // still awaiting host decision
        }
        return nil
    }

    func hasDevice(_ deviceID: String) -> Bool {
        !deviceID.isEmpty && (active?.deviceID == deviceID
            || waiting.contains { $0.deviceID == deviceID }
            || pending.contains { $0.deviceID == deviceID })
    }

    /// Ready-check missed: active guest goes back to the FRONT of
    /// waiting (next spot retained), marked away, next promotes.
    /// Returns the newly promoted guest, if any.
    mutating func requeueActiveToFront() -> RelayGuest? {
        guard var skipped = active else { return nil }
        skipped.away = true
        active = waiting.isEmpty ? nil : waiting.removeFirst()
        waiting.insert(skipped, at: 0)
        if waiting.count > Self.maxWaiting { waiting.removeLast() }
        return active
    }

    mutating func setAway(id: String, away: Bool) {
        if active?.id == id { active?.away = away }
        for i in waiting.indices where waiting[i].id == id {
            waiting[i].away = away
        }
    }

    func position(of id: String) -> Int? {
        if active?.id == id { return 0 }
        if let i = waiting.firstIndex(where: { $0.id == id }) { return i + 1 }
        return nil
    }
}

// MARK: - Minimal MQTT 3.1.1 codec (QoS 0, over WebSocket)
//
// Only what the relay needs: CONNECT, SUBSCRIBE, PUBLISH, PINGREQ out;
// CONNACK, SUBACK, PUBLISH, PINGRESP in. Pure bytes, Linux-tested.

enum MQTTCodec {
    static func remainingLength(_ n: Int) -> [UInt8] {
        var out: [UInt8] = []
        var x = n
        repeat {
            var b = UInt8(x % 128)
            x /= 128
            if x > 0 { b |= 0x80 }
            out.append(b)
        } while x > 0
        return out
    }

    private static func utf8(_ s: String) -> [UInt8] {
        let bytes = Array(s.utf8)
        return [UInt8(bytes.count >> 8), UInt8(bytes.count & 0xff)] + bytes
    }

    private static func packet(_ header: UInt8, _ body: [UInt8]) -> Data {
        Data([header] + remainingLength(body.count) + body)
    }

    static func connect(clientID: String, keepAlive: UInt16 = 30) -> Data {
        var body = utf8("MQTT") + [4, 0x02]   // v3.1.1, clean session
        body += [UInt8(keepAlive >> 8), UInt8(keepAlive & 0xff)]
        body += utf8(clientID)
        return packet(0x10, body)
    }

    static func subscribe(packetID: UInt16, topic: String) -> Data {
        var body: [UInt8] = [UInt8(packetID >> 8), UInt8(packetID & 0xff)]
        body += utf8(topic) + [0]             // QoS 0
        return packet(0x82, body)
    }

    static func publish(topic: String, payload: Data) -> Data {
        packet(0x30, utf8(topic) + [UInt8](payload))
    }

    static func pingreq() -> Data { Data([0xC0, 0x00]) }
    static func disconnect() -> Data { Data([0xE0, 0x00]) }

    enum Packet: Equatable {
        case connack(accepted: Bool)
        case suback
        case publish(topic: String, payload: Data)
        case pingresp
        case other(UInt8)
    }

    /// Incremental parser: append bytes, drain complete packets.
    struct Parser {
        private var buffer: [UInt8] = []
        mutating func feed(_ data: Data) -> [Packet] {
            buffer += [UInt8](data)
            var out: [Packet] = []
            while let (packet, consumed) = next() {
                out.append(packet)
                buffer.removeFirst(consumed)
            }
            return out
        }
        private func next() -> (Packet, Int)? {
            guard buffer.count >= 2 else { return nil }
            var multiplier = 1, length = 0, idx = 1
            while true {
                guard idx < buffer.count else { return nil }
                let b = buffer[idx]; idx += 1
                length += Int(b & 0x7f) * multiplier
                if b & 0x80 == 0 { break }
                multiplier *= 128
                if multiplier > 128 * 128 * 128 { return (.other(buffer[0]), buffer.count) }
            }
            guard buffer.count >= idx + length else { return nil }
            let body = Array(buffer[idx..<(idx + length)])
            let type = buffer[0] >> 4
            let packet: Packet
            switch type {
            case 2: packet = .connack(accepted: body.count >= 2 && body[1] == 0)
            case 9: packet = .suback
            case 13: packet = .pingresp
            case 3:
                guard body.count >= 2 else { packet = .other(type); break }
                let tlen = Int(body[0]) << 8 | Int(body[1])
                guard body.count >= 2 + tlen else { packet = .other(type); break }
                let topic = String(bytes: body[2..<(2 + tlen)], encoding: .utf8) ?? ""
                packet = .publish(topic: topic, payload: Data(body[(2 + tlen)...]))
            default: packet = .other(type)
            }
            return (packet, idx + length)
        }
    }
}
