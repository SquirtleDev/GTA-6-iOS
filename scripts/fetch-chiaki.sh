#!/usr/bin/env bash
# Fetch chiaki-ng pinned to the exact commit Squirtle Dashboard vendors
# (native/chiaki/UPSTREAM_COMMIT.txt) and stage the LAN-only subset into
# Native/vendor/chiaki, mirroring dashboard PATCHES.md:
#   kept:    lib/include, lib/src (minus internet path), lib/protobuf,
#            third-party nanopb/jerasure/gf-complete
#   dropped: lib/src/remote/* (holepunch/rudp: curl/json-c/miniupnpc/
#            libevent), aia*.c, ffmpegdecoder.c, pidecoder.c
#   ours:    Native/remote_stubs.c (fail-closed), Native/aia.h,
#            generated config.h (Opus on, FFmpeg/Pi decoders off —
#            VideoToolbox decodes), pre-generated takion.pb.c/h are
#            regenerated here only if nanopb generator is available;
#            otherwise the dashboard-committed copies must be supplied
#            via TAKION_PB_DIR (see CHIAKI.md).
# Idempotent; safe to re-run. Native/vendor is gitignored.
set -euo pipefail
cd "$(dirname "$0")/.."

CHIAKI_REPO="https://github.com/streetpea/chiaki-ng"
CHIAKI_COMMIT="75b46121e5dc667fad7de253c823a439a94b1316"
NANOPB_COMMIT="160d4f09e5fabb2b66aa2dea32d4f38ace2c4b3f"   # 0.4.9.2
JERASURE_COMMIT="505ccb4bc69eee8d7ea40a6089a056b99671134f"
GFCOMPLETE_COMMIT="fa54a4670a5705c84abf6c24b92b0cd479625478"

VENDOR="Native/vendor"
SRC="$VENDOR/chiaki-ng-src"
OUT="$VENDOR/chiaki"
mkdir -p "$VENDOR"

if [ ! -d "$SRC/.git" ]; then
  git clone --filter=blob:none "$CHIAKI_REPO" "$SRC"
fi
git -C "$SRC" fetch --depth 1 origin "$CHIAKI_COMMIT" || true
git -C "$SRC" checkout --quiet "$CHIAKI_COMMIT"
git -C "$SRC" submodule update --init --depth 1 \
  third-party/nanopb third-party/jerasure third-party/gf-complete || \
  git -C "$SRC" submodule update --init \
  third-party/nanopb third-party/jerasure third-party/gf-complete

# Verify submodule pins match the dashboard build.
check_pin() {
  local path="$1" want="$2" got
  got="$(git -C "$SRC/$path" rev-parse HEAD)"
  if [ "$got" != "$want" ]; then
    echo "pin mismatch $path: got $got want $want" >&2; exit 1
  fi
}
check_pin third-party/nanopb "$NANOPB_COMMIT"
check_pin third-party/jerasure "$JERASURE_COMMIT"
check_pin third-party/gf-complete "$GFCOMPLETE_COMMIT"

rm -rf "$OUT"
mkdir -p "$OUT/lib/src" "$OUT/lib/protobuf" "$OUT/third-party"
cp -R "$SRC/lib/include" "$OUT/lib/include"
# LAN sources only (same exclusion list as dashboard PATCHES.md)
for f in "$SRC"/lib/src/*.c "$SRC"/lib/src/*.h; do
  case "$(basename "$f")" in
    aia.c|aia_openssl.c|aia.h|ffmpegdecoder.c|pidecoder.c) continue ;;
  esac
  cp "$f" "$OUT/lib/src/"
done
cp Native/aia.h "$OUT/lib/src/aia.h"
cp "$SRC/lib/protobuf/takion.proto" "$OUT/lib/protobuf/"
if [ -n "${TAKION_PB_DIR:-}" ] && [ -f "$TAKION_PB_DIR/takion.pb.c" ]; then
  cp "$TAKION_PB_DIR/takion.pb.c" "$TAKION_PB_DIR/takion.pb.h" "$OUT/lib/protobuf/"
elif [ -f "$SRC/lib/protobuf/takion.pb.c" ]; then
  cp "$SRC/lib/protobuf/takion.pb.c" "$SRC/lib/protobuf/takion.pb.h" "$OUT/lib/protobuf/"
else
  echo "takion.pb.c/h not in upstream tree and TAKION_PB_DIR unset." >&2
  echo "Generate per dashboard PATCHES.md or set TAKION_PB_DIR to a dir" >&2
  echo "containing the pre-generated pair (dashboard native/chiaki/lib/protobuf)." >&2
  exit 1
fi

mkdir -p "$OUT/third-party/nanopb" "$OUT/third-party/jerasure" "$OUT/third-party/gf-complete"
cp "$SRC"/third-party/nanopb/pb*.c "$SRC"/third-party/nanopb/pb*.h \
   "$SRC/third-party/nanopb/LICENSE.txt" "$OUT/third-party/nanopb/"
cp -R "$SRC/third-party/jerasure/include" "$SRC/third-party/jerasure/src" \
      "$OUT/third-party/jerasure/"
cp "$SRC/third-party/jerasure/License.txt" "$OUT/third-party/jerasure/" 2>/dev/null || true
cp -R "$SRC/third-party/gf-complete/include" "$SRC/third-party/gf-complete/src" \
      "$OUT/third-party/gf-complete/"
cp "$SRC/third-party/gf-complete/License.txt" "$OUT/third-party/gf-complete/" 2>/dev/null || true

# Generated config.h equivalent (Opus on; VideoToolbox decodes video).
cat > "$OUT/lib/include/chiaki/config.h" <<'EOF'
#ifndef CHIAKI_CONFIG_H
#define CHIAKI_CONFIG_H
#define CHIAKI_LIB_ENABLE_OPUS 1
#define CHIAKI_LIB_ENABLE_PI_DECODER 0
#define CHIAKI_LIB_ENABLE_FFMPEG_DECODER 0
#endif
EOF

cp "$SRC/COPYING" "$OUT/COPYING" 2>/dev/null || true
mkdir -p "$OUT/LICENSES"
cp "$SRC"/LICENSES/* "$OUT/LICENSES/" 2>/dev/null || true
cat > "$OUT/UPSTREAM_COMMIT.txt" <<EOF
chiaki-ng $CHIAKI_REPO
commit $CHIAKI_COMMIT
staged by scripts/fetch-chiaki.sh (LAN-only subset, see CHIAKI.md)
submodule nanopb $NANOPB_COMMIT (0.4.9.2)
submodule jerasure $JERASURE_COMMIT
submodule gf-complete $GFCOMPLETE_COMMIT
EOF
echo "chiaki staged at $OUT (commit $CHIAKI_COMMIT)"
