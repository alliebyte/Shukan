#!/bin/bash
# Offline tests of the parallel compatibility sweep (tools/sweep-parallel.py): per-host pacing across
# processes (SweepPacingCheck.kt), then the coordinator against copies of the contract tests' extension
# and site on 127.0.0.1 (tools/sweep-selftest.py). No outside site is contacted.
#
#   ./sweep-tests.sh                 on the Java that Gradle finds (HotSpot)
#   ./sweep-tests.sh openj9          on our OpenJ9 build
#   ./sweep-tests.sh openj9 --bench 1,2,8,16,24,32 [--bench-jars 64] [--latency 50]
#                                    time the same work with different worker counts instead
set -euo pipefail
cd "$(dirname "$0")"

JAVA=java
case "${1:-}" in
  openj9) JAVA="$(cd .. && pwd)/vendor/openj9-openjdk-jdk17/build/macosx-aarch64-nojit/images/jdk/bin/java"; shift ;;
  /*) JAVA="$1"; shift ;;
esac
[ "$JAVA" != java ] || JAVA="$(command -v java)"

paths="$(./gradlew -q --offline printContractTestPaths)"
CLASSPATH_="$(echo "$paths" | sed -n 's/^CLASSPATH=//p')"
JAR="$(echo "$paths" | sed -n 's/^JAR=//p')"
NATIVES="$(echo "$paths" | sed -n 's/^NATIVES=//p')"

case " $* " in
  *" --bench "*) ;;
  *) "$JAVA" -cp "$CLASSPATH_" shukan.host.real.SweepPacingCheckKt ;;
esac
exec python3 -I ../tools/sweep-selftest.py --java "$JAVA" --classpath "$CLASSPATH_" --natives "$NATIVES" --jar "$JAR" "$@"
