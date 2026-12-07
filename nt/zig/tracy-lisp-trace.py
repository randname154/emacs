#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Convert a bounded Emacs Lisp recording to Chrome Trace Event JSON."""
import argparse
import json
import sys


def read_trace(stream):
    signature, hz, *stats = stream.readline().strip().split("\t")
    if signature != "emacs-lisp-trace-v3" or len(stats) != 7 or int(hz) <= 0:
        raise ValueError("unsupported or invalid Emacs Lisp trace")
    calls, phases, pulses = [], [], []
    for line in stream:
        kind, *fields = line.rstrip("\n").split("\t")
        if kind == "L":
            start, end, depth, name = fields
            calls.append((int(start), int(depth), int(end),
                          bytes.fromhex(name).decode("utf-8", "replace")))
        elif kind == "P":
            start, end, label = fields
            phases.append((int(start), int(end), label))
        elif kind == "H":
            pulses.append(tuple(map(int, fields)))
        else:
            raise ValueError(f"unknown event {kind}")
    return int(hz), sorted(calls), phases, pulses, tuple(map(int, stats))


def export(hz, calls, phases, pulses, truncation):
    origin = min((row[0] for group in (calls, phases, pulses) for row in group), default=0)
    def us(ticks):
        return ticks * 1e6 / hz

    spans = [(start, end, name, "Emacs Lisp", {"depth": depth})
             for start, depth, end, name in calls]
    spans += [(start, end, name, "Emacs C", {}) for start, end, name in phases]
    # Outer intervals precede inner intervals when QPC reports a tie.
    spans.sort(key=lambda row: (row[0], -row[1]))
    events = [
        {"name": "thread_name", "ph": "M", "pid": 1, "tid": 1,
         "args": {"name": "Emacs main"}},
        {"name": "thread_name", "ph": "M", "pid": 1, "tid": 2,
         "args": {"name": "Emacs 60 Hz heartbeat"}},
    ]
    for start, end, name, category, args in spans:
        events.append({"name": name, "cat": category, "ph": "X",
                       "pid": 1, "tid": 1, "ts": us(start - origin),
                       "dur": us(end - start), "args": args})
    for at, busy in pulses:
        stamp = us(at - origin)
        events.append({"name": "60 Hz tick", "ph": "i", "s": "t",
                       "pid": 1, "tid": 2, "ts": stamp})
        events.append({"name": "Emacs main busy", "ph": "C", "pid": 1,
                       "tid": 2, "ts": stamp, "args": {"ms": us(busy) / 1000}})
    return {"traceEvents": events, "emacs": dict(zip(
        ("overwritten", "depth_overflow", "unfinished", "heartbeat_samples",
         "heartbeat_busy_max_ticks", "phases_overwritten", "pulses_overwritten"), truncation))}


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
    hz, calls, phases, pulses, truncation = read_trace(args.input)
    if args.check_smoke:
        check(calls)
    if args.check_heartbeat:
        _, _, _, samples, busy, _, _ = truncation
        if samples < 3 or busy * 60 < hz or not any(phase[2] == "Execute command" for phase in phases):
            raise ValueError(f"heartbeat did not observe a stall: {samples} ticks, max {busy/hz:.3f}s")
    json.dump(export(hz, calls, phases, pulses, truncation), args.output)


if __name__ == "__main__":
    main()
