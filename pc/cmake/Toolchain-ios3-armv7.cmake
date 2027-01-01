# CMake toolchain file for iOS 3.1.3 (armv7, 32-bit, OpenGL ES 2.0)
set(CMAKE_SYSTEM_NAME Darwin)
set(CMAKE_SYSTEM_PROCESSOR armv7)

if(DEFINED ENV{IOS3_SDK})
set(_ios3_sdk "$ENV{IOS3_SDK}")
else()
set(_ios3_sdk "$ENV{HOME}/theos/sdks/iPhoneOS3.1.3.sdk")
endif()
if(NOT EXISTS "${_ios3_sdk}/usr/include")
message(FATAL_ERROR "iOS 3 SDK not found at ${_ios3_sdk} (set IOS3_SDK env var)")
endif()

set(CMAKE_OSX_SYSROOT       "${_ios3_sdk}" CACHE PATH "iOS 3.1.3 SDK" FORCE)
set(CMAKE_OSX_ARCHITECTURES "armv7"        CACHE STRING "Target arch" FORCE)
set(CMAKE_OSX_DEPLOYMENT_TARGET "" CACHE STRING "" FORCE)

set(CMAKE_C_COMPILER    /usr/bin/clang)
set(CMAKE_CXX_COMPILER  /usr/bin/clang++)
set(CMAKE_OBJC_COMPILER /usr/bin/clang)

set(PC_IOS ON CACHE BOOL "Building for iOS 3 armv7" FORCE)

set(_ios3_common "-miphoneos-version-min=3.1.3 -mcpu=cortex-a8 -mfpu=neon -DPC_IOS -DPC_USE_GLES")
set(CMAKE_C_FLAGS_INIT    "${_ios3_common}")
set(CMAKE_OBJC_FLAGS_INIT "${_ios3_common} -fno-objc-arc")
set(CMAKE_CXX_FLAGS_INIT  "${_ios3_common} -nostdinc++ -fno-exceptions -fno-rtti")
# -nostdlib++ stops clang++ adding -lc++ (iOS 3 has no libc++). The 3.1.3 SDK
# only ships the versioned libstdc++.6.dylib (no unversioned libstdc++ link),
# so link it by path to resolve C++ ABI symbols (__cxa_pure_virtual, ...).
set(CMAKE_EXE_LINKER_FLAGS_INIT "-nostdlib++ \"${_ios3_sdk}/usr/lib/libstdc++.6.dylib\"")

set(CMAKE_TRY_COMPILE_TARGET_TYPE STATIC_LIBRARY)

set(CMAKE_FIND_ROOT_PATH "${_ios3_sdk}")
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
