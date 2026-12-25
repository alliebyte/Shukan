#!/usr/bin/env bash
# Fetch the three source trees that make up an OpenJ9 JDK 17 build, all at the
# same release tag, as shallow clones into vendor/. Safe to run again. A tag can be
# moved, so each tree must also be at the commit listed in sources.lock.
#
#   openj9-openjdk-jdk17   OpenJDK 17 class library and build system
#   openj9                 the VM, nested inside the JDK tree
#   omr                    OpenJ9's runtime toolkit, nested inside the JDK tree
. "$(dirname "$0")/env.sh"

clone() {
  local url="$1" dest="$2"
  if [ -d "$dest/.git" ]; then
    echo "already present: ${dest#$ROOT_DIR/}"
  else
    git clone --depth 1 --branch "$OPENJ9_TAG" "$url" "$dest"
  fi
  check_commit "$dest"
}

check_commit() {
  local name="${1#$VENDOR_DIR/}" expected actual
  expected="$(awk -v name="$name" '$2 == name { print $1 }' "$RUNTIME_DIR/sources.lock")"
  actual="$(git -C "$1" rev-parse HEAD)"
  if [ -z "$expected" ] || [ "$actual" != "$expected" ]; then
    echo "$name is at $actual, but runtime/sources.lock expects ${expected:-no such tree}" >&2
    exit 1
  fi
}

clone https://github.com/ibmruntimes/openj9-openjdk-jdk17.git "$JDK_SRC"
clone https://github.com/eclipse-openj9/openj9.git "$JDK_SRC/openj9"
clone https://github.com/eclipse-openj9/openj9-omr.git "$JDK_SRC/omr"

# Record exactly what was fetched, so a build can be reproduced.
{
  echo "tag $OPENJ9_TAG, fetched $(date -u +%Y-%m-%dT%H:%MZ)"
  for d in "$JDK_SRC" "$JDK_SRC/openj9" "$JDK_SRC/omr"; do
    echo "$(git -C "$d" rev-parse HEAD)  ${d#$VENDOR_DIR/}"
  done
} | tee "$LOG_DIR/sources.txt"

du -sh "$JDK_SRC"
