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

And three correctness modules in test/PMUPassthroughFeedbackTest.bsv (GH #80):
the data_in End arrives only after every tile has left data_out, as on a Scan
feedback path, so a passthrough that holds back its newest tile deadlocks.
The control module sends the End at once and validates the harness.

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
FEEDBACK_TOPFILE = "test/PMUPassthroughFeedbackTest.bsv"
FEEDBACK_MODULES = ("mkPMUPassthroughFeedbackControlTest",
                    "mkPMUPassthroughFeedbackTailTest",
                    "mkPMUPassthroughFeedbackWindowTest",
                    "mkPMUPassthroughFeedbackRecycleControlTest",
                    "mkPMUPassthroughFeedbackRecycleTest")
# Same green threshold membench uses for a sweep point (see point_color).
MIN_DRAIN_PER_MILLE = 990
DRAIN = re.compile(r"^Drain rate:\s+(\d+) / 1000", re.M)
COUNTS = re.compile(r"^(Order|Boundary) errors:\s+(\d+)", re.M)
PRE = re.compile(r"^Pre-stall rate:\s+(\d+) / 1000", re.M)
POST = re.compile(r"^Post-stall rate:\s+(\d+) / 1000", re.M)


def build_and_sim(root, build_root, module, timeout, topfile=TOPFILE):
    """Build and simulate one top module. Returns (stdout, sim_log_path)."""
    build = build_root / module
    build.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ, LC_ALL="C", LANG="C")
    make = ["make", f"TOPFILE={topfile}", f"TOPMODULE={module}",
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
    return result, log


def run_case(root, build_root, module, gate_rate, timeout):
    result, log = build_and_sim(root, build_root, module, timeout)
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


def run_feedback_case(root, build_root, module, timeout):
    """End only after all tiles left data_out; no rate is measured."""
    result, log = build_and_sim(root, build_root, module, timeout, FEEDBACK_TOPFILE)
    if result.returncode or "FAIL" in result.stdout or "PASSED" not in result.stdout:
        raise SystemExit(f"{module}: simulation did not pass; see {log}")
    print(f"{module}: PASSED", flush=True)


def run_single_stall(root, build_root, module, gate, timeout):
    """One refusal cycle mid-stream, then an always-ready sink again.

    Proves that a single backpressure event costs the cut-through fast path for
    the whole remainder of the stream: `rg_pt_bypass_armed` is cleared the first
    time a beat takes the store path (ReconfigurableMemoryUnit.bsv:450) and the
    only write that ever sets it again is in `set_config` (:695).

    The refusal cycle is excluded from both measurement windows, so it cannot
    account for the difference. EXPECTED TO FAIL on current RTL; a pass means the
    bypass now re-arms and the defect is fixed.
    """
    result, log = build_and_sim(root, build_root, module, timeout)
    out = result.stdout
    pre, post = PRE.search(out), POST.search(out)
    if pre is None or post is None:
        raise SystemExit(f"{module}: pre/post-stall rates not reported; see {log}")
    pre_rate, post_rate = int(pre[1]), int(post[1])
    for name, value in COUNTS.findall(out):
        if int(value):
            raise SystemExit(f"{module}: {name} errors = {value} -- the stream was "
                             f"corrupted, so the rates are meaningless; see {log}")
    passed = "PASSED" in out and "FAIL" not in out
    print(f"{module}: pre-stall {pre_rate}/1000, post-stall {post_rate}/1000", flush=True)
    if passed:
        print(f"{module}: PASSED -- the bypass re-armed after the stall; "
              f"the permanent-disarm defect is FIXED", flush=True)
        return True
    print(f"{module}: FAILED AS EXPECTED -- one refusal cycle cost "
          f"{pre_rate - post_rate}/1000 tiles/cycle for the rest of the stream. "
          f"See {log}", flush=True)
    if gate:
        raise SystemExit(f"{module}: gated and did not pass; see {log}")
    return False


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    root = Path(__file__).resolve().parents[1]
    parser.add_argument("--build-root", type=Path,
                        default=root / "build/pmu-passthrough")
    parser.add_argument("--timeout", type=float, default=300)
    parser.add_argument("--gate-single-stall", action="store_true",
                        help="fail the suite if the single-stall case does not pass "
                             "(enable once the bypass re-arms)")
    args = parser.parse_args()
    build_root = args.build_root.resolve()
    run_case(root, build_root, "mkPMUPassthroughThroughputTest", True, args.timeout)
    run_case(root, build_root, "mkPMUPassthroughBackpressureTest", False, args.timeout)
    run_single_stall(root, build_root, "mkPMUPassthroughSingleStallTest",
                     args.gate_single_stall, args.timeout)
    for module in FEEDBACK_MODULES:
        run_feedback_case(root, build_root, module, args.timeout)
    print("PASS: passthrough cut-through rate, spill-path handover and feedback tail")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
