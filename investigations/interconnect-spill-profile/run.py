#!/usr/bin/env python3
"""Run identical native PMU fixtures with bus and mesh response transports."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
from analyze import analyze

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--out", type=Path, required=True)
parser.add_argument("--binary", type=Path)
parser.add_argument("--repeat", action="store_true", help="Match issue 130's repeated buffer")
parser.add_argument("--build-dir", type=Path, help="Reuse BSC's dependency-checked build directory")
parser.add_argument("--expect-pipelined", action="store_true", help="Require consecutive uncontended neighbor responses")
args = parser.parse_args()
root = Path(__file__).resolve().parents[2]
out = args.out.resolve()
out.mkdir(parents=True, exist_ok=True)
top = "PMUNeighborRepeatProfileTest" if args.repeat else "PMUNeighborSpillProfileTest"
inputs = [*root.joinpath("elasticy/src").rglob("*.bsv"), root / f"elasticy/test/{top}.bsv"]
def identity():
    return {str(p.relative_to(root)): hashlib.sha256(p.read_bytes()).hexdigest()
            for p in sorted(inputs)}
before = identity()
binary = args.binary.resolve() if args.binary else out / f"bin/mk{top}_b_sim"
if not args.binary:
    with (out / "build.log").open("w") as log:
        subprocess.run([
            "make", "-C", str(root / "elasticy"), "b_compile_mono", "b_link",
            f"TOPFILE=test/{top}.bsv", f"TOPMODULE=mk{top}",
            "MEMORY_BACKEND=pmu", "BSC_DEFS=-D SIM_SCALAR_BITS=4",
            f"B_SIM_BUILD_DIR={args.build_dir.resolve() if args.build_dir else out / 'bsv'}", f"BIN_DIR={out}/bin",
            "BSC_COMP_FLAGS=-aggressive-conditions -no-warn-action-shadowing -show-schedule -steps 400000000 -steps-max-intervals 80 +RTS -K3G -RTS -cpp",
            "BSC_LINK_FLAGS=-parallel-sim-link 2 -Xc++ -O0",
        ], check=True, stdout=log, stderr=subprocess.STDOUT)
records = []
variants = [("local", ["+local"]), ("bus", []), ("mesh", ["+mesh"])]
if args.repeat:
    variants.append(("mesh-contention", ["+mesh", "+contention"]))
    variants.extend([
        ("mesh-held-response", ["+mesh", "+hold_response"]),
        ("mesh-held-output", ["+mesh", "+stall_output"]),
        ("mesh-held-both", ["+mesh", "+hold_response", "+stall_output"]),
        ("mesh-held-boundary", ["+mesh", "+stall_boundary"]),
        ("mesh-held-boundary-response", ["+mesh", "+stall_boundary", "+hold_response"]),
    ])
for name, flags in variants:
    path = out / f"{name}.log"
    with path.open("w") as log:
        run = subprocess.run([str(binary), *flags], cwd=root / "elasticy",
                             stdout=log, stderr=subprocess.STDOUT, timeout=120)
    if run.returncode:
        raise RuntimeError(f"{name} exited {run.returncode}: {path}")
    result = analyze(path)
    expected_mesh = "1" if "+mesh" in flags else "0"
    expected_local = "1" if "+local" in flags else "0"
    if result["mode"] != [(expected_mesh, expected_local)]:
        raise RuntimeError(f"Wrong native transport mode: {result['mode']}")
    if args.expect_pipelined and name in ("bus", "mesh"):
        for owner, measured in result["per_owner"].items():
            if set(measured["within_page_spacing"]) != {1}:
                raise RuntimeError(f"Neighbor service bubble at owner {owner}: {measured}")
    if args.expect_pipelined and name == "local":
        control = result["local_output"]
        if control["span"] != control["payloads"] or set(control["spacing"]) != {1}:
            raise RuntimeError(f"Local throughput regression: {control}")
    if "held" in name and max(result["remote_output"]["spacing"], default=0) < 128:
        raise RuntimeError(f"Requested backpressure was not exercised: {name}")
    result["variant"] = name
    records.append(result)
    print(name, json.dumps(result["remote_output"]), flush=True)
if identity() != before:
    raise RuntimeError("Hardware changed during profiling")
(out / "results.json").write_text(json.dumps(dict(
    source=before, binary_sha256=hashlib.sha256(binary.read_bytes()).hexdigest(),
    library_sha256=hashlib.sha256(Path(str(binary)+'.so').read_bytes()).hexdigest(),
    cases=records), indent=2) + "\n")
