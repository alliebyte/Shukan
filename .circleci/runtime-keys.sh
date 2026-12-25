#!/bin/bash
# Writes the files whose checksums name the two runtime caches in config.yml. Each lists everything
# its part is built from, so a change to any of it builds that part again:
#   build/vm.key    the OpenJ9 runtime and the Java class library (runtime/build-all.sh vm)
#   build/host.key  the Kotlin host jars, the class cache and the bundled extensions (runtime/build-all.sh host)
# The class cache is made with the VM and its class library, so the second includes the first.
set -euo pipefail
cd "$(dirname "$0")/.."
host_steps=(runtime/55-stage-host.sh runtime/56-class-cache.sh runtime/class-cache-stamp.sh runtime/60-fetch-bundled-extensions.sh runtime/host-stamp.sh)
mkdir -p build
{
  xcodebuild -version
  git ls-files -s .circleci/runtime.sh runtime ':!runtime/README.md' "${host_steps[@]/#/:!}"
} | tee build/vm.key
{
  cat build/vm.key
  git ls-files -s "${host_steps[@]}" host docs/bridge-fixtures app/Shukan/Natives app/BundledExtensions.lock
} > build/host.key
