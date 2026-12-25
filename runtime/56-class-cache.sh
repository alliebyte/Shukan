#!/usr/bin/env bash
# Make the class cache the app bundles: the classes that starting the VM, starting the host and using an
# extension need, already parsed, in one file the VM maps read-only (OpenJ9's shared classes). With it
# the VM reads and parses almost no jar or class file at launch, and the parsed classes are clean pages
# of a file instead of the app's own memory.
#
# The Mac build of the VM fills it: it is the same VM, so the iOS one accepts the file. It runs the host's
# offline tests from a copy of what the app bundles, with the same class library, the same jars and the
# same class path. Paths in the cache are relative to that folder (-Dj9shr.root, openj9 patch 0005) and
# files are compared by size; ShukanJava.c passes the same option. A class that is not in the cache, or
# a jar of another size, is loaded from the jar as before.
#
# 55-stage-host.sh runs it. Run it again by hand after 45-make-jre.sh or 50-build-selftest.sh.
#
# Output: build/ios-runtime/host/classes/ (the app bundles build/ios-runtime/host)
. "$(dirname "$0")/env.sh"

OUT="$SHARED_RUNTIME_OUT"
CACHE_SIZE=17m
CACHES="$OUT/host/classes"
[ -d "$OUT/mac-jre" ] || { echo "run 45-make-jre.sh first" >&2; exit 1; }
[ -f "$OUT/selftest.jar" ] || { echo "run 50-build-selftest.sh first" >&2; exit 1; }
[ -d "$OUT/host" ] || { echo "run 55-stage-host.sh first" >&2; exit 1; }

# The same layout as in the app, plus what the class library image needs to run on a Mac.
WORK="$BUILD_DIR/class-cache"
APP="$WORK/app"
# The stamp goes too: if this stops half way, the app build must not take the runtime for complete.
rm -rf "$WORK" "$CACHES" "$OUT/class-cache.stamp"
mkdir -p "$APP" "$WORK/caches" "$WORK/logs"
cp -Rc "$OUT/jre" "$APP/jre"
cp -Rc "$OUT/mac-jre/." "$APP/jre/"
cp -Rc "$OUT/host" "$APP/host"
cp "$OUT/selftest.jar" "$APP/"

paths="$("$ROOT_DIR/host/gradlew" -p "$ROOT_DIR/host" --console=plain -q printContractTestPaths)"
value() { sed -n "s/^$1=//p" <<< "$paths"; }
# Exactly the app's class path (JavaRuntime.swift); the tests come in from outside it.
CLASS_PATH="$(find "$APP/host" -maxdepth 1 -name '*.jar' | LC_ALL=C sort | tr '\n' ':')$APP/selftest.jar"
TESTS="$(value CLASSPATH | tr ':' '\n' | grep '/test$' | tr '\n' ':')$OUT/mac-jre-httpserver"

train() {
  local name="$1"
  shift
  "$APP/jre/bin/java" -Xint -Xdump:none -Xmx512m "-Dj9shr.root=$APP" \
    -Djava.lang.invoke.MethodHandle.TRACE_RESOLVE=true \
    "-Xshareclasses:name=shukan,cacheDir=$WORK/caches" -Xscmx"$CACHE_SIZE" \
    -Dshukan.natives="$(value NATIVES)" -cp "$CLASS_PATH" Outside "$TESTS" "$@" > "$WORK/logs/$name.log" 2>&1 \
    || { echo "class cache: $name failed" >&2; tail -30 "$WORK/logs/$name.log" >&2; exit 1; }
}
train contract shukan.host.contract.RunnerKt "$(value JAR)" "$(value FIXTURES)"
train shims shukan.host.shims.ShimTestsKt
train rest shukan.host.cache.ClassCacheTrainingKt "$APP/host" "$ROOT_DIR/host/src/testExtension/test-signing.p12"

# Method handle classes that jlink could have made (45-make-jre.sh).
sed -nE 's/^(\[[A-Z]*_RESOLVE\] .*) \((fail|generated)\)$/\1/p' "$WORK"/logs/*.log | LC_ALL=C sort -u \
  | grep -vxFf "$RUNTIME_DIR/method-handle-shapes.txt" > "$WORK/new-shapes.txt" || true
[ ! -s "$WORK/new-shapes.txt" ] \
  || echo "note: $(wc -l < "$WORK/new-shapes.txt" | tr -d ' ') lines for runtime/method-handle-shapes.txt are in $WORK/new-shapes.txt"

# A full cache would silently lack classes.
stats="$("$APP/jre/bin/java" -Xdump:none "-Xshareclasses:name=shukan,cacheDir=$WORK/caches,printStats" 2>&1 || true)"
full="$(sed -n 's/^Cache is \([0-9]*\)% full.*/\1/p' <<< "$stats")"
classes="$(sed -n 's/^# ROMClasses *= //p' <<< "$stats")"
[ -n "$full" ] && [ "$full" -lt 99 ] || { echo "class cache: ${full:-?}% full; raise CACHE_SIZE" >&2; exit 1; }

mkdir -p "$CACHES"
cp "$WORK"/caches/* "$CACHES/"
# What it was made from; the app build refuses a cache that is older.
"$RUNTIME_DIR/class-cache-stamp.sh" > "$OUT/class-cache.stamp"
echo "class cache: $classes classes, $full% of $CACHE_SIZE used"
