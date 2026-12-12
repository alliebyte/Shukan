#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""The compatibility sweep's helpers (tools/sweep.sh). Standard library only.

    sweep-parallel.py select <index.json> <sample|all> <count> <jarDir> [<done.tsv>...]
        Picks the work-safe extensions to walk, downloads missing jars and prints one line per jar:
        <path> TAB <number of sources> TAB <home hosts, comma-separated>. Extensions already walked
        in one of the given result files are left out (see completed_jars).

    sweep-parallel.py run --java J --classpath CP --natives N --list L --out O.tsv [options]
        Walks the listed jars with up to --workers long-lived worker processes
        (host/src/test/kotlin/shukan/host/real/SweepWorker.kt), one extension per worker at a time.
        Biggest extensions (most sources) go first; an extension whose site is already being walked
        by another worker waits, so two workers rarely share a host. Requests to the same host start
        at least --gap-ms apart across all workers (SweepPacingInterceptor), and nothing waits
        between steps otherwise.

        O.tsv gets the rows of each finished extension in one piece, in the TSV format of
        RealRunner.kt; O.tsv.done lists the finished jars. A walk that was stopped (time budget,
        Ctrl-C, an error), whose worker died, or that skipped sources after a call could not be
        stopped leaves its rows in O.tsv.partial.tsv instead, so O.tsv never holds half an extension.
        A dead worker or a hung call gets the extension one more try on a new worker (--retries). O.tsv.report.txt says what was finished, failed, stopped and never
        started. Exit status: 0 when everything was walked, 3 when work is left (see the report),
        1 on a setup error.
"""
import argparse
import os
import queue
import random
import signal
import subprocess
import sys
import threading
import time
import traceback
import urllib.parse

COLUMNS = 7


# ---------------------------------------------------------------- results already in hand

def completed_jars(path):
    """The jar names whose walk finished in an earlier result file.

    A file written by this version has <file>.done next to it, listing exactly those. An older file
    has no such list; there the last extension in it may have been stopped half way, so it does not
    count as finished and is walked again."""
    done_list = path + ".done"
    if os.path.exists(done_list):
        with open(done_list, errors="replace") as f:
            return {line.strip() for line in f if line.strip()}
    names = []
    with open(path, errors="replace") as f:
        for line in f:
            name = line.split("\t")[0].strip()
            if name and (not names or names[-1] != name):
                names.append(name)
    if names:
        print(f"note: {path} has no .done list; walking its last extension ({names[-1]}) again "
              f"in case it was stopped half way", file=sys.stderr)
        names = names[:-1]
    return set(names)


def select(argv):
    index, mode, count, jars, *skips = argv
    import json
    import urllib.request
    done = set()
    for skip in skips:
        done |= completed_jars(skip)
    with open(index) as f:
        ex = json.load(f)["extensionList"]["extensions"]
    safe = [e for e in ex if e["contentWarning"].endswith("SAFE")
            and not any("127.0.0.1" in s["homeUrl"] or "localhost" in s["homeUrl"] for s in e["sources"])]
    safe.sort(key=lambda e: e["packageName"])
    if mode == "sample":
        random.Random(42).shuffle(safe)
        safe = safe[:int(count)]
    for e in safe:
        url = e["resources"]["jarUrl"]
        if os.path.basename(url) in done:
            continue
        path = os.path.join(jars, os.path.basename(url))
        if not os.path.exists(path):
            try:
                urllib.request.urlretrieve(url, path)
            except Exception as error:
                print(f"skipped {url}: {error}", file=sys.stderr)
                continue
        hosts = sorted({host_of(s.get("homeUrl", "")) for s in e["sources"]} - {""})
        print(f"{path}\t{len(e['sources'])}\t{','.join(hosts)}")


def host_of(url):
    host = (urllib.parse.urlsplit(url).hostname or "").lower()
    return host[4:] if host.startswith("www.") else host


# ---------------------------------------------------------------- the parallel run

class Item:
    def __init__(self, path, weight, hosts):
        self.path = path
        self.name = os.path.basename(path)
        self.weight = weight
        self.hosts = hosts
        self.attempts = 0
        try:
            self.size = os.path.getsize(path)
        except OSError:
            self.size = 0


def read_list(path):
    items = []
    with open(path) as f:
        for line in f:
            line = line.rstrip("\n")
            if not line.strip():
                continue
            parts = line.split("\t")
            weight = int(parts[1]) if len(parts) > 1 and parts[1].isdigit() else 1
            hosts = set(h for h in parts[2].split(",") if h) if len(parts) > 2 else set()
            items.append(Item(parts[0], weight, hosts))
    return items


def rows_of(path):
    """The result lines in a worker's file, as bytes, each ending in a newline (a half-written last line is dropped)."""
    try:
        with open(path, "rb") as f:
            data = f.read()
    except FileNotFoundError:
        return []
    lines = data.split(b"\n")
    return [line + b"\n" for line in lines[:-1] if line.strip()]


def clock(seconds):
    seconds = int(seconds)
    return f"{seconds // 3600}:{seconds // 60 % 60:02d}:{seconds % 60:02d}"


class Worker:
    """One slot of the pool. Its process is replaced when it dies or after a call that could not be stopped."""

    def __init__(self, run, number):
        self.run = run
        self.number = number
        self.directory = os.path.join(run.work, f"w{number:02d}")
        os.makedirs(self.directory, exist_ok=True)
        self.generation = 0
        self.process = None
        self.state = "dead"
        self.job = None  # (sequence, item, started)
        self.undelivered = False  # the job could not be sent: the process was already gone

    def start(self):
        self.generation += 1
        self.state = "dead"
        self.job = None
        self.undelivered = False
        with open(os.path.join(self.run.work, f"w{self.number:02d}.log"), "ab") as log:
            log.write(f"--- worker start {time.strftime('%Y-%m-%d %H:%M:%S')}\n".encode())
            log.flush()
            process = subprocess.Popen(
                self.run.command + [self.directory],
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=log,
                start_new_session=True,  # Ctrl-C reaches the coordinator only, which stops the workers in order
            )
        self.process = process
        self.run.processes.append(process)  # every process ever started, so none is left behind
        self.state = "starting"
        generation, events = self.generation, self.run.events

        def read():
            try:
                for raw in process.stdout:
                    events.put((self, generation, raw.decode("utf-8", "replace").rstrip("\n")))
            finally:
                events.put((self, generation, None))

        threading.Thread(target=read, daemon=True).start()

    def send(self, sequence, item):
        self.job = (sequence, item, time.monotonic())
        self.state = "busy"
        try:
            self.process.stdin.write(f"WALK\t{sequence}\t{item.path}\n".encode())
            self.process.stdin.flush()
        except (OSError, ValueError):
            # The process is gone; its end of output is on the way and ended() puts the job back.
            self.undelivered = True

    def retire(self):
        """Asks the process to end without waiting for it: end of input, and SIGTERM if it is working."""
        process = self.process
        if process is None:
            return
        self.generation += 1  # events from this process are stale from now on
        try:
            process.stdin.close()
        except (OSError, ValueError):
            pass
        if self.state in ("busy", "starting"):
            try:
                process.terminate()
            except OSError:
                pass
        self.state = "dead"


def reap(processes, grace):
    """Waits for all [processes] together for at most [grace] seconds, then kills the rest."""
    deadline = time.monotonic() + grace
    for process in processes:
        try:
            process.wait(max(0.0, deadline - time.monotonic()))
        except subprocess.TimeoutExpired:
            pass
    for process in processes:
        if process.poll() is None:
            try:
                process.kill()
            except OSError:
                pass
    for process in processes:
        try:
            process.wait(10)
        except subprocess.TimeoutExpired:
            pass


class Run:
    def __init__(self, options):
        self.o = options
        self.out = options.out
        self.work = self.out + ".work"
        os.makedirs(self.work, exist_ok=True)
        self.events = queue.Queue()
        pacing = os.path.join(self.work, "pacing")
        command = [options.java] + list(options.java_opt) + [
            f"-Dshukan.natives={options.natives}",
            f"-Dshukan.sweep.steps={options.steps}",
        ]
        if options.gap_ms > 0:
            if os.path.isdir(pacing):
                for name in os.listdir(pacing):
                    os.remove(os.path.join(pacing, name))
            command += [f"-Dshukan.sweep.pacingDir={pacing}", f"-Dshukan.sweep.hostGapMs={options.gap_ms}"]
        if options.max_sources:
            command += [f"-Dshukan.sweep.maxSources={options.max_sources}"]
        command += ["-cp", options.classpath, "shukan.host.real.SweepWorkerKt"]
        self.command = command

        self.workers = []
        self.processes = []    # every worker process started, live or not
        self.queue = []
        self.total = 0
        self.started = time.monotonic()
        self.done_names = set()
        self.finished_here = 0
        self.crashed = []      # (name, detail): extensions whose worker died on every try
        self.hung = []         # extensions with a call that could not be stopped on every try
        self.incomplete = []   # names stopped half way by the end of the run
        self.failed_steps = 0
        self.stopping = None   # why the run is stopping early
        self.sequence = 0
        self.shut_down = False
        self.prepare_output()

    # -- output files

    def prepare_output(self):
        done_path = self.out + ".done"
        if self.o.resume and os.path.exists(self.out):
            self.done_names = completed_jars(self.out)
            # Keep only finished extensions in the merged file; anything else is partial.
            kept, dropped = [], []
            for line in rows_of(self.out):
                (kept if line.split(b"\t")[0].decode("utf-8", "replace") in self.done_names else dropped).append(line)
            with open(self.out, "wb") as f:
                f.writelines(kept)
            if dropped:
                with open(self.out + ".partial.tsv", "ab") as f:
                    f.writelines(dropped)
                print(f"resume: moved {len(dropped)} row(s) of unfinished extensions to {self.out}.partial.tsv")
            with open(done_path, "w") as f:
                f.writelines(name + "\n" for name in sorted(self.done_names))
            print(f"resume: {len(self.done_names)} extension(s) already finished in {self.out}")
        else:
            if os.path.exists(self.out) and os.path.getsize(self.out) > 0:
                sys.exit(f"{self.out} exists; pass --resume to continue it")
            open(self.out, "wb").close()
            open(done_path, "w").close()

    def finish(self, item, worker_rows, synthetic=None):
        """Appends one finished extension's rows to the merged file, then records it as finished."""
        rows = list(worker_rows)
        if synthetic:
            rows.append(synthetic.encode() + b"\n")
        for row in rows:
            if row.count(b"\t") != COLUMNS - 1:
                print(f"warning: {item.name}: a row without {COLUMNS} columns: {row[:120]!r}", file=sys.stderr)
            if row.split(b"\t")[4:5] == [b"FAIL"]:
                self.failed_steps += 1
        with open(self.out, "ab") as f:
            f.writelines(rows)
            f.flush()
            os.fsync(f.fileno())
        with open(self.out + ".done", "a") as f:
            f.write(item.name + "\n")
        self.done_names.add(item.name)
        self.finished_here += 1
        return len(rows)

    def keep_partial(self, rows):
        if rows:
            with open(self.out + ".partial.tsv", "ab") as f:
                f.writelines(rows)

    def take_rows(self, worker, sequence):
        """The rows a worker wrote for one walk, removing its file."""
        path = os.path.join(worker.directory, f"{sequence}.tsv")
        rows = rows_of(path)
        if os.path.exists(path):
            os.remove(path)
        return rows

    # -- the loop

    def main(self):
        error = None
        try:
            self.loop()
        except Exception as e:  # report what was done and stop every worker, whatever went wrong
            error = e
            self.stopping = f"coordinator error: {e!r}"
            traceback.print_exc()
        finally:
            self.shutdown()
        status = self.report()
        return 1 if error else status

    def loop(self):
        o = self.o
        items = [i for i in read_list(o.list) if i.name not in self.done_names]
        # Most sources first (they take longest), then the biggest jar.
        items.sort(key=lambda i: (-i.weight, -i.size, i.name))
        self.total = len(items)
        self.queue = items
        self.workers = [Worker(self, n + 1) for n in range(max(1, min(o.workers, len(items) or 1)))]
        self.started = time.monotonic()
        deadline = self.started + o.budget if o.budget > 0 else None
        next_checkpoint = self.started + o.progress if o.progress > 0 else None
        startup_failures = 0

        def stop_signal(signum, frame):
            self.stopping = self.stopping or f"stopped by signal {signum}"
        signal.signal(signal.SIGINT, stop_signal)
        signal.signal(signal.SIGTERM, stop_signal)

        print(f"sweep: {self.total} extension(s), {len(self.workers)} worker(s), steps {o.steps}, "
              f"per-host gap {o.gap_ms} ms, budget {str(o.budget) + ' s' if o.budget > 0 else 'none'}; "
              f"results in {self.out}", flush=True)
        if self.total == 0:
            return
        for worker in self.workers:
            worker.start()

        while True:
            if deadline and time.monotonic() >= deadline:
                self.stopping = self.stopping or f"time budget of {o.budget} s used up"
            if self.stopping:
                return
            if self.queue and not any(w.state != "dead" for w in self.workers):
                next(w for w in self.workers).start()  # never leave queued work without a worker
            self.dispatch()
            busy = [w for w in self.workers if w.state == "busy"]
            if not self.queue and not busy:
                return
            wait = 1.0
            if deadline:
                wait = min(wait, max(0.0, deadline - time.monotonic()))
            try:
                worker, generation, line = self.events.get(timeout=wait)
            except queue.Empty:
                worker = None
            if next_checkpoint and time.monotonic() >= next_checkpoint:
                self.checkpoint()
                next_checkpoint += o.progress
            if worker is None or generation != worker.generation:
                continue
            if line is None:
                startup_failures += self.ended(worker)
                if startup_failures > 2 * len(self.workers) + 2:
                    self.stopping = "workers keep failing to start (see the w*.log files in " + self.work + ")"
                continue
            if line == "READY":
                worker.state = "idle"
            elif line.startswith("DONE\t"):
                self.walked(worker, line.split("\t"))
            else:
                print(f"w{worker.number:02d}: unexpected output: {line[:200]}", file=sys.stderr)

    def shutdown(self):
        """Stops every worker process ever started: all are asked at once, then reaped against one
        deadline (--stop-grace) and the rest killed. Walks still running become incomplete."""
        if self.shut_down:
            return
        self.shut_down = True
        running = [(w, w.job) for w in self.workers if w.state == "busy" and w.job]
        for worker in self.workers:
            worker.retire()
        reap(self.processes, self.o.stop_grace)
        for worker, (sequence, item, _) in running:
            if worker.undelivered:
                self.queue.insert(0, item)  # never reached its worker: still pending
                continue
            self.keep_partial(self.take_rows(worker, sequence))
            self.incomplete.append(item.name)

    def replace(self, worker):
        """Retires a worker's process without waiting for it, and starts a new one unless the run is stopping."""
        worker.retire()
        if not self.stopping and (self.queue or any(w.state == "busy" for w in self.workers)):
            worker.start()

    def dispatch(self):
        for worker in self.workers:
            if worker.state != "idle" or not self.queue:
                continue
            busy_hosts = set()
            for other in self.workers:
                if other.state == "busy" and other.job:
                    busy_hosts |= other.job[1].hosts
            pick = next((i for i in self.queue if not (i.hosts & busy_hosts)), None)
            if pick is None:
                return  # everything left shares a site with a walk in progress; wait for one to finish
            self.queue.remove(pick)
            pick.attempts += 1
            self.sequence += 1
            worker.send(self.sequence, pick)

    def walked(self, worker, parts):
        sequence, item, started = worker.job
        if len(parts) < 4 or parts[1] != str(sequence):
            print(f"w{worker.number:02d}: unexpected answer {parts!r}, expected walk {sequence}", file=sys.stderr)
            return
        rows = self.take_rows(worker, sequence)
        seconds = time.monotonic() - started
        worker.job = None
        worker.state = "idle"
        if parts[3] == "1":
            count = self.finish(item, rows)
            self.line(f"{item.name}: {count} rows, {parts[2]} FAIL, {seconds:.0f} s")
            return
        # A call could not be stopped: the rest of the extension was skipped, so it is not finished.
        self.keep_partial(rows)
        if item.attempts <= self.o.retries:
            self.queue.insert(0, item)
            note = f"{item.name}: a call hung after {len(rows)} row(s); worker replaced, trying again"
        else:
            self.hung.append(item.name)
            note = (f"{item.name}: a call hung on each of {item.attempts} tries; left unfinished "
                    f"(rows in .partial.tsv)")
        self.replace(worker)  # after the job is back in the queue, so a new process is started for it
        self.line(note)

    def ended(self, worker):
        """A worker's process ended on its own. Returns 1 if it never got ready."""
        try:
            code = worker.process.wait(5)
        except subprocess.TimeoutExpired:
            code = "?"  # still exiting; reap() deals with it at the end
        never_ready = worker.state == "starting"
        if worker.job:
            sequence, item, started = worker.job
            rows = self.take_rows(worker, sequence)
            self.keep_partial(rows)
            if worker.undelivered:
                item.attempts -= 1  # it never started, so it does not count as a try
                self.queue.insert(0, item)
            elif item.attempts <= self.o.retries:
                self.queue.insert(0, item)
                self.line(f"{item.name}: worker ended (exit {code}) after {len(rows)} row(s); trying again on a new worker")
            else:
                detail = (f"the worker process ended (exit {code}) during this extension on each of "
                          f"{item.attempts} tries; its rows so far are in {os.path.basename(self.out)}.partial.tsv")
                self.finish(item, [], synthetic="\t".join([item.name, "", "", "worker", "FAIL", "0", detail]))
                self.crashed.append((item.name, f"exit {code}"))
                self.line(f"{item.name}: worker ended (exit {code}) again; recorded as a FAIL row")
        worker.job = None
        self.replace(worker)
        return 1 if never_ready else 0

    # -- progress and the report

    def counts(self):
        busy = sum(1 for w in self.workers if w.state == "busy")
        return self.finished_here, busy

    def line(self, text):
        finished, busy = self.counts()
        print(f"[{clock(time.monotonic() - self.started)}] {finished}/{self.total} done, {busy} running, "
              f"{len(self.queue)} queued | {text}", flush=True)

    def checkpoint(self):
        finished, busy = self.counts()
        elapsed = time.monotonic() - self.started
        rate = finished / elapsed if elapsed > 0 else 0
        eta = f", about {clock(len(self.queue) / rate)} more at this rate" if rate > 0 and self.queue else ""
        print(f"=== checkpoint {clock(elapsed)}: {finished}/{self.total} done, {busy} running, "
              f"{len(self.queue)} queued, {self.failed_steps} failed step(s){eta}; continuing", flush=True)
        for w in self.workers:
            if w.state == "busy" and w.job:
                print(f"    w{w.number:02d} {w.job[1].name} for {time.monotonic() - w.job[2]:.0f} s", flush=True)

    def report(self):
        elapsed = time.monotonic() - self.started
        pending = [i.name for i in self.queue]
        lines = [
            f"sweep report for {self.out}",
            f"steps: {self.o.steps}; workers: {self.o.workers}; per-host gap: {self.o.gap_ms} ms; "
            f"budget: {str(self.o.budget) + ' s' if self.o.budget > 0 else 'none'}; elapsed: {clock(elapsed)}",
            f"finished in this run: {self.finished_here} of {self.total}; "
            f"finished in the file in all: {len(self.done_names)}; failed steps in this run: {self.failed_steps}",
            f"stopped early: {self.stopping}" if self.stopping else "stopped early: no",
            f"worker died on every try ({len(self.crashed)}): " + ", ".join(f"{n} ({d})" for n, d in self.crashed),
            f"a call could not be stopped on every try ({len(self.hung)}; unfinished, rows in .partial.tsv): "
            + ", ".join(self.hung),
            f"incomplete, stopped half way ({len(self.incomplete)}; rows in .partial.tsv): " + ", ".join(self.incomplete),
            f"pending, never started ({len(pending)}): " + ", ".join(pending),
        ]
        left = len(self.incomplete) + len(pending) + len(self.hung)
        if left:
            lines.append(f"to continue: SWEEP_RESUME={self.out} with the same sweep.sh arguments and SWEEP_WORKERS")
        text = "\n".join(lines) + "\n"
        with open(self.out + ".report.txt", "w") as f:
            f.write(text)
        print(text, end="", flush=True)
        return 3 if left else 0


def run(argv):
    p = argparse.ArgumentParser(prog="sweep-parallel.py run")
    p.add_argument("--java", required=True)
    p.add_argument("--classpath", required=True)
    p.add_argument("--natives", required=True)
    p.add_argument("--list", required=True)
    p.add_argument("--out", required=True)
    p.add_argument("--workers", type=int, default=8)
    p.add_argument("--steps", choices=["full", "first-image"], default="full")
    p.add_argument("--gap-ms", type=int, default=1500)
    p.add_argument("--budget", type=float, default=0, help="seconds; 0 = no limit")
    p.add_argument("--progress", type=float, default=300, help="seconds between checkpoints; 0 = none")
    p.add_argument("--max-sources", type=int, default=0)
    p.add_argument("--retries", type=int, default=1,
                   help="new tries for an extension whose worker died or had a call that could not be stopped")
    p.add_argument("--stop-grace", type=float, default=10,
                   help="seconds all workers together get to end when the run stops, before they are killed")
    p.add_argument("--resume", action="store_true")
    p.add_argument("--java-opt", action="append", default=[])
    options = p.parse_args(argv)
    if not 1 <= options.workers <= 64:
        sys.exit("--workers must be between 1 and 64")
    return Run(options).main()


if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "select":
        select(sys.argv[2:])
    elif len(sys.argv) > 1 and sys.argv[1] == "run":
        sys.exit(run(sys.argv[2:]))
    else:
        sys.exit(__doc__)
