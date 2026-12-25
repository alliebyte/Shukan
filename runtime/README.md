# runtime: the Java VM for iOS

Builds interpreter-only, non-compressed-refs Eclipse OpenJ9 Java 17 (`OPENJ9_TAG` in `env.sh`, currently `openj9-0.61.0`) and static JDK natives for `iphoneos` and Apple Silicon `iphonesimulator` (`arm64-apple-ios26.0-simulator`). Sources go in `vendor/`, outputs in `build/` (both gitignored).

Requires Xcode (iOS SDK) + Homebrew `autoconf cmake make openjdk@17` (and `openjdk@21` for `host/`). Do **not** install Xcode Metal toolchain (`tools/metal-stub` stubs it).

## Build Pipeline

Run `runtime/build-all.sh` from the repo root (both SDKs; pass `IOS_SDKS=iphoneos` or `iphonesimulator` for one). Scripts are resumable and can be run individually. Steps 30, 35, and 40 read `IOS_SDK` (`iphoneos` default, or `iphonesimulator`), not `IOS_SDKS` — e.g. `IOS_SDK=iphonesimulator runtime/30-cross-ios-vm.sh` (and `35`, `40`):

| Script | Purpose & Output |
|---|---|
| `10-fetch-sources.sh` | Shallow-clone JDK 17, OpenJ9, OMR (~1 GB) → `vendor/`; fails unless each is at its commit in `sources.lock` |
| `20-build-host.sh` | Apply `patches/` and build macOS arm64 no-JIT host JDK |
| `25-host-static-libs.sh` | Build host JDK static native libs and log compile commands |
| `30-cross-ios-vm.sh` | Cross-compile VM components (`IOS_SDK`) → `build/ios-vm-<sdk>/` |
| `35-cross-ios-natives.sh` | Replay step-25 compiles for iOS (`IOS_SDK`) → `build/ios-natives-<sdk>/` |
| `40-link-ios-runtime.sh` | Merge into `build/ios-runtime[-iphonesimulator]/libopenj9-runtime.a` (~10 MB); fails on duplicate symbols |
| `45-make-jre.sh` | `jlink` class library (`build/ios-runtime/jre/`, ~38 MB) |
| `50-build-selftest.sh` | Build & run `tests/SelfTest.java` on Mac → `build/ios-runtime/selftest.jar` |
| `55-stage-host.sh` | Build `../host` jars → `build/ios-runtime/host/` + `host-source.stamp`, then run step 56 |
| `56-class-cache.sh` | Fill the class cache by running the host's offline tests on the Mac VM → `build/ios-runtime/host/classes/` (17 MB) + `class-cache.stamp` |
| `60-fetch-bundled-extensions.sh` | Fetch pinned bundled extensions (`app/BundledExtensions.lock`) → `build/bundled-extensions/` |

Steps 30/35 automatically relocate absolute paths if the checkout moved (`relocate_host_file` in `env.sh`).

## Static Linking into the App

App Store builds cannot ship loose dylibs, so the app links `libopenj9-runtime.a` (`-lopenj9-runtime -Wl,-export_dynamic`, `ENABLE_DEBUG_DYLIB = NO`, `STRIP_STYLE = non-global`) and bundles `jre/`:
- **Built-in library lookup (`omr/0005`):** `omrsl_open_shared_library` resolves built-in VM/JDK component names inside the main executable (`<lib>_<name>` then `<name>`).
- **Unique entry points (`cmake/ios-builtin-components.cmake`):** renames colliding `J9VMDllMain` / `JVM_OnLoad` symbols per component; natives use `-DSTATIC_BUILD=1` (`JNI_OnLoad_<name>`).
- **Runtime image path (`openj9/0003`):** `jvm.c` locates `<app>/jre/lib/default` on iOS.
- **Self-test:** `tests/SelfTest.java` verifies VM + natives offline (loopback + temp dir only); extend it whenever changing VM/natives.

## Fast Bytecode Loop

`openj9/0006` adds `FastBytecodeLoop.hpp`: one small function per common bytecode, chained by guaranteed tail calls (`preserve_none`, `musttail`), so the interpreter's state stays in registers. It is ordinary compiled code, not generated at run time.

- **Only the usual case:** for an exception, an unresolved entry, a contended lock, a pending event or a collection, a function changes nothing and returns to `run()`, which executes that bytecode. Ask every question before the first change, and ask `stackOverflowMark` only once: other threads change it.
- **Pushes:** wrong guesses about the next jump are most of the cost of real code. So a bytecode that only pushes a local or a small constant is done by whatever comes before it, without a jump of its own (`FastEntry`). This runs more instructions but takes a quarter less time.
- **Collector:** the store check is written for `gencon`. With another policy or object layout the VM uses only `run()`.
- **Native versions:** `FastIntrinsics.h` lists small methods of `java.base` (strings, characters, array filling, map lookups) that the loop does natively in the ordinary case. The Java code stays and runs in every other case: null, a bad index, strings of different coders. When you add one, count `this` as an argument, check every index, and add it to `IntrinsicsCompare.java`.
- **Self-test:** step 50 compares every kind of bytecode with the unmodified JDK (`tests/BytecodeCompare.java`), also with a heap so small that objects move all the time, and every native version (`tests/java-base`).

## Idle Memory

OpenJ9 keeps the heap it once needed, and on Apple systems even the parts it frees stay in the app's footprint. With `omr/0007` and `-XX:+IdleTuningGcOnIdle`, `System.gc()` returns them. The host calls it after a pause (`IdleMemory.kt`), the app when it goes to the background or gets a memory warning (`HostRuntime.swift`).

## Class Cache

The app bundles an OpenJ9 shared class cache: the classes that start-up, the host and extensions usually need, already parsed. The VM maps it read-only, so those classes cost no jar reading, unzipping or parsing, and their memory is clean file pages.

- **Class path:** lookups are only fast while the app's class path equals the one the cache was made with (`JavaRuntime.swift` and step 56). `tests/Outside.java`, in `selftest.jar`, runs the tests from outside it.
- **Moving:** paths below `-Dj9shr.root` (the app's folder) are stored relative to it, and files are compared by size once per launch.
- **Read-only:** nothing on the device can add to it or change it. Extensions' own classes are never in it and still come from their verified jars.
- **Optional:** without the file, or with one of another VM build, the VM loads every class from the jars.

## Patches (`patches/<tree>/*.patch`)

Applied in order by every script; iOS-only patches are guarded with `TARGET_OS_IPHONE`:
- `jdk/0001` extra no-JIT platforms; `0002` iOS `libjava`/`libnet` fixes; `0003` strip `statfs`/`statvfs` (privacy manifest).
- `jdk/0004` AES, GHASH, SHA-1/2, MD5, RSA and P-256/P-384/X25519 inner loops as native methods (`natives/shukan_crypto.c`, which `env.sh` copies into `libjava`). HotSpot has intrinsics for the same methods; interpreted they were 50 to 400 times slower. Step 50 compares them with the unmodified JDK (`tests/CryptoCompare.java`). `0005` regex groups are reset with `Arrays.fill`; `0006` string concatenation in the other modules as ordinary code, as in `java.base`; `0007` open zip files share one spare decompressor; `0008` whole point multiplications on P-256 and P-384 and X25519 as native methods, for the start of a TLS connection; `0009` ChaCha20 and Poly1305 as native methods (it also reads extra data in a big-endian `ByteBuffer` in the right order, which the original does not).
- `openj9/0001` Xcode 27 `.cfi` label order; `0002` skip JIT compiler dir; `0003` built-in VM libs & `<app>/jre`; `0004` no search for memory below 4 GB at start-up; `0005` a class cache that may move with the app's folder; `0006` a loop of its own for the common bytecodes; `0007` accept `-XX:+IdleTuningGcOnIdle`; `0008` `Reference.refersTo` without JNI; `0009` jlink's plugin for ready-made method handle classes, which step 45 feeds with `method-handle-shapes.txt`.
- `omr/0001` no core dumps; `0002` no `libproc.h`; `0003` `sys_icache_invalidate`; `0004` no JIT write-protect; `0005` built-in libs; `0006` strip `statfs`/`statvfs`; `0007` really give free heap memory back to the system; `0008` `System.nanoTime` without a kernel message.
