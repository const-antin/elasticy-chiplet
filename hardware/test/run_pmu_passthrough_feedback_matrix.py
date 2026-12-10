#!/usr/bin/env python3
"""Build and run the passthrough feedback matrix (GH #80).

One Bluesim build of test/PMUPassthroughFeedbackMatrixTest.bsv runs every
case; the case parameters are passed as plusargs (see the header of that file).

The cases cover the reported loop shapes (every tile out before any End),
input gaps that leave the reader waiting on the tail for different lengths,
tails at every frame of a set, repeated stalls, an End arriving at every
offset after the last tile, long streams with off-chip storage withheld, and
controls that must be unaffected. Each case's timing digest is written to
--json so two builds can be compared cycle for cycle.

Run from any directory with bsc on PATH. A printed FAIL is an error even when
Bluesim returns zero for $finish(0).
"""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys

TOPFILE = "test/PMUPassthroughFeedbackMatrixTest.bsv"
TOPMODULE = "mkPMUPassthroughFeedbackMatrixTest"

# Input gaps are swept around this many idle cycles.
GAP_PIVOT = 16

PARAMS = ("tiles", "free", "window", "stallat", "stalllen", "stallevery",
          "burst", "gap", "vary", "endfb", "enddly", "nooc", "bound")
METRICS = {
    "tiles_out": re.compile(r"^Tiles out:\s+(\d+) /", re.M),
    "end_out": re.compile(r"^End out:\s+(\d+)", re.M),
    "end_cycle": re.compile(r"^End out:\s+\d+ \(cycle (\d+)\)", re.M),
    "last_tile": re.compile(r"^Last tile out:\s+cycle (\d+)", re.M),
    "max_latency": re.compile(r"^Max latency:\s+(\d+)", re.M),
    "total_latency": re.compile(r"^Total latency:\s+(\d+)", re.M),
    "last_latency": re.compile(r"^Last latency:\s+(\d+)", re.M),
    "stalls": re.compile(r"^Sink stalls:\s+(\d+)", re.M),
    "digest": re.compile(r"^Timing digest:\s+(\d+)", re.M),
}


def case(tiles, free=None, window=0, stallat=8, stalllen=6, stallevery=0,
         burst=0, gap=0, vary=0, endfb=0, enddly=0, nooc=0, bound=0):
    return dict(tiles=tiles, free=tiles if free is None else free,
                window=window, stallat=stallat, stalllen=stalllen,
                stallevery=stallevery, burst=burst, gap=gap, vary=vary,
                endfb=endfb, enddly=enddly, nooc=nooc, bound=bound)


def cases():
    k = GAP_PIVOT
    table = {
        # The reported shapes. endfb=1 withholds the End until every tile is
        # out, as the Scan's Select does.
        "control": case(64),
        "bounded_long_stall": case(2000, stallat=1, stalllen=2000, nooc=1, bound=64),
        "bounded_feedback32": case(1200, free=32, window=32, endfb=1, nooc=1, bound=64),
        "bounded_gaps": case(1200, stallat=4, stalllen=70, stallevery=40,
                             burst=9, vary=1, gap=k+8, endfb=1, nooc=1, bound=64),
        "tail": case(64, endfb=1),
        "window2": case(64, free=2, window=2, endfb=1),
        "window96": case(256, free=96, window=96, endfb=1),
        # One context: the bypass disarms during a free prefix, then every
        # later tile waits for the previous one.
        "single": case(32, free=16, window=1, endfb=1),
        # Bypass never disarms: nothing is stored, nothing is held.
        "nostall_fb": case(64, stallat=0, stalllen=0, endfb=1),
        # A long stall leaves a backlog the reader must drain first.
        "backlog_fb": case(128, stallat=4, stalllen=60, endfb=1),
        # Short input gaps.
        "gaps_short": case(128, stallat=4, burst=5, gap=k - 4),
        # Longer gaps leave the reader waiting on each burst's last tile.
        # Varying the burst length puts that tile at every frame of a set.
        "gaps_long": case(200, stallat=4, burst=9, vary=1, gap=k + 8),
        "gaps_long_fb": case(200, stallat=4, burst=9, vary=1, gap=k + 8, endfb=1),
        # Repeated stalls: the stream spills, drains and catches up many
        # times over, each time from a different point in a set.
        "periodic": case(240, stallat=4, stalllen=3, stallevery=20,
                         burst=9, vary=1, gap=k + 8),
        "periodic_fb": case(240, stallat=4, stalllen=3, stallevery=20,
                            burst=9, vary=1, gap=k + 8, endfb=1),
        "periodic_short_gaps": case(240, stallat=4, stalllen=3, stallevery=20,
                                    burst=9, vary=1, gap=k - 4),
        # Longer than on-chip storage (128 sets x 8 frames) with off-chip
        # withheld: finishes only if every frame is freed behind the reader.
        # One context puts every tile at the tail; bursts cross sets.
        "recycle_single": case(1200, free=16, window=1, endfb=1, nooc=1),
        "recycle_gaps": case(1200, stallat=4, stalllen=3, stallevery=40,
                             burst=9, vary=1, gap=k + 8, endfb=1, nooc=1),
    }
    # The next beat arriving at several offsets after the reader reaches the tail.
    for gap in range(k - 3, k + 6):
        table[f"gap_{gap}"] = case(120, stallat=4, burst=7, vary=1, gap=gap)
    # The End arriving at every offset after the last tile.
    for delay in range(0, k + 12):
        table[f"end_delay_{delay}"] = case(24, stallat=4, enddly=delay)
    return table


def flags(params):
    out = []
    for name in PARAMS:
        value = params[name]
        if not 0 <= value < 1 << 16:
            raise ValueError(f"{name}={value} does not fit in 16 bits")
        out += [f"+{name}_{bit:02d}" for bit in range(16) if value >> bit & 1]
    return out


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    root = Path(__file__).resolve().parents[1]
    parser.add_argument("--build-root", type=Path,
                        default=root / "build/pmu-passthrough-feedback-matrix")
    parser.add_argument("--cases", nargs="*", help="run only these cases")
    parser.add_argument("--json", type=Path, help="write per-case results here")
    parser.add_argument("--bsc-defs", default="")
    parser.add_argument("--no-build", action="store_true",
                        help="reuse the existing binary under --build-root")
    parser.add_argument("--report-only", action="store_true",
                        help="report failures without exiting nonzero "
                             "(for measuring a tree without the fix)")
    parser.add_argument("--timeout", type=float, default=600)
    args = parser.parse_args()

    build = args.build_root.resolve()
    build.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ, LC_ALL="C", LANG="C")
    make = ["make", f"TOPFILE={TOPFILE}", f"TOPMODULE={TOPMODULE}",
            f"BUILD_ROOT={build}", "NPROC=4",
            "BSC_LINK_FLAGS=-parallel-sim-link 4 -Xc++ -O0"]
    if args.bsc_defs: make.append(f"BSC_DEFS={args.bsc_defs}")
    if not args.no_build:
        with (build / "build.log").open("w") as log:
            result = subprocess.run([*make, "b_compile", "b_link"], cwd=root,
                                    env=env, stdout=log, stderr=subprocess.STDOUT)
        if result.returncode:
            raise SystemExit(f"build failed; see {build / 'build.log'}")

    table = cases()
    names = args.cases or list(table)
    unknown = [n for n in names if n not in table]
    if unknown:
        raise SystemExit(f"unknown cases: {' '.join(unknown)}")

    results, failed = {}, []
    for name in names:
        params = table[name]
        result = subprocess.run([*make, "b_sim", f"SIM_ARGS={' '.join(flags(params))}"],
                                cwd=root, env=env, text=True, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, timeout=args.timeout)
        log = build / f"{name}.log"
        log.write_text(result.stdout)
        out = result.stdout
        passed = (not result.returncode and "PASSED" in out and "FAIL" not in out)
        traffic = [json.loads(line.split("MEMORY_TRAFFIC ",1)[1]) for line in out.splitlines()
                   if "MEMORY_TRAFFIC " in line]
        if params.get("bound"):
            passed = passed and bool(traffic) and all(
                row["storage_spill_write_tiles"] == row["storage_reload_read_tiles"] == 0
                for row in traffic)
        entry = dict(params=params, passed=passed, log=str(log), memory_traffic=traffic)
        for key, pattern in METRICS.items():
            match = pattern.search(out)
            entry[key] = int(match[1]) if match else None
        failure = re.search(r"^FAILED.*$", out, re.M)
        entry["failure"] = failure[0] if failure else None
        results[name] = entry
        status = "PASS" if passed else "FAIL"
        detail = entry["failure"] or (f"max latency {entry['max_latency']}, "
                                      f"digest {entry['digest']}")
        print(f"{status} {name}: {detail}", flush=True)
        if not passed:
            failed.append(name)

    if args.json:
        args.json.write_text(json.dumps(results, indent=2, sort_keys=True) + "\n")
    print(f"{len(names) - len(failed)}/{len(names)} passed")
    if failed and not args.report_only:
        raise SystemExit(f"FAIL: {' '.join(failed)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
