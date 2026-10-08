#!/usr/bin/env python3
"""Check issuer ordering, owner forwarding, and accumulation pipeline timing."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
VARIANTS = ((), ("copies4",), ("force",), ("copies4", "force"))
SUITES = (
    ("PMUAccumWindowFullTest", "PASS full window", VARIANTS),
    ("PMUAccumWindowTimingTest", "PASS issuer timing", VARIANTS),
    ("PMUAccumContentionTest", "PASS contention", ((), ("fixed_release",), ("fixed_release", "all_endpoints"))),
    ("PMUAccumPipelineTimingTest", "PASS pipeline timing", ((),)),
)


def hashes(paths):
    return {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest()
            for p in paths}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--no-build", action="store_true",
                        help="Reuse binaries; recorded hashes do not prove their build source")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=False)
    sources = [*sorted((ROOT / "src").rglob("*.bsv")),
               ROOT / "test/PMUAccumWindowHarness.bsv",
               *(ROOT / f"test/{name}.bsv" for name, _, _ in SUITES),
               Path(__file__).resolve()]
    frozen = hashes(sources)
    provenance = dict(source_sha256=frozen,
                      build_mode="reused" if args.no_build else "built", binaries={})
    results = []
    for name, marker, variants in SUITES:
        if not args.no_build:
            with (args.output / f"{name}-build.log").open("w") as log:
                subprocess.run(
                    ["make", "b_compile", "b_link", f"TOPFILE=test/{name}.bsv",
                     f"TOPMODULE=mk{name}", "NPROC=4", "BIN_DIR=build/bin", "BSC_DEFS=-D SIM_SCALAR_BITS=4"],
                    cwd=ROOT, stdout=log, stderr=subprocess.STDOUT,
                    check=True, timeout=3600)
        if hashes(sources) != frozen:
            raise SystemExit("Source changed during qualification; rerun a frozen candidate")
        binary = ROOT / f"build/bin/mk{name}_b_sim"
        provenance["binaries"].update(hashes([binary, Path(str(binary) + ".so")]))
        (args.output / "provenance.json").write_text(json.dumps(provenance, indent=2) + "\n")
        for flags in variants:
            case = "-".join(flags) or "default"
            try:
                run = subprocess.run([str(binary), *("+" + flag for flag in flags)],
                                     cwd=binary.parent, capture_output=True, text=True,
                                     timeout=180)
                output, code = run.stdout + run.stderr, run.returncode
            except subprocess.TimeoutExpired:
                output, code = "FAIL wall-clock timeout\n", -1
            log = args.output / f"{name}-{case}.log"
            log.write_text(output)
            passed = (code == 0 and re.search(r"^" + re.escape(marker) + r"\b", output, re.M)
                      is not None and re.search(r"^(?:FAIL|MISMATCH|FATAL|ERROR|Error:)",
                                               output, re.M) is None)
            # These tests must actually exercise the owner pipeline and forwarding.
            if name in ("PMUAccumContentionTest", "PMUAccumPipelineTimingTest"):
                counters = re.search(r"^OWNER_PIPELINE issued=(\d+) forwarded=(\d+)",
                                     output, re.M)
                passed = passed and counters is not None and all(int(v) > 0 for v in counters.groups())
            results.append(dict(fixture=name, case=case, passed=passed, returncode=code,
                                log_sha256=hashlib.sha256(log.read_bytes()).hexdigest(),
                                summary=[line for line in output.splitlines()
                                         if line.startswith(("PASS", "OWNER_PIPELINE", "ISSUER_WINDOW"))]))
            (args.output / "results.json").write_text(json.dumps(results, indent=2) + "\n")
            print(("PASS " if passed else "FAIL ") + name + "/" + case, flush=True)
            if not passed:
                return 1
    if hashes(sources) != frozen:
        raise SystemExit("Source changed during qualification; rerun a frozen candidate")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
