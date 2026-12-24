import Foundation

// NativeChiakiBridge: Swift side of Native/ChiakiNative (srp_chiaki.h).
// Compiled only in the chiaki build (CHIAKI_NATIVE_LINKED). The default
// build uses StubChiakiBridge and never references these symbols.
//
// Ownership: C callbacks receive `user` = unretained pointer to self.
// The owner must keep the bridge alive while a session runs and call
// stopStream() before releasing it. Video/audio callbacks fire on
// chiaki threads; onEvent is forwarded on that same thread — UI layers
// must hop to main themselves.
#if CHIAKI_NATIVE_LINKED

final class NativeChiakiBridge: ChiakiBridge {
    var onEvent: ((StreamEvent) -> Void)?
    var onFrameTap: ((Data, Int) -> Void)?
    var onAudioTap: ((Data, Int, Int) -> Void)?
    var onRumbleTap: ((UInt8, UInt8) -> Void)?
    var onTriggerTap: ((Int, Int, [UInt8], [UInt8], Int) -> Void)?
    var forwardingEnabled = false
    private let logLock = NSLock()
    private var suppressedLogs = 0
    private var lastSuppressedLogAt = Date.distantPast
    private var audioChannels = 0
    private var audioRate = 0

    /// Decode/display + audio sinks. The stream view attaches
    /// decoder.displayLayer; host-relay passthrough uses onEvent
    /// .videoFrame (raw Annex-B) instead of decoding.
    let decoder = VideoSampleDecoder()
    let audioPlayer = StreamAudioPlayer()
    let controllerInput = ControllerInput()
    /// When true (host forwarding to a guest), skip local decode and
    /// only forward encoded frames via onEvent.
    var passthroughVideo = false

    private let queue = DispatchQueue(label: "com.squirtle.remoteplay.chiaki",
                                      qos: .userInitiated)

    init() {
        controllerInput.onState = { [weak self] state in
            self?.sendController(state)
        }
        decoder.onLog = { [weak self] message in
            self?.onEvent?(.log(message))
        }
        controllerInput.onRumbleLog = { [weak self] message in
            self?.onEvent?(.log(message))
        }
    }

    func setTouchState(_ state: ControllerState) {
        controllerInput.touchState = state
    }

    func setGuestState(_ state: ControllerState) {
        controllerInput.guestState = state
    }

    func testRumble() { controllerInput.testRumble() }

    func configureInput(deadzoneLeft: Double, deadzoneRight: Double, vibration: Double) {
        controllerInput.deadzoneLeftPercent = deadzoneLeft
        controllerInput.deadzoneRightPercent = deadzoneRight
        controllerInput.vibrationStrength = min(max(vibration, 0), 1)
    }

    func discover() async -> [PS5Console] {
        await withCheckedContinuation { continuation in
            queue.async {
                final class Box { var hosts: [PS5Console] = [] }
                let box = Box()
                let cb: @convention(c) (UnsafePointer<srp_host>?, UnsafeMutableRawPointer?) -> Void = { hostPtr, user in
                    guard let hostPtr, let user else { return }
                    let box = Unmanaged<Box>.fromOpaque(user).takeUnretainedValue()
                    var host = hostPtr.pointee
                    box.hosts.append(PS5Console(
                        id: cString(&host.id), name: cString(&host.name),
                        host: cString(&host.addr), isPS5: host.is_ps5 != 0,
                        state: Int(host.state), requestPort: Int(host.request_port)))
                }
                _ = srp_discover(8000, cb, Unmanaged.passUnretained(box).toOpaque())
                continuation.resume(returning: box.hosts)
            }
        }
    }

    func pair(console: PS5Console, pin: String, psnAccountID: Data?) async throws {
        guard pin.count == 8, pin.allSatisfy(\.isNumber), let pinValue = UInt32(pin) else {
            throw ChiakiError.invalidPIN
        }
        if console.isPS5 && (psnAccountID?.count ?? 0) != 8 {
            throw ChiakiError.needsPSNAccountID
        }
        let paired: PairedHost = try await withCheckedThrowingContinuation { continuation in
            queue.async {
                var result = srp_pair_result()
                let status: srp_result = console.host.withCString { hostPtr in
                    if let accountID = psnAccountID {
                        return accountID.withUnsafeBytes { raw in
                            srp_pair(hostPtr, console.isPS5, pinValue,
                                     raw.bindMemory(to: UInt8.self).baseAddress,
                                     nil, 30000, &result)
                        }
                    }
                    return srp_pair(hostPtr, console.isPS5, pinValue,
                                    nil, nil, 30000, &result)
                }
                guard status == SRP_OK else {
                    continuation.resume(throwing: status == SRP_ERR_TIMEOUT
                        ? ChiakiError.streamFailed("pairing timed out")
                        : ChiakiError.pairingFailed)
                    return
                }
                let registKey = withUnsafeBytes(of: result.regist_key) { Data($0) }
                let morning = withUnsafeBytes(of: result.morning) { Data($0) }
                continuation.resume(returning: PairedHost(
                    consoleID: console.id, name: console.name, host: console.host,
                    isPS5: console.isPS5, registKey: registKey,
                    registKeyHex: cString(&result.regist_key_hex),
                    morning: morning))
            }
        }
        PairedHostStore.save(paired)
    }

    private var lastConsole: PS5Console?
    private var lastQuality = "1080p60"
    private var lastHdr = false
    private var lastCodec = "H.265"
    func restartStream(h264Fallback: Bool) {
        guard let console = lastConsole else {
            requestIDR(); return
        }
        onEvent?(.log(h264Fallback
            ? "first-frame ladder: temporary H.264 fallback "
                + "(saved codec preference untouched)"
            : "first-frame ladder: stream restart"))
        stopStream()
        Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            try? await self.startStream(
                console: console, quality: self.lastQuality,
                hdr: h264Fallback ? false : self.lastHdr,
                codec: h264Fallback ? "H.264" : self.lastCodec)
        }
    }
    func startStream(console: PS5Console, quality: String, hdr: Bool, codec: String) async throws {
        lastConsole = console; lastQuality = quality
        lastHdr = hdr; lastCodec = codec
        guard let profile = VideoProfile(quality: quality, isPS5: console.isPS5, hdr: hdr, codecName: codec) else {
            throw ChiakiError.unknownQuality(quality)
        }
        guard let paired = PairedHostStore.load(consoleID: console.id),
              paired.registKey.count == 16, paired.morning.count == 16 else {
            throw ChiakiError.noPairedHost
        }
        decoder.reset()
        audioPlayer.start()
        controllerInput.start()

        var callbacks = srp_callbacks()
        callbacks.on_event = srpEventCallback
        callbacks.on_video = srpVideoCallback
        callbacks.on_audio_header = srpAudioHeaderCallback
        callbacks.on_audio_pcm = srpAudioPCMCallback
        callbacks.on_rumble = srpRumbleCallback
        callbacks.on_trigger_effects = srpTriggerCallback

        var config = srp_stream_config()
        config.ps5 = console.isPS5
        config.width = Int32(profile.width)
        config.height = Int32(profile.height)
        config.fps = Int32(profile.fps)
        config.bitrate_kbps = Int32(profile.bitrateKbps)
        config.codec = Int32(profile.codec)
        withUnsafeMutableBytes(of: &config.regist_key) { dst in
            paired.registKey.copyBytes(to: dst.bindMemory(to: UInt8.self))
        }
        withUnsafeMutableBytes(of: &config.morning) { dst in
            paired.morning.copyBytes(to: dst.bindMemory(to: UInt8.self))
        }
        let user = Unmanaged.passUnretained(self).toOpaque()
        let status: srp_result = console.host.withCString { hostPtr in
            config.host = hostPtr
            return srp_start(&config, &callbacks, user)
        }
        guard status == SRP_OK else {
            controllerInput.stop()
            audioPlayer.stop()
            throw ChiakiError.streamFailed("srp_start failed (\(status.rawValue))")
        }
    }

    func stopStream() {
        srp_stop()
        controllerInput.guestState = .idle
        controllerInput.stop()
        audioPlayer.stop()
        decoder.reset()
    }

    func sendController(_ state: ControllerState) {
        srp_set_controller_touch(state.buttons, Int32(state.l2), Int32(state.r2),
                                 Int32(state.leftX), Int32(state.leftY),
                                 Int32(state.rightX), Int32(state.rightY),
                                 state.touchpadActive,
                                 Int32(state.touchpadX), Int32(state.touchpadY))
    }

    func setLoginPin(_ pin: String) {
        pin.withCString { srp_set_login_pin($0) }
    }

    func requestIDR() {
        _ = srp_request_idr()
    }

    func wake(console: PS5Console) {
        guard let paired = PairedHostStore.load(consoleID: console.id) else { return }
        let credential = paired.registKeyHex.withCString { srp_credential_from_hex($0) }
        queue.async {
            console.host.withCString { _ = srp_wake($0, credential, console.isPS5) }
        }
    }

    // Called from C callbacks (chiaki threads).
    fileprivate func handleEvent(type: Int32, message: String) {
        switch Int(type) {
        case SRP_EV_CONNECTED: onEvent?(.connected)
        case SRP_EV_QUIT: onEvent?(.disconnected(reason: message))
        case SRP_EV_LOGIN_PIN_REQUEST:
            onEvent?(.loginPinRequest(incorrect: message == "incorrect"))
        case SRP_EV_NICKNAME: onEvent?(.nickname(message))
        default:
            // Takion packet-loss lines can arrive many times a
            // second on a bad connection; forwarding each one to
            // the UI re-rendered the stream view and made the
            // lag worse. Count them, summarize at most 1/10 s.
            let lower = message.lowercased()
            if lower.contains("takion") || lower.contains("dropping")
                || lower.contains("missing") {
                logLock.lock()
                suppressedLogs += 1
                let due = Date().timeIntervalSince(lastSuppressedLogAt) > 10
                let count = suppressedLogs
                if due { suppressedLogs = 0; lastSuppressedLogAt = Date() }
                logLock.unlock()
                if due {
                    onEvent?(.log("network: \(count) dropped/missing-frame reports (suppressed)"))
                }
            } else {
                onEvent?(.log(message))
            }
        }
    }

    private var awaitingKeyframe = false
    private var lastIDRRequestAt = Date.distantPast
    fileprivate func handleVideo(_ data: Data, codec: Int, framesLost: Int) -> Bool {
        // Chiaki FEC could not recover lost packets: this AU (and
        // P-frames after it) reference missing data and decode as
        // corrupt smear at reduced fps. Drop until the next
        // keyframe instead of showing/forwarding corruption, and
        // ask the PS5 for that keyframe (throttled).
        let keyframe = MediaPacket.isKeyframe(annexB: data, codec: codec)
        if framesLost > 0, !keyframe { awaitingKeyframe = true }
        if awaitingKeyframe, !keyframe {
            if Date().timeIntervalSince(lastIDRRequestAt) > 1 {
                lastIDRRequestAt = Date()
                requestIDR()
            }
            return true
        }
        awaitingKeyframe = false
        // No per-frame onEvent: nothing consumed .videoFrame, but
        // StreamView's handler dispatched to the main queue for
        // every frame (60/s) — pure frame-time theft. Guest
        // forwarding only while a guest is actually active.
        if forwardingEnabled { onFrameTap?(data, codec) }
        if passthroughVideo { return true }
        return decoder.enqueue(annexB: data, codec: codec)
    }

    fileprivate func handleAudioHeader(channels: Int, rate: Int) {
        audioChannels = channels
        audioRate = rate
    }
    fileprivate func handleAudioPCM(_ data: Data) {
        if forwardingEnabled, audioChannels > 0, audioRate > 0 {
            onAudioTap?(data, audioChannels, audioRate)
        }
    }
}

// MARK: - C callback trampolines

private func bridge(from user: UnsafeMutableRawPointer?) -> NativeChiakiBridge? {
    guard let user else { return nil }
    return Unmanaged<NativeChiakiBridge>.fromOpaque(user).takeUnretainedValue()
}

private let srpEventCallback: @convention(c) (Int32, UnsafePointer<CChar>?, UnsafeMutableRawPointer?) -> Void = { type, msg, user in
    bridge(from: user)?.handleEvent(type: type,
                                    message: msg.map { String(cString: $0) } ?? "")
}

private let srpVideoCallback: @convention(c) (UnsafePointer<UInt8>?, Int, Int32, Int32, UnsafeMutableRawPointer?) -> Bool = { buf, len, framesLost, codec, user in
    guard let buf, len > 0, let bridge = bridge(from: user) else { return false }
    // Zero-copy when solo: the decoder consumes the AU
    // synchronously inside this callback, so no Data copy of
    // every frame. Forwarding queues async, so it needs the copy.
    let data = bridge.forwardingEnabled
        ? Data(bytes: buf, count: len)
        : Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: buf),
               count: len, deallocator: .none)
    return bridge.handleVideo(data, codec: Int(codec),
                              framesLost: Int(framesLost))
}

private let srpAudioHeaderCallback: @convention(c) (Int32, Int32, Int32, UnsafeMutableRawPointer?) -> Void = { channels, rate, frameSize, user in
    guard let bridge = bridge(from: user) else { return }
    bridge.handleAudioHeader(channels: Int(channels), rate: Int(rate))
    bridge.audioPlayer.setHeader(channels: Int(channels), sampleRate: Int(rate))
}

private let srpAudioPCMCallback: @convention(c) (UnsafePointer<UInt8>?, Int, UnsafeMutableRawPointer?) -> Void = { buf, len, user in
    guard let buf, len > 0, let bridge = bridge(from: user) else { return }
    let data = Data(bytes: buf, count: len)
    bridge.audioPlayer.enqueuePCM16(data)
    bridge.handleAudioPCM(data)  // no per-frame onEvent (see video)
}

private let srpTriggerCallback: @convention(c) (Int32, Int32, UnsafePointer<UInt8>?, UnsafePointer<UInt8>?, Int32, UnsafeMutableRawPointer?) -> Void = { typeLeft, typeRight, left, right, intensity, user in
    guard let bridge = bridge(from: user) else { return }
    let l = left.map { Array(UnsafeBufferPointer(start: $0, count: 10)) }
        ?? [UInt8](repeating: 0, count: 10)
    let r = right.map { Array(UnsafeBufferPointer(start: $0, count: 10)) }
        ?? [UInt8](repeating: 0, count: 10)
    // Host DualSense feels it locally; guest gets it too.
    _ = bridge.controllerInput.applyAdaptiveTriggers(.init(
        seq: 0, typeLeft: Int(typeLeft),
        typeRight: Int(typeRight), intensity: Int(intensity),
        left: l, right: r))
    if bridge.forwardingEnabled {
        bridge.onTriggerTap?(Int(typeLeft), Int(typeRight),
                             l, r, Int(intensity))
    }
}

private let srpRumbleCallback: @convention(c) (Int32, Int32, UnsafeMutableRawPointer?) -> Void = { left, right, user in
    guard let bridge = bridge(from: user) else { return }
    let l = UInt8(clamping: left), r = UInt8(clamping: right)
    bridge.controllerInput.playRumble(left: l, right: r)
    // Guest feels it too: forward over the media path while a
    // guest is active (host keeps vibrating locally as well).
    if bridge.forwardingEnabled { bridge.onRumbleTap?(l, r) }
}

/// Read a fixed-size C char array field (tuple in Swift) as a String.
private func cString<T>(_ tuple: inout T) -> String {
    withUnsafePointer(to: &tuple) { ptr in
        String(cString: UnsafeRawPointer(ptr).assumingMemoryBound(to: CChar.self))
    }
}

#endif
