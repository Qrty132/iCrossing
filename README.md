<p align="center">
  <img src="pc/ios/appicon.png" width="128" height="128" alt="iCrossing app icon" />
</p>

<h1 align="center">iCrossing</h1>

<p align="center">
  A standalone native iOS 5 (<code>armv7</code>) port of <em>Animal Crossing</em> (GameCube) for iPad, iPhone, and iPod touch (including Retina displays).<br />
  Created by <strong>Epic994</strong> · Bundle ID: <code>com.epic994.icrossing</code>
</p>

---

## Features

- **Native iOS 5 (`armv7`) OpenGL ES 2.0 renderer** using EAGL with an iOS-specific SDL2 shim (windowing, audio, input, and touch).
- **Universal device support** for iPhone, iPod touch, and iPad (including Retina displays).
- **Full on-screen GameCube controls** — main analog stick, D-pad, C-stick, A/B/X/Y, Start, L, Z, and R.
- **Performance-first defaults** — MSAA disabled (`msaa = 0`) and a compact FPS & game speed overlay enabled by default.
- **In-game Settings menu** for toggling graphics, frame-rate, and overlay options and persisting them to `settings.ini`.
- **Persistent ROM lookup** across `<App>/Documents/rom/`, `/var/mobile/Media/OpenCrossing/rom/`, and `<bundle>/rom/`.

## Requirements

- A jailbroken iOS 5 device (`armv7`), such as an iPad 2, iPhone, or iPod touch.
- Your own legally dumped GameCube ISO (`GAFE01.iso`). **No copyrighted game assets or ROMs are included in this repository.**
- macOS with Xcode / `iPhoneOS6.1.sdk`, CMake, `ldid`, and `appinst` (or your preferred IPA installer).

## Building for iOS (5.0+)

iCrossing compiles against **`iPhoneOS6.1.sdk`** while targeting **iOS 5.0+** (`-miphoneos-version-min=5.0`). You do **not** need an iOS 5.x SDK.

### Prerequisites
- **macOS with Xcode Command Line Tools** (verified on AppleClang 16)
- **CMake** (`brew install cmake`)
- **ldid** for fake-signing the IPA (`brew install ldid`)
- **iOS 6.1 SDK** placed at `~/theos/sdks/iPhoneOS6.1.sdk` (or set `IOS6_SDK=/path/to/iPhoneOS6.1.sdk`)

### Configure, Build, and Package
```bash
cmake -B pc/build-ios5 -S pc -DCMAKE_TOOLCHAIN_FILE=pc/cmake/Toolchain-ios6-armv7.cmake
cmake --build pc/build-ios5 -- -j8
bash pc/ios/package.sh
```


## Installing the ROM

Place `GAFE01.iso` in either:
- `/var/mobile/Media/OpenCrossing/rom/GAFE01.iso` (recommended so it persists across reinstalls), or
- the app's `Documents/rom/` directory.

Make sure the directory is readable by the `mobile` user.

## Credits

- Forked from [**OpenCrossing-A30**](https://github.com/brendn/OpenCrossing-A30) by **brendn**.
- Upstream lineage from [**OpenCrossing-Anbernic**](https://github.com/TechProGabe/OpenCrossing-Anbernic) by **TechProGabe** and the *Animal Crossing* decompilation community.

## AI Disclaimer

Parts of this port, debugging, documentation, and tooling were developed with assistance from AI coding tools.

## TODO

- [ ] Further performance optimization (CPU frame-time breakdown, GX state/uniform caching, and cherry-picking proven improvements across iOS branches)
- [ ] Remove temporary/excessive debug logging (`ac_debug.log` / `stderr` diagnostics and always-on frame profiling)
- [ ] Add Deluxe features
- [ ] Add a button to clear the shader cache (`shader_cache.bin`)

## Game Data Requirements

Before launching the app, place your own legally obtained backup of *Animal Crossing* (`GAFE01.iso`) inside the app's `Documents/rom/` folder.

- **iOS:** Copy `GAFE01.iso` into the app container's `Documents/rom/` directory (e.g., via Files, iTunes/Finder File Sharing, or SSH/SFTP on jailbroken devices).
- **Filename:** Make sure the file is named exactly `GAFE01.iso` and is not nested inside an extra subfolder.
