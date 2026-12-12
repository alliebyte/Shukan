#!/usr/bin/env bash
# Checks that an app executable still exports the names the Java VM looks up inside itself.
#
# The VM is linked into the app and finds its parts at run time by name (dlsym on the
# executable). If those names are stripped away, the app starts and then exits at once. This
# happened to the first TestFlight build: archiving strips symbols unless STRIP_STYLE is
# "non-global". Run this on the executable of any archive or IPA before uploading it:
#
#   tools/check-exported-symbols.sh path/to/Shukan.app/Shukan
set -euo pipefail

EXE="${1:?usage: check-exported-symbols.sh path/to/Shukan.app/Shukan}"
REQUIRED=(
  J9_CreateJavaVM J9_GetCreatedJavaVMs JNI_CreateJavaVM
  omrthread_global omrthread_attach_ex j9port_init_library j9port_getSize
  j9gc29_J9VMDllMain jclse29_J9VMDllMain j9vrb29_J9VMDllMain j9dmp29_J9VMDllMain
  j9trc29_J9VMDllMain j9jnichk29_J9VMDllMain j9vmchk29_J9VMDllMain j9gcchk29_J9VMDllMain
  j9jvmti29_J9VMDllMain j9shr29_J9VMDllMain
  JNI_OnLoad_java JNI_OnLoad_net JNI_OnLoad_nio JNI_OnLoad_zip JNI_OnLoad_verify
)

EXPORTED="$(nm -gU "$EXE")"
MISSING=0
for symbol in "${REQUIRED[@]}"; do
  if ! grep -q " _${symbol}\$" <<<"$EXPORTED"; then
    echo "MISSING  $symbol" >&2
    MISSING=$((MISSING + 1))
  fi
done
COUNT="$(wc -l <<<"$EXPORTED" | tr -d ' ')"
if [ "$MISSING" -ne 0 ]; then
  echo "$MISSING of ${#REQUIRED[@]} required symbols are not exported ($COUNT exported in all)." >&2
  echo "Set STRIP_STYLE = non-global in the app target and build again." >&2
  exit 1
fi
echo "ok: all ${#REQUIRED[@]} required symbols are exported ($COUNT exported in all)"
