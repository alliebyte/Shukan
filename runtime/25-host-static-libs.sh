#!/usr/bin/env bash
# Build the JDK's own static native libraries (libjava, libnet, ...) on the Mac with
# the JDK's built-in "static-libs" mode, and log every compile command.
#
# In that mode the libraries are compiled with -DSTATIC_BUILD=1, which gives each one
# a JNI_OnLoad_<name> entry point so the VM can find it inside the executable.
# 35-cross-ios-natives.sh replays the logged commands with the iPhone SDK.
#
# Only java.base is built: it holds the core natives (java, net, nio, zip, jimage,
# verify). Other modules can be added to TARGETS when something needs them.
#
# The JDK makes every static-libs target depend on HotSpot's generated sources, which
# an OpenJ9 tree does not have. That dependency is declared with `?=`, so giving the
# variable an empty value drops it.
. "$(dirname "$0")/env.sh"

TARGETS="${TARGETS:-java.base-static-libs}"

cd "$JDK_SRC"

# The log must hold the compile command of every file, but make only runs (and logs)
# commands for files that changed. Remove the static outputs so each run recompiles
# them all; it takes about a minute.
rm -rf "build/$HOST_CONF"/support/native/java.base/*/static

"$GMAKE" CONF="$HOST_CONF" JOBS="$JOBS" "${NOJIT_MAKE_ARGS[@]}" \
  JVM_MAIN_GENSRC_TARGETS= LOG=cmdlines $TARGETS \
  2>&1 | tee "$LOG_DIR/host-static-libs.log"

echo "== static libraries produced:"
find "build/$HOST_CONF" -name "*.a" -path "*static*" | sort
