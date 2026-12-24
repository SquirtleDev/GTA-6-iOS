import Foundation

// Linux harness: DiscordWatchURL validation/deep-link, RelayQueue
// capacity 10, RelayMessage backward compatibility (old host ->
// new guest, new host -> old guest). Run:
//   cp Tests/discord_watch_harness.swift /tmp/main.swift
//   swiftc -O SquirtleRemotePlay/Services/DiscordWatch.swift \
//     SquirtleRemotePlay/Services/QueueSpot.swift \
//     SquirtleRemotePlay/Services/RelayProtocol.swift \
//     /tmp/main.swift -o /tmp/discord_watch_harness \
//     && /tmp/discord_watch_harness
var failures = 0
func check(_ cond: Bool, _ name: String) {
    if cond { print("ok - \(name)") } else { failures += 1; print("FAIL - \(name)") }
}

// Valid links
check(DiscordWatchURL.validated(
    "https://discord.com/channels/123456789012345678/123456789012345679") != nil,
    "voice channel link valid")
check(DiscordWatchURL.validated("https://discord.gg/squirtleplay") != nil,
      "invite fallback valid")
check(DiscordWatchURL.validated("https://discord.com/invite/squirtleplay") != nil,
      "discord.com invite valid")
check(DiscordWatchURL.validated(
    "https://www.discord.com/channels/123456789012345678/123456789012345679") != nil,
    "www channel link valid")

// Query/fragment stripped: join code can never ride along
let stripped = DiscordWatchURL.normalizedString(
    "https://discord.gg/squirtleplay?code=12345678#12345678")
check(stripped == "https://discord.gg/squirtleplay",
      "query+fragment stripped (\(stripped ?? "nil"))")

// Invalid links
for bad in ["http://discord.gg/squirtleplay",
            "https://evil.com/channels/123456789012345678/123456789012345679",
            "https://discord.com.evil.com/channels/123456789012345678/123456789012345679",
            "https://discord.gg/",
            "https://discord.com/channels/abc/def",
            "https://discord.com/settings",
            "discord://discord.com/channels/123456789012345678/123456789012345679",
            "https://user:pass@discord.gg/squirtleplay",
            "https://discord.gg:8443/squirtleplay",
            "", "   ", "not a url"] {
    check(DiscordWatchURL.validated(bad) == nil, "rejected: \(bad)")
}
check(DiscordWatchURL.validated(nil) == nil, "nil rejected")

// Deep link
let web = DiscordWatchURL.validated(
    "https://discord.com/channels/123456789012345678/123456789012345679")!
check(DiscordWatchURL.appDeepLink(for: web)?.absoluteString ==
      "discord://discord.com/channels/123456789012345678/123456789012345679",
      "app deep link built")

// Queue capacity: 1 active + 10 waiting, 12th guest full
var q = RelayQueue()
check(RelayQueue.maxWaiting == 10, "maxWaiting is 10")
var positions: [Int?] = []
for i in 0..<11 {
    let g = RelayGuest(id: "g\(i)", name: "Guest\(i)")
    check(q.request(g), "request \(i) accepted")
    positions.append(q.approve(id: g.id))
}
check(positions == [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10],
      "positions 0 active + 1...10 waiting (\(positions))")
check(q.isFull, "queue full at 10 waiting")
check(!q.request(RelayGuest(id: "g11", name: "Late")), "12th guest rejected (queue full)")
check(q.position(of: "g10") == 10, "position 10 renders")
let promoted = q.remove(id: "g0")
check(promoted?.id == "g1" && q.position(of: "g10") == 9,
      "promotion shifts queue up")

// Protocol backward compatibility
let enc = JSONEncoder(); let dec = JSONDecoder()
// Old host message (no discord/queue fields) -> new guest
let oldJSON = #"{"v":1,"type":"approve","from":"host1","to":"me","position":4,"perm":"Control","ts":1}"#
let fromOld = try! dec.decode(RelayMessage.self, from: Data(oldJSON.utf8))
check(fromOld.discordURL == nil && fromOld.queueNames == nil
      && fromOld.position == 4, "old host message decodes, new fields nil")
// New host message -> old guest struct (unknown keys ignored)
struct LegacyMessage: Codable {
    var v: Int; var type: String; var from: String
    var to: String?; var position: Int?; var perm: String?; var ts: Double
}
let newMsg = RelayMessage(type: "approve", from: "host1", to: "me",
                          position: 4, perm: "Control",
                          discordURL: "https://discord.gg/squirtleplay",
                          activeName: "PlayerOne",
                          queueNames: ["A", "B", "C", "D"])
let newData = try! enc.encode(newMsg)
let legacy = try! dec.decode(LegacyMessage.self, from: newData)
check(legacy.position == 4 && legacy.perm == "Control",
      "new host message decodes on old guest")
let roundTrip = try! dec.decode(RelayMessage.self, from: newData)
check(roundTrip.discordURL == "https://discord.gg/squirtleplay"
      && roundTrip.activeName == "PlayerOne"
      && roundTrip.queueNames == ["A", "B", "C", "D"],
      "new fields round-trip")
// Cleared link is "" (distinct from old-host nil)
let cleared = RelayMessage(type: "host-hello", from: "host1", discordURL: "")
let clearedRT = try! dec.decode(RelayMessage.self,
                                from: try! enc.encode(cleared))
check(clearedRT.discordURL == "" &&
      DiscordWatchURL.validated(clearedRT.discordURL) == nil,
      "cleared link hides button")

// Persistent spot reclaim: same device, new session, same position
var rq = RelayQueue()
for i in 0..<4 {
    let g = RelayGuest(id: "s\(i)", name: "P\(i)", deviceID: "dev\(i)")
    _ = rq.request(g); _ = rq.approve(id: g.id)
}
rq.setAway(id: "s2", away: true)
check(rq.reclaim(deviceID: "dev2", newID: "s2-new", name: "P2") == 2,
      "reclaim keeps queue position 2")
check(rq.waiting[1].id == "s2-new" && !rq.waiting[1].away,
      "reclaim swaps session + clears away")
check(rq.reclaim(deviceID: "dev0", newID: "s0-new", name: "P0") == 0,
      "reclaim active position 0")
check(rq.reclaim(deviceID: "nobody", newID: "x", name: "X") == nil,
      "unknown device cannot reclaim")

// Ready-check missed: active -> front of queue, away, next promotes
var mq = RelayQueue()
for i in 0..<3 {
    let g = RelayGuest(id: "m\(i)", name: "M\(i)", deviceID: "md\(i)")
    _ = mq.request(g); _ = mq.approve(id: g.id)
}
let promotedAfterMiss = mq.requeueActiveToFront()
check(promotedAfterMiss?.id == "m1", "ready miss promotes next")
check(mq.waiting.first?.id == "m0" && mq.waiting.first?.away == true,
      "skipped guest keeps next spot, marked away")
check(mq.position(of: "m0") == 1, "skipped guest is queue #1")

// Turn timer
check(TurnTimer.remaining(endsAt: 1000, now: 940) == 60, "timer remaining")
check(TurnTimer.isLastMinute(endsAt: 1000, now: 950), "last minute warning on")
check(!TurnTimer.isLastMinute(endsAt: 1000, now: 900), "last minute warning off")
check(TurnTimer.text(endsAt: 1000, now: 875) == "2:05 left", "timer text")
check(TurnTimer.text(endsAt: nil, now: 0) == nil, "no timer = no text")

// Quality presets
check(StreamQualityPreset.playerPriority.quality == "1080p60", "preset player priority")
check(StreamQualityPreset.balanced.quality == "1080p30", "preset balanced")
check(StreamQualityPreset.discordQuality.quality == "720p30", "preset discord quality")
check(StreamQualityPreset.allCases.map(\.rawValue) ==
      ["Player Priority", "Balanced", "Discord Quality"], "preset labels")

// Saved spot freshness + coding
let spot = GuestQueueSpot(code: "12345678", hostName: "Host",
                          displayName: "Me", position: 3)
let spotRT = try! dec.decode(GuestQueueSpot.self,
                             from: try! enc.encode(spot))
check(spotRT == spot && spot.isFresh, "queue spot round-trips fresh")
let stale = GuestQueueSpot(code: "12345678", hostName: "Host",
                           displayName: "Me", position: 3,
                           savedAt: Date().addingTimeInterval(-3 * 3600))
check(!stale.isFresh, "stale spot expires")

// New protocol fields backward compat
let full = RelayMessage(type: "approve", from: "h", to: "me", position: 0,
                        discordURL: "https://discord.gg/squirtleplay",
                        activeName: "P", queueNames: ["A"],
                        queueAway: [true], turnEndsAt: 9999,
                        takeover: true, streamPreset: "Balanced",
                        readyBy: 8888, notice: "Skipped")
let fullRT = try! dec.decode(RelayMessage.self, from: try! enc.encode(full))
check(fullRT.turnEndsAt == 9999 && fullRT.takeover == true
      && fullRT.streamPreset == "Balanced" && fullRT.readyBy == 8888
      && fullRT.queueAway == [true], "timer/takeover/preset/ready fields round-trip")
let fullLegacy = try! dec.decode(LegacyMessage.self, from: try! enc.encode(full))
check(fullLegacy.position == 0, "full message decodes on old guest")

print(failures == 0 ? "ALL PASS" : "\(failures) FAILURES")
exit(failures == 0 ? 0 : 1)
