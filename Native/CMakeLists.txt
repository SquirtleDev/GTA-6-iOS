# Squirtle Remote Play native chiaki build (iOS static libraries).
#
# Produces, under Native/build/<platform>/:
#   libsrpchiaki.a  — our C seam (ChiakiNative) + chiaki-ng LAN subset
#                     + nanopb/jerasure/gf-complete + remote stubs
# Deps (static OpenSSL libcrypto + Opus) are built by
# scripts/build-chiaki-ios.sh into Native/deps/<platform>/ and linked
# by the app target (project.chiaki.yml), mirroring how the dashboard
# APK links libopus.a/libcrypto.a into libpsstream.so.
#
# Source list mirrors Squirtle Dashboard native/build-chiaki.sh exactly
# (same pin, same LAN-only exclusions). If upstream sources change,
# update both.
cmake_minimum_required(VERSION 3.20)
project(srpchiaki C)

set(CHIAKI "${CMAKE_CURRENT_SOURCE_DIR}/vendor/chiaki")
if(NOT EXISTS "${CHIAKI}/lib/include/chiaki/session.h")
  message(FATAL_ERROR "chiaki not staged; run scripts/fetch-chiaki.sh first")
endif()

set(SOURCES
  ChiakiNative/src/srp_chiaki.c
  ChiakiNative/src/srp_pure.c
  remote_stubs.c
  ${CHIAKI}/lib/src/common.c
  ${CHIAKI}/lib/src/sock.c
  ${CHIAKI}/lib/src/session.c
  ${CHIAKI}/lib/src/thread.c
  ${CHIAKI}/lib/src/base64.c
  ${CHIAKI}/lib/src/http.c
  ${CHIAKI}/lib/src/log.c
  ${CHIAKI}/lib/src/ctrl.c
  ${CHIAKI}/lib/src/rpcrypt.c
  ${CHIAKI}/lib/src/takion.c
  ${CHIAKI}/lib/src/senkusha.c
  ${CHIAKI}/lib/src/streamconnection.c
  ${CHIAKI}/lib/src/ecdh.c
  ${CHIAKI}/lib/src/launchspec.c
  ${CHIAKI}/lib/src/random.c
  ${CHIAKI}/lib/src/gkcrypt.c
  ${CHIAKI}/lib/src/audio.c
  ${CHIAKI}/lib/src/audioreceiver.c
  ${CHIAKI}/lib/src/audiosender.c
  ${CHIAKI}/lib/src/videoreceiver.c
  ${CHIAKI}/lib/src/frameprocessor.c
  ${CHIAKI}/lib/src/packetstats.c
  ${CHIAKI}/lib/src/discovery.c
  ${CHIAKI}/lib/src/discoveryservice.c
  ${CHIAKI}/lib/src/congestioncontrol.c
  ${CHIAKI}/lib/src/stoppipe.c
  ${CHIAKI}/lib/src/reorderqueue.c
  ${CHIAKI}/lib/src/feedback.c
  ${CHIAKI}/lib/src/feedbacksender.c
  ${CHIAKI}/lib/src/controller.c
  ${CHIAKI}/lib/src/takionsendbuffer.c
  ${CHIAKI}/lib/src/time.c
  ${CHIAKI}/lib/src/fec.c
  ${CHIAKI}/lib/src/regist.c
  ${CHIAKI}/lib/src/opusdecoder.c
  ${CHIAKI}/lib/src/opusencoder.c
  ${CHIAKI}/lib/src/orientation.c
  ${CHIAKI}/lib/src/bitstream.c
  ${CHIAKI}/lib/protobuf/takion.pb.c
  ${CHIAKI}/third-party/nanopb/pb_common.c
  ${CHIAKI}/third-party/nanopb/pb_decode.c
  ${CHIAKI}/third-party/nanopb/pb_encode.c
  ${CHIAKI}/third-party/jerasure/src/galois.c
  ${CHIAKI}/third-party/jerasure/src/jerasure.c
  ${CHIAKI}/third-party/jerasure/src/reed_sol.c
  ${CHIAKI}/third-party/jerasure/src/cauchy.c
  ${CHIAKI}/third-party/jerasure/src/liberation.c
  ${CHIAKI}/third-party/gf-complete/src/gf.c
  ${CHIAKI}/third-party/gf-complete/src/gf_wgen.c
  ${CHIAKI}/third-party/gf-complete/src/gf_w4.c
  ${CHIAKI}/third-party/gf-complete/src/gf_w8.c
  ${CHIAKI}/third-party/gf-complete/src/gf_w16.c
  ${CHIAKI}/third-party/gf-complete/src/gf_w32.c
  ${CHIAKI}/third-party/gf-complete/src/gf_w64.c
  ${CHIAKI}/third-party/gf-complete/src/gf_w128.c
  ${CHIAKI}/third-party/gf-complete/src/gf_rand.c
  ${CHIAKI}/third-party/gf-complete/src/gf_general.c
  ${CHIAKI}/third-party/gf-complete/src/gf_cpu.c
)

add_library(srpchiaki STATIC ${SOURCES})
target_compile_definitions(srpchiaki PRIVATE PB_C99_STATIC_ASSERT)
target_compile_options(srpchiaki PRIVATE
  -Wno-unused-parameter -Wno-unused-function -Wno-deprecated-declarations)
target_include_directories(srpchiaki PUBLIC
  ChiakiNative/include
  ${CHIAKI}/lib/include
  ${CHIAKI}/lib/src
  ${CHIAKI}/lib/protobuf
  ${CHIAKI}/third-party/nanopb
  ${CHIAKI}/third-party/jerasure/include
  ${CHIAKI}/third-party/gf-complete/include
  # Opus + OpenSSL headers from scripts/build-chiaki-ios.sh
  ${CMAKE_CURRENT_SOURCE_DIR}/deps/${IOS_PLATFORM}/include
)
