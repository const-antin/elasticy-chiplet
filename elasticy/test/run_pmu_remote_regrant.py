#!/usr/bin/env python3
"""Build and check the public hosted-page release/regrant regressions."""
import argparse
from pathlib import Path
import re
import subprocess

ELASTICY = Path(__file__).resolve().parents[1]
TOP = "mkPMURemoteRegrantTest"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build-root", type=Path, required=True)
    parser.add_argument("--binary", type=Path,
                        help="Run an already-built binary instead of compiling")
    args = parser.parse_args()
    build = args.build_root.resolve()
    build.mkdir(parents=True, exist_ok=True)
    binary = args.binary.resolve() if args.binary else build / "bin" / (TOP + "_b_sim")
    if not args.binary:
        with (build / "build.log").open("w") as log:
            result = subprocess.run([
                "make", "TOPFILE=test/SMU/PMURemoteRegrantTest.bsv",
                "TOPMODULE=" + TOP, "BUILD_ROOT=" + str(build),
                "BSC_DEFS=-D SIM_SCALAR_BITS=1", "NPROC=1",
                "BSC_LINK_FLAGS=-parallel-sim-link 1 -Xc++ -O0",
                "b_compile", "b_link"], cwd=ELASTICY, stdout=log,
                stderr=subprocess.STDOUT)
        if result.returncode:
            print("FAIL build; see", build / "build.log")
            return 1
    failures = 0
    for name, flags, expected in [
        ("ordinary", [], "tiles=3 bounded=0 singleton=0"),
        ("bounded", ["+bounded"], "tiles=3 bounded=1 singleton=0"),
        ("singleton", ["+singleton"], "tiles=1 bounded=1 singleton=1"),
    ]:
        log_path = build / (name + ".log")
        try:
            result = subprocess.run([str(binary), *flags], cwd=ELASTICY,
                                    text=True, stdout=subprocess.PIPE,
                                    stderr=subprocess.STDOUT, timeout=120)
            log_path.write_text(result.stdout)
            # Bluesim can return zero on $fatal: require the precise pass line
            # and reject failure output independently of the process status.
            passed = (result.returncode == 0
                      and "PASS: regranted remote page, " + expected in result.stdout
                      and not re.search(r"FAIL|TIMEOUT|unmapped VP", result.stdout))
        except subprocess.TimeoutExpired as error:
            output = error.stdout or b""
            log_path.write_text(output.decode(errors="replace") if isinstance(output, bytes) else output)
            passed = False
        print(("PASS " if passed else "FAIL ") + name + "; log: " + str(log_path))
        failures += not passed
    return int(failures != 0)


if __name__ == "__main__":
    raise SystemExit(main())
