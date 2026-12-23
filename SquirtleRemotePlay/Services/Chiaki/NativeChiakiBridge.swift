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

    func startStream(console: PS5Console, quality: String, hdr: Bool, codec: String) async throws {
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
        srp_set_controller(state.buttons, Int32(state.l2), Int32(state.r2),
                           Int32(state.leftX), Int32(state.leftY),
                           Int32(state.rightX), Int32(state.rightY))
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
        default: onEvent?(.log(message))
        }
    }

    fileprivate func handleVideo(_ data: Data, codec: Int) -> Bool {
        onEvent?(.videoFrame(data))  // relay passthrough tap
        onFrameTap?(data, codec)     // guest media forward (raw AU)
        if passthroughVideo { return true }
        return decoder.enqueue(annexB: data, codec: codec)
    }

    fileprivate func handleAudioHeader(channels: Int, rate: Int) {
        audioChannels = channels
        audioRate = rate
    }
    fileprivate func handleAudioPCM(_ data: Data) {
        if audioChannels > 0, audioRate > 0 {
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

private let srpVideoCallback: @convention(c) (UnsafePointer<UInt8>?, Int, Int32, Int32, UnsafeMutableRawPointer?) -> Bool = { buf, len, _, codec, user in
    guard let buf, len > 0, let bridge = bridge(from: user) else { return false }
    return bridge.handleVideo(Data(bytes: buf, count: len), codec: Int(codec))
}

private let srpAudioHeaderCallback: @convention(c) (Int32, Int32, Int32, UnsafeMutableRawPointer?) -> Void = { channels, rate, frameSize, user in
    guard let bridge = bridge(from: user) else { return }
    bridge.handleAudioHeader(channels: Int(channels), rate: Int(rate))
    bridge.audioPlayer.setHeader(channels: Int(channels), sampleRate: Int(rate))
    bridge.onEvent?(.audioHeader(channels: Int(channels),
                                 sampleRate: Int(rate), frameSize: Int(frameSize)))
}

private let srpAudioPCMCallback: @convention(c) (UnsafePointer<UInt8>?, Int, UnsafeMutableRawPointer?) -> Void = { buf, len, user in
    guard let buf, len > 0, let bridge = bridge(from: user) else { return }
    let data = Data(bytes: buf, count: len)
    bridge.audioPlayer.enqueuePCM16(data)
    bridge.handleAudioPCM(data)
    bridge.onEvent?(.audioFrame(data))
}

private let srpRumbleCallback: @convention(c) (Int32, Int32, UnsafeMutableRawPointer?) -> Void = { left, right, user in
    guard let bridge = bridge(from: user) else { return }
    bridge.controllerInput.playRumble(left: UInt8(clamping: left),
                                      right: UInt8(clamping: right))
    bridge.onEvent?(.rumble(left: UInt8(clamping: left),
                            right: UInt8(clamping: right)))
}

/// Read a fixed-size C char array field (tuple in Swift) as a String.
private func cString<T>(_ tuple: inout T) -> String {
    withUnsafePointer(to: &tuple) { ptr in
        String(cString: UnsafeRawPointer(ptr).assumingMemoryBound(to: CChar.self))
    }
}

#endif
