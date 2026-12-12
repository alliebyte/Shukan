#!/usr/bin/env bash
# Build the Java class library the app carries: a trimmed runtime image made with the
# host JDK's jlink, minus the parts that only make sense on a Mac.
#
# The class library itself (lib/modules) is platform independent bytecode. What jlink
# also copies, native libraries and launchers built for macOS, is removed: the iPhone
# versions of those are linked into the app executable (see 40-link-ios-runtime.sh).
#
# Modules (decided with the project owner, 2026-10-09): java.base plus the ones Mihon
# extensions are likely to use. Add one to MODULES when an extension needs it.
#
# One was added after the first request from the phone failed (2026-10-09):
# - jdk.crypto.ec: Java's elliptic-curve cryptography. Without it TLS cannot offer the key
#   exchanges modern servers insist on, and they answer "handshake_failure".
# java.management is deliberately NOT included: it needs a native library (libmanagement)
# that is not built for iOS. host/ avoids it (its SystemClock uses System.nanoTime()).
#
# Output: build/ios-runtime/jre/  (the app bundles this folder)
. "$(dirname "$0")/env.sh"

JLINK="$JDK_SRC/build/$HOST_CONF/images/jdk/bin/jlink"
OUT="$SHARED_RUNTIME_OUT/jre"
MODULES="java.base,java.xml,java.logging,java.sql,java.naming,jdk.unsupported,java.net.http,jdk.crypto.ec"

[ -x "$JLINK" ] || { echo "run 20-build-host.sh first" >&2; exit 1; }

rm -rf "$OUT"
# -Xdump:system:none: a crash of the JIT-less host VM would otherwise write a multi-GB core file.
"$JLINK" -J-Xdump:system:none --add-modules "$MODULES" \
  --strip-debug --no-header-files --no-man-pages --output "$OUT"

# macOS-only leftovers.
find "$OUT" -name '*.dylib' -delete
rm -rf "$OUT/bin" "$OUT/lib/default" "$OUT/lib/j9vm" "$OUT/lib/server" "$OUT/lib/jspawnhelper"

# Data files the VM itself reads (trace and message formats). jlink only copies the
# Java parts of an image, so bring these over from the full JDK image.
for f in J9TraceFormat.dat OMRTraceFormat.dat; do
  cp "$JDK_SRC/build/$HOST_CONF/images/jdk/lib/$f" "$OUT/lib/$f"
done

echo "== runtime image: $(du -sh "$OUT" | cut -f1) in $OUT"
du -sh "$OUT"/lib/modules "$OUT"/lib/security "$OUT"/lib/tzdb.dat 2>/dev/null | sed "s|$OUT/||"
