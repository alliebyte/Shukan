#!/usr/bin/env bash
# Build OpenJ9 JDK 17 for macOS arm64 (the "host" build) in the configuration the
# iPhone needs: interpreter only (no JIT) and non-compressed object references.
#
# Why build for the Mac at all:
#   - it produces the Java class library (lib/modules), which is platform independent
#   - it produces the code generators the iPhone build runs during compilation
#   - it generates the CMake settings that the iPhone build replays
#
# Why non-compressed references: compressed mode needs memory below 4 GB, and every
# 64-bit iOS app is given a 4 GB __PAGEZERO there, so the VM would not start.
. "$(dirname "$0")/env.sh"

CONF="$HOST_CONF"
OUT="$JDK_SRC/build/$CONF"

apply_all_patches

if [ ! -f "$OUT/spec.gmk" ]; then
  # METAL and METALLIB are passed as configure arguments; environment variables
  # are ignored for them.
  (cd "$JDK_SRC" && bash configure \
    METAL="$RUNTIME_DIR/tools/metal-stub" \
    METALLIB="$RUNTIME_DIR/tools/metal-stub" \
    --with-conf-name="$CONF" \
    --with-boot-jdk="$BOOT_JDK" \
    --with-noncompressedrefs \
    --disable-ddr \
    --disable-jfr \
    --with-native-debug-symbols=none \
    --disable-warnings-as-errors \
    --disable-warnings-as-errors-omr \
    --disable-warnings-as-errors-openj9) 2>&1 | tee "$LOG_DIR/host-configure.log"
fi

# make does not notice that this source file now comes from elsewhere (openj9 patch 0009).
old_plugin=jdk/tools/jlink/internal/plugins/GenerateJLIClassesPlugin
if [ -f "$OUT/support/j9jcl/jdk.jlink/share/classes/$old_plugin.java" ]; then
  rm -rf "$OUT/support/j9jcl/jdk.jlink" "$OUT/jdk/modules/jdk.jlink"
fi

(cd "$JDK_SRC" && "$GMAKE" CONF="$CONF" JOBS="$JOBS" "${NOJIT_MAKE_ARGS[@]}" \
  images) 2>&1 | tee "$LOG_DIR/host-build.log"

"$OUT/images/jdk/bin/java" -Xdump:system:none -version
echo "JIT library present? $(ls "$OUT"/images/jdk/lib/default/libj9jit29.dylib 2>/dev/null || echo no)"
