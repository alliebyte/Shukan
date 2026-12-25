#!/usr/bin/env bash
# Compile the Java self-test (runtime/tests/SelfTest.java) into a jar the app bundles,
# and run it once on the Mac with the JDK built in step 20, so a mistake in the test
# itself shows up here and not on the phone.
#
# It also checks the native cryptography (runtime/natives/shukan_crypto.c): the same work
# on that JDK and on the unmodified JDK that built it must give the same results.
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

"$BOOT_JDK/bin/javac" --release 17 -Xlint:all -d "$CLASSES" "$RUNTIME_DIR/tests/SelfTest.java"
"$BOOT_JDK/bin/jar" --create --file "$OUT/selftest.jar" -C "$CLASSES" .
echo "built $OUT/selftest.jar"

echo "== running it on the Mac"
"$HOST_JAVA" -Xdump:system:none -cp "$OUT/selftest.jar" SelfTest "$(mktemp -d)"

echo "== comparing its cryptography with the unmodified JDK's"
CRYPTO="$BUILD_DIR/crypto-compare"
EXPORTS=(--add-exports java.base/sun.security.util.math=ALL-UNNAMED
         --add-exports java.base/sun.security.util.math.intpoly=ALL-UNNAMED)
rm -rf "$CRYPTO"
mkdir -p "$CRYPTO"
"$BOOT_JDK/bin/javac" -Xlint:all "${EXPORTS[@]}" -d "$CRYPTO" "$RUNTIME_DIR/tests/CryptoCompare.java"
"$BOOT_JDK/bin/java" "${EXPORTS[@]}" -cp "$CRYPTO" CryptoCompare > "$CRYPTO/expected.txt"
"$HOST_JAVA" -Xdump:none "${EXPORTS[@]}" -cp "$CRYPTO" CryptoCompare > "$CRYPTO/actual.txt"
diff "$CRYPTO/expected.txt" "$CRYPTO/actual.txt"
echo "same results in $(wc -l < "$CRYPTO/actual.txt" | tr -d ' ') groups"
