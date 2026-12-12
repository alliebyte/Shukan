#!/usr/bin/env bash
# Run the whole runtime pipeline in order: fetch the sources, build the macOS host
# JDK and its static native libraries, build the VM and the natives for each iOS SDK and
# merge them into one static library per SDK, make the Java class library image and the
# self-test jar, and stage the Kotlin host. Every step is safe to run again and picks up
# where the last one stopped.
#
# IOS_SDKS chooses the SDKs (default: "iphoneos iphonesimulator"); the app needs the
# iphoneos runtime for devices and the iphonesimulator one for the Simulator.
set -euo pipefail
cd "$(dirname "$0")"

run() {
  echo "=== $*"
  bash "./$1"
}

for step in 10-fetch-sources.sh 20-build-host.sh 25-host-static-libs.sh; do
  run "$step"
done
for sdk in ${IOS_SDKS:-iphoneos iphonesimulator}; do
  for step in 30-cross-ios-vm.sh 35-cross-ios-natives.sh 40-link-ios-runtime.sh; do
    echo "=== $step ($sdk)"
    IOS_SDK="$sdk" bash "./$step"
  done
done
for step in 45-make-jre.sh 50-build-selftest.sh 55-stage-host.sh 60-fetch-bundled-extensions.sh; do
  run "$step"
done
echo "=== done"
