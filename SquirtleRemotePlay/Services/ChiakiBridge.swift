import Foundation

// MARK: - Chiaki integration seam
//
// UI talks to ChiakiBridge only. Two implementations:
//  - StubChiakiBridge: default build (no native lib linked). Reports
//    .notImplemented / throws .notLinked honestly. Never fakes a stream.
//  - NativeChiakiBridge: chiaki build only (#if CHIAKI_NATIVE_LINKED,
//    project.chiaki.yml overlay + Native/ CMake). Wraps the C seam in
//    Native/ChiakiNative/include/srp_chiaki.h over pinned chiaki-ng
//    (same pin as Squirtle Dashboard's LAN stream). See CHIAKI.md.
//
// Pairing keys (regist_key + morning) live in Keychain via
// PairedHostStore only — never UserDefaults, never logs. The 8-digit
// Link Device PIN is used once and never stored.

struct PS5Console: Identifiable, Equatable {
    var id: String; var name: String; var host: String; var isPS5: Bool
    var state: Int = 0          // 0 unknown, 1 ready, 2 standby
    var requestPort: Int = 0
}

/// Button bits match ChiakiControllerButton (controller.h) / SRP_BTN_*.
enum ChiakiButton: UInt32 {
    case cross = 1, circle = 2, square = 4, triangle = 8
    case dpadLeft = 16, dpadRight = 32, dpadUp = 64, dpadDown = 128
    case l1 = 256, r1 = 512, l3 = 1024, r3 = 2048
    case options = 4096, share = 8192, touchpad = 16384, ps = 32768
}

struct ControllerState: Equatable {
    var buttons: UInt32 = 0
    var leftX: Int16 = 0; var leftY: Int16 = 0   // Y positive = down (chiaki)
    var rightX: Int16 = 0; var rightY: Int16 = 0
    var l2: UInt8 = 0; var r2: UInt8 = 0
    /// DualSense touchpad finger: normalized -1000...1000
    /// (x right, y down) while touchpadActive. Sent as real
    /// chiaki touch coords (1920x1080) by the native bridge.
    var touchpadX: Int16 = 0; var touchpadY: Int16 = 0
    var touchpadActive = false

    static let idle = ControllerState()

    /// Union of two input sources (physical controller + touch overlay):
    /// buttons OR, triggers max, sticks take the larger magnitude.
    func merged(with other: ControllerState) -> ControllerState {
        func stick(_ a: Int16, _ b: Int16) -> Int16 {
            abs(Int32(a)) >= abs(Int32(b)) ? a : b
        }
        return ControllerState(
            buttons: buttons | other.buttons,
            leftX: stick(leftX, other.leftX), leftY: stick(leftY, other.leftY),
            rightX: stick(rightX, other.rightX), rightY: stick(rightY, other.rightY),
            l2: max(l2, other.l2), r2: max(r2, other.r2),
            touchpadX: other.touchpadActive ? other.touchpadX : touchpadX,
            touchpadY: other.touchpadActive ? other.touchpadY : touchpadY,
            touchpadActive: touchpadActive || other.touchpadActive)
    }

    /// Radial deadzone per stick; percent is the settings value (0...100).
    func applyingDeadzone(leftPercent: Double, rightPercent: Double) -> ControllerState {
        func apply(_ x: Int16, _ y: Int16, _ pct: Double) -> (Int16, Int16) {
            let dz = min(max(pct, 0), 90) / 100.0
            let fx = Double(x) / 32767.0, fy = Double(y) / 32767.0
            let mag = (fx * fx + fy * fy).squareRoot()
            if mag <= dz || mag == 0 { return (0, 0) }
            let scale = min((mag - dz) / (1 - dz), 1) / mag
            return (Int16(clamping: Int(fx * scale * 32767)),
                    Int16(clamping: Int(fy * scale * 32767)))
        }
        var out = self
        (out.leftX, out.leftY) = apply(leftX, leftY, leftPercent)
        (out.rightX, out.rightY) = apply(rightX, rightY, rightPercent)
        return out
    }

    /// Guest permission filter: blocked buttons are removed before the
    /// state reaches the host session (and hidden in guest UI entirely).
    func filtering(blockPS: Bool, blockOptions: Bool, blockShare: Bool) -> ControllerState {
        var out = self
        if blockPS { out.buttons &= ~ChiakiButton.ps.rawValue }
        if blockOptions { out.buttons &= ~ChiakiButton.options.rawValue }
        if blockShare { out.buttons &= ~ChiakiButton.share.rawValue }
        return out
    }
}

/// Stream profile from the UI quality string. Table mirrors
/// srp_parse_quality in Native/ChiakiNative/src/srp_pure.c (unit-tested
/// on Linux); keep the two in sync.
struct VideoProfile: Equatable {
    var width: Int; var height: Int; var fps: Int; var bitrateKbps: Int
    var codec: Int  // 0 H.264, 1 H.265, 2 H.265 HDR (ChiakiCodec)

    init?(quality: String, isPS5: Bool, hdr: Bool, codecName: String = "H.265") {
        let table: [String: (Int, Int, Int, Int)] = [
            "1080p60": (1920, 1080, 60, 15000), "1080p30": (1920, 1080, 30, 10000),
            "720p60": (1280, 720, 60, 10000), "720p30": (1280, 720, 30, 6000),
            "540p60": (960, 540, 60, 6000), "540p30": (960, 540, 30, 3000),
            "360p30": (640, 360, 30, 2000),
        ]
        guard let v = table[quality] else { return nil }
        width = v.0; height = v.1; fps = v.2; bitrateKbps = v.3
        // HDR is real: it requests the PS5 H.265 HDR stream
        // (codec 2) even when the Codec row says H.264 — HDR
        // cannot ride H.264. PS5-only; PS4 stays H.264.
        codec = !isPS5 ? 0 : hdr ? 2 : (codecName == "H.264" ? 0 : 1)
    }
}

enum StreamEvent {
    case connected, disconnected(reason: String), rumble(left: UInt8, right: UInt8)
    case videoFrame(Data), audioFrame(Data), notImplemented
    case loginPinRequest(incorrect: Bool), nickname(String)
    case audioHeader(channels: Int, sampleRate: Int, frameSize: Int)
    case log(String)
}

enum ChiakiError: Error, Equatable {
    case notLinked              // native chiaki not in this build
    case invalidPIN             // not 8 digits
    case needsPSNAccountID      // PS5 registration requires it
    case pairingFailed
    case noPairedHost           // startStream before pair / keys missing
    case streamFailed(String)
    case unknownQuality(String)
}

protocol ChiakiBridge: AnyObject {
    var onEvent: ((StreamEvent) -> Void)? { get set }
    /// Guest-media taps (in addition to onEvent, which the stream
    /// view owns): raw Annex-B AU + codec, PCM16 + channels/rate.
    /// Called on chiaki threads.
    var onFrameTap: ((Data, Int) -> Void)? { get set }
    var onAudioTap: ((Data, Int, Int) -> Void)? { get set }
    /// Game rumble tap (left/right 0...255) for guest forwarding.
    /// Fires only while forwardingEnabled, like the media taps.
    var onRumbleTap: ((UInt8, UInt8) -> Void)? { get set }
    var onTriggerTap: ((Int, Int, [UInt8], [UInt8], Int) -> Void)? { get set }
    /// Guest forwarding gate: taps fire ONLY while an approved
    /// guest is active. Off (the normal solo stream) the video/
    /// audio callbacks do zero relay work per frame.
    var forwardingEnabled: Bool { get set }
    /// LAN discovery (UDP broadcast, PS5 9302 / PS4 987). Empty in stub.
    func discover() async -> [PS5Console]
    /// Pair with the 8-digit Link Device code (Remote Play on; PIN used
    /// once, never stored). PS5 also needs the 8-byte PSN account ID.
    /// On success keys are saved to Keychain via PairedHostStore.
    func pair(console: PS5Console, pin: String, psnAccountID: Data?) async throws
    func startStream(console: PS5Console, quality: String, hdr: Bool, codec: String) async throws
    /// First-frame ladder restart; h264Fallback is temporary
    /// and never rewrites the saved codec preference.
    func restartStream(h264Fallback: Bool)
    func stopStream()
    func sendController(_ state: ControllerState)
    /// Touch overlay state: merged with physical controller + deadzones
    /// in the bridge (never sent raw, which would stomp the pad).
    func setTouchState(_ state: ControllerState)
    /// Approved guest's relayed input: merged as a third source.
    func setGuestState(_ state: ControllerState)
    /// One strong test buzz (connect / diagnostics).
    func testRumble()
    /// Settings wiring: deadzones (percent), vibration strength 0...1.
    func configureInput(deadzoneLeft: Double, deadzoneRight: Double, vibration: Double)
    /// Answer a .loginPinRequest event only (see srp_set_login_pin note).
    func setLoginPin(_ pin: String)
    func requestIDR()
    func wake(console: PS5Console)
}

extension ChiakiBridge {
    func setTouchState(_ state: ControllerState) {}
    func setGuestState(_ state: ControllerState) {}
    func testRumble() {}
    func configureInput(deadzoneLeft: Double, deadzoneRight: Double, vibration: Double) {}
    func pair(console: PS5Console, pin: String) async throws {
        try await pair(console: console, pin: pin, psnAccountID: nil)
    }
    func setLoginPin(_ pin: String) {}
    func requestIDR() {}
    func restartStream(h264Fallback: Bool) {}
}

final class StubChiakiBridge: ChiakiBridge {
    var onEvent: ((StreamEvent) -> Void)?
    var onFrameTap: ((Data, Int) -> Void)?
    var onAudioTap: ((Data, Int, Int) -> Void)?
    var onRumbleTap: ((UInt8, UInt8) -> Void)?
    var onTriggerTap: ((Int, Int, [UInt8], [UInt8], Int) -> Void)?
    var forwardingEnabled = false
    func discover() async -> [PS5Console] { [] }
    func pair(console: PS5Console, pin: String, psnAccountID: Data?) async throws {
        onEvent?(.notImplemented); throw ChiakiError.notLinked
    }
    func startStream(console: PS5Console, quality: String, hdr: Bool, codec: String) async throws {
        onEvent?(.notImplemented); throw ChiakiError.notLinked
    }
    func stopStream() {}
    func sendController(_ state: ControllerState) {}
    func wake(console: PS5Console) {}
}

/// The bridge the app should use: native when linked, stub otherwise.
/// Retained for the app's lifetime so the native session survives popups.
let sharedChiakiBridge: ChiakiBridge = makeChiakiBridge()

func makeChiakiBridge() -> ChiakiBridge {
    #if CHIAKI_NATIVE_LINKED
    return NativeChiakiBridge()
    #else
    return StubChiakiBridge()
    #endif
}

// MARK: - Guest/host relay seam (STUB)
//
// Host forwards the PS5's encoded video to ONE guest over WebRTC (passthrough,
// no decode/re-encode on host); guest sends ControllerState back; host injects
// it into the Chiaki session. Join code maps to a signaling session; codes
// never expire, refreshing invalidates the old code. Queue max is fixed at 3.
// Host stays on Host settings; game screen is on the PS5 TV. Active gameplay
// on the guest must never be blocked or obscured by overlays.
// Next milestone after the Chiaki stream is device-verified; see CHIAKI.md.
protocol RelayBridge: AnyObject {
    func hostSession(code: String) async throws
    func joinSession(code: String) async throws
    func endSession()
}
final class StubRelayBridge: RelayBridge {
    func hostSession(code: String) async throws {}
    func joinSession(code: String) async throws {}
    func endSession() {}
}
