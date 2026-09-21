#!/usr/bin/env python3
"""Build the PMU close/retirement regression and sweep End timing.

Run from any directory with bsc/bluetcl on PATH. Logs are kept under
elasticy/build/pmu-end-retirement by default. A printed FAIL is an error even
when Bluesim returns zero for $finish(1).
"""
import argparse
import os
from pathlib import Path
import subprocess


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    root = Path(__file__).resolve().parents[1]
    parser.add_argument("--build-root", type=Path,
                        default=root / "build/pmu-end-retirement")
    args = parser.parse_args()
    build = args.build_root.resolve()
    build.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ, LC_ALL="C", LANG="C")
    make = ["make", "TOPFILE=test/PMUAccumEndRetirementTest.bsv",
            "TOPMODULE=mkPMUAccumEndRetirementTest", f"BUILD_ROOT={build}",
            "BSC_DEFS=-D SIM_SCALAR_BITS=4", "NPROC=4",
            "BSC_LINK_FLAGS=-parallel-sim-link 4 -Xc++ -O0"]
    with (build / "build.log").open("w") as log:
        result = subprocess.run([*make, "b_compile", "b_link"], cwd=root,
                                env=env, stdout=log, stderr=subprocess.STDOUT)
    if result.returncode:
        raise SystemExit(f"Build failed; see {build / 'build.log'}")
    for delay in range(33):
        # The default itself is the original failing timing. Other cases use
        # binary plusargs so zero and both sides of the race are covered too.
        flags = [] if delay == 6 else ["+sweep", *[
            f"+d{1 << i:03d}" for i in range(8) if delay & (1 << i)]]
        result = subprocess.run([*make, "b_sim", f"SIM_ARGS={' '.join(flags)}"],
                                cwd=root, env=env, text=True,
                                stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, timeout=30)
        log = build / f"delay-{delay}.log"
        log.write_text(result.stdout)
        if (result.returncode or "FAIL" in result.stdout
                or "PASS: PMU End retirement" not in result.stdout
                or f"close_cycle={delay} " not in result.stdout):
            raise SystemExit(f"End retirement failed at delay {delay}; see {log}")
    print("PASS: PMU End retirement timing sweep, 33 cases (0..32)")


if __name__ == "__main__":
    main()
