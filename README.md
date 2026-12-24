# Squirtle Remote Play — GTA 6 on iPhone

Play **GTA 6** from your PS5 on your iPhone, and let a friend anywhere in the
world join with a code and control your session while you watch on the PS5 TV.

- **Host** connects their iPhone to their PS5 (Chiaki Remote Play core, same
  family as the Squirtle Dashboard stream), stays on the Host settings tab,
  and the game stays on the TV.
- **Guest** enters the 8-digit join code, host approves, guest controls the
  one virtual controller. View or Control permission, queue of 3 fixed,
  queue-watch (view only) while waiting, auto next guest, session timer.
- Join codes **never expire** — refreshing instantly invalidates the old code.
  Codes are 8 digits, shown grouped (`1234-5678`); guests can type or paste
  them grouped, spaced, or plain, scan the Host-tab QR, or paste a legacy
  `SQRT-XXXXXX` code from an old dashboard host during the transition.
- Session timer minutes can be **typed** on the Host tab (1–1440) or picked
  from the 15/30/60/120 presets; a change applies to the active turn's
  countdown immediately.
- Blocked PlayStation / Options / Capture buttons are **hidden from the
  guest entirely**, not just disabled.
- Active GTA 6 gameplay is never blocked or obscured by overlays.
- Vibration relays to the guest controller/phone. **No adaptive triggers**
  (Remote Play doesn't expose real trigger force).
- GTA 6 control scheme previews: On Foot / Aiming / Melee / Land-Water /
  Aircraft / Bicycle, for **PlayStation (default), Xbox, and Keyboard &
  Mouse** (GTA preset from Squirtle Dashboard v1.27: WASD move, IJKL look,
  double-tap W sprint, Space jump, mouse look opt-in). No Switch option.
- Touch controls editor: D-pad and face buttons move as one group each,
  Auto-Hide / Always Show / Always Hidden when a controller connects.
- GTA VI settings UI 1:1 with the reference previews: exact supplied purple
  palm backdrop, tabs **Guest · Video · Controller · Audio · Controls ·
  Host**, exact menu sounds + correlated haptics (`MENU-SOUNDS.md`).

## Status — scaffold v1.0 (build 1)

UI shell, settings + persistence, popups, touch editor, and control scheme
are in. **Streaming is not wired yet**: `Services/ChiakiBridge.swift` is the
honest stub seam (discover / pair / stream / controller / wake) and the
guest-host WebRTC relay is a protocol stub. Nothing fakes a stream.

Known feasibility flags, kept honest:
- **Background hosting** (lock phone, keep hosting) is unproven on iOS. Best
  shot: host forwards encoded PS5 video without decoding, kept alive by the
  voice/game-audio session. A toggle alone doesn't guarantee it.
- **Input delay compensation** can't predict locally (guest only sees video);
  real levers are Low Latency Mode (Host tab) and frame extrapolation.
- HDR is real via PS5 H.265 HDR; relaying it needs passthrough/tone-mapping.

## Build (unsigned IPA via GitHub Actions)

Bundle `com.squirtle.remoteplay`, iOS 17+, SwiftUI, XcodeGen.

1. Repo: `SquirtleDev/GTA-6-iOS` (public, no license — all rights reserved).
   Binary UI assets (exact backdrop + menu sounds) are stored base64-encoded
   under `AssetsEncoded/`; CI decodes them byte-identical via
   `scripts/decode-assets.py` before building. Locally run that script once
   after cloning.
2. Upload `squirtle-remote-play-build-ios-ipa.yml` to
   `.github/workflows/build-ios-ipa.yml` in the repo (workflow files can't be
   pushed by Muse — that's the one manual upload).
3. Run **Build iOS IPA** from the Actions tab. It installs XcodeGen,
   generates the project, builds unsigned, and uploads
   `SquirtleRemotePlay.ipa` as an artifact.
4. Sign/install with your own method.

Local: `brew install xcodegen && xcodegen generate && open SquirtleRemotePlay.xcodeproj`

## Chiaki integration (seam done, device verification next)

Full plan/milestones: `CHIAKI.md`. Summary:

1. ✅ C seam over pinned chiaki-ng (same commit as Squirtle Dashboard's
   LAN stream): discovery (PS5 9302 / PS4 987), wake, pairing with the
   8-digit Link Device code (+ PSN account ID on PS5; PIN used once,
   never stored/logged; keys in Keychain only), stream session,
   controller in, rumble out. `Native/ChiakiNative/`, Linux harness
   56 checks green (`scripts/run-linux-harness.sh`).
2. ✅ Swift side: `NativeChiakiBridge` (chiaki build only), VideoToolbox
   Annex-B decode to `AVSampleBufferDisplayLayer`, Opus->PCM audio,
   GameController + touch merge with deadzones, rumble to controller/
   phone. Default build keeps the honest stub; nothing fakes a stream.
3. ⏳ CI chiaki build: `scripts/fetch-chiaki.sh` +
   `scripts/build-chiaki-ios.sh` (CMake iOS, Opus/OpenSSL static) +
   `project.chiaki.yml` overlay; proposed workflow in `CI/`. First
   Swift compile + device stream test happen there/on iPhone.
4. Then `RelayBridge`: signaling maps join code → session, WebRTC
   passthrough video host→guest, controller state + voice guest↔host,
   host approve/kick/override, queue max 3.
5. Metal upscale (FSR-style) + motion frame gen on the guest side.
