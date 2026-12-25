#!/usr/bin/env bash
# Stage what the app bundles for the Kotlin host: its jars. The app bundles no extension; the
# user installs extensions from a repository they add (M6).
#
# Ends with 56-class-cache.sh, as the class cache must fit these jars.
#
# Output: build/ios-runtime/host/*.jar
. "$(dirname "$0")/env.sh"

OUT="$SHARED_RUNTIME_OUT"

"$ROOT_DIR/host/gradlew" -p "$ROOT_DIR/host" --console=plain -q installDist "$@"
rm -rf "$OUT/host"
mkdir -p "$OUT/host"
cp "$ROOT_DIR"/host/build/install/shukan-host/lib/*.jar "$OUT/host/"
cp -R "$ROOT_DIR/host/licenses" "$OUT/host/"
# Record which host sources these jars were built from; the app build refuses a stale copy.
"$RUNTIME_DIR/host-stamp.sh" > "$OUT/host-source.stamp"
echo "host: $(ls "$OUT/host" | wc -l | tr -d ' ') jars, $(du -sh "$OUT/host" | cut -f1)"
exec bash "$RUNTIME_DIR/56-class-cache.sh"
