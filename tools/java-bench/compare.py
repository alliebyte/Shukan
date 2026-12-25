#!/usr/bin/env python3
"""Runs one java-bench script with several set-ups in turn and prints medians side by side.

  python3 -I tools/java-bench/compare.py <script> <runs> <name>[:KEY=VALUE,...] <name>[:KEY=VALUE,...] ...

Each KEY=VALUE is an environment variable of run.sh (BENCH_RUNTIME, BENCH_SHARED, BENCH_NAME,
BENCH_JAVA_OPTIONS, ...). A value may hold spaces; use ';' between settings when one holds a comma.
The set-ups alternate (A B, B A, ...), so slow changes in the Mac's load reach all of them. BENCH_WRAP
is a command put before every run, for example one that keeps other work from running meanwhile.
"""
import os, pathlib, statistics, subprocess, sys

here = pathlib.Path(__file__).resolve().parent
script, runs = sys.argv[1], int(sys.argv[2])
setups = []
for text in sys.argv[3:]:
    name, _, settings = text.partition(":")
    pairs = [s for s in settings.split(";" if ";" in settings else ",") if s]
    setups.append((name, dict(s.split("=", 1) for s in pairs)))

results = {name: {} for name, _ in setups}
order = []
for run in range(runs):
    for name, settings in (setups if run % 2 == 0 else reversed(setups)):
        command = os.environ.get("BENCH_WRAP", "").split() + [str(here / "run.sh"), "run", script]
        done = subprocess.run(command, env={**os.environ, **settings}, capture_output=True, text=True)
        if done.returncode != 0:
            sys.exit(f"{name}: exit {done.returncode}\n{done.stdout[-2000:]}\n{done.stderr[-2000:]}")
        for line in done.stdout.splitlines():
            fields = line.split("\t")
            try:
                values = [float(f) for f in fields[2:]]
            except ValueError:
                continue
            if len(values) < 6:
                continue
            if fields[0] not in order:
                order.append(fields[0])
            results[name].setdefault(fields[0], []).append(values)

# Columns of bench.c after the label and the count.
columns = [("cpu_ms", 1), ("Minstr", 2), ("footprint", 3), ("peak", 4)]
print("median of", runs, "runs:", " | ".join(name for name, _ in setups))
print(f"{'':28}" + "".join(f"{title:>{11 * len(setups)}}" for title, _ in columns))
for label in order:
    row = f"{label[:27]:28}"
    for _, index in columns:
        for name, _ in setups:
            samples = [v[index] for v in results[name].get(label, [])]
            row += f"{statistics.median(samples):11.1f}" if samples else f"{'-':>11}"
    print(row)
