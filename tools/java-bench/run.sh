#!/bin/bash
# Measures the embedded Java side (OpenJ9 runtime, C glue, Kotlin host) in the iOS Simulator, offline:
# starting the VM and the host, loading extensions, bridge calls against an invented site on 127.0.0.1,
# and single kinds of work. See bench.c for the columns.
#
#   tools/java-bench/run.sh prepare           build the fixtures, the extension and bench once
#   tools/java-bench/run.sh serve             run the fixture server (127.0.0.1:18794 and :18795)
#   tools/java-bench/run.sh run <script>      run a script from tools/java-bench/scripts (or a path)
#
# Environment: BENCH_DEVICE (Simulator id, required for run), BENCH_RUNTIME (folder with
# libopenj9-runtime.a, default build/ios-runtime-iphonesimulator), BENCH_SHARED (folder with jre/ and
# host/, default build/ios-runtime), BENCH_GLUE (folder with ShukanJava.c and Natives/, default
# app/Shukan; for a program from older sources), BENCH_NAME (output name of the program), BENCH_JAVA_OPTIONS
# (extra VM options), BENCH_VERBOSE=1 (print answers), BENCH_PROFILE=<file> (sample Java stacks into a
# file for profile.py).
set -euo pipefail
cd "$(dirname "$0")/../.."
root="$PWD"
out="$root/build/java-bench"
shared="${BENCH_SHARED:-$root/build/ios-runtime}"
runtime="${BENCH_RUNTIME:-$root/build/ios-runtime-iphonesimulator}"
program="$out/${BENCH_NAME:-bench}"
glue="${BENCH_GLUE:-app/Shukan}"
mkdir -p "$out"

link() {
  local sdk
  sdk="$(xcrun --sdk iphonesimulator --show-sdk-path)"
  local flags=()
  while read -r flag value; do flags+=("$flag"); [ -z "$value" ] || flags+=("$value"); done < "$runtime/link-flags.txt"
  xcrun clang -target arm64-apple-ios26.0-simulator -isysroot "$sdk" -O2 -fobjc-arc \
    -I "$shared/include" -I "$PWD/vendor/openj9-openjdk-jdk17/build/macosx-aarch64-nojit/images/jdk/include" \
    -I "$glue" tools/java-bench/bench.c "$glue"/ShukanJava.c "$glue"/Natives/*.c \
    "$glue"/Natives/*.m "$runtime/libopenj9-runtime.a" "${flags[@]}" -Wl,-export_dynamic \
    -framework CoreGraphics -framework CoreText -framework ImageIO -framework JavaScriptCore -framework Security -lcompression \
    -o "$program"
}

case "${1:-}" in
  prepare)
    export JAVA_HOME="${JAVA_HOME:-/opt/homebrew/opt/openjdk@21}"
    [ -f "$out/fixtures/leaf.pem" ] || python3 -I tools/java-bench/fixtures.py make "$out/fixtures"
    (cd host && ./gradlew -q --offline benchClasses)
    rm -rf "$out/extension" && mkdir -p "$out/extension"
    cp -R host/build/classes/kotlin/bench/. "$out/extension/"
    cat > "$out/extension/AndroidManifest.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="shukan.bench" android:versionCode="1" android:versionName="1.0">
<application><meta-data android:name="tachiyomi.extension.class" android:value=".BenchSource" /></application></manifest>
XML
    rm -f "$out"/*.jar
    "$JAVA_HOME/bin/jar" --create --file "$out/unsigned.jar" -C "$out/extension" .
    "$JAVA_HOME/bin/jarsigner" -keystore host/src/testExtension/test-signing.p12 -storetype PKCS12 \
      -storepass contracttest -digestalg SHA-256 -sigalg SHA256withRSA -signedjar "$out/bench-extension.jar" \
      "$out/unsigned.jar" contracttest > /dev/null
    link
    ;;
  link) link ;;
  serve) exec python3 -I tools/java-bench/fixtures.py serve "$out/fixtures" ;;
  run)
    script="$2"
    [ -f "$script" ] || script="tools/java-bench/scripts/$2.txt"
    work="$(mktemp -d)"
    trap 'rm -rf "$work"' EXIT
    sed -e "s|@FIXTURES@|$out/fixtures|g" -e "s|@OUT@|$out|g" -e "s|@WORK@|$work|g" -e "s|@ROOT@|$root|g" "$script" > "$work/script.txt"
    export SIMCTL_CHILD_BENCH_VERBOSE="${BENCH_VERBOSE:-}" SIMCTL_CHILD_OPENJ9_JAVA_OPTIONS="${BENCH_JAVA_OPTIONS:-}"
    [ -z "${BENCH_PROFILE:-}" ] || export SIMCTL_CHILD_BENCH_PROFILE="$BENCH_PROFILE"
    [ -n "$SIMCTL_CHILD_BENCH_VERBOSE" ] || unset SIMCTL_CHILD_BENCH_VERBOSE
    [ -n "$SIMCTL_CHILD_OPENJ9_JAVA_OPTIONS" ] || unset SIMCTL_CHILD_OPENJ9_JAVA_OPTIONS
    # The VM looks for its options and messages in the jre folder next to the program, as in the app.
    ln -sfn "$shared/jre" "$out/jre"
    xcrun simctl spawn "${BENCH_DEVICE:?set BENCH_DEVICE to a Simulator id}" "$program" \
      "$shared/jre" "$shared/host" "$out/unsigned.jar" "$work" "$work/script.txt"
    ;;
  *) sed -n '2,17p' "$0"; exit 2 ;;
esac
