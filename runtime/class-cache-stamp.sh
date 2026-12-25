#!/usr/bin/env bash
# Prints one SHA-256 over what the class cache (56-class-cache.sh) is made from: the class library, the
# VM, the host's jars and the self-test jar. The app build compares it with the one stored at that time.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../build/ios-runtime"
{
  shasum -a 256 jre/lib/modules mac-jre/lib/default/libj9vm29.dylib selftest.jar
  LC_ALL=C shasum -a 256 host/*.jar
} | shasum -a 256 | cut -d' ' -f1
