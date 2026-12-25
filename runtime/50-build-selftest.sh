#!/usr/bin/env bash
# Compile the Java self-test (runtime/tests/SelfTest.java) into a jar the app bundles,
# and run it once on the Mac with the JDK built in step 20, so a mistake in the test
# itself shows up here and not on the phone.
#
# It also checks the native cryptography (runtime/natives/shukan_crypto.c): the same work
# on that JDK and on the unmodified JDK that built it must give the same results. The same goes for
# the loop for common bytecodes (runtime/patches/openj9/0006-fast-bytecode-loop.patch).
#
# Output: build/ios-runtime/selftest.jar
. "$(dirname "$0")/env.sh"

OUT="$SHARED_RUNTIME_OUT"
CLASSES="$OUT/selftest-classes"
HOST_JAVA="$JDK_SRC/build/$HOST_CONF/images/jdk/bin/java"

[ -x "$HOST_JAVA" ] || { echo "run 20-build-host.sh first" >&2; exit 1; }
mkdir -p "$OUT"
rm -rf "$CLASSES"
mkdir -p "$CLASSES"

"$BOOT_JDK/bin/javac" --release 17 -Xlint:all -d "$CLASSES" "$RUNTIME_DIR/tests/SelfTest.java" "$RUNTIME_DIR/tests/Outside.java"
# A fixed date, so that the same sources always make the same file (the class cache checks its size).
"$BOOT_JDK/bin/jar" --create --date=2026-01-01T00:00:00Z --file "$OUT/selftest.jar" -C "$CLASSES" .
echo "built $OUT/selftest.jar"

echo "== running it on the Mac"
"$HOST_JAVA" -Xdump:system:none -cp "$OUT/selftest.jar" SelfTest "$(mktemp -d)"

echo "== comparing its cryptography with the unmodified JDK's"
CRYPTO="$BUILD_DIR/crypto-compare"
EXPORTS=(--add-modules jdk.crypto.ec
         --add-exports java.base/sun.security.util.math=ALL-UNNAMED
         --add-exports java.base/sun.security.util.math.intpoly=ALL-UNNAMED
         --add-exports jdk.crypto.ec/sun.security.ec=ALL-UNNAMED
         --add-exports jdk.crypto.ec/sun.security.ec.point=ALL-UNNAMED)
OPENS=(--add-opens java.base/com.sun.crypto.provider=ALL-UNNAMED)
rm -rf "$CRYPTO"
mkdir -p "$CRYPTO"
"$BOOT_JDK/bin/javac" -Xlint:all "${EXPORTS[@]}" -d "$CRYPTO" "$RUNTIME_DIR/tests/CryptoCompare.java"
"$BOOT_JDK/bin/java" "${EXPORTS[@]}" "${OPENS[@]}" -cp "$CRYPTO" CryptoCompare > "$CRYPTO/expected.txt"
"$HOST_JAVA" -Xdump:none "${EXPORTS[@]}" "${OPENS[@]}" -cp "$CRYPTO" CryptoCompare > "$CRYPTO/actual.txt"
diff "$CRYPTO/expected.txt" "$CRYPTO/actual.txt"
echo "same results in $(wc -l < "$CRYPTO/actual.txt" | tr -d ' ') groups"

echo "== comparing its bytecodes with the unmodified JDK's"
BYTECODES="$BUILD_DIR/bytecode-compare"
rm -rf "$BYTECODES"
mkdir -p "$BYTECODES"
"$BOOT_JDK/bin/javac" --release 17 -Xlint:all -d "$BYTECODES" "$RUNTIME_DIR/tests/BytecodeCompare.java"
"$BOOT_JDK/bin/java" -cp "$BYTECODES" BytecodeCompare > "$BYTECODES/expected.txt"
# Once like the app, and once with little memory, so that objects move all the time.
for memory in "-Xmx512m -Xgcthreads1 -XX:+IdleTuningGcOnIdle" "-Xmn1m -Xmx40m"; do
    # shellcheck disable=SC2086
    "$HOST_JAVA" -Xdump:none $memory -cp "$BYTECODES" BytecodeCompare > "$BYTECODES/actual.txt"
    diff "$BYTECODES/expected.txt" "$BYTECODES/actual.txt"
done
echo "same results in $(wc -l < "$BYTECODES/actual.txt" | tr -d ' ') groups"

echo "== comparing its native versions of java.base methods with the unmodified JDK's"
INTRINSICS="$BUILD_DIR/intrinsics-compare"
rm -rf "$INTRINSICS"
mkdir -p "$INTRINSICS"
"$BOOT_JDK/bin/javac" -Xlint:all --patch-module java.base="$RUNTIME_DIR/tests/java-base" -d "$INTRINSICS/classes" "$RUNTIME_DIR/tests/java-base/java/lang/IntrinsicsCompare.java"
"$BOOT_JDK/bin/java" --patch-module java.base="$INTRINSICS/classes" java.lang.IntrinsicsCompare > "$INTRINSICS/expected.txt"
"$HOST_JAVA" -Xdump:none --patch-module java.base="$INTRINSICS/classes" java.lang.IntrinsicsCompare > "$INTRINSICS/actual.txt"
diff "$INTRINSICS/expected.txt" "$INTRINSICS/actual.txt"
echo "same results in $(wc -l < "$INTRINSICS/actual.txt" | tr -d ' ') groups"
