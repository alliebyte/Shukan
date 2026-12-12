#!/usr/bin/env python3
"""Replay the JDK's logged macOS compile commands with the iPhone SDK.

The JDK build, run with LOG=cmdlines, prints every compiler call as
    Executing: [/usr/bin/clang <args...>]
For the libraries named on the command line this reads those calls, swaps the
macOS target, SDK and version flags for iOS ones, redirects the object files
and archives each library. Compile errors are collected into one report so a
single run shows the whole porting to-do list.

Usage: replay_compile.py [--define LIB=NAME=VALUE]... [--exclude LIB=FILE.o]...
                         LOG OUT_DIR SDK_PATH TRIPLE JOBS LIB [LIB ...]
  LIB is a directory name under support/native/java.base, e.g. libjava
  --define  add -DNAME=VALUE when compiling LIB (used to rename symbols that would
            clash once all libraries live in one executable)
  --exclude leave FILE.o out of LIB (used when another library already provides it)
"""
import argparse
import concurrent.futures
import os
import re
import shlex
import subprocess
import sys

parser = argparse.ArgumentParser()
parser.add_argument("--define", action="append", default=[])
parser.add_argument("--exclude", action="append", default=[])
parser.add_argument("log")
parser.add_argument("out_dir")
parser.add_argument("sdk")
parser.add_argument("triple")
parser.add_argument("jobs", type=int)
parser.add_argument("libs", nargs="+")
args = parser.parse_args()
log, out_dir, sdk, triple, jobs, libs = args.log, args.out_dir, args.sdk, args.triple, args.jobs, args.libs

defines = {lib: [] for lib in libs}
for item in args.define:
    lib, _, definition = item.partition("=")
    defines[lib].append(f"-D{definition}")
excluded = {lib: set() for lib in libs}
for item in args.exclude:
    lib, _, name = item.partition("=")
    excluded[lib].add(name)

line_re = re.compile(r"^Executing: \[(.*)\]$")
jobs_by_lib = {lib: [] for lib in libs}

for raw in open(log, errors="replace"):
    m = line_re.match(raw.rstrip("\n"))
    if not m:
        continue
    argv = shlex.split(m.group(1))
    if "-c" not in argv or "-o" not in argv or not argv[0].endswith(("clang", "clang++")):
        continue
    target = argv[argv.index("-o") + 1]
    for lib in libs:
        if f"/support/native/java.base/{lib}/static/" in target and target.endswith(".o"):
            if os.path.basename(target) not in excluded[lib]:
                jobs_by_lib[lib].append((argv, target))

empty = [lib for lib, items in jobs_by_lib.items() if not items]
if empty:
    sys.exit(f"no compile commands for {', '.join(empty)} in {log}; "
             "run 25-host-static-libs.sh, which recompiles everything, and try again")


def rewrite(lib, argv, obj):
    skip_with_value = {"-MF", "-arch", "-isysroot", "-iframework", "-o"}
    skip_alone = {"-MMD"}
    skip_prefix = ("-mmacosx-version-min", "-DMAC_OS_X_VERSION_MIN_REQUIRED")
    out, i = [argv[0]], 1
    while i < len(argv):
        a = argv[i]
        if a in skip_with_value:
            i += 2
        elif a in skip_alone or a.startswith(skip_prefix):
            i += 1
        else:
            out.append(a)
            i += 1
    out += defines[lib]
    out += [
        "-target", triple,
        "-isysroot", sdk,
        "-iframework", f"{sdk}/System/Library/Frameworks",
        "-o", obj,
    ]
    return out


def compile_one(item):
    lib, argv, host_obj = item
    obj = os.path.join(out_dir, lib, os.path.basename(host_obj))
    os.makedirs(os.path.dirname(obj), exist_ok=True)
    proc = subprocess.run(rewrite(lib, argv, obj), capture_output=True, text=True)
    return lib, obj, proc


work = [(lib, argv, obj) for lib, items in jobs_by_lib.items() for argv, obj in items]
print(f"replaying {len(work)} compile commands for: {', '.join(libs)}")

objects = {lib: [] for lib in libs}
errors = []
with concurrent.futures.ThreadPoolExecutor(max_workers=jobs) as pool:
    for lib, obj, proc in pool.map(compile_one, work):
        if proc.returncode == 0:
            objects[lib].append(obj)
        else:
            errors.append((lib, obj, proc.stderr))

report = os.path.join(out_dir, "compile-errors.txt")
with open(report, "w") as f:
    for lib, obj, err in errors:
        f.write(f"== {lib}/{os.path.basename(obj)}\n{err}\n")

for lib in libs:
    if len(objects[lib]) == len(jobs_by_lib[lib]) and objects[lib]:
        archive = os.path.join(out_dir, lib, f"{lib}.a")
        if os.path.exists(archive):
            os.remove(archive)
        subprocess.run(["/usr/bin/ar", "-r", "-cs", archive, *sorted(objects[lib])],
                       check=True, capture_output=True)
        print(f"  {lib}: {len(objects[lib])} objects -> {archive}")
    else:
        print(f"  {lib}: {len(jobs_by_lib[lib]) - len(objects[lib])} of "
              f"{len(jobs_by_lib[lib])} files failed, no archive")

if errors:
    print(f"\n{len(errors)} files failed; errors in {report}")
    first = {}
    for lib, obj, err in errors:
        for line in err.splitlines():
            if "error:" in line:
                first.setdefault(os.path.basename(obj), line.strip())
                break
    for name, line in sorted(first.items()):
        print(f"  {name}: {line[line.find('error:'):][:150]}")
    sys.exit(1)
