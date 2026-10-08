#!/usr/bin/env python3
"""Qualify parallel accumulation with numerical, stop-token, and End checks."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def cases():
    result = []
    for size in ([], ["crossing"], ["spill"]):
        for layout in ([], ["subblocks"]):
            for count in ("copies1", "copies2", "copies3", "copies4"):
                result.append(size + layout + [count])
            result.append(size + layout + ["repeat"])
            result.append(size + layout + ["reuse", "hold"])
        for count in ("copies1", "copies2", "copies4"):
            result.append(size + [count, "force"])
        result.append(size + ["m3", "copies3", "hold"])
    result += [["spill", "copies4", "credits"],
               ["spill", "subblocks", "copies4", "credits"],
               ["spill", "force", "credits"],
               ["spill", "subblocks", "force", "credits"],
               ["spill", "repeat", "reuse", "credits", "hold"]]
    result += [["heads128", "copies3"], ["heads128", "subblocks", "copies4"],
               ["heads128", "repeat", "reuse", "hold"]]
    for size in ([], ["crossing"], ["spill"]):
        result += [size + ["metadata", "outer", "copies3"],
                   size + ["metadata", "subblocks", "copies3"],
                   size + ["metadata", "copies1"],
                   size + ["metadata", "copies1", "force"],
                   size + ["metadata", "force", "credits"],
                   size + ["metadata", "repeat", "reuse", "hold"]]
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--suite", choices=("storage", "neighbor", "reorder"), default="storage")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--no-build", action="store_true")
    parser.add_argument("--binary", type=Path)
    parser.add_argument("--case", action="append", help="Comma-separated plusargs")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=False)
    name = {"storage": "PMUAccumParallelStorageTest",
            "neighbor": "PMUAccumParallelNeighborTest",
            "reorder": "PMUAccumWindowReorderTest"}[args.suite]
    binary = (args.binary or ROOT / f"build/bin/mk{name}_b_sim").resolve()
    source_paths = [*sorted((ROOT / "src").rglob("*.bsv")), ROOT / f"test/{name}.bsv",
                    ROOT / "test/PMUAccumParallelHarness.bsv", Path(__file__).resolve()]
    before = {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in source_paths}
    if not args.no_build:
        with (args.output / "build.log").open("w") as log:
            subprocess.run(["make", "lightning", f"TOPFILE=test/{name}.bsv",
                            f"TOPMODULE=mk{name}", "NPROC=4", "BIN_DIR=build/bin", "BSC_DEFS=-D SIM_SCALAR_BITS=4"],
                           cwd=ROOT, stdout=log, stderr=subprocess.STDOUT,
                           check=True, timeout=1800)
    after = {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in source_paths}
    if before != after:
        raise SystemExit("Source changed during build; rerun against a frozen candidate")
    paths = [*source_paths, binary, Path(str(binary) + ".so")]
    provenance = {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in paths}
    (args.output / "provenance.json").write_text(json.dumps(provenance, indent=2) + "\n")
    results = []
    selected = [c.split(",") for c in args.case] if args.case else cases()
    if not args.case and args.suite == "reorder":
        selected = [["spill", *flags] for flags in (
            ["copies2"], ["copies3"], ["copies4", "metadata"],
            ["copies3", "hold"], ["copies4", "credits"], ["force"],
            ["repeat"], ["reuse", "hold"],
            ["owner_oc", "copies3", "metadata"],
            ["owner_oc", "force", "credits"]) ]
    if not args.case and args.suite == "neighbor":
        selected += [["spill", "owner_oc", "metadata", *flags] for flags in
                     ([], ["copies4"], ["force"], ["repeat", "hold"], ["copies4", "credits"])]
    for flags in selected:
        name = "-".join(flags) or "resident"
        try:
            run = subprocess.run([str(binary), *("+" + flag for flag in flags)],
                                 cwd=binary.parent, capture_output=True, text=True, timeout=180)
            output = run.stdout + run.stderr
            code = run.returncode
        except subprocess.TimeoutExpired:
            output = "FAILED: wall-clock timeout\n"
            code = -1
        (args.output / (name + ".log")).write_text(output)
        passed = (code == 0 and re.search(r"^PASSED$", output, re.M) is not None
                  and re.search(r"FAIL|MISMATCH|FATAL|ERROR|HARD TIMEOUT", output) is None)
        results.append(dict(case=name, passed=passed, returncode=code))
        (args.output / "results.json").write_text(json.dumps(results, indent=2) + "\n")
        print(("PASS " if passed else "FAIL ") + name, flush=True)
    return int(any(not row["passed"] for row in results))


if __name__ == "__main__":
    raise SystemExit(main())
