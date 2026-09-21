#!/usr/bin/env python3
"""Check that PMU, Select, and Reassemble consume input Ends before done."""
import argparse
import os
from pathlib import Path
import subprocess


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--skip-build", action="store_true")
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    env = dict(os.environ, LC_ALL="C", LANG="C")
    suites = (
        ("PMUInputCompletionTest", "pmu-input-completion", ((),)),
        ("SelectInputCompletionTest", "select-input-completion", ((), ("+delay-counter",))),
        ("ReassembleInputCompletionTest", "reassemble-input-completion", ((), ("+swap-ends",))),
    )
    for name, directory, cases in suites:
        build = root / "build" / directory
        build.mkdir(parents=True, exist_ok=True)
        if not args.skip_build:
            command = ["make", "b_compile", "b_link", f"TOPFILE=test/{name}.bsv",
                       f"TOPMODULE=mk{name}", f"BUILD_ROOT={build}",
                       "BSC_DEFS=-D SIM_SCALAR_BITS=4", "NPROC=4",
                       "BSC_LINK_FLAGS=-parallel-sim-link 4 -Xc++ -O0"]
            with (build / "build.log").open("w") as log:
                result = subprocess.run(command, cwd=root, env=env, stdout=log,
                                        stderr=subprocess.STDOUT)
            if result.returncode:
                raise SystemExit(f"Build failed: {build / 'build.log'}")
        for index, flags in enumerate(cases):
            result = subprocess.run([str(build / "bin" / f"mk{name}_b_sim"), *flags],
                                    cwd=root, env=env, text=True, stdout=subprocess.PIPE,
                                    stderr=subprocess.STDOUT, timeout=30)
            log = build / f"case-{index}.log"
            log.write_text(result.stdout)
            # Bluesim can return zero after $finish(1).
            if result.returncode or "FAIL" in result.stdout or "PASS:" not in result.stdout:
                raise SystemExit(f"Input completion failed: {log}")
            print(next(line for line in result.stdout.splitlines() if line.startswith("PASS:")))


if __name__ == "__main__":
    main()
