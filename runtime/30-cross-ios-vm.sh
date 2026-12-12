#!/usr/bin/env bash
# Compile the OpenJ9 VM (OMR plus the OpenJ9 runtime, interpreter only) with an iOS SDK,
# by pointing OpenJ9's own CMake build at a different compiler and SDK.
#
# IOS_SDK=iphoneos (the default, devices) or iphonesimulator selects the SDK; the output
# goes to build/ios-vm-<sdk>/ (see env.sh).
#
# It reuses the host build (20-build-host.sh) for three things:
#   - the CMake options the host build chose, replayed as an initial cache
#   - the code generators (hookgen, tracegen, ...) that run during compilation
#   - the version files that the JDK make step writes before CMake runs
#
# The build runs with `make -k`, so one failing file does not hide the others. The
# per-file error list in build/logs/ios-vm-failures.txt is the porting to-do list
# (ios-vm-failures-iphonesimulator.txt for the Simulator).
. "$(dirname "$0")/env.sh"
apply_all_patches

SDK_PATH="$(xcrun --sdk "$IOS_SDK" --show-sdk-path)"
TRIPLE="$IOS_TRIPLE"

OUT="$BUILD_DIR/ios-vm-$IOS_SDK"
REPORT="$LOG_DIR/ios-vm-failures$IOS_LOG_SUFFIX.txt"
[ -f "$HOST_VM/CMakeCache.txt" ] || { echo "run 20-build-host.sh first" >&2; exit 1; }
mkdir -p "$OUT"

# 1. Toolchain. CMAKE_SYSTEM_NAME stays Darwin so OMR keeps choosing its macOS
#    platform code; the iOS SDK and target triple make the compiler produce
#    iOS (or iOS Simulator) objects. try_compile builds a static library because an iOS executable
#    cannot be linked and run here.
cat > "$OUT/ios-toolchain.cmake" <<EOF
set(CMAKE_SYSTEM_NAME Darwin)
set(CMAKE_SYSTEM_PROCESSOR arm64)
set(CMAKE_OSX_SYSROOT "$SDK_PATH")
set(CMAKE_OSX_ARCHITECTURES arm64)
set(CMAKE_OSX_DEPLOYMENT_TARGET "")
set(CMAKE_C_COMPILER "$(xcrun --find clang)")
set(CMAKE_CXX_COMPILER "$(xcrun --find clang++)")
set(CMAKE_C_FLAGS_INIT "-target $TRIPLE")
set(CMAKE_CXX_FLAGS_INIT "-target $TRIPLE")
set(CMAKE_ASM_FLAGS_INIT "-target $TRIPLE")
set(CMAKE_TRY_COMPILE_TARGET_TYPE STATIC_LIBRARY)
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
EOF

# 2. Replay every project option (J9VM_*, OMR_*, ...) from the host build's cache,
#    except CMake's own settings and the tool-import path, which we set below.
relocate_host_file "$HOST_VM/CMakeCache.txt" "$OUT/host-cache.txt"
python3 -I - "$OUT/host-cache.txt" "$OUT/host-options.cmake" <<'EOF'
import re, sys
src, dst = sys.argv[1], sys.argv[2]
entry = re.compile(r"^([A-Za-z0-9_]+):(BOOL|STRING|PATH|FILEPATH|UNINITIALIZED)=(.*)$")
own_settings = re.compile(r"^(CMAKE_|FETCHCONTENT_)")
skip = {"OMR_TOOLS", "OMR_TOOLS_IMPORTFILE"}
lines = []
for raw in open(src):
    m = entry.match(raw.rstrip("\n"))
    if not m or own_settings.match(m.group(1)) or m.group(1) in skip:
        continue
    name, kind, value = m.groups()
    kind = "STRING" if kind == "UNINITIALIZED" else kind
    value = value.replace("\\", "\\\\").replace('"', '\\"')
    lines.append(f'set({name} "{value}" CACHE {kind} "")')
open(dst, "w").write("\n".join(lines) + "\n")
print(f"replayed {len(lines)} options from the host build")
EOF

# 3. The generators were built for the Mac. OMR imports them inside its own
#    subdirectory, where OpenJ9's directories cannot see them, so import them once
#    at the top level.
TOOLS_IMPORT="$OUT/host-import-tools.cmake"
relocate_host_file "$HOST_VM/runtime/omr/tools/ImportTools.cmake" "$TOOLS_IMPORT"
cat > "$OUT/import-host-tools.cmake" <<EOF
include("$TOOLS_IMPORT")
include("$RUNTIME_DIR/cmake/ios-builtin-components.cmake")
EOF

# constgen is compiled for the target but must run during the build. An iOS
# binary cannot run on the Mac, so run its Mac-built twin from the host build.
cat > "$OUT/host-exec" <<EOF
#!/usr/bin/env bash
exec "$HOST_VM/runtime/\$(basename "\$1")" "\${@:2}"
EOF
chmod +x "$OUT/host-exec"

cmake -S "$JDK_SRC/openj9" -B "$OUT" \
  -C "$OUT/host-options.cmake" \
  -DCMAKE_TOOLCHAIN_FILE="$OUT/ios-toolchain.cmake" \
  -DCMAKE_PROJECT_INCLUDE="$OUT/import-host-tools.cmake" \
  -DOMR_TOOLS_IMPORTFILE="$TOOLS_IMPORT" \
  -DOMR_EXE_LAUNCHER="$OUT/host-exec" \
  -DCMAKE_BUILD_TYPE=Release \
  2>&1 | tee "$LOG_DIR/ios-vm-configure$IOS_LOG_SUFFIX.log"

# Files the JDK make step generates before it runs CMake.
for f in runtime/include/openj9_version_info.h runtime/compiler/jit.version runtime/omr/OMR_VERSION_STRING; do
  if [ -f "$HOST_VM/$f" ]; then
    mkdir -p "$(dirname "$OUT/$f")"
    cp "$HOST_VM/$f" "$OUT/$f"
  fi
done

# 4. Build everything; keep going past failures to collect the whole list.
set +e
"$GMAKE" -C "$OUT" -k -j"$JOBS" 2>&1 | tee "$LOG_DIR/ios-vm-build$IOS_LOG_SUFFIX.log"
set -e

# 5. Which files failed, and why.
grep -E "^/.+:[0-9]+:[0-9]+: (fatal )?error:" "$LOG_DIR/ios-vm-build$IOS_LOG_SUFFIX.log" \
  | sed -E "s|$JDK_SRC/||" | sort -u > "$REPORT" || true
echo "== compile errors: $(wc -l < "$REPORT" | tr -d ' ') lines in $(cut -d: -f1 "$REPORT" | sort -u | wc -l | tr -d ' ') files (see $REPORT)"
cut -d: -f1 "$REPORT" | sort | uniq -c | sort -rn | head -40
echo "== libraries built:"
find "$OUT" \( -name "*.a" -o -name "*.dylib" \) -newer "$OUT/ios-toolchain.cmake" | sed "s|$OUT/||" | sort | head -80
