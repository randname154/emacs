#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Convert a bounded Emacs Lisp recording to Chrome Trace Event JSON."""
import argparse
import json
import sys


def read_trace(stream):
    signature, hz, *stats = stream.readline().strip().split("\t")
    if signature != "emacs-lisp-trace-v2" or len(stats) != 5 or int(hz) <= 0:
        raise ValueError("unsupported or invalid Emacs Lisp trace")
    calls = []
    for line in stream:
        start, end, depth, name = line.rstrip("\n").split("\t")
        calls.append((int(start), int(depth), int(end), bytes.fromhex(name).decode("utf-8", "replace")))
    return int(hz), sorted(calls), tuple(map(int, stats))


def export(hz, calls, truncation):
    origin = calls[0][0] if calls else 0
    events = [{"name": "thread_name", "ph": "M", "pid": 1, "tid": 1,
               "args": {"name": "Emacs main (Lisp)"}}]
    for start, depth, end, name in calls:
        events.append({"name": name, "cat": "Emacs Lisp", "ph": "X",
                       "pid": 1, "tid": 1, "ts": (start - origin) * 1e6 / hz,
                       "dur": (end - start) * 1e6 / hz, "args": {"depth": depth}})
    return {"traceEvents": events, "emacs": dict(zip(
        ("overwritten", "depth_overflow", "unfinished", "heartbeat_samples",
         "heartbeat_busy_max_ticks"), truncation))}


def check(calls):
    """Verify return, throw and error all close the recorded call."""
    phases = {name: (start, depth, end) for start, depth, end, name in calls
              if name.startswith("tracy-test-")}
    root = phases["tracy-test-root"]
    previous = root[0]
    for name in ("ok", "throw", "error", "after"):
        start, depth, end = phases["tracy-test-" + name]
        if not (previous <= start <= end <= root[2] and depth > root[1]):
            raise ValueError(f"unbalanced call timings for {name}")
        previous = end
    if phases["tracy-test-ok"][1] != phases["tracy-test-after"][1]:
        raise ValueError("non-local exit changed call depth")
    start, depth, end = phases["tracy-test-bytecode"]
    child_start, child_depth, child_end = phases["tracy-test-bytecode-leaf"]
    if not (start <= child_start <= child_end <= end and child_depth > depth):
        raise ValueError("unbalanced byte-code call")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input", type=argparse.FileType("r", encoding="utf-8"))
    parser.add_argument("output", nargs="?", type=argparse.FileType("w", encoding="utf-8"), default=sys.stdout)
    parser.add_argument("--check-smoke", action="store_true")
    parser.add_argument("--check-heartbeat", action="store_true")
    args = parser.parse_args()
    hz, calls, truncation = read_trace(args.input)
    if args.check_smoke:
        check(calls)
    if args.check_heartbeat:
        _, _, _, samples, busy = truncation
        if samples < 3 or busy * 60 < hz:
            raise ValueError(f"heartbeat did not observe a stall: {samples} ticks, max {busy/hz:.3f}s")
    json.dump(export(hz, calls, truncation), args.output)


if __name__ == "__main__":
    main()
