# Chiaki integration — plan, seam, milestones

Status: **seam implemented locally, not device-verified, no stream faked.**
Default build still uses `StubChiakiBridge` (reports notImplemented).
The chiaki build links pinned chiaki-ng and `NativeChiakiBridge`.
UI/views/layout untouched by this work.

## Architecture

```
SwiftUI (approved UI, unchanged)
  ChiakiBridge protocol          Services/ChiakiBridge.swift
    StubChiakiBridge             default build, honest notImplemented
    NativeChiakiBridge           #if CHIAKI_NATIVE_LINKED
      VideoSampleDecoder         Annex-B -> AVSampleBufferDisplayLayer
      StreamAudioPlayer          PCM16LE -> AVAudioEngine
      ControllerInput            GameController + touch merge, rumble out
      PairedHostStore            Keychain-only pairing keys
  C seam (srp_chiaki.h)          Native/ChiakiNative/{include,src}
    srp_discover / srp_wake / srp_pair / srp_start / srp_stop /
    srp_set_controller / srp_set_login_pin / srp_request_idr
  chiaki-ng LAN subset           Native/vendor/chiaki (fetched, pinned)
    + nanopb / jerasure / gf-complete, Opus 1.5.2, OpenSSL libcrypto
```

Same chiaki-ng pin as Squirtle Dashboard's working LAN stream:
commit `75b46121e5dc667fad7de253c823a439a94b1316`, nanopb `160d4f09…`
(0.4.9.2), jerasure `505ccb4b…`, gf-complete `fa54a467…`. LAN-only:
`holepunch_session`/`rudp` always NULL, internet path (curl/json-c/
miniupnpc/libevent) excluded, fail-closed stubs in
`Native/remote_stubs.c` — identical approach to dashboard PATCHES.md.
AGPL-3.0 + OpenSSL exception: keep COPYING/LICENSES, source offer
before any public release beyond the current repo.

## How each piece works

- **Discovery**: chiaki discovery service, UDP broadcast SRCH to PS4
  port 987 + PS5 port 9302, 3 s collect, deduped snapshot. iOS needs
  the Local Network permission prompt (usage string already in
  Info.plist). Known risk: some networks drop 255.255.255.255 limited
  broadcast; fallback is per-interface broadcast addrs
  (`getifaddrs`) into `broadcast_addrs` — add only if device test
  shows empty discovery on a network where the dashboard finds the PS5.
- **Pairing**: `chiaki_regist_start`, 8-digit Link Device PIN (PS5:
  Settings > System > Remote Play > Link Device; Remote Play on).
  PS5 registration also needs the 8-byte PSN account ID — the bridge
  throws `.needsPSNAccountID` without it instead of failing obscurely.
  PIN used once, never stored/logged. Result keys
  (`regist_key` padded 16 B + hex form, `morning` 16 B) go to
  Keychain only (`PairedHostStore`).
- **Wake**: `chiaki_discovery_wakeup`, credential = regist-key hex
  parsed as integer (`srp_credential_from_hex`, same rule as dashboard
  PsWake — byte-reversing it silently never wakes).
- **Stream**: `chiaki_session_*` with video profile from the UI quality
  string (`srp_parse_quality` / `VideoProfile`, tables kept in sync):
  PS5 H.265 (HDR variant when HDR on), PS4 H.264, auto-downgrade on,
  DualSense enabled on PS5, IDR-on-FEC-failure on. Login-PIN event is
  surfaced; answer only via `setLoginPin` in response to the event
  (session thread holds state_mutex through the request).
- **Video**: Annex-B access units -> NAL split -> parameter sets build
  `CMVideoFormatDescription` (H.264 SPS/PPS, HEVC VPS/SPS/PPS) ->
  AVCC sample buffers enqueued display-immediately on
  `AVSampleBufferDisplayLayer`. Any failure returns false, chiaki
  requests IDR. Host-relay passthrough taps raw frames via
  `.videoFrame` and can skip local decode (`passthroughVideo`).
- **Audio**: chiaki's Opus decoder -> PCM16LE -> `StreamAudioPlayer`
  (Float32, ~120 ms queue cap, drop beats drift). `.playAndRecord`
  session so voice chat shares it; background audio mode already in
  Info.plist.
- **Controller in**: GameController extended gamepad + touch overlay
  merged (`ControllerState.merged`), settings deadzones applied,
  Y inverted (GC up-positive -> chiaki down-positive), triggers analog
  (C seam adds L2/R2 bits). Guest blocked buttons filtered before the
  host session (`filtering(blockPS:blockOptions:blockShare:)`).
- **Rumble out**: chiaki rumble event -> controller CoreHaptics
  (intensity = stronger motor, sharpness from high-freq motor), phone
  impact fallback, scaled by vibration strength. No adaptive triggers
  (Remote Play exposes no real trigger force) — vibration only.
- **Key/log safety**: keys copied into `ChiakiConnectInfo`, local
  copies wiped; log level INFO+ only (VERBOSE hexdumps the session
  request); forwarded log lines scrubbed (`srp_scrub_log`) and
  rate-capped. Same rules as dashboard `jni_chiaki.c`.

## Build integration

Default (current green path, unchanged):
`xcodegen generate` + existing workflow -> stub bridge IPA.

Chiaki build (CI, macos-26):
1. `scripts/fetch-chiaki.sh` — clone pinned chiaki-ng + submodules,
   verify pins, stage LAN subset into `Native/vendor/chiaki`
   (gitignored). `TAKION_PB_DIR=Native/takion-pb` supplies the
   pre-generated nanopb pair (copied from dashboard; regenerate per
   dashboard PATCHES.md if `takion.proto` changes).
2. `scripts/build-chiaki-ios.sh` — Opus 1.5.2 (sha256 pinned, same as
   dashboard) + OpenSSL 3.3.2 libcrypto (sha256 checked against the
   published .sha256; **hard-pin the hash after first green CI**) +
   CMake `Native/CMakeLists.txt` with `Native/cmake/ios.toolchain.cmake`
   -> `Native/build/OS64/libsrpchiaki.a`. Source list mirrors dashboard
   `build-chiaki.sh` exactly (verified by diff, 58 chiaki sources).
3. `xcodegen generate --spec project.yml --spec project.chiaki.yml` —
   overlay adds bridging header, `CHIAKI_NATIVE_LINKED`, library search
   paths, `-lsrpchiaki -lopus -lcrypto`, VideoToolbox/AVFoundation/
   GameController/CoreHaptics/Security frameworks. `project.yml` itself
   is untouched so the scaffold build can't break.
4. Proposed workflow: `CI/build-ios-ipa-with-chiaki.yml` (manual upload
   to `.github/workflows/build-ios-ipa.yml` when parent decides; deps
   cached). Do not swap it in until the scaffold IPA is green.

## Verification so far (Linux only — NOT device, NOT a real stream)

- `scripts/run-linux-harness.sh`: 56 checks, ASan+UBSan clean.
  Pure helpers (log scrub, wake credential, quality table, Annex-B
  H.264/H.265) + full seam lifecycle against `Tests/harness/
  fake_chiaki.c` compiled with the **real vendored headers**:
  discovery, wake, pair success/failure, start/stop/restart,
  controller clamp + analog bits, video accept/reject (IDR path),
  audio header/PCM, rumble, login PIN, IDR, init-failure path.
- All 58 real chiaki LAN sources compile on Linux (gcc, dashboard opus
  headers) — proves the CMake source list, not iOS linking.
- Swift sources are **not compiled anywhere yet** (no Swift toolchain
  on this box, no Mac run). First compile is CI. Expect possible
  bridging-header/C-interop fixes there; they are contained to
  `Services/Chiaki/` + overlay.

## Milestones

- [x] M0 seam + stub honesty + harness (this change)
- [ ] M1 CI chiaki build green: fetch + deps + CMake + overlay compile,
      unsigned IPA artifact (fix Swift/C interop fallout here)
- [ ] M2 device: discovery finds PS5 on LAN (Local Network prompt),
      wake from standby
- [ ] M3 device: pairing with Link Device PIN + PSN account ID,
      keys in Keychain, relaunch keeps pairing
- [ ] M4 device: stream 1080p60 H.265 + Opus audio + controller in +
      rumble out on iPhone 14; measure latency; IDR recovery on loss
- [ ] M5 host/guest relay (WebRTC passthrough, join code, queue 3,
      approve/kick/override) — only after M4; gameplay never obscured
- [ ] M6 extras: Metal upscale / frame-gen defaults already recorded
      (do not add before M4), stats overlay, background-hosting proof

Open questions for M1/M2: OpenSSL `ios64simulator-xcrun` target name
(simulator build only; device `ios64-xcrun` is standard), broadcast
discovery on the user's network, PSN account ID entry UX (paste
base64/hex in Host tab — UI change needs user approval, not done here).
