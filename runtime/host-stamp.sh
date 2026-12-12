#!/usr/bin/env bash
# Prints one SHA-256 over everything that goes into the staged host jars: the host's sources,
# build files, bundled libraries and licences. 55-stage-host.sh records it next to the staged
# jars, and tools/check-app-inputs.sh compares it during every app build, so an app is never
# built with host jars older than the host sources (a stale host lacks bridge methods the app calls).
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root/host"
find src/main build.gradle.kts settings.gradle.kts libs licenses \
    -type f ! -name '.DS_Store' \
  | LC_ALL=C sort \
  | while IFS= read -r file; do printf '%s  %s\n' "$(shasum -a 256 < "$file" | cut -d' ' -f1)" "$file"; done \
  | shasum -a 256 | cut -d' ' -f1
