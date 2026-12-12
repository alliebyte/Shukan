#!/bin/bash
# Compatibility sweep: walks a repository's work-safe (SAFE) extensions through the bridge and writes a
# TSV (see host/src/test/kotlin/shukan/host/real/RealRunner.kt). CONTACTS REAL SITES. Run by hand.
#
#   tools/sweep.sh sample [N]   N extensions (default 10), chosen with a fixed seed, same every time
#   tools/sweep.sh all          every SAFE extension (hundreds of sites: only with a go-ahead)
#
# By default one extension and one request at a time, with a 1.5 s pause before every step.
#
# SWEEP_SKIP=file[:file...]: TSVs of earlier parts; extensions finished in them are not walked again
#   (a TSV's .done list says which finished; an older TSV without one has its last extension walked again).
# Needs build/extensions/index.json (a repository index in JSON). Jars are cached in build/extensions/sweep.
# Results go to build/sweep-results/.
# Extensions whose home is a local address (self-hosted servers) are skipped.
#
# Parallel mode (Mac only, opt-in; see docs/verify.md and tools/sweep-parallel.py):
#   SWEEP_WORKERS=N       N long-lived OpenJ9 worker processes (1-64), one extension per worker at a time,
#                         biggest extensions first. Requests to the same host start at least SWEEP_GAP_MS
#                         apart across all workers (default 1500); there is no pause between steps otherwise.
#   SWEEP_STEPS=first-image  only popular, series details and chapters, pages and the first image
#                         (default full: the same steps as the serial sweep)
#   SWEEP_BUDGET=S        stop after S seconds and report what was left (default: none; 300 with first-image;
#                         0 = none). Without a budget the run goes on past its 5-minute checkpoints.
#   SWEEP_RESUME=file     continue that parallel result file, skipping the extensions it finished
#   SWEEP_MAX_SOURCES=K   walk at most K sources of each extension
#   SWEEP_PROGRESS=S      seconds between checkpoints (default 300)
#   SWEEP_JAVA=path       another java (default: the OpenJ9 build); SWEEP_JAVA_OPTS: extra VM options
#
# SWEEP_IN=simulator runs the same walk inside the iOS Simulator, on the iOS build of the VM, instead
# of on the Mac's OpenJ9 (needs runtime/build-all.sh for the Simulator). It builds the app (Debug),
# installs it on SWEEP_SIMULATOR (a device name or UDID; default "iPhone 18 Pro"), boots that if
# needed, and launches it in sweep mode (app/Shukan/Diagnostics/DebugLaunch.swift); the app puts the
# host's current classes and test classes first on its class path, walks the jars and exits. It stages
# the host jars first (runtime/55-stage-host.sh), so the app bundles the current host as well.
# Same TSV, same folder.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
mode="${1:-sample}"; count="${2:-10}"
jars="$root/build/extensions/sweep"; mkdir -p "$jars" "$root/build/sweep-results"
stamp="$(date +%Y%m%d-%H%M%S)"
out="$root/build/sweep-results/sweep-$mode-$stamp.tsv"

if [ -z "${SWEEP_WORKERS:-}" ]; then
  for option in SWEEP_STEPS SWEEP_BUDGET SWEEP_RESUME SWEEP_MAX_SOURCES; do
    [ -z "${!option:-}" ] || { echo "$option needs the parallel mode (SWEEP_WORKERS=N; N=1 is fine)" >&2; exit 1; }
  done
elif [ "${SWEEP_IN:-mac}" != mac ]; then
  echo "SWEEP_WORKERS (the parallel mode) runs on the Mac only" >&2; exit 1
fi
if [ -n "${SWEEP_RESUME:-}" ]; then
  out="$SWEEP_RESUME"
  [ -f "$out" ] || { echo "SWEEP_RESUME: no file $out" >&2; exit 1; }
fi

skip_files=()
[ -z "${SWEEP_SKIP:-}" ] || IFS=: read -ra skip_files <<< "$SWEEP_SKIP"
[ -z "${SWEEP_RESUME:-}" ] || skip_files+=("$SWEEP_RESUME")
# One line per jar: path, number of sources, home hosts.
listing="$(python3 -I "$root/tools/sweep-parallel.py" select "$root/build/extensions/index.json" "$mode" "$count" "$jars" \
  ${skip_files[@]+"${skip_files[@]}"})"
list="$(printf '%s\n' "$listing" | cut -f1)"

if [ -n "${SWEEP_WORKERS:-}" ]; then
  steps="${SWEEP_STEPS:-full}"
  budget="${SWEEP_BUDGET:-}"
  [ -n "$budget" ] || { [ "$steps" = first-image ] && budget=300 || budget=0; }
  java="${SWEEP_JAVA:-$root/vendor/openj9-openjdk-jdk17/build/macosx-aarch64-nojit/images/jdk/bin/java}"
  paths="$(cd "$root/host" && ./gradlew -q --offline printContractTestPaths)"
  mkdir -p "$out.work"
  printf '%s\n' "$listing" > "$out.work/list.txt"
  java_options=()
  for option in ${SWEEP_JAVA_OPTS:-}; do java_options+=(--java-opt="$option"); done
  resume=()
  [ -z "${SWEEP_RESUME:-}" ] || resume=(--resume)
  set +e
  python3 -I "$root/tools/sweep-parallel.py" run --java "$java" \
    --classpath "$(echo "$paths" | sed -n 's/^CLASSPATH=//p')" --natives "$(echo "$paths" | sed -n 's/^NATIVES=//p')" \
    --list "$out.work/list.txt" --out "$out" --workers "$SWEEP_WORKERS" --steps "$steps" \
    --gap-ms "${SWEEP_GAP_MS:-1500}" --budget "$budget" --progress "${SWEEP_PROGRESS:-300}" \
    --max-sources "${SWEEP_MAX_SOURCES:-0}" ${resume[@]+"${resume[@]}"} ${java_options[@]+"${java_options[@]}"}
  status=$?
  set -e
  echo "results: $out (report: $out.report.txt)"
  exit $status
fi
cd "$root/host"
if [ "${SWEEP_IN:-mac}" != simulator ]; then
  # shellcheck disable=SC2086
  ./real-extensions.sh openj9 "$out" 1500 $list | cut -c1-260
  echo "results: $out"
  exit 0
fi

# In the Simulator.
export JAVA_HOME="${JAVA_HOME:-/opt/homebrew/opt/openjdk@21}"
classpath="$(./gradlew -q --offline printContractTestPaths | sed -n 's/^CLASSPATH=//p')"
arguments="${out%.tsv}-arguments.txt"
{ echo "$out"; echo 1500; echo "$list"; } > "$arguments"
simulator="$(xcrun simctl list devices available -j | python3 -I -c '
import json, sys
wanted = sys.argv[1]
for runtime, devices in json.load(sys.stdin)["devices"].items():
    for device in devices:
        if wanted in (device["name"], device["udid"]):
            print(device["udid"])
            sys.exit(0)
sys.exit("no available simulator named " + wanted)
' "${SWEEP_SIMULATOR:-iPhone 18 Pro}")"
derived="$root/build/DerivedData-sweep"
# The app bundles the staged host jars; stage the current host so the app carries it too.
"$root/runtime/55-stage-host.sh" > "$root/build/logs/sweep-stage-host.log" 2>&1 \
  || { echo "staging the host failed; see build/logs/sweep-stage-host.log" >&2; exit 1; }
xcodebuild -project "$root/app/Shukan.xcodeproj" -scheme Shukan -configuration Debug \
  -destination "id=$simulator" -derivedDataPath "$derived" build \
  > "$root/build/logs/sweep-app-build.log" 2>&1 \
  || { echo "app build failed; see build/logs/sweep-app-build.log" >&2; exit 1; }
xcrun simctl boot "$simulator" 2>/dev/null || true
xcrun simctl bootstatus "$simulator" -b > /dev/null
xcrun simctl install "$simulator" "$derived/Build/Products/Debug-iphonesimulator/Shukan.app"
xcrun simctl launch --console-pty --terminate-running-process "$simulator" com.shukanreader.app \
  --sweep "$arguments" --classpath "$classpath" | cut -c1-260
echo "results: $out"
