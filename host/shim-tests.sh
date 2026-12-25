#!/bin/bash
# Runs the tests of the Android stand-ins that use the native backend (android.graphics, android.text,
# app.cash.quickjs; src/test/kotlin/shukan/host/shims/ShimTests.kt), then the org.json stand-in
# (JsonTests.kt), the reader of text manifests (PlainXmlTests.kt) and Brotli (BrotliTests.kt), on a
# chosen Java, with the Mac build of app/Shukan/Natives (the same C code the app runs).
#
#   ./shim-tests.sh                 on the Java that Gradle finds (HotSpot)
#   ./shim-tests.sh openj9          on our OpenJ9 build, the VM the app carries
#   ./shim-tests.sh /path/to/java   on any other java
#
# No outside site is contacted.
set -euo pipefail
cd "$(dirname "$0")"

JAVA=java
case "${1:-}" in
  openj9) JAVA="$(cd .. && pwd)/vendor/openj9-openjdk-jdk17/build/macosx-aarch64-nojit/images/jdk/bin/java"; shift ;;
  /*) JAVA="$1"; shift ;;
esac

paths="$(./gradlew -q --offline printContractTestPaths)"
CLASSPATH_="$(echo "$paths" | sed -n 's/^CLASSPATH=//p')"
NATIVES="$(echo "$paths" | sed -n 's/^NATIVES=//p')"

"$JAVA" -Dshukan.natives="$NATIVES" -cp "$CLASSPATH_" shukan.host.shims.ShimTestsKt "$@"
echo; echo "== org.json"
"$JAVA" -cp "$CLASSPATH_" shukan.host.shims.JsonTestsKt
echo; echo "== text manifests"
"$JAVA" -cp "$CLASSPATH_" shukan.host.shims.PlainXmlTestsKt
echo; echo "== Brotli"
exec "$JAVA" -cp "$CLASSPATH_" "-Dshukan.natives=$NATIVES" shukan.host.shims.BrotliTestsKt
