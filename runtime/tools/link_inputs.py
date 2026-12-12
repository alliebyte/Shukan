#!/usr/bin/env python3
"""List what CMake linked into each VM component library.

Every component is a CMake target whose link command is written to
<dir>/CMakeFiles/<target>.dir/link.txt. This reads those commands and prints the object
files and static archives they use (one path per line, first occurrence only, in order),
so the same inputs can be linked into the app executable instead of into dylibs.

Usage: link_inputs.py RUNTIME_BUILD_DIR TARGET [TARGET ...]
Prints inputs to stdout; prints "# framework X" / "# library X" lines for the system
frameworks and libraries the components asked for.
"""
import glob
import os
import shlex
import sys

root, *targets = sys.argv[1:]
seen = set()
system = []

for target in targets:
    matches = glob.glob(os.path.join(root, "**", "CMakeFiles", f"{target}.dir", "link.txt"),
                        recursive=True)
    if len(matches) != 1:
        sys.exit(f"link_inputs: expected one link.txt for target {target}, found {len(matches)}")
    link_txt = matches[0]
    # The command runs from the directory that holds CMakeFiles/.
    work_dir = os.path.dirname(os.path.dirname(os.path.dirname(link_txt)))
    argv = shlex.split(open(link_txt).read())
    i = 0
    while i < len(argv):
        arg = argv[i]
        if arg == "-framework":
            system.append(("framework", argv[i + 1]))
            i += 2
            continue
        if arg.startswith("-l") and len(arg) > 2:
            system.append(("library", arg[2:]))
        elif arg.endswith((".o", ".a")) and not arg.startswith("-"):
            path = os.path.normpath(os.path.join(work_dir, arg))
            # Every component carries its own copy of the same copyright string object;
            # one is enough in a single executable.
            if os.path.basename(path) == "copyright.c.o":
                if "copyright.c.o" in seen:
                    i += 1
                    continue
                seen.add("copyright.c.o")
            if path not in seen:
                seen.add(path)
                print(path)
        i += 1

for kind, name in dict.fromkeys(system):
    print(f"# {kind} {name}")
