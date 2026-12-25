#!/bin/bash
# Builds whichever part of the iOS runtime the caches did not restore, with the tools it needs.
set -euo pipefail
cd "$(dirname "$0")/.."

# The build runs third-party code, which has no use for the release credentials.
unset GH_TOKEN OPENCODE_API_KEY "${!APPLE_@}" "${!APP_STORE_@}" "${!ASC_@}"

out=build/ios-runtime
parts=()
for file in libopenj9-runtime.a link-flags.txt include jre/lib/modules mac-jre mac-jre-httpserver selftest.jar; do
  [ -e "$out/$file" ] || { parts=(vm); break; }
done
# The class cache fits only the VM build it was made with, and the two caches can expire apart.
{ [ -f "$out/host-source.stamp" ] && [ -d build/bundled-extensions ] \
  && [ "$(cat "$out/class-cache.stamp" 2>/dev/null)" = "$(runtime/class-cache-stamp.sh 2>/dev/null)" ]; } || parts+=(host)
if [ "${#parts[@]}" -eq 0 ]; then
  echo "The caches hold the whole runtime; nothing to build."
  exit 0
fi
echo "Not cached: ${parts[*]}"

tools=(openjdk@21)
if [ "${parts[0]}" = vm ]; then tools+=(autoconf cmake make openjdk@17 python@3.13); fi
brew install "${tools[@]}"
JAVA_HOME="$(brew --prefix openjdk@21)/libexec/openjdk.jdk/Contents/Home"
export JAVA_HOME
if [ "${parts[0]}" = vm ]; then
  PATH="$(brew --prefix python@3.13)/libexec/bin:$PATH"
  export PATH
fi
for part in "${parts[@]}"; do
  IOS_SDKS=iphoneos bash runtime/build-all.sh "$part"
done
