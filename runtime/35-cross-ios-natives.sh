#!/usr/bin/env bash
# Compile the JDK's native libraries for iOS, as static archives.
#
# IOS_SDK=iphoneos (the default, devices) or iphonesimulator selects the SDK; the output
# goes to build/ios-natives-<sdk>/ (see env.sh).
#
# The JDK's build cannot target iOS, so this replays the compile commands that
# 25-host-static-libs.sh logged for the Mac, with the iOS SDK substituted in
# (runtime/tools/replay_compile.py). The result is one .a per library, each with a
# JNI_OnLoad_<name> entry point because the sources were built with -DSTATIC_BUILD=1.
#
# Libraries: the core of java.base. libjli (the java launcher) and libosxsecurity
# (macOS keychain) are left out on purpose: the app starts the VM itself and has no
# use for either.
. "$(dirname "$0")/env.sh"
apply_all_patches

SDK_PATH="$(xcrun --sdk "$IOS_SDK" --show-sdk-path)"
OUT="$BUILD_DIR/ios-natives-$IOS_SDK"
LIBS=(libfdlibm libjava libjimage libnet libnio libverify libzip)

[ -f "$LOG_DIR/host-static-libs.log" ] || { echo "run 25-host-static-libs.sh first" >&2; exit 1; }
mkdir -p "$OUT"
relocate_host_file "$LOG_DIR/host-static-libs.log" "$OUT/host-static-libs.log"

# These libraries end up in one executable together with the VM, so a name that two of
# them define would clash (40-link-ios-runtime.sh reports every such clash):
# - libjava and libnio each carry a private getTraceInterfaceFromVM; give each its own name
# - OpenJ9's own jclse library already implements jdk.internal.reflect.ConstantPool, so
#   libjava's version is left out
python3 -I "$RUNTIME_DIR/tools/replay_compile.py" \
  --define libjava=getTraceInterfaceFromVM=java_getTraceInterfaceFromVM \
  --define libnio=getTraceInterfaceFromVM=nio_getTraceInterfaceFromVM \
  --exclude libjava=ConstantPool.o \
  "$OUT/host-static-libs.log" "$OUT" "$SDK_PATH" "$IOS_TRIPLE" "$JOBS" "${LIBS[@]}"
