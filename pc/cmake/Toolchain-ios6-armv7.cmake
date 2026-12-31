# CMake toolchain file for iOS 6 (armv7, 32-bit, OpenGL ES 2.0)
#
# Targets a jailbroken iOS 6 device using the theos iPhoneOS6.1 SDK and the
# host Xcode clang. Output binaries are fake-signed afterwards with
# `ldid -S` (bundle ID org.opencrossing.ac) -- no codesign step here.
#
# Usage:
#   cmake -S pc -B pc/build-ios6 \
#         -DCMAKE_TOOLCHAIN_FILE=pc/cmake/Toolchain-ios6-armv7.cmake
#
# Notes:
#  * CMAKE_SYSTEM_NAME is "Darwin" (not "iOS"): modern CMake's iOS mode
#    assumes an Xcode-shipped SDK and rejects/rewrites a standalone 6.1 SDK.
#    APPLE is still true; PC_IOS is the project-level discriminator.
#  * try_compile builds a static library only, so CMake configures without
#    invoking the linker. Whether Xcode 16's ld-prime can link armv7 against
#    the 6.1 SDK is NOT yet verified (the final link is out of scope for the
#    current porting step).
#  * C++ uses -nostdinc++ (no libstdc++/libc++ headers); C++ sources must be
#    freestanding or supply their own headers.

set(CMAKE_SYSTEM_NAME Darwin)
set(CMAKE_SYSTEM_PROCESSOR armv7)

# --- SDK ---------------------------------------------------------------------
if(DEFINED ENV{IOS6_SDK})
    set(_ios6_sdk "$ENV{IOS6_SDK}")
else()
    set(_ios6_sdk "$ENV{HOME}/theos/sdks/iPhoneOS6.1.sdk")
endif()
if(NOT EXISTS "${_ios6_sdk}/usr/include")
    message(FATAL_ERROR "iOS 6 SDK not found at ${_ios6_sdk} (set IOS6_SDK env var)")
endif()

set(CMAKE_OSX_SYSROOT       "${_ios6_sdk}" CACHE PATH "iOS 6.1 SDK" FORCE)
set(CMAKE_OSX_ARCHITECTURES "armv7"        CACHE STRING "Target arch" FORCE)
# Deployment target is passed as -miphoneos-version-min below; leave
# CMAKE_OSX_DEPLOYMENT_TARGET empty so CMake does not add -mmacosx-version-min.
set(CMAKE_OSX_DEPLOYMENT_TARGET "" CACHE STRING "" FORCE)

# --- Tools -------------------------------------------------------------------
set(CMAKE_C_COMPILER   /usr/bin/clang)
set(CMAKE_CXX_COMPILER /usr/bin/clang++)
set(CMAKE_OBJC_COMPILER /usr/bin/clang)

# Discriminator consumed by pc/CMakeLists.txt
set(PC_IOS ON CACHE BOOL "Building for iOS 6 armv7" FORCE)

# --- Flags -------------------------------------------------------------------
set(_ios6_common "-miphoneos-version-min=6.0 -DPC_IOS -DPC_USE_GLES")
set(CMAKE_C_FLAGS_INIT   "${_ios6_common}")
# Objective-C: iOS 6 runtime has no ARC weak support guarantees; shims use MRC.
set(CMAKE_OBJC_FLAGS_INIT "${_ios6_common} -fno-objc-arc")
set(CMAKE_CXX_FLAGS_INIT "${_ios6_common} -nostdinc++ -fno-exceptions -fno-rtti")

# Frameworks are linked explicitly in pc/CMakeLists.txt (-framework ...).
set(CMAKE_TRY_COMPILE_TARGET_TYPE STATIC_LIBRARY)

# --- Find rules --------------------------------------------------------------
set(CMAKE_FIND_ROOT_PATH "${_ios6_sdk}")
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)   # build tools from host
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
