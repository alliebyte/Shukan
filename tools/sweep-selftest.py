#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Self-test and benchmark of the parallel sweep (tools/sweep-parallel.py). Offline: copies of the
contract tests' extension walk the contract tests' site on 127.0.0.1 (SweepFixtureServer.kt).
Run through host/sweep-tests.sh, which supplies the paths:

    sweep-selftest.py --java J --classpath CP --natives N --jar contract-test-extension.jar
    sweep-selftest.py ... --bench 1,2,8,16,24,32 [--bench-jars 64] [--latency 50]
"""
import argparse
import collections
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time

TOOLS = os.path.dirname(os.path.abspath(__file__))
COORDINATOR = os.path.join(TOOLS, "sweep-parallel.py")
FIRST_IMAGE_STEPS = {"extension.load", "popular", "mangaUpdate", "pages", "pageImage"}

failures = []


def expect(condition, what):
    print(("ok    " if condition else "FAIL  ") + what, flush=True)
    if not condition:
        failures.append(what)


class Server:
    """The fixture site, with `latency` ms added to every answer; logs every request."""

    def __init__(self, o, work, latency):
        self.log = os.path.join(work, f"requests-{latency}.log")
        self.process = subprocess.Popen(
            [o.java, "-cp", o.classpath, "shukan.host.real.SweepFixtureServerKt", str(latency), self.log],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.url = self.process.stdout.readline().strip()
        assert self.url.startswith("http://127.0.0.1:"), self.url

    def requests(self, since=0.0):
        with open(self.log) as f:
            return [int(line.split("\t")[0]) for line in f if line.strip() and int(line.split("\t")[0]) >= since * 1000]

    def close(self):
        self.process.stdin.close()
        self.process.wait(30)


def tsv(path):
    rows = []
    if os.path.exists(path):
        with open(path, encoding="utf-8", errors="replace") as f:
            for line in f:
                if line.strip():
                    rows.append(line.rstrip("\n").split("\t"))
    return rows


def by_jar(rows):
    """jar -> multiset of (source id, step, ok/FAIL): what a walk covered, without timings and details."""
    result = collections.defaultdict(collections.Counter)
    for r in rows:
        result[r[0]][(r[1], r[3], r[4])] += 1
    return result


def lines(path):
    if not os.path.exists(path):
        return []
    with open(path) as f:
        return [line.strip() for line in f if line.strip()]


def run_arguments(o, server, jars, out, workers, *extra, hosts=""):
    listing = out + ".list"
    with open(listing, "w") as f:
        for jar in jars:
            f.write(f"{jar}\t1\t{hosts}\n")
    return ["--java", o.java, "--classpath", o.classpath, "--natives", o.natives, "--list", listing,
            "--out", out, "--workers", str(workers), f"--java-opt=-Dshukan.contract.baseUrl={server.url}", *extra]


def coordinator(o, server, jars, out, workers, *extra, hosts="", timeout=600):
    command = [sys.executable, "-I", COORDINATOR, "run", *run_arguments(o, server, jars, out, workers, *extra, hosts=hosts)]
    started = time.time()
    done = subprocess.run(command, capture_output=True, text=True, timeout=timeout)
    if done.returncode not in (0, 3):
        print(done.stdout, done.stderr, sep="\n")
    return done.returncode, done.stdout + done.stderr, time.time() - started


def in_process(o, server, jars, out, workers, *extra, patch=None):
    """Runs the coordinator in this process, with [patch](module) applied first, to inject faults.
    Returns (exit status, the Run object)."""
    import signal
    sp = load_coordinator()
    runs = []
    original_report = sp.Run.report

    def report(self):
        runs.append(self)
        return original_report(self)
    sp.Run.report = report
    if patch:
        patch(sp)
    handlers = signal.getsignal(signal.SIGINT), signal.getsignal(signal.SIGTERM)
    try:
        status = sp.run(run_arguments(o, server, jars, out, workers, *extra))
    finally:
        signal.signal(signal.SIGINT, handlers[0])
        signal.signal(signal.SIGTERM, handlers[1])
    return status, runs[0]


def serial_reference(o, server, jar, work):
    """The serial runner's walk of one jar (RealRunner.kt, no pause): the coverage to match."""
    out = os.path.join(work, "serial.tsv")
    subprocess.run([o.java, f"-Dshukan.natives={o.natives}", f"-Dshukan.contract.baseUrl={server.url}",
                    "-cp", o.classpath, "shukan.host.real.RealRunnerKt", out, "0", jar],
                   check=True, capture_output=True, timeout=300)
    rows = tsv(out)
    expect(lines(out + ".done") == [os.path.basename(jar)], "serial runner writes its .done list")
    return by_jar(rows)[os.path.basename(jar)]


def copies(o, work, count, prefix="fx"):
    directory = os.path.join(work, f"jars-{prefix}")
    os.makedirs(directory, exist_ok=True)
    paths = []
    for n in range(1, count + 1):
        path = os.path.join(directory, f"{prefix}-{n:02d}.jar")
        shutil.copyfile(o.jar, path)
        paths.append(path)
    return paths


def worker_processes(work_directory):
    found = subprocess.run(["pgrep", "-f", work_directory], capture_output=True, text=True)
    return found.stdout.split()


def load_coordinator():
    spec = importlib.util.spec_from_file_location("sweep_parallel", COORDINATOR)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def test_select(work):
    """`select` and the skip rules (SWEEP_SKIP), on a synthetic index with the jars already present."""
    sp = load_coordinator()
    jars = os.path.join(work, "select-jars")
    os.makedirs(jars)

    def extension(name, warning, home, sources=1):
        open(os.path.join(jars, f"{name}.jar"), "w").close()
        return {"packageName": f"x.{name}", "contentWarning": warning,
                "resources": {"jarUrl": f"https://repo.invalid/jars/{name}.jar"},
                "sources": [{"homeUrl": home, "name": name}] * sources}

    index = os.path.join(work, "index.json")
    with open(index, "w") as f:
        json.dump({"extensionList": {"extensions": [
            extension("a", "SAFE", "https://www.site-a.invalid/x", 2), extension("b", "SAFE", "https://site-b.invalid"),
            extension("c", "SAFE", "https://site-c.invalid"), extension("d", "NSFW", "https://site-d.invalid"),
            extension("e", "SAFE", "http://127.0.0.1:4567")]}}, f)

    def pick(*skips):
        done = subprocess.run([sys.executable, "-I", COORDINATOR, "select", index, "all", "0", jars, *skips],
                              capture_output=True, text=True, check=True)
        return [line.split("\t") for line in done.stdout.splitlines()], done.stderr

    picked, _ = pick()
    expect([os.path.basename(p[0]) for p in picked] == ["a.jar", "b.jar", "c.jar"], "select: SAFE, non-local extensions only")
    expect(picked[0][1:] == ["2", "site-a.invalid"], f"select: source count and home host listed ({picked[0][1:]})")

    # An older result file (no .done): its last extension may be half done, so it is walked again.
    legacy = os.path.join(work, "legacy.tsv")
    with open(legacy, "w") as f:
        f.write("a.jar\t\t\textension.load\tok\t1\t1 sources\nb.jar\t\t\textension.load\tok\t1\t1 sources\n")
    picked, notes = pick(legacy)
    expect([os.path.basename(p[0]) for p in picked] == ["b.jar", "c.jar"], "SWEEP_SKIP, older file: last extension walked again")
    expect("b.jar" in notes, "SWEEP_SKIP, older file: says which extension it walks again")
    expect(sp.completed_jars(legacy) == {"a.jar"}, "completed_jars of an older file")

    # A file with a .done list: exactly the extensions listed are finished, even with rows of others.
    with open(legacy + ".done", "w") as f:
        f.write("b.jar\n")
    picked, _ = pick(legacy)
    expect([os.path.basename(p[0]) for p in picked] == ["a.jar", "c.jar"], "SWEEP_SKIP with .done: only listed extensions skipped")


def test_dispatch():
    """Extensions that share a site are not walked at the same time."""
    sp = load_coordinator()

    class FakeWorker:
        def __init__(self):
            self.state, self.job = "idle", None

        def send(self, sequence, item):
            self.state, self.job = "busy", (sequence, item, 0)

    run = sp.Run.__new__(sp.Run)
    run.workers = [FakeWorker() for _ in range(3)]
    run.sequence = 0
    a1, a2, b = sp.Item("/x/a1.jar", 1, {"a.invalid"}), sp.Item("/x/a2.jar", 1, {"a.invalid"}), sp.Item("/x/b.jar", 1, {"b.invalid"})
    run.queue = [a1, a2, b]
    run.dispatch()
    running = sorted(w.job[1].name for w in run.workers if w.job)
    expect(running == ["a1.jar", "b.jar"] and run.queue == [a2], f"dispatch: same-site extension waits ({running})")


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--java", required=True)
    p.add_argument("--classpath", required=True)
    p.add_argument("--natives", required=True)
    p.add_argument("--jar", required=True)
    p.add_argument("--bench", help="comma-separated worker counts; runs the benchmark instead of the tests")
    p.add_argument("--bench-jars", type=int, default=64)
    p.add_argument("--latency", type=int, default=50, help="ms added to each fixture answer in the benchmark")
    p.add_argument("--keep", action="store_true", help="keep the work directory")
    o = p.parse_args()
    work = tempfile.mkdtemp(prefix="shukan-sweep-selftest-")
    try:
        if o.bench:
            bench(o, work)
        else:
            tests(o, work)
    finally:
        if o.keep:
            print("work directory:", work)
        else:
            shutil.rmtree(work, ignore_errors=True)
    if not o.bench:
        print("sweep self-test passed" if not failures else f"{len(failures)} sweep self-test check(s) FAILED")
    sys.exit(1 if failures else 0)


def tests(o, work):
    test_select(work)
    test_dispatch()

    server = Server(o, work, 0)
    try:
        reference = serial_reference(o, server, o.jar, work)
        expect(("", "extension.load", "ok") in reference and any(k[1] == "pageImage" and k[2] == "ok" for k in reference),
               "serial reference reaches a page image")

        def same_coverage(rows, names, what):
            got = by_jar(rows)
            bad = [n for n in names if got.get(n) != reference]
            expect(not bad, f"{what}: every walk covers the same steps as the serial runner" + (f" (differs: {bad})" if bad else ""))

        # 1. Full steps, 4 workers: same coverage as the serial runner, nothing partial.
        jars = copies(o, work, 6)
        names = [os.path.basename(j) for j in jars]
        out = os.path.join(work, "full.tsv")
        code, text, _ = coordinator(o, server, jars, out, 4, "--gap-ms", "0")
        rows = tsv(out)
        expect(code == 0, "full: exit 0")
        expect(all(len(r) == 7 for r in rows), "full: every row has 7 columns")
        same_coverage(rows, names, "full")
        expect(sorted(lines(out + ".done")) == names, "full: .done lists every extension")
        expect(not os.path.exists(out + ".partial.tsv"), "full: no partial rows")
        expect("pending, never started (0)" in text, "full: report says nothing is pending")

        # 2. One host, 4 workers, 250 ms gap: requests to it start at least 250 ms apart across all workers.
        out = os.path.join(work, "paced.tsv")
        jars4 = copies(o, work, 4, "paced")
        since = time.time()
        code, _, seconds = coordinator(o, server, jars4, out, 4, "--gap-ms", "250")
        starts = sorted(server.requests(since))
        gaps = [b - a for a, b in zip(starts, starts[1:])]
        expect(code == 0 and len(starts) > 10, f"paced: finished ({len(starts)} requests to the one host)")
        expect(min(gaps) >= 250 - 60, f"paced: smallest gap between requests to the same host {min(gaps)} ms >= 190")
        same_coverage(tsv(out), [os.path.basename(j) for j in jars4], "paced")

        # 3. First image only.
        out = os.path.join(work, "first.tsv")
        code, _, _ = coordinator(o, server, jars[:2], out, 2, "--gap-ms", "0", "--steps", "first-image")
        rows = tsv(out)
        steps = {r[3] for r in rows}
        expect(code == 0 and steps <= FIRST_IMAGE_STEPS, f"first-image: only {sorted(FIRST_IMAGE_STEPS)} ({sorted(steps)})")
        expect(any(r[3] == "pageImage" and r[4] == "ok" for r in rows), "first-image: reaches a page image")

        # 4. A worker that dies in the middle of one extension: tried again once, then a FAIL row; others unaffected.
        out = os.path.join(work, "crash.tsv")
        jars_c = copies(o, work, 4, "crash")
        code, text, _ = coordinator(o, server, jars_c, out, 3, "--gap-ms", "0", "--java-opt=-Dshukan.sweep.testCrashJar=crash-02.jar")
        rows = tsv(out)
        crashed = [r for r in rows if r[0] == "crash-02.jar"]
        expect(code == 0, "crash: exit 0 (the dead worker is replaced)")
        expect(len(crashed) == 1 and crashed[0][3] == "worker" and crashed[0][4] == "FAIL",
               f"crash: one 'worker FAIL' row for the extension that kills its worker ({[r[3:5] for r in crashed]})")
        expect(len([r for r in tsv(out + ".partial.tsv") if r[0] == "crash-02.jar"]) == 2,
               "crash: the rows written before each death are kept in .partial.tsv")
        same_coverage(rows, ["crash-01.jar", "crash-03.jar", "crash-04.jar"], "crash")
        expect("worker died on every try (1): crash-02.jar" in text, "crash: report names it")

        # 5. A call that cannot be stopped in the first source: the other sources are never visited, so
        #    the walk is not finished, in the serial runner and in the parallel one.
        jars_h = copies(o, work, 3, "hang")
        names_h = [os.path.basename(j) for j in jars_h]
        out = os.path.join(work, "hang-serial.tsv")
        subprocess.run([o.java, f"-Dshukan.natives={o.natives}", f"-Dshukan.contract.baseUrl={server.url}",
                        "-Dshukan.sweep.testHangJar=hang-02.jar", "-cp", o.classpath, "shukan.host.real.RealRunnerKt",
                        out, "0", *jars_h], check=True, capture_output=True, timeout=300)
        hung_rows = [r for r in tsv(out) if r[0] == "hang-02.jar"]
        expect(len({r[1] for r in hung_rows if r[1]}) == 1 and any(r[4] == "FAIL" and r[6].startswith("hung") for r in hung_rows),
               f"hang, serial: one source walked, then a hung row ({[r[3:5] for r in hung_rows]})")
        expect(lines(out + ".done") == ["hang-01.jar", "hang-03.jar"], "hang, serial: the cut-short walk is not in .done")

        out = os.path.join(work, "hang.tsv")
        code, text, _ = coordinator(o, server, jars_h, out, 3, "--gap-ms", "0", "--java-opt=-Dshukan.sweep.testHangJar=hang-02.jar")
        partial = [r for r in tsv(out + ".partial.tsv") if r[0] == "hang-02.jar"]
        expect(code == 3, f"hang: exit 3, work left ({code})")
        expect("hang-02.jar" not in by_jar(tsv(out)) and "hang-02.jar" not in lines(out + ".done"),
               "hang: the cut-short walk is neither merged nor in .done")
        expect(len(partial) == 4 and len({r[1] for r in partial if r[1]}) == 1,
               f"hang: two tries, each stopping after the first source, kept in .partial.tsv ({len(partial)} rows)")
        expect("a call could not be stopped on every try (1; unfinished, rows in .partial.tsv): hang-02.jar" in text,
               "hang: report names it")
        same_coverage(tsv(out), ["hang-01.jar", "hang-03.jar"], "hang")
        code, _, _ = coordinator(o, server, jars_h, out, 3, "--gap-ms", "0", "--resume")
        expect(code == 0 and sorted(lines(out + ".done")) == names_h, "hang: resume finishes it once the call answers")
        same_coverage(tsv(out), names_h, "hang, resumed")

        # 6. A worker that died while idle: the job sent to it fails with a broken pipe, goes back to the
        #    queue without counting as a try (--retries 0), and is walked by the new worker.
        jars_p = copies(o, work, 3, "pipe")
        out = os.path.join(work, "pipe.tsv")

        def kill_before_first_send(sp):
            original, killed = sp.Worker.send, []

            def send(self, sequence, item):
                if not killed:
                    killed.append(item.name)
                    self.process.kill()
                    self.process.wait()
                return original(self, sequence, item)
            sp.Worker.send = send
        status, run = in_process(o, server, jars_p, out, 2, "--gap-ms", "0", "--retries", "0", patch=kill_before_first_send)
        expect(status == 0 and not run.crashed, f"broken pipe: exit 0, nothing recorded as a crash ({status}, {run.crashed})")
        same_coverage(tsv(out), [os.path.basename(j) for j in jars_p], "broken pipe")

        # 7. An error in the coordinator in the middle of a run (here: a new worker fails to start):
        #    every worker started is stopped, finished work is kept, the rest reported.
        jars_e = copies(o, work, 4, "error")
        out = os.path.join(work, "error.tsv")

        def third_start_fails(sp):
            original, starts = sp.Worker.start, []

            def start(self):
                starts.append(self.number)
                if len(starts) > 2:
                    raise OSError("injected: cannot start a worker")
                original(self)
            sp.Worker.start = start
        status, run = in_process(o, server, jars_e, out, 2, "--gap-ms", "0",
                                 "--java-opt=-Dshukan.sweep.testCrashJar=error-02.jar", patch=third_start_fails)
        report = open(out + ".report.txt").read()
        expect(status == 1, f"error: exit 1 ({status})")
        expect("coordinator error: OSError('injected: cannot start a worker')" in report, "error: report says what went wrong")
        expect(all(p.poll() is not None for p in run.processes) and not worker_processes(out + ".work"),
               f"error: all {len(run.processes)} worker processes ended")
        expect(set(lines(out + ".done")) == set(by_jar(tsv(out))), "error: the merged file still holds exactly the finished extensions")
        left = len(run.queue) + len(run.incomplete) + run.finished_here
        expect(left == 4, f"error: every extension is finished, incomplete or pending in the report ({left} of 4)")
    finally:
        server.close()

    # 8. A hard time budget on a slow site: stops the workers, keeps only finished extensions, reports the rest.
    slow = Server(o, work, 400)
    try:
        reference_slow = reference
        jars_b = copies(o, work, 6, "budget")
        names_b = [os.path.basename(j) for j in jars_b]
        # The budget includes starting the workers. On a busy machine they may not be walking when it ends;
        # then try once more with more time and a slower site.
        budget = 8
        out = os.path.join(work, "budget.tsv")
        code, text, seconds = coordinator(o, slow, jars_b, out, 2, "--gap-ms", "0", "--budget", str(budget))
        if not tsv(out) and not tsv(out + ".partial.tsv"):
            print("note: no worker was walking within 8 s; trying with 40 s", flush=True)
            slow.close()
            slow = Server(o, work, 2000)
            budget = 40
            out = os.path.join(work, "budget-more.tsv")
            code, text, seconds = coordinator(o, slow, jars_b, out, 2, "--gap-ms", "0", "--budget", str(budget))
        rows = tsv(out)
        finished = lines(out + ".done")
        report = open(out + ".report.txt").read()
        expect(code == 3, f"budget: exit 3 when work is left ({code})")
        expect(seconds < budget + 25, f"budget: stopped in {seconds:.0f} s (budget {budget} s, grace for stopping workers)")
        expect(not worker_processes(out + ".work"), "budget: no worker process left running")
        expect(set(by_jar(rows)) == set(finished), "budget: the merged file holds exactly the finished extensions")
        expect(all(by_jar(rows)[n] == reference_slow for n in finished), "budget: every finished extension is complete")
        expect("incomplete, stopped half way (" in report and "incomplete, stopped half way (0" not in report,
               "budget: walks in progress reported as incomplete")
        expect(f"time budget of {budget}.0 s used up" in report, "budget: report says why it stopped")
        expect(len(tsv(out + ".partial.tsv")) > 0, "budget: rows of stopped walks kept in .partial.tsv")

        # 9. Resume the same file: the rest is walked, each extension once.
        code, text, _ = coordinator(o, slow, jars_b, out, 3, "--gap-ms", "0", "--resume")
        rows = tsv(out)
        expect(code == 0, "resume: exit 0")
        expect(sorted(lines(out + ".done")) == names_b, "resume: .done lists every extension once")
        expect(all(by_jar(rows)[n] == reference_slow for n in names_b) and len(by_jar(rows)) == 6,
               "resume: every extension complete and present once")
        expect(f"resume: {len(finished)} extension(s) already finished" in text, "resume: skipped what was finished")

        # 10. Workers that do not end when asked (shutdown never finishes): they are all asked at once and
        #     killed together after --stop-grace, so the budget is overshot by the grace once, not per worker.
        jars_s = copies(o, work, 8, "stuck")
        out = os.path.join(work, "stuck.tsv")
        code, text, seconds = coordinator(o, slow, jars_s, out, 4, "--gap-ms", "0", "--budget", "4", "--stop-grace", "3",
                                          "--java-opt=-Dshukan.sweep.testBlockShutdown=1")
        expect(code == 3, f"stuck workers: exit 3 ({code})")
        expect(seconds < 4 + 3 + 4, f"stuck workers: stopped in {seconds:.1f} s (budget 4 + grace 3; one at a time would take over 16)")
        expect(not worker_processes(out + ".work"), "stuck workers: all killed")
        expect(set(lines(out + ".done")) == set(by_jar(tsv(out))), "stuck workers: merged file holds exactly the finished extensions")
    finally:
        slow.close()


def bench(o, work):
    """Wall time of the same work with different worker counts. All requests go to one local host, so
    pacing is off (--gap-ms 0): this measures how far the Mac scales VMs, not a site's limits."""
    import platform
    counts = [int(c) for c in o.bench.split(",")]
    server = Server(o, work, o.latency)
    jars = copies(o, work, o.bench_jars, "bench")
    cpu = subprocess.run(["sysctl", "-n", "machdep.cpu.brand_string", "hw.ncpu", "hw.memsize"], capture_output=True, text=True).stdout.split("\n")
    print(f"benchmark: {o.bench_jars} copies of the test extension, full steps, {o.latency} ms per answer, "
          f"{cpu[0]}, {cpu[1]} cores, {int(cpu[2]) // 2**30} GB, {platform.mac_ver()[0]}", flush=True)
    base = None
    try:
        for n in counts:
            out = os.path.join(work, f"bench-{n}.tsv")
            code, _, seconds = coordinator(o, server, jars, out, n, "--gap-ms", "0", timeout=3600)
            done = len(lines(out + ".done"))
            base = base or seconds
            print(f"  workers {n:>2}: {seconds:7.1f} s, {done}/{len(jars)} done, exit {code}, "
                  f"{done / seconds * 60:6.1f} extensions/min, speed-up {base / seconds:4.1f}x", flush=True)
            if code != 0:
                failures.append(f"bench with {n} workers")
    finally:
        server.close()


if __name__ == "__main__":
    main()
