import Foundation
import SwiftUI
import CryptoKit
import UIKit

// MARK: - Guest relay service (M5 phase 1: signaling/approval/input)
//
// See RelayProtocol.swift for the wire design. Host listens on the
// join-code topic whenever the app is open with a code set, so a guest
// entering the code actually reaches the host (approval popup).
// Guest sends a request, host approves/denies, queue max 3, the
// active guest's controller input is injected into the host session.
// Video/voice relay is the next phase (WebRTC) — not faked here.

@MainActor
final class RelayService: ObservableObject {
    static let shared = RelayService()

    enum HostState: Equatable { case off, connecting, listening, error(String) }
    enum GuestState: Equatable {
        case idle, connecting, requesting, queued(Int), active, denied, noHost, error(String)
    }

    @Published var hostState: HostState = .off
    @Published var guestState: GuestState = .idle
    @Published var queue = RelayQueue()
    @Published var guestLatencyMs: Int?
    /// First guest awaiting the host's decision (drives approval popup).
    var pendingGuest: RelayGuest? { queue.pending.first }

    /// Set by the app: current settings (blocked buttons, guest input…).
    var settingsProvider: (() -> AppSettings)?
    /// Set by the app: inject approved guest input into the session.
    var onGuestInput: ((ControllerState) -> Void)?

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

    private init() {}

    // MARK: Host

    func startHosting(code: String) {
        let code = code.trimmingCharacters(in: .whitespaces).uppercased()
        guard !code.isEmpty else { return }
        if hostCode == code, hostState == .listening || hostState == .connecting { return }
        stopHosting()
        hostCode = code
        hostState = .connecting
        let client = MQTTClient(code: code, sessionID: sessionID + "-h")
        hostClient = client
        client.onConnected = { [weak self] in
            Task { @MainActor in
                guard let self, self.hostCode == code else { return }
                self.hostState = .listening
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
    }

    func stopHosting() {
        if let hostClient {
            hostClient.send(RelayMessage(type: "bye", from: sessionID))
            hostClient.disconnect()
        }
        hostClient = nil
        hostCode = nil
        hostState = .off
        queue = RelayQueue()
        onGuestInput?(.idle)
    }

    private func publishHostHello(to: String? = nil) {
        hostClient?.send(RelayMessage(type: "host-hello", from: sessionID, to: to,
                                      name: UIDevice.current.name))
    }

    private func handleHostMessage(_ msg: RelayMessage) {
        guard msg.from != sessionID else { return }
        switch msg.type {
        case "guest-request":
            let guest = RelayGuest(id: msg.from, name: msg.name ?? "Guest")
            if queue.request(guest) {
                MenuSounds.shared.play(.popupYes)
            } else if let pos = queue.position(of: msg.from) {
                sendApprove(to: msg.from, position: pos)   // re-request: resend state
            } else {
                hostClient?.send(RelayMessage(type: "deny", from: sessionID, to: msg.from,
                                              name: "Queue full"))
            }
            publishHostHello(to: msg.from)
        case "input":
            guard queue.active?.id == msg.from,
                  let s = settingsProvider?(), s.guestInput, !s.pauseInput,
                  s.guestPermission == .control else { return }
            let state = ControllerState(
                buttons: msg.buttons ?? 0,
                leftX: msg.lx ?? 0, leftY: msg.ly ?? 0,
                rightX: msg.rx ?? 0, rightY: msg.ry ?? 0,
                l2: msg.l2 ?? 0, r2: msg.r2 ?? 0)
                .filtering(blockPS: s.blockPSButton,
                           blockOptions: s.blockOptionsButton,
                           blockShare: s.blockCaptureButton)
            onGuestInput?(state)
            lastGuestInputAt = Date()
            startHostInputWatchdog()
        case "leave":
            let promoted = queue.remove(id: msg.from)
            if promoted != nil || queue.active == nil { onGuestInput?(.idle) }
            broadcastPositions()
        case "ping":
            hostClient?.send(RelayMessage(type: "pong", from: sessionID, to: msg.from, ts: msg.ts))
        default: break
        }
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
        sendApprove(to: guest.id, position: pos)
        broadcastPositions()
    }

    func deny(_ guest: RelayGuest) {
        queue.deny(id: guest.id)
        hostClient?.send(RelayMessage(type: "deny", from: sessionID, to: guest.id))
    }

    /// Host kicks the active/queued guest (host override).
    func kick(id: String) {
        hostClient?.send(RelayMessage(type: "deny", from: sessionID, to: id, name: "Removed by host"))
        _ = queue.remove(id: id)
        onGuestInput?(.idle)
        broadcastPositions()
    }

    private func sendApprove(to id: String, position: Int) {
        hostClient?.send(RelayMessage(type: "approve", from: sessionID, to: id,
                                      name: UIDevice.current.name, position: position))
    }

    private func broadcastPositions() {
        if let a = queue.active { sendApprove(to: a.id, position: 0) }
        for (i, g) in queue.waiting.enumerated() { sendApprove(to: g.id, position: i + 1) }
    }

    // MARK: Guest

    func join(code: String) {
        let code = code.trimmingCharacters(in: .whitespaces).uppercased()
        guard !code.isEmpty else { guestState = .error("Enter a join code first"); return }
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
        leaveGuest()
        guestCode = code
        guestState = .connecting
        let client = MQTTClient(code: code, sessionID: sessionID + "-g")
        guestClient = client
        client.onConnected = { [weak self] in
            Task { @MainActor in
                guard let self, self.guestCode == code else { return }
                self.guestState = .requesting
                self.guestRequestSentAt = Date()
                client.send(RelayMessage(type: "guest-request", from: self.sessionID,
                                         name: UIDevice.current.name))
                self.startGuestTimeout(code: code)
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
                        name: UIDevice.current.name))
                } else { return }
            }
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard let self, self.guestCode == code, self.guestState == .requesting else { return }
            self.guestState = .noHost
        }
    }

    private func handleGuestMessage(_ msg: RelayMessage) {
        guard msg.from != sessionID else { return }
        if let to = msg.to, to != sessionID { return }
        switch msg.type {
        case "approve":
            guestTimeoutTask?.cancel()
            guestState = (msg.position ?? 0) == 0 ? .active : .queued(msg.position ?? 1)
            startGuestHeartbeat()
        case "deny":
            guestTimeoutTask?.cancel()
            guestHeartbeatTask?.cancel(); guestHeartbeatTask = nil
            guestState = .denied
        case "bye":
            if guestState == .active || guestState == .requesting { guestState = .noHost }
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
                    self.publishGuestInput(self.lastInputState, force: true)
                }
                if tick % 50 == 0 {
                    self.guestClient?.send(RelayMessage(
                        type: "ping", from: self.sessionID,
                        ts: Date().timeIntervalSince1970))
                }
                if tick > 0, tick % 100 == 0 {
                    self.guestClient?.send(RelayMessage(
                        type: "guest-request", from: self.sessionID,
                        name: UIDevice.current.name))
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
        publishGuestInput(state, force: false)
    }

    private func publishGuestInput(_ state: ControllerState, force: Bool) {
        guard guestState == .active, let guestClient else { return }
        lastInputSent = Date()
        guestClient.send(RelayMessage(
            type: "input", from: sessionID, buttons: state.buttons,
            lx: state.leftX, ly: state.leftY, rx: state.rightX, ry: state.rightY,
            l2: state.l2, r2: state.r2))
    }

    var guestStatusText: String {
        switch guestState {
        case .idle: return "Idle"
        case .connecting: return "Connecting…"
        case .requesting: return "Waiting for host…"
        case .queued(let p): return "Queued #\(p)"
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

// MARK: - MQTT-over-WebSocket client (free public brokers)

private final class MQTTClient: NSObject, URLSessionWebSocketDelegate {
    // Free public brokers, tried in order. No account, no paid VPS.
    private static let brokers = [
        "wss://test.mosquitto.org:8081/mqtt",
        "wss://broker.hivemq.com:8884/mqtt",
        "wss://broker.emqx.io:8084/mqtt",
    ]
    var onConnected: (() -> Void)?
    var onMessage: ((RelayMessage) -> Void)?
    var onFailure: ((String) -> Void)?

    private let topic: String
    private let key: SymmetricKey
    private let clientID: String
    private var task: URLSessionWebSocketTask?
    private var session: URLSession?
    private var parser = MQTTCodec.Parser()
    private var brokerIndex = 0
    private var connected = false
    private var closed = false
    private var pingTimer: Timer?
    private let queue = DispatchQueue(label: "relay.mqtt")

    init(code: String, sessionID: String) {
        let digest = SHA256.hash(data: Data("squirtle-relay-topic:\(code)".utf8))
        topic = "srp1/" + digest.map { String(format: "%02x", $0) }.joined().prefix(32)
        key = SymmetricKey(data: SHA256.hash(data: Data("squirtle-relay-key:\(code)".utf8)))
        clientID = "srp-" + sessionID.prefix(20)
        super.init()
    }

    func connect() { openSocket() }

    private func openSocket() {
        guard brokerIndex < Self.brokers.count,
              let url = URL(string: Self.brokers[brokerIndex]) else {
            onFailure?("Relay unreachable — check internet")
            return
        }
        var request = URLRequest(url: url)
        request.setValue("mqtt", forHTTPHeaderField: "Sec-WebSocket-Protocol")
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = false
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        let task = session!.webSocketTask(with: request)
        self.task = task
        task.resume()
        receiveLoop()
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didOpenWithProtocol protocol: String?) {
        queue.async { [weak self] in
            guard let self else { return }
            self.sendRaw(MQTTCodec.connect(clientID: self.clientID))
        }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        handleDrop()
    }

    private func receiveLoop() {
        task?.receive { [weak self] result in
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
                    for packet in self.parser.feed(data) { self.handle(packet) }
                }
                self.receiveLoop()
            case .failure:
                self.handleDrop()
            }
        }
    }

    private func handle(_ packet: MQTTCodec.Packet) {
        switch packet {
        case .connack(let accepted):
            guard accepted else { handleDrop(); return }
            sendRaw(MQTTCodec.subscribe(packetID: 1, topic: topic))
        case .suback:
            if !connected {
                connected = true
                DispatchQueue.main.async { [weak self] in
                    self?.pingTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { _ in
                        self?.queue.async { self?.sendRaw(MQTTCodec.pingreq()) }
                    }
                }
                onConnected?()
            }
        case .publish(_, let payload):
            if let msg = decrypt(payload) { onMessage?(msg) }
        case .pingresp, .other:
            break
        }
    }

    private func handleDrop() {
        queue.async { [weak self] in
            guard let self, !self.closed else { return }
            self.connected = false
            self.task?.cancel()
            self.brokerIndex += 1
            if self.brokerIndex < Self.brokers.count {
                self.parser = MQTTCodec.Parser()
                self.openSocket()
            } else {
                self.onFailure?("Relay unreachable — check internet")
            }
        }
    }

    func send(_ message: RelayMessage) {
        queue.async { [weak self] in
            guard let self, self.connected,
                  let json = try? JSONEncoder().encode(message),
                  let sealed = try? ChaChaPoly.seal(json, using: self.key) else { return }
            self.sendRaw(MQTTCodec.publish(topic: self.topic, payload: sealed.combined))
        }
    }

    private func decrypt(_ payload: Data) -> RelayMessage? {
        guard let box = try? ChaChaPoly.SealedBox(combined: payload),
              let json = try? ChaChaPoly.open(box, using: key) else { return nil }
        return try? JSONDecoder().decode(RelayMessage.self, from: json)
    }

    private func sendRaw(_ data: Data) {
        task?.send(.data(data)) { [weak self] error in
            if error != nil { self?.handleDrop() }
        }
    }

    func disconnect() {
        closed = true
        pingTimer?.invalidate()
        queue.async { [weak self] in
            self?.sendRaw(MQTTCodec.disconnect())
            self?.task?.cancel(with: .normalClosure, reason: nil)
            self?.session?.invalidateAndCancel()
        }
    }
}
