<!-- Status: Tracked (public, contributor-facing). -->

# New-Machine Setup

How to set up a macOS machine (Apple Silicon) to build and test 週刊 Shūkan.

## 1. Required Tools

| Tool | Install | Used for |
|---|---|---|
| **Xcode 27.1+** (iOS 27 SDK + iOS Simulator runtime) | App Store, then `sudo xcodebuild -license accept` and first launch | iOS app, Simulator, Swift packages, cross-compiling OpenJ9 |
| **Homebrew** | `brew.sh` | Build tools below |
| **VM build tools** (`cmake`, `autoconf`, `make`, `openjdk@17`) | `brew install cmake autoconf make openjdk@17` | Only for `runtime/build-all.sh` (`runtime/env.sh` expects `/opt/homebrew`) |
| **JDK 21** (`openjdk@21`) | `brew install openjdk@21` | Gradle for `host/` and HotSpot contract tests |
| **GitHub CLI** (`gh`) | `brew install gh && gh auth login && gh auth setup-git` | Git over HTTPS |
| **uv + Python 3.13** | `curl -LsSf https://astral.sh/uv/install.sh \| sh && uv python install 3.13 --default` | Build helper scripts (`~/.local/bin/python3`) |
| **Gradle** | Nothing to install — `host/gradlew` downloads Gradle 9.8 automatically | `host/` |

### Tooling Rules

- **Python:** Always use `~/.local/bin/python3` (Python 3.13, managed by `uv`) and `uv pip` into a 3.13 venv. Never use `/usr/bin/python3` (system 3.9), bare `pip`/`pip3`, or `--break-system-packages`.
- **Metal toolchain:** Do **not** install the Xcode Metal toolchain. `runtime/tools/metal-stub` stands in for `metal` / `metallib` during the JDK build.
- **Git identity:** Use your configured global git `user.name` and `user.email`. Never override identity per repo.

## 2. Apple Developer & Device Signing

- Sign in to Xcode (`Settings › Accounts`) with your Apple Developer account.
- For builds on a physical device, create `app/Signing.local.xcconfig` (gitignored) containing your own team, for example `DEVELOPMENT_TEAM = ABCDE12345`. `app/Signing.xcconfig` includes it if present. Never commit a team ID. Simulator builds need no team.
- Local Files uses iCloud Drive, in the container `iCloud.<bundle identifier>`. With your own bundle identifier, change the container name under `NSUbiquitousContainers` in `app/Shukan-Info.plist` too. Free Apple accounts cannot sign apps that use iCloud: add `SHUKAN_ENTITLEMENTS =` to `Signing.local.xcconfig`, and Local Files keeps to the folder on the device.
- Automatic signing creates Development certificates; TestFlight / App Store uploads require a valid Apple Distribution certificate in your keychain.
- **Physical devices:** Pair and trust the Mac; enable Developer Mode on the device. Devices lock during multi-minute builds and refuse `devicectl ... process launch` while locked — unlock the device before launching from the CLI.

## 3. Build the Embedded Java Runtime

App and Simulator builds link static archives from `build/ios-runtime/` (device) and `build/ios-runtime-iphonesimulator/` (Simulator), both gitignored.

- **Fresh checkout (first time):** Run `runtime/build-all.sh` (fetches ~1 GB of OpenJ9/OpenJDK/OMR sources into `vendor/` and builds both `iphoneos` and `iphonesimulator` runtimes; takes a while). To build only one SDK, pass `IOS_SDKS=iphoneos` or `IOS_SDKS=iphonesimulator`.
- **Host-only changes:** If `build/ios-runtime/` already exists, run only `runtime/55-stage-host.sh` to rebuild and restage the Kotlin host jars and their class cache.
- **Pure Swift package or Kotlin host work:** `swift test` and `host/contract-tests.sh` (HotSpot) work without building `runtime/`.

## 4. Verify the Setup

Run the verification checklist in [docs/verify.md](verify.md) (Swift package tests → Kotlin host contract tests → Simulator app build).

If your checkout has optional local private notes (gitignored, not in the repo), check them for maintainer-specific backup restoration steps, device IDs, and local preferences.
