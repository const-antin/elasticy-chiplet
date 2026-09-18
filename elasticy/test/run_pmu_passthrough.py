#!/usr/bin/env python3
"""Build and run the PMU passthrough (cut-through) throughput regressions.

Two modules, both in test/PMUPassthroughThroughputTest.bsv:

  mkPMUPassthroughThroughputTest    always-ready sink; gates the DRAIN RATE.
                                    A passthrough bufferize must overlap its
                                    store and its read, so the whole stream has
                                    to cross the PMU at ~1 tile/cycle. Anything
                                    near 0.5 means the two have serialised; the
                                    pre-bypass implementation measured 0.663.
  mkPMUPassthroughBackpressureTest  sink refuses 1 cycle in 4, which disarms the
                                    cut-through bypass mid-stream and forces the
                                    handover to the spill path. Correctness only:
                                    its rate is bounded by the sink, not the PMU.

Run from any directory with bsc on PATH. Logs are kept under
elasticy/build/pmu-passthrough. A printed FAIL is an error even when Bluesim
returns zero for $finish(0).
"""
import argparse
import os
from pathlib import Path
import re
import subprocess

TOPFILE = "test/PMUPassthroughThroughputTest.bsv"
# Same green threshold membench uses for a sweep point (see point_color).
MIN_DRAIN_PER_MILLE = 990
DRAIN = re.compile(r"^Drain rate:\s+(\d+) / 1000", re.M)
COUNTS = re.compile(r"^(Order|Boundary) errors:\s+(\d+)", re.M)


def run_case(root, build_root, module, gate_rate, timeout):
    build = build_root / module
    build.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ, LC_ALL="C", LANG="C")
    make = ["make", f"TOPFILE={TOPFILE}", f"TOPMODULE={module}",
            f"BUILD_ROOT={build}", "NPROC=4",
            "BSC_LINK_FLAGS=-parallel-sim-link 4 -Xc++ -O0"]
    with (build / "build.log").open("w") as log:
        result = subprocess.run([*make, "b_compile", "b_link"], cwd=root,
                                env=env, stdout=log, stderr=subprocess.STDOUT)
    if result.returncode:
        raise SystemExit(f"{module}: build failed; see {build / 'build.log'}")
    result = subprocess.run([*make, "b_sim"], cwd=root, env=env, text=True,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            timeout=timeout)
    log = build / "sim.log"
    log.write_text(result.stdout)
    if result.returncode or "FAIL" in result.stdout or "PASSED" not in result.stdout:
        raise SystemExit(f"{module}: simulation did not pass; see {log}")
    # The module's own PASSED already covers count/order/boundary, but check the
    # error counters explicitly so a future edit to the module cannot weaken the
    # gate silently.
    for name, value in COUNTS.findall(result.stdout):
        if int(value):
            raise SystemExit(f"{module}: {name} errors = {value}; see {log}")
    match = DRAIN.search(result.stdout)
    if match is None:
        raise SystemExit(f"{module}: no drain rate reported; see {log}")
    rate = int(match[1])
    if gate_rate and rate < MIN_DRAIN_PER_MILLE:
        raise SystemExit(f"{module}: drain rate {rate}/1000 is below "
                         f"{MIN_DRAIN_PER_MILLE}/1000 -- the cut-through path "
                         f"has regressed; see {log}")
    print(f"{module}: PASSED, drain rate {rate}/1000"
          f"{'' if gate_rate else ' (sink-bound, not gated)'}", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    root = Path(__file__).resolve().parents[1]
    parser.add_argument("--build-root", type=Path,
                        default=root / "build/pmu-passthrough")
    parser.add_argument("--timeout", type=float, default=300)
    args = parser.parse_args()
    build_root = args.build_root.resolve()
    run_case(root, build_root, "mkPMUPassthroughThroughputTest", True, args.timeout)
    run_case(root, build_root, "mkPMUPassthroughBackpressureTest", False, args.timeout)
    print("PASS: passthrough cut-through rate and spill-path handover")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
