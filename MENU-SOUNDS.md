# Menu sounds spec — from reference video (14.8s, 1280×720, 30fps)

Method: audio transient detection + waveform cross-correlation (high-passed 800 Hz) +
frame-diff at 30fps to label each action. Audio onset precedes the visible UI change
by ~20–30 ms (one frame) consistently. All sounds are centered stereo (L≈R).
Background menu music is present under everything (tonal, ~330/522/659 Hz chord);
extracted samples therefore have music bleed — `*-clean-hp500.wav` versions are
high-passed at 500 Hz to reduce it. Relative levels below are as recorded; do not
normalize samples individually or the hierarchy is lost.

## The sounds (5 distinct)

| Sound | Peak (recorded) | Relative | Duration | Character |
|---|---|---|---|---|
| Move down | 0.130–0.148 | 0 dB ref | ~4 ms spike, tail <15 ms | Short dry click/thock, energy mostly 300–1000 Hz + some 1–2.5 kHz, centroid ~2.5–3.8 kHz |
| Move up | 0.097–0.098 | −3.4 dB vs down | same | **Same sample as move down** (waveform corr 0.81–0.92), just quieter |
| Adjust left/right (slider + option cycle) | 0.060–0.067 | −7.5 dB vs down | softer, ~8–10 ms decay | **Same tick for slider and option cycle, both directions** (corr 0.88–0.96 within group, ~0.3 vs move). Duller: 81–95% energy 300–1000 Hz |
| Tab L1/R1 | 0.185–0.199 | +2.6 dB vs down (loudest) | ~4 ms spike + short ring | **Same sound L1 and R1** (corr 0.98). Brighter/harder: strong 1.5–2.0 kHz cluster, 72–77% energy 1–2.5 kHz |
| Select (preview row ✕) | 0.107–0.123 | −1.7 dB vs down | ~250 ms sequence | Layered sequence, hits at 0 / +20 / +70 / +84 / +96 / +246 ms. First hit is a high shimmer (82–88% energy 5–10 kHz, peak ~8.4–8.6 kHz), +96 ms a mid thock, +246 ms a quiet tick (peak ~0.055). Likely tied to the preview-diagram animation, not a plain confirm click |

## Event-by-event correlation

### Control Scheme tab
| Time | Action (frame-verified) | Sound |
|---|---|---|
| 0.402 | Down: Default → On Foot | move down |
| 0.828 | Down: On Foot → Aiming | move down |
| 1.312 | ✕ select Aiming preview (dot + diagram change) | select sequence (hits 1.312/1.400/1.557) |
| 2.012 | Down: Aiming → Melee | move down |
| 2.480 | ✕ select Melee preview | select sequence (2.480/2.570, final tick masked by next move) |
| 2.706 | Up: Melee → Aiming | move up (quieter) |
| 2.972 | Up: Aiming → On Foot | move up (quieter) |
| 3.408 | ✕ select On Foot preview | select sequence (3.408/3.500/3.653) |
| 4.469 | R1: Control Scheme → Controller | tab |
| 5.445 | R1: Controller → Gameplay | tab |
| 6.213 | L1: Gameplay → Controller | tab |

### Controller tab — Horizontal Look Sensitivity slider (starts 7)
| Time | Action | Sound |
|---|---|---|
| 7.035 | Right 7→8 | adjust tick |
| 7.435 | Left 8→7 | adjust tick |
| 7.675 | Left 7→6 | adjust tick |
| 7.877 | Left 6→5 | adjust tick |
| 8.144 | Right 5→6 | adjust tick |
| 8.352 | Right 6→7 | adjust tick |
| 8.613 | Right 7→8 | adjust tick |
| 8.912 | Left 8→7 | adjust tick |

### Controller tab — move down ×6, then Aim Response Curve option
| Time | Action | Sound |
|---|---|---|
| 9.922–10.850 | Down ×6: Horizontal → Vertical → Horiz Aim → Vert Aim → Look Accel → Aim Accel → Aim Response Curve | move down ×6 |
| 11.147 | Right Standard→Linear | adjust tick |
| 11.488 | Left Linear→Standard | adjust tick |
| 11.808 | Right Standard→Linear | adjust tick |
| 12.048 | Right Linear→Precision | adjust tick |
| 12.283 | Left Precision→Linear | adjust tick |
| 12.448 | Left Linear→Standard | adjust tick |

## Not in this video (do not invent from it)
- Back/cancel (○), toggle on/off, error/boundary (slider min/max, option wrap),
  popup open/close, pairing confirm. None occur; a second clip is needed for those.

## Implementation notes for Squirtle Remote Play
- Hierarchy: tab loudest > move down > select > move up > adjust tick quietest.
- Move up = move-down sample at −3.4 dB; adjust = one tick both directions;
  tab = one sound both directions. Only 4 samples + select sequence needed.
- Play sound on input, not after UI animation (audio leads frame by ~1 frame).
- Extracted samples in this folder preserve recorded relative levels.
  `select-preview-full.wav` is the whole 250 ms sequence; for a generic
  confirm (e.g. PAIR) the first hit alone is the safer mapping until a
  plain-confirm clip is provided.

## Update — two more clips (Gameplay + Display/UI, 14.6s + 14.7s)

Audio in both clips cuts out at ~13.2s (silent tail after); actions after that
have no audio evidence and were not used.

| Sound | Peak | Character / evidence |
|---|---|---|
| Back/cancel (popup NO ○) | 0.072–0.078 | **New distinct sound.** Bright short tick/shimmer, centroid ~2.6 kHz, energy spread 300 Hz–10 kHz (unlike move/adjust thocks). Heard twice: clip A 1.689 (SAVE SETTINGS? → NO, values restored) and 10.063 (same popup → NO again). Pair corr 0.63 (music bleed differs); low corr vs all prior samples |
| Popup open | — | **Silent.** Clip A: toggle at 9.295, SAVE SETTINGS? popup appears 9.4–9.5 with no transient. Back press that opens the popup makes no sound; only NO/cancel closing it does |
| Toggle on/off (left/right) | 0.060–0.068 | **Same sound on and off** (pair corr 0.957), quiet low thock (centroid ~170–270 Hz, mostly <300 Hz). Clip A Simplified Mini Games flipped 8× (4.559–8.159) + Reduced Vehicle Damage 9.295, all same tick. Distinct from adjust tick spectrum; do not reuse adjust sample for toggles |
| Boundary (list top/bottom) | 0.094–0.095 | **No error sound — list wraps.** Clip B 9.645 up from 1/12 wraps to 12/12, 11.645 down from 12/12 wraps to 1/12; both play the normal move sample (corr 0.73–0.75 vs move-down) at move-up level |
| Tab / move (confirm prior) | tab 0.185–0.203, down 0.13–0.17, up 0.09–0.12 | Same hierarchy as first clip |

New samples (relative levels preserved, `-clean-hp500` versions included):
`back-cancel.wav`, `popup-cancel-alt.wav`, `toggle-on.wav`, `toggle-off.wav`,
`boundary-wrap-up.wav`, `boundary-wrap-down.wav`.

## Update 2 — two more clips (Display/Safe Zone 14.8s + Gameplay/popup 14.7s)

Clip 52 (Display): move up 1.439 (peak 0.103, corr 0.74 vs move-up) →
**plain select ✕ Safe Zone 2.307** → Safe Zone screen 2.400 → **back ○
3.064** → settings → move down 3.780 (0.143) → Player Status slider held:
at max until ~6.8, adjust ticks down 6.834/7.015/7.176/7.340 to min,
min dwell 7.4–8.45, adjust ticks up 8.450/8.984/9.143/9.304/9.479 to max
~9.6, max dwell to ~10.6 (audio cuts ~10.6–11). Slider position verified
by pink-fill pixel count per frame.

Clip 73 (Gameplay): move down ×~23 (0.164–4.463) → toggle Reduced Vehicle
Damage Off→On 6.001 (0.051) → SAVE SETTINGS? popup ~6.13 (no onset at
appearance) → **popup YES ✕ 7.415** → settings, value On → toggle Off
8.573 → toggle On 9.105 → popup again by 9.45 (silent appearance) →
**popup YES ✕ 9.575** → settings On → toggle Off 10.380 (no popup when
disabling) → **back ○ exits settings 11.228** → VI main menu fade 11.3–11.8.

| Sound | Peak | Character / evidence |
|---|---|---|
| Plain select ✕ (Safe Zone row) | 0.123 | **Same layered sequence as select-preview** (lag-corr 0.82): hits 0/+20/+70–96/+246 ms, first hit high shimmer (centroid ~7.0 kHz/30 ms). Not a plain click — every ✕ select uses this sequence |
| Popup YES ✕ | 0.140–0.141 | **Same select sequence** (corr 0.81–0.82 vs select-preview, hits 0/+96/+246 visible), slightly louder than plain select. YES = select sound, no separate confirm |
| Slider past min/max | — | **Silent / no error sound.** Dwells at max (3.8–6.8, 9.6–10.6) and min (7.4–8.45) contain only music-level onsets (strength 0.004–0.007 vs adjust tick 0.009–0.018); no tick, buzz, or wrap. Caveat: presses during dwell can't be seen on video — if pushed, they made no sound |
| Back ○ from submenu (Safe Zone screen) | 0.069 | Short bright tick, centroid ~2.0 kHz/30 ms, decays by ~10 ms. Distinct from popup-NO back-cancel (corr −0.19) and move sounds |
| Back ○ exiting settings to main menu | 0.097 | Low thock, centroid ~0.42 kHz/30 ms, move-up level. Corr 0.41 vs back-submenu, 0.24 vs move-up, 0.22 vs back-cancel — related family, not identical sample (music bleed differs) |
| Popup open (again) | — | Silent; appears ~0.1–0.35 s after the enabling toggle with no transient |
| Toggle on/off (confirm) | 0.051–0.086 | Same quiet low thock both ways; enabling Reduced Vehicle Damage triggers SAVE popup, disabling does not |

New samples (relative levels preserved, `-clean-hp500` versions included):
`plain-select.wav`, `popup-yes.wav`, `popup-yes-alt.wav`,
`back-submenu.wav`, `back-exit-menu.wav`. No slider-boundary sample —
it is silent.

## Haptic mapping (INFERRED, not measured)

User reports every action also vibrates in correlation with its sound.
No haptic data exists in the videos; the mapping below is inferred from
audio peak (relative intensity) and duration/pattern only. Scale:
intensity 0–1 relative to tab sound (loudest, peak ~0.19). Multiply by
the user's Vibration & Haptics Strength slider (0 = off).

| Action | Intensity (inferred) | Pattern / duration (inferred) |
|---|---|---|
| Tab L1/R1 | 1.00 | Single firm pulse, ~30 ms |
| Move down | 0.75 | Single pulse, ~20 ms |
| Plain select ✕ / popup YES | 0.70 | Multi-pulse mirroring hits: strong 0 ms, medium +20 ms, light +70/+84/+96 ms, faint +246 ms |
| Move up / boundary wrap | 0.50 | Single pulse, ~20 ms (move-down pulse at lower intensity) |
| Back ○ exit menu | 0.50 | Single soft pulse, ~25 ms |
| Back ○ submenu / popup NO | 0.38 | Single short sharp pulse, ~15 ms |
| Toggle on/off | 0.32 | Single soft thock pulse, ~20 ms, same both ways |
| Adjust slider/option L/R | 0.32 | Single light tick pulse, ~15 ms, repeats per step while held |
| Popup open | 0 | None (silent) |
| Slider past min/max | 0 | None (silent) — do not add error buzz |

Implementation: iOS — transient haptics (CHHapticEngine) with intensity
above and sharpness high for tab/back-submenu, low for toggle/back-exit;
select = pattern of transients at the hit offsets. DualSense — rumble
strength ∝ intensity for the same durations/pattern. Verify against a
real controller before calling exact; these values are a starting point
derived from audio, not measured vibration.

## Still missing (not in any clip yet)
- Option-cycle wrap/error (slider boundary is silent; option wrap untested)
- Nothing else from the original list: plain select, popup YES, slider
  min/max, and generic back-exit are all captured above
