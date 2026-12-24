import Foundation
import CryptoKit
import Darwin

// MARK: - Guest media relay (M5 phase 2: video + audio)
//
// Host forwards the PS5's raw encoded stream to the approved guest:
// no decode/re-encode on the host, guest decodes with the same
// VideoSampleDecoder as the local stream. Transport is ICE-lite
// P2P over UDP (see MediaProtocol.swift): candidates (host + STUN
// srflx + TURN relay) exchanged over the existing encrypted MQTT
// signaling, UDP hole-punch probes raced on every candidate pair,
// first authenticated packet locks the path (direct preferred,
// TURN upgraded to direct if it arrives later). Free infra only:
// public STUN (Google/Cloudflare) + OpenRelay TURN
// (openrelay.metered.ca, public test credentials). If both direct
// and TURN fail (hard symmetric NAT/CGNAT + TURN unreachable) the
// status says so plainly and input keeps working — never faked.
// Every datagram is ChaChaPoly-encrypted with a join-code-derived
// key; only someone with the code can inject or read media.
// IPv4 only this phase.

@MainActor
final class MediaRelay: ObservableObject {
    static let shared = MediaRelay()

    /// Guest screen status line (video state/path/fps/bitrate).
    @Published var guestVideoState = "Video connecting…"
    @Published var guestVideoLive = false
    /// Host-side status (also mirrored to the stream log).
    @Published var hostVideoState = "Video idle"

    /// Guest decode sinks (GuestControlView attaches the layer).
    let guestDecoder = VideoSampleDecoder()
    let guestAudio = StreamAudioPlayer()
    /// Guest-side game vibration: same engine as the host stream
    /// (connected controller motors when present, phone fallback),
    /// strength from the guest's own Vibration setting.
    let guestRumble = ControllerInput()
    var guestVolume: Float = 0.8 { didSet { guestAudio.volume = guestVolume } }

    /// Set by the app: guest asked for a keyframe -> bridge.requestIDR().
    var onIDRRequest: (() -> Void)?
    /// Host decoder's cached SPS/PPS, prepended to forwarded
    /// keyframes that lack them (guest joined mid-stream).
    var parameterSetProvider: ((Int) -> Data?)?
    private var lastIDRRequest = Date.distantPast

    /// One session per guest: active player + queued watchers
    /// (queue watch view-only). Forwarding fans out to all.
    private var hostSessions: [String: MediaSession] = [:]
    private var hostCode: String?
    private var guestSession: MediaSession?
    private var guestKey: String?

    private init() {
        RelayService.shared.onMediaSignal = { [weak self] msg, asHost in
            self?.handleSignal(msg, asHost: asHost)
        }
    }

    // MARK: Host

    func startHost(code: String, guestID: String) {
        syncHostGuests(code: code, guestIDs: [guestID])
    }

    /// Match host media sessions to active + queued guests:
    /// queued guests watch view-only (video+audio+voice, no
    /// input — input is gated to the active guest in relay).
    func syncHostGuests(code: String, guestIDs: [String]) {
        let code = JoinCode.canonicalize(code) ?? code
        if hostCode != code { stopHost(); hostCode = code }
        for (id, session) in hostSessions where !guestIDs.contains(id) {
            session.stop(); hostSessions[id] = nil
        }
        for guestID in guestIDs where hostSessions[guestID] == nil {
            startHostSession(code: code, guestID: guestID)
        }
        sharedChiakiBridge.forwardingEnabled = !hostSessions.isEmpty
        refreshVoice()
    }

    private func startHostSession(code: String, guestID: String) {
        hostVideoState = "Video connecting to guest…"
        let session = MediaSession(role: .host, code: code, peerID: guestID)
        session.parameterSetProvider = parameterSetProvider
        session.fecEnabled = RelayService.shared.settingsProvider?().fecOn ?? true
        session.lowLatency = RelayService.shared.settingsProvider?().lowLatencyMode ?? true
        session.qosMarking = RelayService.shared.settingsProvider?().qosMarkingOn ?? true
        session.onState = { [weak self] text, _ in
            Task { @MainActor in
                self?.hostVideoState = text
                // Stats lines (fps/Mbps, 1/s) stay in Host tab
                // state; only real transitions hit the stream log.
                if !text.contains("Mbps") {
                    RelayService.shared.onHostLog?(text)
                }
            }
        }
        session.onIDRRequest = { [weak self] in
            Task { @MainActor in self?.requestIDRThrottled() }
        }
        session.onVoice = { pcm in VoiceChat.shared.receive(pcm) }
        hostSessions[guestID] = session
        session.start()
    }

    func stopHost() {
        sharedChiakiBridge.forwardingEnabled = false
        for session in hostSessions.values { session.stop() }
        hostSessions = [:]
        hostCode = nil
        hostVideoState = "Video idle"
        refreshVoice()
    }

    /// Raw Annex-B AU tap from the Chiaki bridge (chiaki thread).
    func hostVideoFrame(_ data: Data, codec: Int) {
        for session in hostSessions.values { session.sendVideo(au: data, codec: codec) }
    }
    /// Game rumble tap from the Chiaki bridge (chiaki thread):
    /// forwarded to active + queued guests over the media path.
    func hostRumble(left: UInt8, right: UInt8) {
        for session in hostSessions.values {
            session.sendRumble(left: left, right: right)
        }
    }
    /// PCM16 tap from the Chiaki bridge (chiaki thread).
    func hostAudioFrame(_ data: Data, channels: Int, sampleRate: Int) {
        for session in hostSessions.values {
            session.sendAudio(pcm: data, channels: channels, sampleRate: sampleRate)
        }
    }

    /// Voice chat on/off from settings + session presence.
    /// Capture only while a peer session exists; muted = receive.
    func refreshVoice() {
        let s = RelayService.shared.settingsProvider?()
        let inSession = !hostSessions.isEmpty || guestSession != nil
        VoiceChat.shared.gain = Float((s?.micVolume ?? 7) / 10)
        VoiceChat.shared.preferredInputName = s?.microphone
        VoiceChat.shared.onSend = { [weak self] pcm in
            guard let self else { return }
            for session in self.hostSessions.values { session.sendVoice(pcm) }
            self.guestSession?.sendVoice(pcm)
        }
        if (s?.voiceChat ?? false), inSession {
            let muted = !(UserDefaults.standard.object(
                forKey: "squirtleRemotePlay.micEnabled") as? Bool ?? true)
            VoiceChat.shared.start(muted: muted)
        } else {
            VoiceChat.shared.stop()
        }
    }

    private func requestIDRThrottled() {
        guard Date().timeIntervalSince(lastIDRRequest) > 1 else { return }
        lastIDRRequest = Date()
        onIDRRequest?()
    }

    // MARK: Guest

    /// Guest screenshot: ask host for a keyframe to capture.
    func requestGuestIDR() { guestSession?.sendIDRRequestPublic() }

    func startGuest(code: String) {
        let code = JoinCode.canonicalize(code) ?? code
        guard guestKey != code else { return }
        stopGuest()
        guestKey = code
        guestVideoLive = false
        guestVideoState = "Video connecting (STUN/TURN)…"
        guestDecoder.reset()
        guestDecoder.onLog = { [weak self] text in
            Task { @MainActor in self?.guestVideoState = "Video: \(text)" }
        }
        guestAudio.volume = guestVolume
        let session = MediaSession(role: .guest, code: code, peerID: nil)
        session.jitterBuffer = RelayService.shared.settingsProvider?().jitterBufferOn ?? true
        session.qosMarking = RelayService.shared.settingsProvider?().qosMarkingOn ?? true
        session.guestDecoder = guestDecoder
        session.parameterSetProvider = parameterSetProvider
        session.guestAudio = guestAudio
        session.onState = { [weak self] text, live in
            Task { @MainActor in
                self?.guestVideoState = text
                if live { self?.guestVideoLive = true }
            }
        }
        session.onVoice = { pcm in VoiceChat.shared.receive(pcm) }
        session.onRumble = { [weak self] left, right in
            guard let self else { return }
            self.guestRumble.vibrationStrength =
                min(max((RelayService.shared.settingsProvider?()
                    .vibrationStrength ?? 10) / 10, 0), 1)
            self.guestRumble.playRumble(left: left, right: right)
        }
        guestSession = session
        session.start()
        refreshVoice()
    }

    func stopGuest() {
        guestSession?.stop()
        guestSession = nil
        guestKey = nil
        guestVideoLive = false
        guestRumble.stopRumble()
        guestAudio.stop()
        guestDecoder.reset()
        refreshVoice()
    }

    // MARK: Signaling (MQTT via RelayService)

    private func handleSignal(_ msg: RelayMessage, asHost: Bool) {
        switch msg.type {
        case "media-candidates":
            guard let cand = msg.cand else { return }
            let list = MediaCandidate.decodeList(cand)
            if asHost {
                hostSessions[msg.from]?.receivePeerCandidates(list)
            } else {
                guestSession?.receivePeerCandidates(list)
            }
        case "idr-request":
            if asHost { requestIDRThrottled() }
        default: break
        }
    }
}

// MARK: - One media session (host or guest), queue-confined

final class MediaSession {
    enum Role: UInt8 { case host = 1, guest = 2 }
    let role: Role
    let peerID: String?
    var onState: ((String, Bool) -> Void)?
    var onIDRRequest: (() -> Void)?
    var onVoice: ((Data) -> Void)?
    var onRumble: ((UInt8, UInt8) -> Void)?  // guest: forwarded game vibration
    /// Host Low Latency Mode: 1 frame in flight instead of 2.
    var lowLatency = false
    var guestDecoder: VideoSampleDecoder?
    var guestAudio: StreamAudioPlayer?
    var parameterSetProvider: ((Int) -> Data?)?
    var fecEnabled = true
    var qosMarking = true
    var jitterBuffer = true { didSet { reassembler.jitterBuffer = jitterBuffer } }

    private let code: String
    private let key: SymmetricKey
    private let token = UInt64.random(in: .min ... .max)
    private let queue = DispatchQueue(label: "relay.media", qos: .userInitiated)
    private var fd: Int32 = -1
    private var readSource: DispatchSourceRead?
    private var timer: DispatchSourceTimer?
    private var stopped = false
    private var localPort: UInt16 = 0

    private var localCandidates: [MediaCandidate] = []
    private var peerCandidates: [MediaCandidate] = []
    private enum Path: Equatable {
        case direct(ip: String, port: UInt16)
        case turn(peerIP: String, peerPort: UInt16)
        var label: String {
            switch self {
            case .direct(let ip, _):
                return ip.hasPrefix("192.168.") || ip.hasPrefix("10.")
                    || ip.hasPrefix("172.") ? "direct (same WiFi)" : "direct P2P"
            case .turn: return "via TURN relay"
            }
        }
        var isDirect: Bool { if case .direct = self { return true }; return false }
    }
    private var lockedPath: Path?
    private var lastPeerPacketAt = Date.distantPast
    private var startedAt = Date()
    private var lastLockAt: Date?
    private var lastCandidateSignal = Date.distantPast
    private var lastProbe = Date.distantPast
    private var lastKeepalive = Date.distantPast
    private var lastStatePublish = Date.distantPast
    private var announcedFailure = false

    // STUN/TURN servers (free public infra).
    private static let stunServers = [("stun.l.google.com", UInt16(19302)),
                                      ("stun1.l.google.com", UInt16(19302)),
                                      ("stun.cloudflare.com", UInt16(3478))]
    private static let turnServers = [("openrelay.metered.ca", UInt16(80)),
                                      ("openrelay.metered.ca", UInt16(443))]
    private static let turnUsername = "openrelayproject"
    private static let turnPassword = "openrelayproject"
    private var resolved: [String: String] = [:]       // host -> ip
    private var stunTxns: [String: (ip: String, port: UInt16)] = [:]
    private var turnTxns: [String: (ip: String, port: UInt16)] = [:]
    private struct TurnAllocation {
        var serverIP: String; var serverPort: UInt16
        var relayIP: String; var relayPort: UInt16
        var realm: String; var nonce: String
        var expiresAt: Date
        var permissionIPs: Set<String> = []
        var permissionExpiresAt = Date.distantPast
    }
    private var turn: TurnAllocation?
    private var turnRealmNonce: [String: (realm: String, nonce: String)] = [:]  // server ip:port
    private var turnFailed = false
    private var lastTurnAttempt = Date.distantPast

    // Media state
    private var frameID: UInt32 = 0
    private var audioSeq: UInt32 = 0
    private let reassembler = AUReassembler()
    private var guestAudioRate = 0
    private var bytesWindow = 0
    private var framesWindow = 0
    private var windowStart = Date()
    private var bitrateMbps = 0.0
    private var fps = 0
    private var droppedNoPath = 0
    private var lastIDRFromGuest = Date.distantPast
    private var lastRumbleSeq: UInt32 = 0
    // Congestion control: sendVideo/sendAudio are called on the
    // chiaki thread and hop to `queue`. Without a bound, a slow
    // guest path queued stale frames unboundedly — encrypting and
    // sending seconds-old video while stealing CPU from decode.
    // Cap in-flight frames; when congested drop until the next
    // keyframe (guest chain stays valid) and ask the PS5 for one.
    private let pendingLock = NSLock()
    private var pendingVideo = 0
    private var pendingAudio = 0
    private var dropUntilKeyframe = false

    init(role: Role, code: String, peerID: String?) {
        self.role = role
        // Media key derives from the canonical code, same as relay.
        let code = JoinCode.canonicalize(code)
            ?? code.trimmingCharacters(in: .whitespaces).uppercased()
        self.code = code
        self.peerID = peerID
        self.key = SymmetricKey(data: SHA256.hash(
            data: Data(JoinCode.mediaKeyInput(code).utf8)))
    }

    func start() {
        queue.async { [weak self] in self?.startOnQueue() }
    }
    func stop() {
        queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            self.stopped = true
            self.timer?.cancel()
            self.readSource?.cancel()
            if self.fd >= 0 { close(self.fd); self.fd = -1 }
        }
    }

    private func startOnQueue() {
        startedAt = Date()
        fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { publishState("Video failed: no UDP socket", live: false); return }
        var rcvbuf: Int32 = 4 << 20  // absorb keyframe bursts
        setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &rcvbuf,
                   socklen_t(MemoryLayout<Int32>.size))
        var sndbuf: Int32 = 1 << 20
        setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &sndbuf,
                   socklen_t(MemoryLayout<Int32>.size))
        if qosMarking {
            // DSCP EF (46 << 2) + Darwin net-service type VI
            // (interactive video): WiFi WMM + router QoS priority
            // for guest media over bulk traffic.
            var tos: Int32 = 46 << 2
            setsockopt(fd, IPPROTO_IP, IP_TOS, &tos,
                       socklen_t(MemoryLayout<Int32>.size))
            var serviceType: Int32 = 3  // NET_SERVICE_TYPE_VI
            setsockopt(fd, SOL_SOCKET, 0x1116, &serviceType,  // SO_NET_SERVICE_TYPE
                       socklen_t(MemoryLayout<Int32>.size))
        }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = INADDR_ANY
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else { publishState("Video failed: UDP bind", live: false); return }
        var actual = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &actual) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                _ = getsockname(fd, $0, &len)
            }
        }
        localPort = UInt16(bigEndian: actual.sin_port)
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        for ip in Self.localIPv4Addresses() {
            localCandidates.append(MediaCandidate(kind: .host, ip: ip, port: localPort))
        }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.receiveAvailable() }
        source.resume()
        readSource = source

        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.1, repeating: 0.1)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t

        signalCandidates(force: true)
        gatherSTUNAndTURN()
    }

    // MARK: Candidate gathering

    private func resolve(_ host: String) -> String? {
        if let ip = resolved[host] { return ip }
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_DGRAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &result) == 0, let first = result else {
            return nil
        }
        defer { freeaddrinfo(result) }
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let node = cursor {
            if let sa = node.pointee.ai_addr {
                let ip = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                    String(cString: inet_ntoa($0.pointee.sin_addr))
                }
                resolved[host] = ip
                return ip
            }
            cursor = node.pointee.ai_next
        }
        return nil
    }

    private func gatherSTUNAndTURN() {
        for (host, port) in Self.stunServers {
            guard let ip = resolve(host) else { continue }
            let txn = Self.randomTxn()
            stunTxns[Self.txnKey(txn)] = (ip, port)
            sendRaw(STUN.build(type: STUN.bindingRequest, transactionID: txn),
                    ip: ip, port: port)
        }
        attemptTURN()
    }

    private func attemptTURN() {
        guard turn == nil else { return }
        lastTurnAttempt = Date()
        for (host, port) in Self.turnServers {
            guard let ip = resolve(host) else { continue }
            let serverKey = "\(ip):\(port)"
            let txn = Self.randomTxn()
            turnTxns[Self.txnKey(txn)] = (ip, port)
            let auth = turnRealmNonce[serverKey]
            sendRaw(STUN.allocateRequest(
                transactionID: txn,
                username: auth == nil ? nil : Self.turnUsername,
                realm: auth?.realm, nonce: auth?.nonce,
                password: Self.turnPassword), ip: ip, port: port)
        }
    }

    private static func randomTxn() -> [UInt8] {
        (0..<12).map { _ in UInt8.random(in: 0...255) }
    }
    private static func txnKey(_ txn: [UInt8]) -> String {
        txn.map { String(format: "%02x", $0) }.joined()
    }

    static func localIPv4Addresses() -> [String] {
        var out: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return out }
        defer { freeifaddrs(ifaddr) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let node = cursor {
            let ifa = node.pointee
            if let sa = ifa.ifa_addr, sa.pointee.sa_family == sa_family_t(AF_INET),
               ifa.ifa_flags & UInt32(IFF_UP) != 0,
               ifa.ifa_flags & UInt32(IFF_LOOPBACK) == 0 {
                let ip = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                    String(cString: inet_ntoa($0.pointee.sin_addr))
                }
                if !out.contains(ip) { out.append(ip) }
            }
            cursor = ifa.ifa_next
        }
        return out
    }

    // MARK: Signaling out (MQTT, via RelayService)

    private func signalCandidates(force: Bool = false) {
        guard force || Date().timeIntervalSince(lastCandidateSignal) > 3 else { return }
        lastCandidateSignal = Date()
        let cand = MediaCandidate.encodeList(localCandidates)
        let asHost = role == .host
        let peer = peerID
        Task { @MainActor in
            let relay = RelayService.shared
            let to = asHost ? peer : relay.hostSessionID
            relay.sendMediaSignal(RelayMessage(
                type: "media-candidates", from: relay.relaySessionID,
                to: to, cand: cand), asHost: asHost)
        }
    }

    func receivePeerCandidates(_ list: [MediaCandidate]) {
        queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            let new = list.filter { !self.peerCandidates.contains($0) }
            self.peerCandidates += new
            if !new.isEmpty {
                self.ensureTurnPermissions()
                self.probe()
                // Answer with our candidates too (guest may have
                // signaled before host media started).
                self.signalCandidates(force: true)
            }
        }
    }

    // MARK: Probing / locking

    private func probe() {
        guard lockedPath == nil || !(lockedPath?.isDirect ?? true) else { return }
        lastProbe = Date()
        let hello = encrypt(MediaPacket.helloPacket(role: role.rawValue, token: token))
        for cand in peerCandidates {
            switch cand.kind {
            case .host, .srflx:
                sendRaw(hello, ip: cand.ip, port: cand.port)
            case .relay:
                if let turn {
                    if let wrapped = STUN.sendIndication(
                        transactionID: Self.randomTxn(), peerIP: cand.ip,
                        peerPort: cand.port, payload: hello) {
                        sendRaw(wrapped, ip: turn.serverIP, port: turn.serverPort)
                    }
                } else {
                    // No allocation yet: direct hello to the relay
                    // address can still land if peer permissioned us.
                    sendRaw(hello, ip: cand.ip, port: cand.port)
                }
            }
        }
    }

    private func ensureTurnPermissions() {
        guard let turn else { return }
        let ips = Set(peerCandidates.map(\.ip)).subtracting(turn.permissionIPs)
        let expired = Date() > turn.permissionExpiresAt
        guard !ips.isEmpty || expired else { return }
        var updated = turn
        let targets = expired ? Set(peerCandidates.map(\.ip)) : ips
        for ip in targets {
            if let req = STUN.createPermissionRequest(
                transactionID: Self.randomTxn(), peerIP: ip, peerPort: 0,
                username: Self.turnUsername, realm: turn.realm,
                nonce: turn.nonce, password: Self.turnPassword) {
                sendRaw(req, ip: turn.serverIP, port: turn.serverPort)
            }
            updated.permissionIPs.insert(ip)
        }
        updated.permissionExpiresAt = Date().addingTimeInterval(240)
        self.turn = updated
    }

    private func lock(_ path: Path) {
        let wasLocked = lockedPath != nil
        lockedPath = path
        lastPeerPacketAt = Date()
        lastLockAt = Date()
        announcedFailure = false
        if !wasLocked || path.isDirect {
            publishState(stateText(), live: role == .guest && reassembler.framesReleased > 0)
            if role == .host { onIDRRequest?() }  // guest needs a keyframe now
            if role == .guest { sendIDRRequest() }
        }
    }

    private func unlock(reason: String) {
        guard lockedPath != nil else { return }
        lockedPath = nil
        publishState(reason, live: false)
        probe()
    }

    // MARK: Sending media (host)

    func sendVideo(au: Data, codec: Int) {
        pendingLock.lock()
        let congested = pendingVideo >= (lowLatency ? 1 : 2)
        if !congested { pendingVideo += 1 }
        pendingLock.unlock()
        if congested {
            // Already 2 frames in flight: this one would only add
            // latency. Drop it (and following P-frames, whose
            // references the guest would miss) until a keyframe.
            if MediaPacket.isKeyframe(annexB: au, codec: codec) {
                queue.async { [weak self] in self?.dropUntilKeyframe = false }
            } else {
                queue.async { [weak self] in
                    guard let self, !self.dropUntilKeyframe else { return }
                    self.dropUntilKeyframe = true
                    self.onIDRRequest?()
                }
                return
            }
            pendingLock.lock(); pendingVideo += 1; pendingLock.unlock()
        }
        queue.async { [weak self] in
            guard let self else { return }
            self.pendingLock.lock(); self.pendingVideo -= 1; self.pendingLock.unlock()
            guard !self.stopped, self.role == .host else { return }
            guard self.lockedPath != nil else { self.droppedNoPath += 1; return }
            let keyframe = MediaPacket.isKeyframe(annexB: au, codec: codec)
            if self.dropUntilKeyframe, !keyframe { return }
            if keyframe { self.dropUntilKeyframe = false }
            var au = au
            if keyframe,
               !VideoSampleDecoder.hasParameterSets(annexB: au, codec: codec),
               let params = self.parameterSetProvider?(codec) {
                // Guest joined after SPS/PPS went out; without
                // them its decoder stays black forever.
                au = params + au
            }
            self.frameID &+= 1
            let pts = UInt32(truncatingIfNeeded:
                Int(Date().timeIntervalSince1970 * 1000))
            let fragments = MediaPacket.fragmentVideo(
                au: au, codec: codec, keyframe: keyframe,
                frameID: self.frameID, ptsMs: pts,
                fecEnabled: self.fecEnabled)
            for (index, fragment) in fragments.enumerated() {
                self.sendMedia(self.encrypt(fragment))
                // Pace bursts: a keyframe is 100+ datagrams; firing
                // them instantly overflowed the guest/WiFi queues,
                // losing fragments and killing whole frames (guest
                // black at 3 fps). ~8 packets per 0.4 ms spreads a
                // keyframe over ~5 ms, inside the frame budget.
                if index % 8 == 7 { usleep(400) }
            }
            self.bytesWindow += au.count
            self.framesWindow += 1
        }
    }

    private var voiceSeq: UInt32 = 0
    func sendVoice(_ pcm: Data) {
        queue.async { [weak self] in
            guard let self, !self.stopped, self.lockedPath != nil else { return }
            self.voiceSeq &+= 1
            self.sendMedia(self.encrypt(MediaPacket.voicePacket(
                seq: self.voiceSeq, pcmMono16: pcm)))
        }
    }

    private var rumbleSeq: UInt32 = 0
    /// Host -> guest rumble. Latest-wins, no queue bound needed:
    /// native coalesces to meaningful changes only.
    func sendRumble(left: UInt8, right: UInt8) {
        queue.async { [weak self] in
            guard let self, !self.stopped, self.role == .host,
                  self.lockedPath != nil else { return }
            self.rumbleSeq &+= 1
            self.sendMedia(self.encrypt(MediaPacket.rumblePacket(
                seq: self.rumbleSeq, left: left, right: right)))
        }
    }

    func sendAudio(pcm: Data, channels: Int, sampleRate: Int) {
        pendingLock.lock()
        if pendingAudio >= 4 { pendingLock.unlock(); return }  // stale audio = drop
        pendingAudio += 1
        pendingLock.unlock()
        queue.async { [weak self] in
            guard let self else { return }
            self.pendingLock.lock(); self.pendingAudio -= 1; self.pendingLock.unlock()
            guard !self.stopped, self.role == .host,
                  self.lockedPath != nil else { return }
            let (mono, rate) = MediaPacket.downmixMono(
                pcm: pcm, channels: channels, sampleRate: sampleRate)
            guard !mono.isEmpty else { return }
            self.audioSeq &+= 1
            self.sendMedia(self.encrypt(MediaPacket.audioPacket(
                seq: self.audioSeq, sampleRate: rate, pcmMono16: mono)))
            self.bytesWindow += mono.count
        }
    }

    private func sendMedia(_ datagram: Data) {
        guard let path = lockedPath else { return }
        switch path {
        case .direct(let ip, let port):
            sendRaw(datagram, ip: ip, port: port)
        case .turn(let peerIP, let peerPort):
            guard let turn,
                  let wrapped = STUN.sendIndication(
                    transactionID: Self.randomTxn(), peerIP: peerIP,
                    peerPort: peerPort, payload: datagram) else { return }
            sendRaw(wrapped, ip: turn.serverIP, port: turn.serverPort)
        }
    }

    func sendIDRRequestPublic() { sendIDRRequest() }
    private func sendIDRRequest() {
        // UDP if locked, MQTT as backup (QoS0 either way, throttled
        // host-side). Guest -> host only.
        if lockedPath != nil { sendMedia(encrypt(MediaPacket.idrPacket())) }
        Task { @MainActor in
            let relay = RelayService.shared
            relay.sendMediaSignal(RelayMessage(
                type: "idr-request", from: relay.relaySessionID,
                to: relay.hostSessionID), asHost: false)
        }
    }

    // MARK: Receiving

    private func receiveAvailable() {
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            var src = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = buffer.withUnsafeMutableBufferPointer { buf in
                withUnsafeMutablePointer(to: &src) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        recvfrom(fd, buf.baseAddress, buf.count, 0, $0, &len)
                    }
                }
            }
            if n <= 0 { return }
            let data = Data(buffer[0..<n])
            let ip = String(cString: inet_ntoa(src.sin_addr))
            let port = UInt16(bigEndian: src.sin_port)
            handleDatagram(data, fromIP: ip, fromPort: port)
        }
    }

    private func handleDatagram(_ data: Data, fromIP: String, fromPort: UInt16) {
        if STUN.isSTUN(data), let msg = STUN.parse(data) {
            handleSTUN(msg, fromIP: fromIP, fromPort: fromPort)
            return
        }
        handleMedia(data, path: .direct(ip: fromIP, port: fromPort))
    }

    private func handleSTUN(_ msg: STUN.Message, fromIP: String, fromPort: UInt16) {
        switch msg.type {
        case STUN.bindingSuccess:
            guard stunTxns[Self.txnKey(msg.transactionID)] != nil else { return }
            let mapped = msg.attr(0x0020).flatMap {
                STUN.xorAddress($0, transactionID: msg.transactionID)
            } ?? msg.attr(0x0001).flatMap { STUN.mappedAddress($0) }
            guard let mapped else { return }
            let cand = MediaCandidate(kind: .srflx, ip: mapped.ip, port: mapped.port)
            if !localCandidates.contains(cand) {
                localCandidates.append(cand)
                signalCandidates(force: true)
            }
        case STUN.allocateError:
            guard let server = turnTxns[Self.txnKey(msg.transactionID)],
                  let realmData = msg.attr(0x0014),
                  let nonceData = msg.attr(0x0015),
                  let realm = String(data: realmData, encoding: .utf8),
                  let nonce = String(data: nonceData, encoding: .utf8) else {
                turnFailed = true
                return
            }
            // 401 challenge: retry authenticated (also covers stale nonce).
            turnRealmNonce["\(server.ip):\(server.port)"] = (realm, nonce)
            if var t = turn, t.serverIP == server.ip, t.serverPort == server.port {
                t.realm = realm; t.nonce = nonce; turn = t
            }
            let txn = Self.randomTxn()
            turnTxns[Self.txnKey(txn)] = server
            sendRaw(STUN.allocateRequest(
                transactionID: txn, username: Self.turnUsername,
                realm: realm, nonce: nonce, password: Self.turnPassword),
                ip: server.ip, port: server.port)
        case STUN.allocateSuccess, STUN.refreshSuccess:
            guard let server = turnTxns[Self.txnKey(msg.transactionID)] else { return }
            let relayed = msg.attr(0x0016).flatMap {
                STUN.xorAddress($0, transactionID: msg.transactionID)
            }
            let lifetime = msg.attr(0x000D).map {
                Int(MediaPacket.readBE32([UInt8]($0), 0))
            } ?? 600
            if let relayed {
                let auth = turnRealmNonce["\(server.ip):\(server.port)"]
                if turn == nil || turn?.serverIP == server.ip {
                    turn = TurnAllocation(
                        serverIP: server.ip, serverPort: server.port,
                        relayIP: relayed.ip, relayPort: relayed.port,
                        realm: auth?.realm ?? turn?.realm ?? "",
                        nonce: auth?.nonce ?? turn?.nonce ?? "",
                        expiresAt: Date().addingTimeInterval(Double(lifetime)),
                        permissionIPs: turn?.permissionIPs ?? [],
                        permissionExpiresAt: turn?.permissionExpiresAt ?? .distantPast)
                    let cand = MediaCandidate(kind: .relay, ip: relayed.ip,
                                              port: relayed.port)
                    if !localCandidates.contains(cand) {
                        localCandidates.append(cand)
                        signalCandidates(force: true)
                    }
                    ensureTurnPermissions()
                    probe()
                }
            } else if var t = turn {
                t.expiresAt = Date().addingTimeInterval(Double(lifetime))
                turn = t
            }
        case STUN.dataIndication:
            guard let unwrapped = STUN.parseDataIndication(msg) else { return }
            handleMedia(unwrapped.payload,
                        path: .turn(peerIP: unwrapped.ip, peerPort: unwrapped.port))
        default:
            break
        }
    }

    private func handleMedia(_ datagram: Data, path: Path) {
        guard let plain = decrypt(datagram), let type = plain.first else { return }
        // Authenticated (knows the join code). Lock/upgrade path.
        if lockedPath == nil {
            lock(path)
        } else if lockedPath == path {
            lastPeerPacketAt = Date()
        } else if path.isDirect, !(lockedPath?.isDirect ?? false) {
            lock(path)  // upgrade TURN -> direct
        }
        switch type {
        case MediaPacket.hello:
            break  // liveness handled above
        case MediaPacket.video where role == .guest:
            guard let fragment = MediaPacket.parseVideo(plain) else { return }
            bytesWindow += plain.count
            let frames = reassembler.feed(fragment, now: Date().timeIntervalSince1970)
            deliver(frames)
            if reassembler.needsKeyframe,
               Date().timeIntervalSince(lastIDRFromGuest) > 1 {
                lastIDRFromGuest = Date()
                sendIDRRequest()
            }
        case MediaPacket.fec where role == .guest:
            guard let packet = MediaPacket.parseFEC(plain) else { return }
            bytesWindow += plain.count
            deliver(reassembler.feedFEC(packet, now: Date().timeIntervalSince1970))
            if reassembler.needsKeyframe,
               Date().timeIntervalSince(lastIDRFromGuest) > 1 {
                lastIDRFromGuest = Date()
                sendIDRRequest()
            }
        case MediaPacket.audio where role == .guest:
            guard let audio = MediaPacket.parseAudio(plain) else { return }
            if audio.sampleRate != guestAudioRate {
                guestAudioRate = audio.sampleRate
                guestAudio?.setHeader(channels: 1, sampleRate: audio.sampleRate)
            }
            guestAudio?.enqueuePCM16(audio.pcm)
        case MediaPacket.voice:
            if let v = MediaPacket.parseAudio(plain) { onVoice?(v.pcm) }
        case MediaPacket.rumble where role == .guest:
            guard let r = MediaPacket.parseRumble(plain) else { return }
            // Latest wins: a reordered stale level must not
            // override a newer one (wrap-safe compare).
            if lastRumbleSeq != 0,
               Int32(bitPattern: r.seq &- lastRumbleSeq) <= 0 { return }
            lastRumbleSeq = r.seq
            onRumble?(r.left, r.right)
        case MediaPacket.ack where role == .host:
            break
        case MediaPacket.idrRequest where role == .host:
            onIDRRequest?()
        default:
            break
        }
    }

    private func deliver(_ frames: [AUReassembler.Frame]) {
        for frame in frames {
            framesWindow += 1
            if guestDecoder?.enqueue(annexB: frame.au, codec: frame.codec) == false {
                // Decoder can't use this (missing params/format):
                // drop P-frames, keep requesting IDR until a
                // keyframe actually displays.
                reassembler.invalidate()
                if Date().timeIntervalSince(lastIDRFromGuest) > 1 {
                    lastIDRFromGuest = Date()
                    sendIDRRequest()
                }
            }
        }
        if !frames.isEmpty, guestDecoder?.hasFirstFrame == true {
            publishState(stateText(), live: true)
        }
    }

    // MARK: Tick: probes, keepalive, timeouts, refresh, stats

    private func tick() {
        guard !stopped else { return }
        let now = Date()
        // Stats window (1 s)
        if now.timeIntervalSince(windowStart) >= 1 {
            bitrateMbps = Double(bytesWindow) * 8 / 1_000_000
            fps = framesWindow
            bytesWindow = 0; framesWindow = 0; windowStart = now
            if lockedPath != nil { publishState(stateText(), live: role == .guest && reassembler.framesReleased > 0) }
        }
        // Re-signal candidates until locked; probe pairs.
        if lockedPath == nil {
            signalCandidates()
            if now.timeIntervalSince(lastProbe) > 0.2 { probe() }
            // Retry STUN/TURN gathering if nothing arrived.
            if turn == nil, now.timeIntervalSince(lastTurnAttempt) > 6 {
                gatherSTUNAndTURN()
            }
            let reference = lastLockAt ?? startedAt
            if now.timeIntervalSince(reference) > 15, !announcedFailure {
                announcedFailure = true
                publishState(role == .guest
                    ? "Video P2P failed (NAT blocks direct, TURN unreachable) — input still works, retrying…"
                    : "Guest video P2P failed (NAT/TURN) — input still works, retrying…",
                    live: false)
            }
        } else {
            // Keepalive hello (NAT binding + liveness) + guest ack.
            if now.timeIntervalSince(lastKeepalive) > 1 {
                lastKeepalive = now
                sendMedia(encrypt(MediaPacket.helloPacket(role: role.rawValue, token: token)))
                if role == .guest {
                    sendMedia(encrypt(MediaPacket.ackPacket(
                        lastFrame: 0,
                        framesReceived: UInt32(clamping: reassembler.framesReleased))))
                }
            }
            if now.timeIntervalSince(lastPeerPacketAt) > 4 {
                unlock(reason: role == .guest
                    ? "Video reconnecting…" : "Guest video reconnecting…")
            }
        }
        // TURN refresh before expiry.
        if let turn, now > turn.expiresAt.addingTimeInterval(-120) {
            let txn = Self.randomTxn()
            turnTxns[Self.txnKey(txn)] = (turn.serverIP, turn.serverPort)
            sendRaw(STUN.refreshRequest(
                transactionID: txn, username: Self.turnUsername,
                realm: turn.realm, nonce: turn.nonce,
                password: Self.turnPassword),
                ip: turn.serverIP, port: turn.serverPort)
            var t = turn
            t.expiresAt = now.addingTimeInterval(300)  // avoid spam; success updates
            self.turn = t
        }
        ensureTurnPermissions()
        if role == .guest {
            let frames = reassembler.tick(now: now.timeIntervalSince1970)
            deliver(frames)
            // Black-screen recovery: keep asking for a keyframe
            // until frames actually release (one request on lock
            // was easily lost with the first keyframe's fragments).
            if lockedPath != nil, reassembler.needsKeyframe,
               now.timeIntervalSince(lastIDRFromGuest) > 1 {
                lastIDRFromGuest = now
                sendIDRRequest()
            }
        }
    }

    private func stateText() -> String {
        guard let path = lockedPath else {
            return role == .guest ? "Video connecting (NAT punch)…"
                                  : "Video connecting to guest…"
        }
        if role == .guest {
            if guestDecoder?.hasFirstFrame != true {
                return "Video connected \(path.label) — waiting for first frame…"
            }
            return String(format: "Video LIVE %@ · %d fps · %.1f Mbps",
                          path.label, fps, bitrateMbps)
        }
        return String(format: "Guest video %@ · %d fps · %.1f Mbps",
                      path.label, fps, bitrateMbps)
    }

    private var lastPublishedText = ""
    private var lastPublishedLive = false
    private func publishState(_ text: String, live: Bool) {
        // deliver() calls this per frame; dedupe + 0.4 s throttle
        // (first live transition always goes through immediately).
        let firstLive = live && !lastPublishedLive
        guard firstLive || text != lastPublishedText,
              firstLive || Date().timeIntervalSince(lastStatePublish) > 0.4
        else { return }
        lastStatePublish = Date()
        lastPublishedText = text
        lastPublishedLive = live
        onState?(text, live)
    }

    // MARK: Crypto + raw UDP

    private func encrypt(_ plain: Data) -> Data {
        (try? ChaChaPoly.seal(plain, using: key).combined) ?? Data()
    }
    private func decrypt(_ datagram: Data) -> Data? {
        guard let box = try? ChaChaPoly.SealedBox(combined: datagram) else { return nil }
        return try? ChaChaPoly.open(box, using: key)
    }

    private func sendRaw(_ data: Data, ip: String, port: UInt16) {
        guard fd >= 0, !data.isEmpty else { return }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr(ip)
        data.withUnsafeBytes { raw in
            _ = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, raw.baseAddress, data.count, 0, $0,
                           socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }
}
