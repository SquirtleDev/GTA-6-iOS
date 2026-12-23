# Minimal iOS toolchain for the chiaki native build (no third-party
# toolchain fetch). Usage:
#   cmake -DCMAKE_TOOLCHAIN_FILE=Native/cmake/ios.toolchain.cmake \
#         -DIOS_PLATFORM=OS64 (device arm64) | SIMULATORARM64
# Deployment target matches project.yml (iOS 17).
set(CMAKE_SYSTEM_NAME iOS)
set(CMAKE_OSX_DEPLOYMENT_TARGET "17.0" CACHE STRING "iOS deployment target")

if(NOT DEFINED IOS_PLATFORM)
  set(IOS_PLATFORM "OS64")
endif()

if(IOS_PLATFORM STREQUAL "OS64")
  set(CMAKE_OSX_SYSROOT "iphoneos" CACHE STRING "SDK")
  set(CMAKE_OSX_ARCHITECTURES "arm64" CACHE STRING "arch")
elseif(IOS_PLATFORM STREQUAL "SIMULATORARM64")
  set(CMAKE_OSX_SYSROOT "iphonesimulator" CACHE STRING "SDK")
  set(CMAKE_OSX_ARCHITECTURES "arm64" CACHE STRING "arch")
else()
  message(FATAL_ERROR "IOS_PLATFORM must be OS64 or SIMULATORARM64")
endif()

set(CMAKE_XCODE_ATTRIBUTE_CODE_SIGNING_ALLOWED "NO")
set(CMAKE_TRY_COMPILE_TARGET_TYPE STATIC_LIBRARY)
