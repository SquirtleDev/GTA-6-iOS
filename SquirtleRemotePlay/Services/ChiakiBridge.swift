import Foundation

// MARK: - Chiaki integration seam (STUB — no streaming yet)
//
// The real build links chiaki-ng (same core as the dashboard APK's PS stream)
// as a C library + a thin Swift wrapper. This protocol is the contract the UI
// talks to so screens can be built/tested before the native core lands.
// See README "Chiaki integration" for the exact steps. Do not fake a stream:
// the stub reports .notImplemented honestly.

struct PS5Console: Identifiable, Equatable {
    var id: String; var name: String; var host: String; var isPS5: Bool
}
struct ControllerState: Equatable {
    var buttons: UInt32 = 0          // Chiaki button bits: Cross 1 ... PS 32768
    var leftX: Int16 = 0; var leftY: Int16 = 0; var rightX: Int16 = 0; var rightY: Int16 = 0
    var l2: UInt8 = 0; var r2: UInt8 = 0
}
enum StreamEvent {
    case connected, disconnected(reason: String), rumble(left: UInt8, right: UInt8)
    case videoFrame(Data), audioFrame(Data), notImplemented
}

protocol ChiakiBridge: AnyObject {
    var onEvent: ((StreamEvent) -> Void)? { get set }
    func discover() async -> [PS5Console]
    /// Pair with the 8-digit Link Device code. SharePlay must be enabled for
    /// the account and Remote Play turned on. PIN is used once, never stored.
    func pair(console: PS5Console, pin: String) async throws
    func startStream(console: PS5Console, quality: String, hdr: Bool) async throws
    func stopStream()
    func sendController(_ state: ControllerState)
    func wake(console: PS5Console)
}

final class StubChiakiBridge: ChiakiBridge {
    var onEvent: ((StreamEvent) -> Void)?
    func discover() async -> [PS5Console] { [] }
    func pair(console: PS5Console, pin: String) async throws { onEvent?(.notImplemented) }
    func startStream(console: PS5Console, quality: String, hdr: Bool) async throws { onEvent?(.notImplemented) }
    func stopStream() {}
    func sendController(_ state: ControllerState) {}
    func wake(console: PS5Console) {}
}

// MARK: - Guest/host relay seam (STUB)
//
// Host forwards the PS5's encoded video to ONE guest over WebRTC (passthrough,
// no decode/re-encode on host); guest sends ControllerState back; host injects
// it into the Chiaki session. Join code maps to a signaling session; codes
// never expire, refreshing invalidates the old code. Queue max is fixed at 3.
// Host stays on Host settings; game screen is on the PS5 TV. Active gameplay
// on the guest must never be blocked or obscured by overlays.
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
