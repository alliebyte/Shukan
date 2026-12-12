#!/usr/bin/env bash
# Merge the whole iOS runtime into one static library the app can link:
#
#   - the VM and its component libraries (what 30-cross-ios-vm.sh built as dylibs),
#     taken from the objects and archives CMake linked into each of them
#   - the JDK's native libraries (what 35-cross-ios-natives.sh built)
#
# The merge is a relocatable link (`ld -r`) with every archive member kept, because
# much of this is only reached by name at run time (dlsym) and a normal link would
# drop it. It also fails on any symbol defined twice, which is the check that the
# components can live in one executable.
#
# IOS_SDK=iphoneos (the default, devices) or iphonesimulator selects the SDK.
#
# Output in build/ios-runtime/ (devices) or build/ios-runtime-iphonesimulator/:
#   libopenj9-runtime.a  the merged runtime
#   link-flags.txt       the system frameworks and libraries the app must link
#   include/             the JNI headers
. "$(dirname "$0")/env.sh"

SDK_PATH="$(xcrun --sdk "$IOS_SDK" --show-sdk-path)"
VM="$BUILD_DIR/ios-vm-$IOS_SDK/runtime"
NATIVES="$BUILD_DIR/ios-natives-$IOS_SDK"
OUT="$IOS_RUNTIME_OUT"
MERGE_LOG="$LOG_DIR/ios-runtime-merge$IOS_LOG_SUFFIX.log"
mkdir -p "$OUT"

# Every VM component, including the entry-point library (jvm) the app calls into.
COMPONENTS=(jvm j9vm j9gc jclse j9prt j9thr j9hookable j9zlib omrsig
            j9vrb j9dmp j9trc j9jnichk j9vmchk j9gcchk j9jvmti j9shr)
NATIVE_LIBS=(libfdlibm libjava libjimage libnet libnio libverify libzip)

python3 -I "$RUNTIME_DIR/tools/link_inputs.py" "$VM" "${COMPONENTS[@]}" > "$OUT/inputs.txt"
grep -v '^#' "$OUT/inputs.txt" > "$OUT/inputs-files.txt"
echo "$(wc -l < "$OUT/inputs-files.txt" | tr -d ' ') distinct objects and archives from ${#COMPONENTS[@]} components"

ARGS=()
while IFS= read -r f; do ARGS+=("$f"); done < "$OUT/inputs-files.txt"
# The VM's own archives are pulled in only as needed, as in a normal link. The JDK
# natives are reached only by name at run time (Java_* and JNI_OnLoad_*), so every
# member of those must be kept.
for lib in "${NATIVE_LIBS[@]}"; do ARGS+=(-force_load "$NATIVES/$lib/$lib.a"); done

if ! xcrun ld -r -arch arm64 -platform_version "$IOS_LD_PLATFORM" "$IOS_MIN" "$IOS_MIN" -syslibroot "$SDK_PATH" \
    "${ARGS[@]}" -o "$OUT/openj9-runtime.o" > "$MERGE_LOG" 2>&1; then
  echo "merge failed; first problems (full log: $MERGE_LOG):" >&2
  grep -v "^ld: warning: ignoring duplicate libraries" "$MERGE_LOG" | head -60 >&2
  exit 1
fi
echo "merged without duplicate symbols"

rm -f "$OUT/libopenj9-runtime.a"
xcrun libtool -static -o "$OUT/libopenj9-runtime.a" "$OUT/openj9-runtime.o"

# What the merged runtime needs from the system: whatever the components asked for,
# plus what a test link of the JDK natives showed they need (see runtime/README.md).
# One flag per line, without duplicates.
{
  grep -E '^# (framework|library) ' "$OUT/inputs.txt" \
    | sed -E 's/^# framework (.*)/-framework \1/; s/^# library (.*)/-l\1/'
  printf '%s\n' "-framework CoreFoundation" "-framework Foundation" \
    "-framework SystemConfiguration" "-framework CFNetwork" "-framework CoreServices" \
    "-lobjc" "-lc++"
} | awk '!seen[$0]++' > "$OUT/link-flags.txt"

# The JNI headers the app's glue code compiles against (from the host JDK image).
HOST_INCLUDE="$JDK_SRC/build/$HOST_CONF/images/jdk/include"
mkdir -p "$OUT/include"
cp "$HOST_INCLUDE/jni.h" "$HOST_INCLUDE/darwin/jni_md.h" "$OUT/include/"

ls -lh "$OUT/libopenj9-runtime.a" | awk '{print "built " $9 " (" $5 ")"}'
