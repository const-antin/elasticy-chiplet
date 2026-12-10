#!/usr/bin/env python3
"""Compare identical nonuniform-data fixtures against an unchanged pre-fix tree.

Build PMUStorageThroughputTest in both trees first with SIM_SCALAR_BITS=4.
The baseline must be an unpatched main checkout, not PR 76.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess


def run(root, flags, log_path, module):
    exe = root / f"build/bin/mk{module}_b_sim"
    proc = subprocess.run([str(exe), *flags], capture_output=True, text=True, timeout=120)
    log = proc.stdout + proc.stderr
    log_path.write_text(log)
    if proc.returncode or "PASS:" not in log or re.search(r"FAIL|FATAL|Error:", log):
        raise RuntimeError(f"Simulation failed: {log_path}")
    rows = [dict((k, int(v)) for k, v in re.findall(r"(\w+)=(\d+)", line))
            for line in log.splitlines() if line.startswith("RESULT:")]
    if len(rows) != 3:
        raise RuntimeError(f"Missing reconfiguration epochs: {log_path}")
    for row in rows:
        row["read_rate"] = row["count"] / (row["last"] - row["first"] + 1)
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, required=True, help="Unmodified elasticy/ directory")
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    args.output.mkdir(parents=True, exist_ok=False)
    modules = ("PMUStorageThroughputTest", "PMUSmallAccumSweepTest")
    for module in modules:
        fixture = f"test/{module}.bsv"
        if (root / fixture).read_bytes() != (args.baseline / fixture).read_bytes():
            raise RuntimeError("Baseline and candidate fixtures differ")
    source_hashes = {label: {str(p.relative_to(tree)): hashlib.sha256(p.read_bytes()).hexdigest()
                           for p in sorted((tree / "src").rglob("*.bsv"))}
                     for label, tree in (("baseline", args.baseline), ("candidate", root))}
    (args.output / "provenance.json").write_text(json.dumps(dict(
        fixture_sha256={m: hashlib.sha256((root / "test" / (m + ".bsv")).read_bytes()).hexdigest() for m in modules},
        source_sha256=source_hashes,
        build_flags="-D SIM_SCALAR_BITS=4",
        artifact_sha256={label: {name: hashlib.sha256((tree / "build/bin" / name).read_bytes()).hexdigest()
                                for name in ("mk" + m + suffix for m in modules for suffix in ("_b_sim", "_b_sim.so"))}
                         for label, tree in (("baseline", args.baseline), ("candidate", root))}), indent=2) + "\n")
    results = []
    for mode, sizes in (("ordinary", (2, 4, 8, 9, 16, 32, 64, 128, 256)),
                        ("repeat", (2, 4, 8, 16, 128)),
                        ("scalar-accum", (2, 4, 8, 16))):
        for n in sizes:
            name = f"{mode}-n{n}"
            flags = [f"+n{n}", "+slots2"] + (["+disabled"] if n > 8 else []) + (["+repeat"] if mode == "repeat" else [])
            module = "PMUSmallAccumSweepTest" if mode == "scalar-accum" else "PMUStorageThroughputTest"
            before = run(args.baseline, flags, args.output / (name + "-baseline.log"), module)
            after = run(root, flags, args.output / (name + "-candidate.log"), module)
            ratios = [a["read_rate"] / b["read_rate"] for a, b in zip(after, before)]
            passed = min(ratios) >= 0.99
            results.append(dict(name=name, passed=passed, baseline=before, candidate=after,
                                min_throughput_ratio=min(ratios)))
            (args.output / "results.json").write_text(json.dumps(results, indent=2) + "\n")
            print(f"{'PASS' if passed else 'FAIL'} {name}: {before[0]['read_rate']:.6f} -> "
                  f"{after[0]['read_rate']:.6f}; worst ratio {min(ratios):.6f}", flush=True)
    return int(any(not row["passed"] for row in results))


if __name__ == "__main__":
    raise SystemExit(main())
