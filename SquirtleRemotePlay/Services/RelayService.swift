import Foundation
import SwiftUI
import CryptoKit
import UIKit
import UserNotifications

// MARK: - Guest relay service (M5 phase 1: signaling/approval/input)
//
// See RelayProtocol.swift for the wire design. Host listens on the
// join-code topic whenever the app is open with a code set, so a guest
// entering the code actually reaches the host (approval popup).
// Guest sends a request, host approves/denies, queue max 10 waiting, the
// active guest's controller input is injected into the host session.
// Video+audio relay: MediaRelay (P2P UDP, candidates signaled
// here). Voice chat is not relayed yet.

@MainActor
final class RelayService: ObservableObject {
    static let shared = RelayService()

    enum HostState: Equatable { case off, connecting, listening, error(String) }
    enum GuestState: Equatable {
        case idle, connecting, requesting, queued(Int), readyCheck, active, denied, noHost, error(String)
    }

    @Published var hostState: HostState = .off
    @Published var guestState: GuestState = .idle
    @Published var queue = RelayQueue()
    @Published var guestLatencyMs: Int?
    /// Fastest broker to answer the race (first SUBACK), for status.
    @Published var fastestBroker: String?
    /// First guest awaiting the host's decision (drives approval popup).
    var pendingGuest: RelayGuest? { queue.pending.first }

    /// Set by the app: current settings (blocked buttons, guest input…).
    var settingsProvider: (() -> AppSettings)?
    /// Set by the app: inject approved guest input into the session.
    var onGuestInput: ((ControllerState) -> Void)?
    /// Set by the app: host diagnostics -> stream log (guest input
    /// accepted/dropped, so a dead guest path is visible, not silent).
    var onHostLog: ((String) -> Void)?
    /// Guest side: input packets actually published (status pill).
    @Published var guestInputsSent = 0
    /// Media signaling (candidates / IDR) rides the same MQTT
    /// clients; MediaRelay installs this handler. Bool = host side.
    var onMediaSignal: ((RelayMessage, Bool) -> Void)?
    var relaySessionID: String { sessionID }
    /// Host's session id, learned from approve/host-hello (guest).
    private(set) var hostSessionID: String?
    /// Host-granted permission learned from approve (guest UI
    /// hides controls in View-only).
    @Published var guestPermissionGranted: GuestPermission = .control
    /// Watch on Discord (guest): host's validated Discord stream
    /// link, learned from approve/host-hello. Nil = host hasn't
    /// set one (or old host). Queue snapshot names ride along.
    @Published var hostDiscordWatchURL: URL?
    @Published var queueActiveName: String?
    @Published var queueWaitingNames: [String] = []
    @Published var queueAwayFlags: [Bool] = []
    /// Turn timer / takeover / preset / notice (guest, from host).
    @Published var turnEndsAt: Double?
    @Published var hostTakeoverActive = false
    @Published var streamPresetLabel: String?
    @Published var hostNotice: String?
    @Published var readyBy: Double?
    /// Persistent queue spot saved on this device (guest).
    @Published var savedQueueSpot: GuestQueueSpot?
    /// Input viewer data (host): last accepted guest input state,
    /// mirrored for the host clean-stream overlay / Host tab.
    @Published var lastGuestInputState: ControllerState = .idle
    @Published var lastGuestInputMirrorAt: Date?
    /// Host-side turn deadline for the active guest.
    @Published var hostTurnEndsAt: Date?
    /// Set by the app: persist a ban (SettingsStore.banGuest).
    var onBanGuest: ((String, String) -> Void)?
    /// Stable guest identity for the ban list: random UUID kept
    /// in UserDefaults, sent only inside the encrypted relay.
    static var guestDeviceID: String {
        let key = "squirtleRemotePlay.guestDeviceID"
        if let existing = UserDefaults.standard.string(forKey: key) {
            return existing
        }
        let fresh = UUID().uuidString
        UserDefaults.standard.set(fresh, forKey: key)
        return fresh
    }
    var displayName: String {
        settingsProvider?().displayNameValue ?? UIDevice.current.name
    }
    private var sessionTimerTask: Task<Void, Never>?
    private var readyTask: Task<Void, Never>?
    private var pendingReadyID: String?
    private var pendingReadyDeadline: Date?
    private var lastSeenByGuest: [String: Date] = [:]
    private var awaySweepTask: Task<Void, Never>?
    private var activeSince: Date?
    private var timedGuestID: String?
    private var reconnectTask: Task<Void, Never>?
    private var reconnectAttempts = 0
    /// Failed manual joins cool down (JoinAttemptThrottle);
    /// reconnect/reclaim bypass it. Host side: recently denied
    /// devices can't re-trigger the approval popup for 30 s.
    private var joinThrottle = JoinAttemptThrottle()
    private var deniedAtByDevice: [String: Date] = [:]
    /// User explicitly left/denied: never auto-reconnect.
    private var guestIntentionalExit = false

    func sendMediaSignal(_ msg: RelayMessage, asHost: Bool) {
        (asHost ? hostClient : guestClient)?.send(msg)
    }

    /// Keep the media session matched to the active guest: start
    /// forwarding when someone is active, stop when nobody is.
    /// MediaRelay.startHost no-ops for the same guest, so calling
    /// this after every queue change never disrupts a live path.
    private func syncHostMedia() {
        // Active player + first 3 queued watchers get media
        // (view-only); queue spots 4-10 are status + Watch on
        // Discord only, so a full 10 queue can't tank host upload
        // with 11 video copies. Input stays gated to active.
        let ids = ([queue.active].compactMap { $0 }
                   + Array(queue.waiting.prefix(3))).map(\.id)
        if let hostCode, !ids.isEmpty {
            MediaRelay.shared.syncHostGuests(code: hostCode, guestIDs: ids)
        } else {
            MediaRelay.shared.stopHost()
        }
        armSessionTimer()
    }

    /// Session Timer / Auto-Kick: active guest is kicked after
    /// the configured minutes (waiting guests unaffected).
    private func armSessionTimer() {
        sessionTimerTask?.cancel(); sessionTimerTask = nil
        guard let active = queue.active else {
            activeSince = nil; timedGuestID = nil; hostTurnEndsAt = nil; return
        }
        if timedGuestID != active.id {
            timedGuestID = active.id; activeSince = Date()
        }
        let minutes = TurnTimer.validatedMinutes(
            settingsProvider?().sessionTimerMinutes ?? 60)
        let deadline = (activeSince ?? Date()).addingTimeInterval(Double(minutes) * 60)
        hostTurnEndsAt = deadline
        let wait = max(1, deadline.timeIntervalSinceNow)
        let id = active.id
        sessionTimerTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard let self, !Task.isCancelled, self.queue.active?.id == id else { return }
            self.onHostLog?("session timer: \(minutes) min up — auto-kicking \(self.queue.active?.name ?? "guest")")
            self.kick(id: id, force: true)
        }
    }

    /// Session timer minutes changed (typed or preset): applies
    /// to the ACTIVE turn right away — deadline recomputes from
    /// when the turn started and guests get the new turnEndsAt
    /// countdown immediately. No active guest = next turn uses it.
    func applySessionTimerChange() {
        guard queue.active != nil else { return }
        armSessionTimer()
        broadcastPositions()
        publishHostHello()
        onHostLog?("session timer now \(TurnTimer.validatedMinutes(settingsProvider?().sessionTimerMinutes ?? 60)) min — active turn deadline updated")
    }

    /// Host extends the active turn (Host tab EXTEND +5).
    func extendTurn(minutes: Int = 5) {
        guard queue.active != nil else { return }
        activeSince = (activeSince ?? Date())
            .addingTimeInterval(Double(minutes) * 60)
        armSessionTimer()
        broadcastPositions()
        onHostLog?("turn extended +\(minutes) min")
    }

    /// Ready-check: promoted guest has 60 s to tap Ready.
    /// Input stays gated until they do. Missed = back to front
    /// of queue (next spot retained, marked away), next promotes.
    private func startReadyCheck(for guest: RelayGuest) {
        readyTask?.cancel()
        pendingReadyID = guest.id
        pendingReadyDeadline = Date().addingTimeInterval(60)
        sendApprove(to: guest.id, position: 0)
        broadcastPositions()
        let id = guest.id
        readyTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            guard let self, !Task.isCancelled,
                  self.pendingReadyID == id,
                  self.queue.active?.id == id else { return }
            self.pendingReadyID = nil; self.pendingReadyDeadline = nil
            self.onHostLog?("ready-check missed by \(guest.name) — skipped, next spot kept")
            let skippedID = id
            let promoted = self.queue.requeueActiveToFront()
            self.onGuestInput?(.idle)
            // Tell the skipped guest exactly what happened.
            self.hostClient?.send(RelayMessage(
                type: "approve", from: self.sessionID, to: skippedID,
                name: self.displayName,
                position: self.queue.position(of: skippedID) ?? 1,
                perm: self.settingsProvider?().guestPermission.rawValue,
                discordURL: self.hostDiscordURLString,
                activeName: self.queue.active?.name,
                queueNames: self.queueSnapshotNames,
                queueAway: self.queue.waiting.map(\.away),
                notice: "Skipped — you weren't ready. Next spot kept."))
            if let promoted { self.startReadyCheck(for: promoted) }
            self.broadcastPositions()
            self.syncHostMedia()
        }
    }

    private func clearReadyCheck() {
        readyTask?.cancel(); readyTask = nil
        pendingReadyID = nil; pendingReadyDeadline = nil
    }

    /// Guest tapped Ready (guest side).
    func confirmReady() {
        guard guestState == .readyCheck else { return }
        guestClient?.send(RelayMessage(type: "ready", from: sessionID))
        guestState = .active
        readyBy = nil
        hostNotice = nil
    }

    private let sessionID = UUID().uuidString
    private var hostCode: String?
    private var guestCode: String?
    private var hostClient: MQTTClient?
    private var guestClient: MQTTClient?
    private var guestRequestSentAt: Date?
    private var guestTimeoutTask: Task<Void, Never>?
    private var lastInputSent = Date.distantPast
    private var lastInputState: ControllerState = .idle
    private var guestHeartbeatTask: Task<Void, Never>?
    private var hostInputWatchdog: Task<Void, Never>?
    private var lastGuestInputAt = Date.distantPast
    private var guestInputCount = 0
    private var lastGuestInputLog = Date.distantPast
    private var lastGuestDropLog = Date.distantPast
    private var lastLoggedGuestButtons: UInt32 = 0

    private init() {
        if let d = UserDefaults.standard.data(forKey: Self.spotKey),
           var spot = try? JSONDecoder().decode(GuestQueueSpot.self, from: d),
           spot.isFresh,
           let code = JoinCode.canonicalize(spot.code) {
            spot.code = code   // canonical numeric (legacy kept)
            savedQueueSpot = spot
        }
    }
    private static let spotKey = "squirtleRemotePlay.queueSpot"
    private func saveSpot(position: Int, hostName: String) {
        guard let guestCode else { return }
        let spot = GuestQueueSpot(code: guestCode, hostName: hostName,
                                  displayName: displayName,
                                  position: position)
        savedQueueSpot = spot
        if let d = try? JSONEncoder().encode(spot) {
            UserDefaults.standard.set(d, forKey: Self.spotKey)
        }
    }
    private func clearSpot() {
        savedQueueSpot = nil
        UserDefaults.standard.removeObject(forKey: Self.spotKey)
    }
    /// Resume a saved queue spot: rejoin the same host; the host
    /// reclaims our exact position by stable device UUID.
    func resumeQueueSpot() {
        guard let spot = savedQueueSpot, spot.isFresh,
              let code = JoinCode.canonicalize(spot.code) else { return }
        performJoin(code: code)   // reclaim never throttled
    }

    // MARK: Host

    func startHosting(code: String) {
        guard let code = JoinCode.canonicalize(code) else {
            if !code.trimmingCharacters(in: .whitespaces).isEmpty {
                hostState = .error("Invalid join code — refresh it on the Host tab")
            }
            return
        }
        if hostCode == code, hostState == .listening || hostState == .connecting { return }
        stopHosting()
        hostCode = code
        hostState = .connecting
        let client = MQTTClient(code: code, sessionID: sessionID + "-h",
                                qosMarking: settingsProvider?().qosMarkingOn ?? true)
        hostClient = client
        client.onConnected = { [weak self] broker in
            Task { @MainActor in
                guard let self, self.hostCode == code else { return }
                self.fastestBroker = broker
                self.hostState = .listening
                self.publishHostHello()
            }
        }
        client.onBrokerJoined = { [weak self] in
            // A slower broker just hooked up: re-announce so a guest
            // whose fastest broker differs still hears the host.
            Task { @MainActor in
                guard let self, self.hostCode == code else { return }
                self.publishHostHello()
            }
        }
        client.onMessage = { [weak self] msg in
            Task { @MainActor in self?.handleHostMessage(msg) }
        }
        client.onFailure = { [weak self] why in
            Task { @MainActor in
                guard let self, self.hostCode == code else { return }
                self.hostState = .error(why)
            }
        }
        client.connect()
        startAwaySweep()
    }

    /// Guests silent >30 s are marked away (app closed / Discord);
    /// their spot is kept and reclaim clears away on return.
    private func startAwaySweep() {
        awaySweepTask?.cancel()
        awaySweepTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                guard let self, self.hostClient != nil else { return }
                var changed = false
                let ids = ([self.queue.active].compactMap { $0 }
                           + self.queue.waiting).map(\.id)
                for id in ids {
                    let seen = self.lastSeenByGuest[id] ?? .distantPast
                    let away = Date().timeIntervalSince(seen) > 30
                    let current = self.queue.active?.id == id
                        ? (self.queue.active?.away ?? false)
                        : (self.queue.waiting.first { $0.id == id }?.away ?? false)
                    if away != current {
                        self.queue.setAway(id: id, away: away)
                        changed = true
                    }
                }
                if changed { self.broadcastPositions() }
            }
        }
    }

    func stopHosting() {
        awaySweepTask?.cancel(); awaySweepTask = nil
        clearReadyCheck()
        if let hostClient {
            hostClient.send(RelayMessage(type: "bye", from: sessionID))
            hostClient.disconnect()
        }
        hostClient = nil
        hostCode = nil
        hostState = .off
        queue = RelayQueue()
        onGuestInput?(.idle)
        MediaRelay.shared.stopHost()
    }

    /// Host's Discord watch link, validated + normalized before
    /// sharing; "" = cleared/not set (guests hide the button).
    private var hostDiscordURLString: String {
        DiscordWatchURL.normalizedString(
            settingsProvider?().discordStreamURL) ?? ""
    }
    private var queueSnapshotNames: [String] {
        queue.waiting.prefix(RelayQueue.maxWaiting)
            .map { String($0.name.prefix(24)) }
    }

    private func publishHostHello(to: String? = nil) {
        hostClient?.send(RelayMessage(type: "host-hello", from: sessionID, to: to,
                                      name: self.displayName,
                                         gid: Self.guestDeviceID,
                                      discordURL: hostDiscordURLString,
                                      activeName: queue.active?.name,
                                      queueNames: queueSnapshotNames,
                                      queueAway: queue.waiting.map(\.away),
                                      turnEndsAt: hostTurnEndsAt?.timeIntervalSince1970,
                                      takeover: settingsProvider?().hostTakeoverOn,
                                      streamPreset: settingsProvider?().streamPresetValue.rawValue))
    }

    /// Host changed Discord Stream URL / queue state outside the
    /// approve path: push fresh state to every known guest.
    func broadcastHostState() {
        publishHostHello()
        broadcastPositions()
    }

    private func handleHostMessage(_ msg: RelayMessage) {
        guard msg.from != sessionID else { return }
        switch msg.type {
        case "guest-request":
            let deviceID = msg.gid ?? msg.from
            // Ban list: denied before the approval popup ever
            // shows. Heartbeat re-requests get the same deny.
            if settingsProvider?().bannedGuestList
                .contains(where: { $0.id == deviceID }) == true {
                hostClient?.send(RelayMessage(type: "deny", from: sessionID,
                                              to: msg.from, name: "Banned by host"))
                return
            }
            lastSeenByGuest[msg.from] = Date()
            // Persistent spot reclaim: same device, new session
            // (app was closed) — same position, no re-approval.
            if queue.hasDevice(deviceID),
               !queue.isPending(id: msg.from) {
                if let pos = queue.reclaim(deviceID: deviceID,
                                           newID: msg.from,
                                           name: msg.name ?? "Guest") {
                    lastSeenByGuest[msg.from] = Date()
                    if pos == 0, pendingReadyID != msg.from {
                        // Returning active player must ready-check.
                        if let a = queue.active { startReadyCheck(for: a) }
                    } else {
                        sendApprove(to: msg.from, position: pos)
                    }
                    broadcastPositions(); syncHostMedia()
                    publishHostHello(to: msg.from)
                    return
                }
            }
            // Approval spam throttle: a device the host just denied
            // can't re-pop the approval popup for 30 s, and new
            // pending requests cap at 5 (known guests, reclaim and
            // the queue itself are unaffected).
            let isKnown = queue.hasDevice(deviceID)
                || queue.position(of: msg.from) != nil
                || queue.isPending(id: msg.from)
            if !isKnown {
                if let deniedAt = deniedAtByDevice[deviceID],
                   Date().timeIntervalSince(deniedAt) < 30 {
                    hostClient?.send(RelayMessage(
                        type: "deny", from: sessionID, to: msg.from,
                        name: "Host declined — wait a bit before asking again"))
                    return
                }
                if queue.pending.count >= 5 {
                    hostClient?.send(RelayMessage(
                        type: "deny", from: sessionID, to: msg.from,
                        name: "Too many requests — try again in a minute"))
                    return
                }
            }
            let guest = RelayGuest(id: msg.from, name: msg.name ?? "Guest",
                                   deviceID: deviceID)
            if queue.request(guest) {
                MenuSounds.shared.play(.popupYes)
            } else if queue.isPending(id: msg.from) {
                // Already awaiting decision (broker race / retry copy):
                // keep waiting, do NOT deny as queue-full.
            } else if let pos = queue.position(of: msg.from) {
                sendApprove(to: msg.from, position: pos)   // re-request: resend state
            } else {
                hostClient?.send(RelayMessage(type: "deny", from: sessionID, to: msg.from,
                                              name: "Queue full"))
            }
            publishHostHello(to: msg.from)
        case "input":
            guard queue.active?.id == msg.from else {
                logGuestDrop("guest input dropped: sender is not the active guest")
                return
            }
            guard let s = settingsProvider?() else {
                logGuestDrop("guest input dropped: no settings")
                return
            }
            guard pendingReadyID != msg.from else {
                logGuestDrop("guest input dropped: ready-check not confirmed yet")
                return
            }
            guard s.guestInput, !s.pauseInput, !s.hostTakeoverOn,
                  s.guestPermission == .control else {
                logGuestDrop("guest input dropped: Guest Input \(s.guestInput ? "on" : "OFF"), Pause \(s.pauseInput ? "ON" : "off"), Takeover \(s.hostTakeoverOn ? "ON" : "off"), Permission \(s.guestPermission.rawValue) — check Host tab")
                return
            }
            let state = ControllerState(
                buttons: msg.buttons ?? 0,
                leftX: msg.lx ?? 0, leftY: msg.ly ?? 0,
                rightX: msg.rx ?? 0, rightY: msg.ry ?? 0,
                l2: msg.l2 ?? 0, r2: msg.r2 ?? 0,
                touchpadX: msg.tpx ?? 0, touchpadY: msg.tpy ?? 0,
                touchpadActive: msg.tpa ?? false)
                .filtering(blockPS: s.blockPSButton,
                           blockOptions: s.blockOptionsButton,
                           blockShare: s.blockCaptureButton)
            onGuestInput?(state)
            lastGuestInputState = state          // input viewer mirror
            lastGuestInputMirrorAt = Date()
            lastSeenByGuest[msg.from] = Date()
            lastGuestInputAt = Date()
            guestInputCount += 1
            // Stream-log proof guest input is arriving + injected:
            // every button change, plus a 2 s heartbeat count.
            if state.buttons != lastLoggedGuestButtons
                || Date().timeIntervalSince(lastGuestInputLog) > 2 {
                lastLoggedGuestButtons = state.buttons
                lastGuestInputLog = Date()
                onHostLog?("guest input #\(guestInputCount) buttons=0x\(String(state.buttons, radix: 16)) lx=\(state.leftX) ly=\(state.leftY) l2=\(state.l2) r2=\(state.r2)")
            }
            startHostInputWatchdog()
        case "leave":
            let promoted = queue.remove(
                id: msg.from,
                autoPromote: settingsProvider?().autoNextGuest ?? true)
            if promoted != nil || queue.active == nil { onGuestInput?(.idle) }
            if let promoted { startReadyCheck(for: promoted) }
            broadcastPositions()
            syncHostMedia()
        case "ready":
            if pendingReadyID == msg.from, queue.active?.id == msg.from {
                clearReadyCheck()
                activeSince = nil; timedGuestID = nil
                armSessionTimer()
                sendApprove(to: msg.from, position: 0)
                broadcastPositions(); syncHostMedia()
                onHostLog?("ready-check passed — guest has control")
            }
        case "media-candidates", "idr-request":
            onMediaSignal?(msg, true)
        case "ping":
            lastSeenByGuest[msg.from] = Date()
            if queue.active?.id == msg.from || queue.waiting.contains(where: { $0.id == msg.from }) {
                queue.setAway(id: msg.from, away: false)
            }
            hostClient?.send(RelayMessage(type: "pong", from: sessionID, to: msg.from, ts: msg.ts))
        default: break
        }
    }

    private func logGuestDrop(_ why: String) {
        guard Date().timeIntervalSince(lastGuestDropLog) > 3 else { return }
        lastGuestDropLog = Date()
        onHostLog?(why)
    }

    /// Guest input is QoS 0: if it stops (guest app killed, network
    /// drop) clear the injected state so no button sticks on the PS5.
    /// Guest resends held state at 10 Hz, so 2 s of silence = gone.
    private func startHostInputWatchdog() {
        guard hostInputWatchdog == nil else { return }
        hostInputWatchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self else { return }
                if self.queue.active == nil { break }
                if Date().timeIntervalSince(self.lastGuestInputAt) > 2 {
                    self.onGuestInput?(.idle)
                }
            }
            self?.hostInputWatchdog = nil
        }
    }

    func approve(_ guest: RelayGuest) {
        guard let pos = queue.approve(id: guest.id) else { return }
        onHostLog?("guest \(guest.name) approved (position \(pos))")
        sendApprove(to: guest.id, position: pos)
        broadcastPositions()
        syncHostMedia()
    }

    /// Auto Next Guest off: host manually promotes next waiting.
    func promoteNextGuest() {
        guard let next = queue.promoteNext() else { return }
        activeSince = nil
        onHostLog?("guest \(next.name) promoted by host")
        startReadyCheck(for: next)
        broadcastPositions()
        syncHostMedia()
    }

    func deny(_ guest: RelayGuest) {
        deniedAtByDevice[guest.deviceID.isEmpty ? guest.id : guest.deviceID] = Date()
        queue.deny(id: guest.id)
        hostClient?.send(RelayMessage(type: "deny", from: sessionID, to: guest.id))
    }

    /// Host kicks the active/queued guest. Host Override off =
    /// kick disabled (session timer still force-kicks).
    func kick(id: String, force: Bool = false) {
        if !force, !(settingsProvider?().hostOverride ?? true) {
            onHostLog?("kick blocked: Host Override is off")
            return
        }
        activeSince = nil
        hostClient?.send(RelayMessage(type: "deny", from: sessionID, to: id, name: "Removed by host"))
        if pendingReadyID == id { clearReadyCheck() }
        let promoted = queue.remove(id: id,
                         autoPromote: settingsProvider?().autoNextGuest ?? true)
        onGuestInput?(.idle)
        if let promoted { startReadyCheck(for: promoted) }
        broadcastPositions()
        syncHostMedia()
    }

    /// Ban a guest for good: persist device id, deny + remove
    /// now, future requests auto-denied (see guest-request).
    func ban(_ guest: RelayGuest) {
        onBanGuest?(guest.deviceID.isEmpty ? guest.id : guest.deviceID,
                    guest.name)
        onHostLog?("guest \(guest.name) banned")
        hostClient?.send(RelayMessage(type: "deny", from: sessionID,
                                      to: guest.id, name: "Banned by host"))
        queue.deny(id: guest.id)
        if pendingReadyID == guest.id { clearReadyCheck() }
        let promoted = queue.remove(id: guest.id,
                         autoPromote: settingsProvider?().autoNextGuest ?? true)
        onGuestInput?(.idle)
        if let promoted { startReadyCheck(for: promoted) }
        broadcastPositions()
        syncHostMedia()
    }

    private func sendApprove(to id: String, position: Int) {
        let s = settingsProvider?()
        hostClient?.send(RelayMessage(type: "approve", from: sessionID, to: id,
                                      name: self.displayName, position: position,
                                      perm: s?.guestPermission.rawValue,
                                      lowLat: s?.lowLatencyMode,
                                      discordURL: hostDiscordURLString,
                                      activeName: queue.active?.name,
                                      queueNames: queueSnapshotNames,
                                      queueAway: queue.waiting.map(\.away),
                                      turnEndsAt: hostTurnEndsAt?.timeIntervalSince1970,
                                      takeover: s?.hostTakeoverOn,
                                      streamPreset: s?.streamPresetValue.rawValue,
                                      readyBy: pendingReadyID == id
                                          ? pendingReadyDeadline?.timeIntervalSince1970
                                          : nil))
    }

    private func broadcastPositions() {
        if let a = queue.active { sendApprove(to: a.id, position: 0) }
        for (i, g) in queue.waiting.enumerated() { sendApprove(to: g.id, position: i + 1) }
    }

    // MARK: Guest

    /// Manual join (popup / Join Host / QR / deep link): code is
    /// canonicalized (grouped digits and legacy SQRT-XXXXXX both
    /// accepted) and repeated failures cool down. Reconnect and
    /// queue-spot reclaim call performJoin directly, unthrottled.
    func join(code: String) {
        guard let canonical = JoinCode.canonicalize(code) else {
            guestState = .error(code.trimmingCharacters(in: .whitespaces).isEmpty
                ? "Enter a join code first"
                : "That code isn't valid — enter the host's 8-digit code (1234-5678)")
            return
        }
        let wait = joinThrottle.remaining(now: Date().timeIntervalSince1970)
        if wait > 0, guestCode != canonical {
            guestState = .error("Too many failed joins — wait \(wait)s, then check the code and try again")
            return
        }
        performJoin(code: canonical)
    }

    private func performJoin(code: String) {
        // Re-joining the same code while already in would send leave +
        // request on two connections; if the host processed request
        // first it resent approval, then leave removed the guest —
        // guest screen said YOU HAVE CONTROL while host had dropped
        // them and input went nowhere. Same code = already in, no-op.
        if guestCode == code, guestState == .active || guestState == .requesting
            || guestState == .connecting {
            return
        }
        if case .queued = guestState, guestCode == code { return }
        let attempts = reconnectAttempts
        leaveGuest()
        reconnectAttempts = attempts
        guestIntentionalExit = false
        guestCode = code
        guestState = .connecting
        UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound]) { _, _ in }
        let client = MQTTClient(code: code, sessionID: sessionID + "-g",
                                qosMarking: settingsProvider?().qosMarkingOn ?? true)
        guestClient = client
        client.onConnected = { [weak self] broker in
            Task { @MainActor in
                guard let self, self.guestCode == code else { return }
                self.fastestBroker = broker
                self.guestState = .requesting
                self.guestRequestSentAt = Date()
                client.send(RelayMessage(type: "guest-request", from: self.sessionID,
                                         name: self.displayName,
                                         gid: Self.guestDeviceID))
                self.startGuestTimeout(code: code)
            }
        }
        client.onBrokerJoined = { [weak self] in
            // A slower broker just hooked up: re-send the request on
            // it too, in case the host's fastest broker differs.
            Task { @MainActor in
                guard let self, self.guestCode == code,
                      self.guestState == .requesting else { return }
                client.send(RelayMessage(type: "guest-request", from: self.sessionID,
                                         name: self.displayName,
                                         gid: Self.guestDeviceID))
            }
        }
        client.onMessage = { [weak self] msg in
            Task { @MainActor in self?.handleGuestMessage(msg) }
        }
        client.onFailure = { [weak self] why in
            Task { @MainActor in
                guard let self, self.guestCode == code else { return }
                self.guestState = .error(why)
            }
        }
        client.connect()
    }

    func leaveGuest() {
        guestIntentionalExit = true
        reconnectTask?.cancel(); reconnectTask = nil
        guestTimeoutTask?.cancel()
        guestHeartbeatTask?.cancel()
        guestHeartbeatTask = nil
        lastInputState = .idle
        if let guestClient {
            guestClient.send(RelayMessage(type: "leave", from: sessionID))
            guestClient.disconnect()
        }
        guestClient = nil
        guestCode = nil
        guestState = .idle
        guestLatencyMs = nil
        hostSessionID = nil
        hostDiscordWatchURL = nil
        queueActiveName = nil
        queueWaitingNames = []
        MediaRelay.shared.stopGuest()
    }

    private func startGuestTimeout(code: String) {
        guestTimeoutTask?.cancel()
        guestTimeoutTask = Task { [weak self] in
            // Re-send the request a few times (QoS 0 can drop), then
            // honestly report no host answered.
            for _ in 0..<3 {
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                guard let self, self.guestCode == code else { return }
                if self.guestState == .requesting {
                    self.guestClient?.send(RelayMessage(
                        type: "guest-request", from: self.sessionID,
                        name: self.displayName,
                                         gid: Self.guestDeviceID))
                } else { return }
            }
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard let self, self.guestCode == code, self.guestState == .requesting else { return }
            self.guestState = .noHost
            self.joinThrottle.registerFailure(now: Date().timeIntervalSince1970)
            self.scheduleReconnect()
        }
    }

    private func applyHostWatchState(_ msg: RelayMessage) {
        // nil = old host that doesn't send it (keep current);
        // "" = host cleared it; anything else must validate.
        if let d = msg.discordURL {
            hostDiscordWatchURL = DiscordWatchURL.validated(d)
        }
        if let names = msg.queueNames {
            queueWaitingNames = Array(names.prefix(RelayQueue.maxWaiting))
            queueActiveName = msg.activeName
            queueAwayFlags = Array((msg.queueAway ?? [])
                .prefix(RelayQueue.maxWaiting))
        }
        if let ends = msg.turnEndsAt { turnEndsAt = ends }
        if let takeover = msg.takeover { hostTakeoverActive = takeover }
        if let preset = msg.streamPreset { streamPresetLabel = preset }
        if let notice = msg.notice { hostNotice = notice }
    }

    private func handleGuestMessage(_ msg: RelayMessage) {
        guard msg.from != sessionID else { return }
        if let to = msg.to, to != sessionID { return }
        switch msg.type {
        case "approve":
            joinThrottle.registerSuccess()
            guestTimeoutTask?.cancel()
            hostSessionID = msg.from
            let pos = msg.position ?? 0
            if pos == 0, let ready = msg.readyBy,
               ready > Date().timeIntervalSince1970 {
                guestState = .readyCheck
                readyBy = ready
                notifyReadyCheck()
            } else {
                guestState = pos == 0 ? .active : .queued(pos)
                readyBy = nil
            }
            saveSpot(position: pos, hostName: msg.name ?? "Host")
            if let perm = msg.perm {
                guestPermissionGranted = perm == "View" ? .view : .control
            }
            applyHostWatchState(msg)
            reconnectAttempts = 0
            startGuestHeartbeat()
            // Queue watch: queued guests receive video/audio
            // view-only; controls/input only when active.
            if let guestCode {
                MediaRelay.shared.startGuest(code: guestCode)
            }
        case "host-hello":
            hostSessionID = msg.from
            applyHostWatchState(msg)
        case "media-candidates":
            onMediaSignal?(msg, false)
        case "deny":
            // Explicit host decision: never auto-reconnect.
            guestIntentionalExit = true
            guestTimeoutTask?.cancel()
            guestHeartbeatTask?.cancel(); guestHeartbeatTask = nil
            joinThrottle.registerFailure(now: Date().timeIntervalSince1970)
            guestState = msg.name == "Banned by host"
                ? .error("Banned by host") : .denied
            hostDiscordWatchURL = nil
            queueActiveName = nil
            queueWaitingNames = []
            clearSpot()
            MediaRelay.shared.stopGuest()
        case "bye":
            if guestState == .active || guestState == .requesting
                || isQueued { guestState = .noHost }
            MediaRelay.shared.stopGuest()
            scheduleReconnect()
        case "pong":
            guestLatencyMs = Int((Date().timeIntervalSince1970 - msg.ts) * 1000)
        default: break
        }
    }

    /// While approved: ping for latency, resend held input state
    /// (QoS 0 drops must not lose a held button), and re-send the
    /// request every 10 s as a heartbeat. Host answers a known guest
    /// with its position; if the host lost the guest (restart, race)
    /// the request reappears as a fresh approval popup instead of
    /// the guest silently controlling nothing.
    private func startGuestHeartbeat() {
        guard guestHeartbeatTask == nil else { return }
        guestHeartbeatTask = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                guard let self, self.guestClient != nil else { return }
                if self.guestState == .active {
                    self.publishGuestInput(self.lastInputState, force: true,
                                           count: self.lastInputState != .idle)
                }
                if tick % 50 == 0 {
                    self.guestClient?.send(RelayMessage(
                        type: "ping", from: self.sessionID,
                        ts: Date().timeIntervalSince1970), droppable: true)
                }
                if tick > 0, tick % 100 == 0 {
                    self.guestClient?.send(RelayMessage(
                        type: "guest-request", from: self.sessionID,
                        name: self.displayName,
                                         gid: Self.guestDeviceID))
                }
                tick += 1
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
    }

    /// Guest controller input -> host. Throttled to ~30 Hz, sent
    /// immediately on button changes so taps never wait.
    func sendGuestInput(_ state: ControllerState) {
        guard guestState == .active, guestClient != nil else { return }
        let now = Date()
        let buttonsChanged = state.buttons != lastInputState.buttons
            || (state.l2 > 0) != (lastInputState.l2 > 0)
            || (state.r2 > 0) != (lastInputState.r2 > 0)
        lastInputState = state
        guard buttonsChanged || now.timeIntervalSince(lastInputSent) >= 1.0 / 30.0 else { return }
        publishGuestInput(state, force: false, count: true)
    }

    private func publishGuestInput(_ state: ControllerState, force: Bool, count: Bool) {
        guard guestState == .active, let guestClient else { return }
        lastInputSent = Date()
        if count { guestInputsSent += 1 }
        // Droppable: never queue stale input behind a reconnect —
        // the 10 Hz heartbeat resends the current held state.
        // Guest-side turbo (guest's own setting) pulses here;
        // heartbeat resends re-enter publish, so a held button
        // keeps pulsing at the heartbeat rate or faster.
        let state = Turbo.apply(state, config: InputEffectsConfig.current())
        guestClient.send(RelayMessage(
            type: "input", from: sessionID, buttons: state.buttons,
            lx: state.leftX, ly: state.leftY, rx: state.rightX, ry: state.rightY,
            l2: state.l2, r2: state.r2,
            tpx: state.touchpadX, tpy: state.touchpadY,
            tpa: state.touchpadActive), droppable: true)
    }

    var isQueued: Bool { if case .queued = guestState { return true }; return false }

    /// Back from Discord (or any backgrounding): re-ask the host
    /// for our position + Watch on Discord state right away
    /// instead of waiting for the 10 s heartbeat. Queue/session
    /// state is untouched — this only refreshes it.
    func resyncGuest() {
        guard guestClient != nil,
              guestState == .active || guestState == .readyCheck || isQueued
        else { return }
        guestClient?.send(RelayMessage(type: "guest-request", from: sessionID,
                                       name: displayName,
                                       gid: Self.guestDeviceID))
        guestClient?.send(RelayMessage(type: "ping", from: sessionID,
                                       ts: Date().timeIntervalSince1970),
                          droppable: true)
    }

    /// Reconnect Auto-Resume: dropped guest session (host bye /
    /// no answer) rejoins the same code with backoff, max 5.
    /// Explicit leave/deny never reconnects.
    private func scheduleReconnect() {
        guard settingsProvider?().reconnectAutoResume ?? true,
              !guestIntentionalExit, let code = guestCode,
              reconnectAttempts < 5 else { return }
        reconnectAttempts += 1
        let delay = Double(min(30, 3 << reconnectAttempts))
        guestState = .error("Connection lost — reconnecting in \(Int(delay))s (\(reconnectAttempts)/5)…")
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled, !self.guestIntentionalExit,
                  self.guestCode == code else { return }
            self.guestState = .idle  // allow join past its guard
            self.performJoin(code: code)   // reconnect never throttled
        }
    }

    /// Local alert when our turn arrives. iOS only delivers this
    /// if notifications are allowed; the in-app Ready prompt is
    /// the primary path (no push server exists).
    private func notifyReadyCheck() {
        let content = UNMutableNotificationContent()
        content.title = "Your turn!"
        content.body = "Tap Ready in Squirtle Remote Play within 60 seconds to claim control."
        content.sound = .default
        let req = UNNotificationRequest(
            identifier: "squirtle.readyCheck", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    var guestStatusText: String {
        switch guestState {
        case .idle: return "Idle"
        case .connecting: return "Connecting… (racing brokers)"
        case .requesting:
            return fastestBroker.map { "Waiting for host… (via \($0), racing brokers)" }
                ?? "Waiting for host…"
        case .queued(let p): return "Queued #\(p)"
        case .readyCheck: return "Your turn — tap Ready!"
        case .active: return "Connected — you have control"
        case .denied: return "Host declined"
        case .noHost: return "No host answered"
        case .error(let e): return e
        }
    }

    var hostStatusText: String {
        switch hostState {
        case .off: return "Off"
        case .connecting: return "Connecting…"
        case .listening:
            if let a = queue.active { return "Hosting · \(a.name) playing" }
            return queue.waiting.isEmpty ? "Hosting · waiting for guest"
                                         : "Hosting · \(queue.waiting.count) queued"
        case .error(let e): return e
        }
    }
}

// MARK: - MQTT-over-WebSocket client (free public brokers, raced)
//
// All brokers are hooked up simultaneously. Every message is
// published to every connected broker; whichever delivers first
// wins and later copies are dropped by message id. This is what
// makes the request fast: previously brokers were tried one at a
// time, so a slow/hanging first broker delayed everything, and
// racing to a single broker per phone would break rendezvous
// (host and guest could land on different brokers and never meet).
// The first broker to answer (SUBACK) is reported as the fastest
// and shown in status; if it drops, the next connected broker is
// promoted and the dropped one reconnects in the background.
// Payloads stay ChaChaPoly-encrypted; brokers only see ciphertext.

private final class MQTTClient: NSObject, URLSessionWebSocketDelegate {
    struct Broker { let name: String; let url: String }
    // Free public brokers, no account, no paid VPS.
    private static let brokers = [
        Broker(name: "Mosquitto", url: "wss://test.mosquitto.org:8081/mqtt"),
        Broker(name: "HiveMQ", url: "wss://broker.hivemq.com:8884/mqtt"),
        Broker(name: "EMQX", url: "wss://broker.emqx.io:8084/mqtt"),
    ]

    /// Fires once, with the fastest broker's name, when the first
    /// broker completes subscribe.
    var onConnected: ((String) -> Void)?
    /// Fires when a slower broker hooks up after the fastest.
    var onBrokerJoined: (() -> Void)?
    var onMessage: ((RelayMessage) -> Void)?
    var onFailure: ((String) -> Void)?

    private final class Connection {
        let broker: Broker
        var task: URLSessionWebSocketTask?
        var parser = MQTTCodec.Parser()
        var connected = false
        var attempts = 0
        init(broker: Broker) { self.broker = broker }
    }

    private let topic: String
    private let key: SymmetricKey
    private let clientID: String
    private var session: URLSession?
    private var connections: [Connection] = []
    private var primary: Broker?          // fastest to answer
    private var announced = false
    private var closed = false
    private var pingTimer: Timer?
    private var pending: [Data] = []      // encrypted payloads pre-connect
    private var seenIDs: [String] = []    // dedupe, FIFO capped
    private var seenSet = Set<String>()
    private let queue = DispatchQueue(label: "relay.mqtt")

    private let qosMarking: Bool
    init(code: String, sessionID: String, qosMarking: Bool = true) {
        self.qosMarking = qosMarking
        // Derivation always uses the canonical code, even if a
        // caller passed the grouped display form.
        let code = JoinCode.canonicalize(code)
            ?? code.trimmingCharacters(in: .whitespaces).uppercased()
        let digest = SHA256.hash(data: Data(JoinCode.relayTopicInput(code).utf8))
        topic = "srp1/" + digest.map { String(format: "%02x", $0) }.joined().prefix(32)
        key = SymmetricKey(data: SHA256.hash(data: Data(JoinCode.relayKeyInput(code).utf8)))
        // MUST be unique per client instance: host and guest clients
        // on the SAME phone share the session UUID, and truncating it
        // made both use one MQTT clientID — brokers kick the older
        // connection on duplicate clientID, so the guest phone's own
        // host client and guest client kept disconnecting each other
        // and guest input mostly never left the phone (request/
        // approve slipped through between kicks). Role + random
        // suffix keeps every connection distinct on every broker.
        clientID = "srp-" + sessionID.prefix(8) + "-"
            + String(sessionID.suffix(2)) + "-"
            + UUID().uuidString.prefix(8)
        super.init()
    }

    func connect() {
        queue.async { [weak self] in
            guard let self, !self.closed else { return }
            let config = URLSessionConfiguration.default
            config.waitsForConnectivity = false
            // QoS: responsive-data service type gets DSCP/WMM
            // priority for input + signaling on WiFi.
            if qosMarking { config.networkServiceType = .responsiveData }
            self.session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
            self.connections = Self.brokers.map { Connection(broker: $0) }
            for conn in self.connections { self.openSocket(conn) }
            DispatchQueue.main.async { [weak self] in
                self?.pingTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { _ in
                    self?.queue.async {
                        guard let self else { return }
                        for conn in self.connections where conn.connected {
                            self.sendRaw(MQTTCodec.pingreq(), on: conn)
                        }
                    }
                }
            }
            // If no broker answers at all, say so instead of hanging.
            self.queue.asyncAfter(deadline: .now() + 12) { [weak self] in
                guard let self, !self.closed, !self.announced else { return }
                self.onFailure?("Relay unreachable — check internet")
            }
        }
    }

    private func openSocket(_ conn: Connection) {
        guard !closed, let url = URL(string: conn.broker.url), let session else { return }
        conn.parser = MQTTCodec.Parser()
        conn.connected = false
        conn.attempts += 1
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue("mqtt", forHTTPHeaderField: "Sec-WebSocket-Protocol")
        let task = session.webSocketTask(with: request)
        conn.task = task
        task.resume()
        receiveLoop(conn, task: task)
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didOpenWithProtocol protocol: String?) {
        queue.async { [weak self] in
            guard let self,
                  let conn = self.connections.first(where: { $0.task === webSocketTask })
            else { return }
            self.sendRaw(MQTTCodec.connect(clientID: self.clientID), on: conn)
        }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        queue.async { [weak self] in
            guard let self,
                  let conn = self.connections.first(where: { $0.task === webSocketTask })
            else { return }
            self.handleDrop(conn)
        }
    }

    private func receiveLoop(_ conn: Connection, task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                let data: Data
                switch message {
                case .data(let d): data = d
                case .string(let s): data = Data(s.utf8)
                @unknown default: data = Data()
                }
                self.queue.async {
                    guard conn.task === task else { return }
                    for packet in conn.parser.feed(data) { self.handle(packet, on: conn) }
                }
                self.receiveLoop(conn, task: task)
            case .failure:
                self.queue.async {
                    guard conn.task === task else { return }
                    self.handleDrop(conn)
                }
            }
        }
    }

    private func handle(_ packet: MQTTCodec.Packet, on conn: Connection) {
        switch packet {
        case .connack(let accepted):
            guard accepted else { handleDrop(conn); return }
            sendRaw(MQTTCodec.subscribe(packetID: 1, topic: topic), on: conn)
        case .suback:
            conn.connected = true
            conn.attempts = 0
            if primary == nil { primary = conn.broker }   // fastest wins
            if !announced {
                announced = true
                let queued = pending; pending = []
                for payload in queued { publish(payload) }
                onConnected?(conn.broker.name)
            } else {
                onBrokerJoined?()
            }
        case .publish(_, let payload):
            guard let msg = decrypt(payload) else { return }
            let dedupeKey = msg.mid ?? "\(msg.from)|\(msg.type)|\(msg.ts)"
            guard !seenSet.contains(dedupeKey) else { return }  // slower copy
            seenSet.insert(dedupeKey)
            seenIDs.append(dedupeKey)
            if seenIDs.count > 512 {
                for old in seenIDs.prefix(256) { seenSet.remove(old) }
                seenIDs.removeFirst(256)
            }
            onMessage?(msg)
        case .pingresp, .other:
            break
        }
    }

    private func handleDrop(_ conn: Connection) {
        guard !closed else { return }
        let wasPrimary = primary?.name == conn.broker.name
        conn.connected = false
        conn.task?.cancel()
        conn.task = nil
        if wasPrimary {
            // Promote the next already-connected broker for the session.
            primary = connections.first(where: { $0.connected })?.broker
        }
        // Reconnect this broker in the background with capped backoff
        // so the race stays fully hooked for the whole session.
        let delay = min(30.0, 3.0 * pow(2.0, Double(min(conn.attempts, 3))))
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, !self.closed, conn.task == nil else { return }
            self.openSocket(conn)
        }
    }

    func send(_ message: RelayMessage, droppable: Bool = false) {
        queue.async { [weak self] in
            guard let self else { return }
            var msg = message
            if msg.mid == nil { msg.mid = UUID().uuidString }
            guard let json = try? JSONEncoder().encode(msg),
                  let sealed = try? ChaChaPoly.seal(json, using: self.key) else { return }
            if self.connections.contains(where: { $0.connected }) {
                self.publish(sealed.combined)
            } else if !droppable, self.pending.count < 50 {
                // Signaling only. Input/ping are droppable: queueing
                // them flushes stale button states after a reconnect
                // and fills the queue so real signaling is dropped.
                self.pending.append(sealed.combined)
            }
        }
    }

    /// Publish to every connected broker; first delivery wins at the
    /// other end, duplicates are dropped by message id.
    private func publish(_ payload: Data) {
        let packet = MQTTCodec.publish(topic: topic, payload: payload)
        for conn in connections where conn.connected {
            sendRaw(packet, on: conn)
        }
    }

    private func decrypt(_ payload: Data) -> RelayMessage? {
        guard let box = try? ChaChaPoly.SealedBox(combined: payload),
              let json = try? ChaChaPoly.open(box, using: key) else { return nil }
        return try? JSONDecoder().decode(RelayMessage.self, from: json)
    }

    private func sendRaw(_ data: Data, on conn: Connection) {
        conn.task?.send(.data(data)) { [weak self] error in
            if error != nil {
                self?.queue.async { self?.handleDrop(conn) }
            }
        }
    }

    func disconnect() {
        queue.async { [weak self] in
            guard let self, !self.closed else { return }
            self.closed = true
            DispatchQueue.main.async { self.pingTimer?.invalidate() }
            for conn in self.connections {
                if conn.connected { self.sendRaw(MQTTCodec.disconnect(), on: conn) }
                conn.task?.cancel(with: .normalClosure, reason: nil)
                conn.task = nil
                conn.connected = false
            }
            self.session?.invalidateAndCancel()
        }
    }
}
