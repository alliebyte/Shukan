# Shared settings for the OpenJ9 runtime build.
# Source it from the other scripts:  . "$(dirname "$0")/env.sh"

set -euo pipefail

RUNTIME_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$RUNTIME_DIR/.." && pwd)"

# Third-party sources and build output. Both are ignored by git.
VENDOR_DIR="$ROOT_DIR/vendor"
BUILD_DIR="$ROOT_DIR/build"
LOG_DIR="$BUILD_DIR/logs"

# Release to build. The Java 17 source tree (ibmruntimes/openj9-openjdk-jdk17)
# is the limit: its newest tag is 0.61.0 even though OpenJ9 itself has 0.62.0.
OPENJ9_TAG="${OPENJ9_TAG:-openj9-0.61.0}"
JDK_SRC="$VENDOR_DIR/openj9-openjdk-jdk17"

# Same minimum as the app (app/Shukan.xcodeproj).
IOS_MIN="26.0"

# Which iOS SDK steps 30, 35 and 40 build for: iphoneos (devices, the default) or
# iphonesimulator (the iOS Simulator on an Apple-silicon Mac). Each SDK has its own output
# folders; the device runtime keeps its original place, build/ios-runtime/, which also holds
# what both share (the Java class library, the self-test jar and the host jars).
IOS_SDK="${IOS_SDK:-iphoneos}"
case "$IOS_SDK" in
  iphoneos)
    IOS_TRIPLE="arm64-apple-ios$IOS_MIN"
    IOS_LD_PLATFORM="ios"
    IOS_RUNTIME_OUT="$BUILD_DIR/ios-runtime"
    IOS_LOG_SUFFIX=""
    ;;
  iphonesimulator)
    IOS_TRIPLE="arm64-apple-ios$IOS_MIN-simulator"
    IOS_LD_PLATFORM="ios-simulator"
    IOS_RUNTIME_OUT="$BUILD_DIR/ios-runtime-iphonesimulator"
    IOS_LOG_SUFFIX="-iphonesimulator"
    ;;
  *)
    echo "IOS_SDK must be iphoneos or iphonesimulator, not $IOS_SDK" >&2
    exit 1
    ;;
esac
# Files that both SDKs use (step 45 onwards).
SHARED_RUNTIME_OUT="$BUILD_DIR/ios-runtime"

BREW_PREFIX="/opt/homebrew"
BOOT_JDK="${BOOT_JDK:-$BREW_PREFIX/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home}"
GMAKE="$BREW_PREFIX/bin/gmake"
JOBS="${JOBS:-$(sysctl -n hw.ncpu)}"

# The macOS host build, and the settings every `make` call on it must carry so the
# interpreter-only configuration (no JIT library) is used consistently.
HOST_CONF="macosx-aarch64-nojit"
HOST_VM="$JDK_SRC/build/$HOST_CONF/vm"
NOJIT_MAKE_ARGS=(
  "EXTRA_CMAKE_ARGS=-DJ9VM_MODULE_J9JIT_VM=OFF -DJ9VM_MODULE_CODERT_VM=OFF -DJ9VM_INTERP_JIT_ON_BY_DEFAULT=OFF"
  "EXTRA_NO_JIT_PLATFORMS=macosx_aarch64"
)

# CMake 4 rejects projects that declare an old cmake_minimum_required, and
# parts of OMR still do.
export CMAKE_POLICY_VERSION_MINIMUM=3.5
export PATH="$BREW_PREFIX/bin:$BREW_PREFIX/opt/make/libexec/gnubin:$PATH"

mkdir -p "$VENDOR_DIR" "$BUILD_DIR" "$LOG_DIR"

# Apply runtime/patches/<name>/*.patch to the source tree at <repo>. A patch that
# neither applies nor is already applied stops the script, so a bad patch cannot
# go unnoticed.
apply_patches() {
  local name="$1" repo="$2" p
  for p in "$RUNTIME_DIR"/patches/"$name"/*.patch; do
    [ -e "$p" ] || continue
    if git -C "$repo" apply --check "$p" 2>/dev/null; then
      git -C "$repo" apply "$p"
      echo "applied   $name/$(basename "$p")"
    elif git -C "$repo" apply --reverse --check "$p" 2>/dev/null; then
      echo "already   $name/$(basename "$p")"
    else
      echo "FAILED    $name/$(basename "$p") does not apply" >&2
      exit 1
    fi
  done
}

# The host build (steps 20 and 25) records absolute paths, in its CMake cache, its tool
# import file and the compile-command log. If the checkout has moved since it ran, the
# iOS steps read copies of those files with the old location replaced by the current one.
host_build_root() {
  local dir
  dir="$(sed -n 's|^# For build in directory: ||p' "$HOST_VM/CMakeCache.txt" | head -1)"
  echo "${dir%"${HOST_VM#"$ROOT_DIR"}"}"
}

# relocate_host_file FILE DEST: copy FILE to DEST with the host build's checkout path
# replaced by the current one (a plain copy when it has not moved).
relocate_host_file() {
  local old
  old="$(host_build_root)"
  if [ -n "$old" ] && [ "$old" != "$ROOT_DIR" ]; then
    perl -pe 'BEGIN { ($old, $new) = splice(@ARGV, 0, 2) } s/\Q$old\E(?=\/)/$new/g' \
      "$old" "$ROOT_DIR" "$1" > "$2"
  else
    cp "$1" "$2"
  fi
}

# Native code of our own that belongs in the JDK's libjava. Patches in patches/jdk/ declare
# its methods; the JDK's build compiles every C file it finds in this folder.
copy_natives() {
  local f dest
  for f in "$RUNTIME_DIR"/natives/*.c; do
    dest="$JDK_SRC/src/java.base/share/native/libjava/$(basename "$f")"
    # Only when it changed, so make does not rebuild without a reason.
    cmp -s "$f" "$dest" || cp "$f" "$dest"
  done
}

apply_all_patches() {
  copy_natives
  apply_patches jdk "$JDK_SRC"
  apply_patches openj9 "$JDK_SRC/openj9"
  apply_patches omr "$JDK_SRC/omr"
}
