#!/usr/bin/env bash
# Linux harness for the chiaki seam: pure helpers + srp_chiaki.c lifecycle
# against Tests/harness/fake_chiaki.c, compiled with the REAL vendored
# chiaki headers so signature drift breaks the build. Proves seam logic
# only — not a real PS5 stream, not VideoToolbox, not device.
#
# Header source: $CHIAKI_INCLUDE if set, else the Squirtle Dashboard
# vendored copy (same pin), else Native/vendor/chiaki from fetch-chiaki.sh.
set -euo pipefail
cd "$(dirname "$0")/.."

CHIAKI_INCLUDE="${CHIAKI_INCLUDE:-}"
if [ -z "$CHIAKI_INCLUDE" ]; then
  for cand in \
    "$HOME/workspace/SquirtleDashboard/native/chiaki/lib/include" \
    "Native/vendor/chiaki/lib/include"; do
    if [ -f "$cand/chiaki/session.h" ]; then CHIAKI_INCLUDE="$cand"; break; fi
  done
fi
if [ -z "$CHIAKI_INCLUDE" ] || [ ! -f "$CHIAKI_INCLUDE/chiaki/session.h" ]; then
  echo "chiaki headers not found; run scripts/fetch-chiaki.sh or set CHIAKI_INCLUDE" >&2
  exit 1
fi
echo "chiaki headers: $CHIAKI_INCLUDE"

OUT="$(mktemp -d)/test_srp"
"${CC:-gcc}" -std=c11 -Wall -Wextra -Wno-unused-parameter -g \
  -fsanitize=address,undefined \
  -INative/ChiakiNative/include -I"$CHIAKI_INCLUDE" -ITests/harness \
  Native/ChiakiNative/src/srp_pure.c \
  Native/ChiakiNative/src/srp_chiaki.c \
  Tests/harness/fake_chiaki.c \
  Tests/harness/test_srp.c \
  -lpthread -lm -o "$OUT"
"$OUT"
