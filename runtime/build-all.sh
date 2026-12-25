#!/usr/bin/env bash
# Run the whole runtime pipeline in order: fetch the sources, build the macOS host
# JDK and its static native libraries, build the VM and the natives for each iOS SDK and
# merge them into one static library per SDK, make the Java class library image and the
# self-test jar, and stage the Kotlin host. Every step is safe to run again and picks up
# where the last one stopped.
#
# IOS_SDKS chooses the SDKs (default: "iphoneos iphonesimulator"); the app needs the
# iphoneos runtime for devices and the iphonesimulator one for the Simulator.
#
# An argument builds only one part: "vm" is everything built from runtime/ alone, "host" is the
# Kotlin host, the class cache and the bundled extension files (it needs what "vm" made). CI caches the two apart.
set -euo pipefail
cd "$(dirname "$0")"

part="${1:-all}"
case "$part" in all | vm | host) ;; *) echo "usage: build-all.sh [vm|host]" >&2; exit 1 ;; esac

run() {
  echo "=== $1${IOS_SDK:+ ($IOS_SDK)} (${SECONDS}s so far)"
  bash "./$1"
}

if [ "$part" != host ]; then
  for step in 10-fetch-sources.sh 20-build-host.sh 25-host-static-libs.sh; do
    run "$step"
  done
  for sdk in ${IOS_SDKS:-iphoneos iphonesimulator}; do
    for step in 30-cross-ios-vm.sh 35-cross-ios-natives.sh 40-link-ios-runtime.sh; do
      IOS_SDK="$sdk" run "$step"
    done
  done
  for step in 45-make-jre.sh 50-build-selftest.sh; do
    run "$step"
  done
fi
if [ "$part" != vm ]; then
  for step in 55-stage-host.sh 60-fetch-bundled-extensions.sh; do
    run "$step"
  done
fi
echo "=== done (${SECONDS}s)"
