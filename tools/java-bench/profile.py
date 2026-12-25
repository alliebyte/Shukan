#!/usr/bin/env python3
"""Sums up the stacks that BENCH_PROFILE wrote: python3 -I profile.py <file> [step] [lines] [text]

`step` limits it to one label of the script ("" for all); `text` to stacks with a method that contains it.
"""
import collections, sys

path = sys.argv[1]
step = sys.argv[2] if len(sys.argv) > 2 else ""
lines = int(sys.argv[3]) if len(sys.argv) > 3 else 30
text = sys.argv[4] if len(sys.argv) > 4 else ""

# Threads that only wait in native code look as if they ran.
waiting = ("socketRead0", "socketAccept", ".poll", ".kevent", "KQueue", "waitForSignal", ".park", "Object.wait",
           "Socket.accept", "Net.accept", "BridgeWorker", "Native.call0")
own, inclusive, steps, total = (collections.Counter() for _ in range(4))
for line in open(path):
    label, *frames = line.rstrip("\n").split(";")
    if not frames or any(w in frames[-1] for w in waiting):
        continue
    steps[label] += 1
    if (step and label != step) or (text and text not in line):
        continue
    total["all"] += 1
    own[frames[-1]] += 1
    for frame in set(frames):
        inclusive[frame] += 1
print("samples per step:", dict(steps))
count = max(total["all"], 1)
for title, table in (("self", own), ("inclusive", inclusive)):
    print(f"-- {title}, % of {count}")
    for name, samples in table.most_common(lines if title == "self" else lines * 2):
        print(f"{100 * samples / count:6.1f}  {name}")
