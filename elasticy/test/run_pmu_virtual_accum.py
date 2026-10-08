#!/usr/bin/env python3
"""Check nonparallel accumulation with exhausted SRAM and off-chip partials.

Each build uses the production memory wrapper and four-bit scalar arithmetic.
Bluesim can return zero after a fatal, so verdicts are checked explicitly.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
SUITES = {
    "host": ("PMUAccumNeighborHostTest", [
        [f"pre{n}", *ctx]
        for ctx in ([], ["ctx2"])
        for n in (0, 1000, 1500, 2000, 2048, 3000)
    ] + [["pre2048", "ctx2", "credits"], ["pre3000", "gap0", "credits"]]),
    "mixed": ("PMUAccumMixedTrafficTest", [[f"hold{h}"] for h in range(1, 17)] + [["local_oc"]]),
    "reciprocal": ("PMUAccumReciprocalTest", [[], ["hold"], ["hold", "credits"], ["hold", "four_groups", "credits"]]),
    "resident_neighbor": ("PMUAccumResidentNeighborTest", [["recycle", "fast"]]),
    "owner": ("PMUAccumContentionTest", [[]]),
    "remote": ("PMUAccumRemoteTest", [
        [size, *finish, *credits]
        for size in ("small", "medium", "spill")
        for finish in ([], ["force"])
        for credits in ([], ["credits"])
    ] + [[size, "peer_evict", *finish, *credits]
         for size in ("medium", "spill")
         for finish in ([], ["force"])
         for credits in ([], ["credits"])]
      + [["medium", "links"], ["medium", "peer_evict", "links"], ["spill", "links", "credits"]]
      + [["medium", "owner_hold"], ["medium", "owner_hold", "credits"]]
      + [["medium", "metadata"], ["medium", "force", "metadata"],
         ["medium", "peer_evict", "force", "metadata", "credits"],
         ["small", "fillonly", "metadata"], ["medium", "peer_evict", "fillonly", "metadata", "credits"],
         ["spill", "fillonly", "metadata", "credits"]]
      + [[size, *finish, "metadata"] for size in ("one", "ragged")
         for finish in ([], ["force"], ["fillonly"])]
      + [["ragged", "peer_evict", "force", "metadata", "credits"],
         ["ragged", "peer_evict", "fillonly", "metadata", "credits"],
         ["medium", "evict_overlap", "metadata"],
         ["medium", "evict_overlap", "force", "metadata", "credits"]]
      + [[size, "epochs", *finish, "metadata"] for size in ("one", "ragged", "medium")
         for finish in ([], ["force"], ["fillonly"])]
      + [["medium", "epochs", "links", "metadata", *finish, *credits]
         for finish in ([], ["force"]) for credits in ([], ["credits"])]),
    "wide": ("PMUAccumWideTest", [
        [*size, *finish, *credits]
        for size in (["small"], [], ["spill"])
        for finish in ([], ["force"])
        for credits in ([], ["credits"])
    ] + [["spill", "retention"], ["spill", "retention", "credits"], ["pooled"], ["pooled", "force"],
         ["small", "force", "fillonly"], ["spill", "force", "fillonly", "credits"],
         ["pooled", "force", "fillonly"], ["creditspare"], ["recycle"], ["recycle", "fast"], ["spill", "tokenhold"],
         ["spill", "overlap"], ["spill", "overlap", "credits"]]),
}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--suite", choices=SUITES, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--no-build", action="store_true")
    parser.add_argument("--binary", type=Path)
    parser.add_argument("--case", action="append", help="Comma-separated plusargs")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=False)
    name, cases = SUITES[args.suite]
    binary = (args.binary or ROOT / f"build/bin/mk{name}_b_sim").resolve()
    if not args.no_build:
        with (args.output / "build.log").open("w") as log:
            subprocess.run([
                "make", "lightning", f"TOPFILE=test/{name}.bsv",
                f"TOPMODULE=mk{name}", "NPROC=4", "BIN_DIR=build/bin", "BSC_DEFS=-D SIM_SCALAR_BITS=4",
            ], cwd=ROOT, stdout=log, stderr=subprocess.STDOUT, check=True, timeout=1800)
    paths = [*sorted((ROOT / "src").rglob("*.bsv")), ROOT / f"test/{name}.bsv",
             Path(__file__).resolve(), binary, Path(str(binary) + ".so")]
    if args.suite in ("wide", "resident_neighbor"):
        paths.append(ROOT / "test/PMUAccumWideHarness.bsv")
    provenance = {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in paths}
    (args.output / "provenance.json").write_text(json.dumps(provenance, indent=2) + "\n")
    results = []
    for flags in [c.split(",") for c in args.case] if args.case else cases:
        case = "-".join(flags) or "resident"
        run = subprocess.run([str(binary), *("+" + f for f in flags)],
                             cwd=binary.parent, capture_output=True, text=True, timeout=600)
        output = run.stdout + run.stderr
        (args.output / f"{case}.log").write_text(output)
        verdict = r"^ACCUM_NEIGHBOR_PASS$" if args.suite == "host" else r"^PASS (tiles=|contention )"
        passed = (run.returncode == 0 and re.search(verdict, output, re.M) is not None
                  and not re.search(r"FAIL|MISMATCH|FATAL|ERROR", output))
        results.append(dict(case=case, passed=passed, returncode=run.returncode))
        (args.output / "results.json").write_text(json.dumps(results, indent=2) + "\n")
        print(("PASS " if passed else "FAIL ") + case, flush=True)
    return int(any(not r["passed"] for r in results))


if __name__ == "__main__":
    raise SystemExit(main())
