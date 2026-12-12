#!/bin/bash
# Runs the bridge contract tests (docs/bridge-contract.md section 8) on a chosen Java, four times:
# the fixtures over Java's own sockets (the default everywhere), the same fixtures with the host's OkHttp
# client on the experimental URLSession transport (-Dshukan.httpTransport=urlsession), the
# URLSession transport's own tests (src/test/kotlin/shukan/host/transport), and the tests of the
# Cloudflare solver, the shared cookie jar and the WebView stand-in against a stand-in for the app's web
# views (src/test/kotlin/shukan/host/web). --record runs only the first.
#
#   ./contract-tests.sh                 on the Java that Gradle finds (HotSpot)
#   ./contract-tests.sh openj9          on our OpenJ9 build, the VM the app carries
#   ./contract-tests.sh /path/to/java   on any other java
#   add --record to write the answers into docs/bridge-fixtures instead of comparing
#
# No outside site is contacted: the test extension talks to a server on 127.0.0.1.
set -euo pipefail
cd "$(dirname "$0")"

JAVA=java
case "${1:-}" in
  openj9) JAVA="$(cd .. && pwd)/vendor/openj9-openjdk-jdk17/build/macosx-aarch64-nojit/images/jdk/bin/java"; shift ;;
  /*) JAVA="$1"; shift ;;
esac

paths="$(./gradlew -q --offline printContractTestPaths)"
CLASSPATH_="$(echo "$paths" | sed -n 's/^CLASSPATH=//p')"
JAR="$(echo "$paths" | sed -n 's/^JAR=//p')"
FIXTURES="$(echo "$paths" | sed -n 's/^FIXTURES=//p')"
NATIVES="$(echo "$paths" | sed -n 's/^NATIVES=//p')"

"$JAVA" -Dshukan.natives="$NATIVES" -cp "$CLASSPATH_" shukan.host.contract.RunnerKt "$JAR" "$FIXTURES" "$@"
case " $* " in *" --record "*) exit 0 ;; esac
echo; echo "== The same fixtures over URLSession"
"$JAVA" -Dshukan.natives="$NATIVES" -Dshukan.httpTransport=urlsession -cp "$CLASSPATH_" shukan.host.contract.RunnerKt "$JAR" "$FIXTURES" "$@"
echo; echo "== URLSession transport"
"$JAVA" -Dshukan.natives="$NATIVES" -cp "$CLASSPATH_" shukan.host.transport.TransportTestsKt
echo; echo "== Cloudflare, cookies and WebView"
exec "$JAVA" -Dshukan.natives="$NATIVES" -cp "$CLASSPATH_" shukan.host.web.WebTestsKt
