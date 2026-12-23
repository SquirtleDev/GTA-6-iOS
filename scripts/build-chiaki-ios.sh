#!/usr/bin/env bash
# Build the native chiaki stack for iOS (macOS/Xcode only — CI step).
#
#   scripts/fetch-chiaki.sh        # pinned chiaki-ng LAN subset
#   scripts/build-chiaki-ios.sh    # this: deps + libsrpchiaki.a
#
# Outputs (gitignored):
#   Native/deps/OS64/{include,lib/libopus.a,lib/libcrypto.a}
#   Native/build/OS64/libsrpchiaki.a
# Then: xcodegen generate --spec project.yml --spec project.chiaki.yml
#
# Pins: Opus 1.5.2 (same tarball + sha256 as Squirtle Dashboard
# native/deps/OPUS_VERSION.txt). OpenSSL 3.3.2, sha256 hard-pinned
# below from the .sha256 published next to the tarball (that file is
# hash-only, so `shasum -c` on it fails — verified CI run 2026-12-23).
# NOT yet run on a Mac: first execution is the CI chiaki workflow.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"

PLATFORM="${IOS_PLATFORM:-OS64}"
DEPS="Native/deps/$PLATFORM"
BUILD="Native/build/$PLATFORM"
WORK="Native/vendor/deps-src"
mkdir -p "$DEPS/include" "$DEPS/lib" "$BUILD" "$WORK"

OPUS_VERSION="1.5.2"
OPUS_SHA256="65c1d2f78b9f2fb20082c38cbe47c951ad5839345876e46941612ee87f9a7ce1"
OPENSSL_VERSION="3.3.2"
OPENSSL_SHA256="2e8a40b01979afe8be0bbfb3de5dc1c6709fedb46d6c89c10da114ab5fc3d281"

# ---- Opus (static) -------------------------------------------------------
if [ ! -f "$DEPS/lib/libopus.a" ]; then
  cd "$WORK"
  if [ ! -f "opus-$OPUS_VERSION.tar.gz" ]; then
    curl -fL --retry 5 --retry-all-errors --retry-delay 3 -O "https://downloads.xiph.org/releases/opus/opus-$OPUS_VERSION.tar.gz"
  fi
  echo "$OPUS_SHA256  opus-$OPUS_VERSION.tar.gz" | shasum -a 256 -c -
  tar xzf "opus-$OPUS_VERSION.tar.gz"
  cmake -S "opus-$OPUS_VERSION" -B "opus-build-$PLATFORM" \
    -DCMAKE_TOOLCHAIN_FILE="$ROOT/Native/cmake/ios.toolchain.cmake" \
    -DIOS_PLATFORM="$PLATFORM" \
    -DCMAKE_BUILD_TYPE=Release \
    -DOPUS_BUILD_SHARED_LIBRARY=OFF \
    -DOPUS_BUILD_PROGRAMS=OFF -DOPUS_BUILD_TESTING=OFF \
    -DCMAKE_INSTALL_PREFIX="$ROOT/$DEPS"
  cmake --build "opus-build-$PLATFORM" -j"$(sysctl -n hw.ncpu)"
  cmake --install "opus-build-$PLATFORM"
  cd "$ROOT"
fi

# ---- OpenSSL libcrypto (static) ------------------------------------------
if [ ! -f "$DEPS/lib/libcrypto.a" ]; then
  cd "$WORK"
  if [ ! -f "openssl-$OPENSSL_VERSION.tar.gz" ]; then
    curl -fL --retry 5 --retry-all-errors --retry-delay 3 -O "https://www.openssl.org/source/openssl-$OPENSSL_VERSION.tar.gz"
  fi
  echo "$OPENSSL_SHA256  openssl-$OPENSSL_VERSION.tar.gz" | shasum -a 256 -c -
  tar xzf "openssl-$OPENSSL_VERSION.tar.gz"
  cd "openssl-$OPENSSL_VERSION"
  case "$PLATFORM" in
    OS64)           TARGET="ios64-xcrun" ;;
    SIMULATORARM64) TARGET="ios64simulator-xcrun" ;;
    *) echo "unknown IOS_PLATFORM $PLATFORM" >&2; exit 1 ;;
  esac
  ./Configure "$TARGET" no-shared no-tests no-apps \
    --prefix="$ROOT/$DEPS" --openssldir="$ROOT/$DEPS/ssl"
  make -j"$(sysctl -n hw.ncpu)" build_libs
  make install_dev
  cd "$ROOT"
fi

# ---- chiaki seam + lib ----------------------------------------------------
cmake -S Native -B "$BUILD" \
  -DCMAKE_TOOLCHAIN_FILE="$PWD/Native/cmake/ios.toolchain.cmake" \
  -DIOS_PLATFORM="$PLATFORM" \
  -DCMAKE_BUILD_TYPE=Release
cmake --build "$BUILD" -j"$(sysctl -n hw.ncpu)"

ls -lh "$BUILD/libsrpchiaki.a" "$DEPS/lib/libopus.a" "$DEPS/lib/libcrypto.a"
