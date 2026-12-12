#!/bin/bash
# Walks real extensions through the bridge (see RealRunner.kt). This CONTACTS REAL SITES, one request
# at a time, so it is run by hand and never as part of the contract tests.
#
#   ./real-extensions.sh [openj9|/path/to/java] <output.tsv> <delayMs> <extension.jar>...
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
exec "$JAVA" -Dshukan.natives="$NATIVES" -cp "$CLASSPATH_" "${MAIN:-shukan.host.real.RealRunnerKt}" "$@"
