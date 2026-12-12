# runtime: the Java VM for iOS

Builds the Eclipse OpenJ9 Java 17 VM and the JDK's native libraries with the iPhone
SDK, and again with the iOS Simulator SDK so the Simulator app runs the same Java. Shūkan uses Java only to run Mihon extensions, so the VM is **interpreter only**
(no JIT) and uses **non-compressed object references**; iOS apps always get a 4 GB
`__PAGEZERO`, which compressed references cannot live with.

Everything is derived from upstream source at one release tag (`OPENJ9_TAG` in
`env.sh`, currently `openj9-0.61.0`, the newest tag with a Java 17 source tree). The
source goes in `vendor/` and the output in `build/`; git ignores both.

Needs Xcode with the iOS SDK and Homebrew `autoconf cmake make openjdk@17`.

## Steps

`build-all.sh` runs them in order. Each one can be run alone and picks up where it
stopped.

Steps 30, 35 and 40 are run once per iOS SDK, chosen with `IOS_SDK`: `iphoneos` (devices, the
default) or `iphonesimulator` (the iOS Simulator on an Apple-silicon Mac, target
`arm64-apple-ios26.0-simulator`). `build-all.sh` does both; `IOS_SDKS=iphoneos` limits it to one.
Each SDK has its own output folders and logs (the Simulator's carry `-iphonesimulator`). The
device runtime stays in `build/ios-runtime/`; the Simulator's goes to
`build/ios-runtime-iphonesimulator/`. Steps 45 to 55 make platform-independent files (Java class
library, jars) once, in `build/ios-runtime/`, and both app builds bundle those.

```bash
IOS_SDK=iphonesimulator runtime/30-cross-ios-vm.sh     # a minute or two with all cores
IOS_SDK=iphonesimulator runtime/35-cross-ios-natives.sh
IOS_SDK=iphonesimulator runtime/40-link-ios-runtime.sh
```

| Script | What it does |
|---|---|
| `10-fetch-sources.sh` | Shallow-clones the JDK 17 tree, the OpenJ9 VM and OMR at the tag (about 1 GB). Records the commits in `build/logs/sources.txt`. |
| `20-build-host.sh` | Applies `patches/`, then builds the JDK for macOS arm64 in the same no-JIT configuration. It provides the class library (`lib/modules`), the code generators and the CMake settings that the iPhone build replays. |
| `25-host-static-libs.sh` | Builds the JDK's static native libraries on the Mac with the JDK's own `static-libs` mode and logs every compile command. |
| `30-cross-ios-vm.sh` | Compiles the VM with the iOS SDK by replaying the host build's CMake options. Output: `build/ios-vm-<sdk>/` (the VM's 16 component libraries, such as `libj9vm29.dylib`, `libj9gc29.dylib` and `libjvm.dylib`, and the `.a` archives they are made from). |
| `35-cross-ios-natives.sh` | Replays the logged compile commands from step 25 with the iOS SDK. Output: `build/ios-natives-<sdk>/<lib>/<lib>.a` for `libjava`, `libfdlibm`, `libnet`, `libnio`, `libzip`, `libjimage` and `libverify`. |
| `40-link-ios-runtime.sh` | Merges everything from steps 30 and 35 into one static library, `build/ios-runtime/libopenj9-runtime.a` (about 10 MB; `build/ios-runtime-iphonesimulator/` for the Simulator), using the objects and archives CMake linked into each component (`tools/link_inputs.py`). The merge fails on any symbol defined twice. Also stages the JNI headers and writes `link-flags.txt`. |
| `45-make-jre.sh` | Builds the Java class library the app carries, `build/ios-runtime/jre/`, with the host JDK's `jlink` (`java.base`, `java.xml`, `java.logging`, `java.sql`, `java.naming`, `jdk.unsupported`, `java.net.http`, `jdk.crypto.ec`; 38 MB), minus the macOS-only native libraries and launchers, plus the VM's trace format files. |
| `50-build-selftest.sh` | Compiles `tests/SelfTest.java` into `build/ios-runtime/selftest.jar` and runs it once on the Mac, so a mistake in the test shows up there and not on the phone. |
| `55-stage-host.sh` | Builds the Kotlin host (`../host`) and copies its jars to `build/ios-runtime/host/`. Records a stamp of the host sources in `build/ios-runtime/host-source.stamp` (`host-stamp.sh`); the app build refuses host jars older than `host/`. |
| `60-fetch-bundled-extensions.sh` | Downloads the extension files every app build bundles, pinned by commit and SHA-256 in `app/BundledExtensions.lock`, into `build/bundled-extensions/`. Files already there with the right checksum are kept. |

**If the checkout moves.** The host build (steps 20 and 25) stores absolute paths. Steps 30 and
35 read copies of its CMake cache, tool import file and compile-command log with the old location
replaced by the current one (`relocate_host_file` in `env.sh`), so a moved checkout needs no host
rebuild. Re-running 20 or 25 themselves in a moved checkout does need a fresh configure.

The natives are built with `-DSTATIC_BUILD=1`, so each exports `JNI_OnLoad_<name>`
(for example `JNI_OnLoad_java`), which is how a statically linked JNI library is found.

## How the VM ends up inside the app

An App Store build may not carry loose dylibs, so the app links `libopenj9-runtime.a`
(`-lopenj9-runtime -Wl,-export_dynamic`) and bundles the `jre` folder. The VM is built to
find its parts by name at run time, so three things make that work without dylibs:

- **Opening a component** (`omr/0005`): `omrsl_open_shared_library` recognises a fixed list
  of built-in names (`j9gc29`, `jclse29`, `java`, `net`, ...) and hands out a private
  descriptor. Looking a name up in it searches the executable for `<library>_<name>`
  first, then the plain name.
- **Unique entry points** (`cmake/ios-builtin-components.cmake`): every component defines
  `J9VMDllMain`, and some `JVM_OnLoad`. Each is renamed `<library>_<name>` with a compile
  definition on the component's own CMake target. A few other names that clash once
  everything is in one executable are renamed the same way, and step 40 reports any that
  are left.
- **Finding the runtime image** (`openj9/0003`): `jvm.c` works out the VM's folders from
  where its code was loaded. On iOS it uses `<app>/jre/lib/default`, so the VM finds
  `lib/`, its message catalog and `options.default` as in a standard image.

The app's Xcode project links `build/ios-runtime/libopenj9-runtime.a` (for the Simulator,
`build/ios-runtime-iphonesimulator/libopenj9-runtime.a`, through `[sdk=iphonesimulator*]`
variants of `LIBRARY_SEARCH_PATHS` and `HEADER_SEARCH_PATHS`) and bundles
`build/ios-runtime/jre`, so on a fresh checkout run `runtime/build-all.sh` (it takes a
while) before building the app.

## The self-test

`tests/SelfTest.java` is a permanent check that the runtime works, including the JDK natives
linked into the executable. The app runs it at launch and shows one line per check (`ok` or
`FAIL`); the same text goes to the console. It uses no network beyond the loopback address
and writes only inside the app's temporary folder. Add a check whenever a change touches
the VM or the natives.

App side: `app/Shukan/ShukanJava.c` starts the VM on its own thread (16 MB stack) with
`-Xint -Xshareclasses:none -Xdump:none -Xrs`, among others, and reads back a few system
properties. Xcode's debug-dylib split is switched off (`ENABLE_DEBUG_DYLIB = NO`) so all
the code stays in the one executable.

## Patches

`patches/<tree>/*.patch` are applied in order by every script. A patch that neither
applies nor is already applied stops the script. Each file starts with a plain-language
explanation. The iOS-specific ones (`omr/*`, `jdk/0002`, `jdk/0003` and `openj9/0003`) are guarded
with `TARGET_OS_IPHONE`, which is also set for the Simulator, so they apply to both iOS SDKs
and macOS code is unchanged; the other three also apply to the macOS host build, which
needs them.

| Patch | Why |
|---|---|
| `jdk/0001-extra-no-jit-platforms` | The JDK packaging step skips the JIT library only on RISC-V; let the build add platforms. |
| `jdk/0002-ios-java-base-natives` | `libjava` and `libnet` need three small changes to compile against the iPhone SDK (proxy settings, a header name, a missing header). |
| `jdk/0003-ios-no-disk-space` | Leaves the free-disk-space calls (`statfs`, `statvfs`, ...) out of the JDK natives on iOS, so the privacy manifest needs no reason for them. |
| `openj9/0001-libffi-cfi-after-label` | Xcode 27's assembler rejects unwind directives placed before the function label. |
| `openj9/0002-skip-compiler-without-jit` | The JIT compiler directory was built even with the JIT switched off. |
| `omr/0001-ios-no-core-dump` | Core dumps need `fork()` and Mach task ports, which iOS apps cannot use. |
| `omr/0002-ios-no-libproc` | `libproc.h` does not exist on iOS (open-file count, process list). |
| `omr/0003-ios-icache-flush` | `__clear_cache` is not exported by iOS; use `sys_icache_invalidate`. |
| `omr/0004-ios-no-jit-write-protect` | `pthread_jit_write_protect_np` is unavailable on iOS; an interpreter has nothing to protect. |
| `omr/0005-ios-builtin-libraries` | Component and JDK native libraries are opened by name from inside the executable instead of with `dlopen` (see above). |
| `omr/0006-ios-no-disk-space` | The same for OMR's file code (file-system type and size queries). |
| `openj9/0003-ios-jvm-builtin-libraries` | `jvm.c` finds the VM libraries in the executable and the runtime image in `<app>/jre` (see above). |

`tools/metal-stub` stands in for Apple's `metal` and `metallib`, which Xcode 27 does not
install by default; the JDK only uses them for desktop graphics shaders. `tools/replay_compile.py`
does the compile-command replay for step 35.

## What the natives need at link time (for M1c)

A test link of the seven archives against the iPhone SDK leaves only symbols the VM
supplies undefined (`JVM_*` and `jio_*`). The frameworks and libraries needed are
CoreFoundation, Foundation, SystemConfiguration, CFNetwork, CoreServices, `libobjc`
and `libc++`.

## The Simulator

The Simulator build is the device build with another SDK: the same sources, patches, options
and self-test, and no Simulator-only code. It passes the self-test and the bridge diagnostics with
a real extension (`app/README.md` has the commands). It is a convenience for checking screens with
real data and for running the compatibility sweep (`tools/sweep.sh`, `SWEEP_IN=simulator`); it
does not replace the device checks the project plan names, since the Simulator runs on the Mac's
CPU, memory and network stack.

## Not done yet

- Only a Debug build has run on a device. A Release archive and its App Store validation
  are M2.
- Only what `tests/SelfTest.java` covers, plus the diagnostics screen's walk through one real
  extension (popular, details, pages, images over HTTPS), has been exercised on a device.
- Memory use and startup time beyond the first boot (about 180 ms) are not measured.
- Licences of the bundled pieces (OpenJ9, the OpenJDK class library) still need the check
  listed in the project plan.
