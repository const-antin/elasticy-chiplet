#!/usr/bin/env python3
"""
End-to-end flow orchestrator for STeP → hwsim → elasticy.

Flags (combine freely, no flags = run all):
  -c  compile    STeP program → graph.pb + .npy tensors
  -s  simulate   Run step_perf golden simulation → golden.json
  -p  pnr        hwsim place-and-route → PackedConfigs.bsv
  -d  dfsim      Enable DAM dataflow simulation during PnR
  -x  hex        Convert .npy → .hex for elasticy IO
  -e  elasticy   Run Bluesim (Phase A: instructions.hex, Phase B: full system)

Examples:
  python3 scripts/run_flow.py tiny_linear          # full flow
  python3 scripts/run_flow.py tiny_linear -cs      # compile + simulate only
  python3 scripts/run_flow.py tiny_linear -pe      # PnR + elasticy only
  python3 scripts/run_flow.py tiny_linear -cspxe   # everything explicit
"""

from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent


def run(cmd: list[str], cwd: Path | None = None, env: dict | None = None) -> int:
    """Run a subprocess, streaming output. Returns exit code."""
    merged_env = {**os.environ, **(env or {})}
    print(f"  $ {' '.join(cmd)}")
    result = subprocess.run(cmd, cwd=cwd, env=merged_env)
    if result.returncode != 0:
        print(f"  FAILED (exit {result.returncode})", file=sys.stderr)
    return result.returncode


def step_tl_env() -> dict:
    """Extra env vars for step_tl Python imports."""
    st = REPO_ROOT / "step_tl" / "src"
    paths = [str(st), str(st / "step_py"), str(st / "sim"), str(st / "proto")]
    existing = os.environ.get("PYTHONPATH", "")
    return {"PYTHONPATH": ":".join(paths + ([existing] if existing else []))}


def stage_compile(program: str, out_dir: Path, seed: int) -> bool:
    """Stage -c: compile STeP program to .pb + .npy."""
    print("\n[stage: compile]")
    rc = run(
        [sys.executable, str(REPO_ROOT / "scripts" / "build_and_simulate.py"),
         program, "--out-dir", str(out_dir), "--seed", str(seed)],
        env=step_tl_env(),
    )
    return rc == 0


def stage_simulate(program: str, out_dir: Path, seed: int) -> bool:
    """Stage -s: run step_perf golden simulation."""
    print("\n[stage: simulate]")
    rc = run(
        [sys.executable, str(REPO_ROOT / "scripts" / "build_and_simulate.py"),
         program, "--out-dir", str(out_dir), "--seed", str(seed), "--simulate"],
        env=step_tl_env(),
    )
    return rc == 0


def stage_pnr(out_dir: Path, dfsim: bool) -> bool:
    """Stage -p: hwsim place-and-route."""
    print("\n[stage: place-and-route]")
    config_path = out_dir / "config.json"
    if not config_path.exists():
        print(f"  error: {config_path} missing (run -c first)", file=sys.stderr)
        return False
    config = json.loads(config_path.read_text())
    stem = config["stem"]
    pb_path = out_dir / f"{stem}.pb"
    if not pb_path.exists():
        print(f"  error: {pb_path} missing (run -c first)", file=sys.stderr)
        return False

    hwsim_out = out_dir / "hwsim"
    hwsim_out.mkdir(parents=True, exist_ok=True)

    cmd = [
        "cargo", "run", "--bin", "pnr", "-p", "hwsim", "--",
        "--pb", str(pb_path),
        "--out-dir", str(hwsim_out),
    ]
    if dfsim:
        cmd.append("--dfsim")

    rc = run(cmd, cwd=REPO_ROOT / "hwsim")
    return rc == 0


def stage_hex(out_dir: Path) -> bool:
    """Stage -x: convert .npy to .hex."""
    print("\n[stage: hex-convert]")
    rc = run(
        [sys.executable, str(REPO_ROOT / "scripts" / "npy_to_hex.py"),
         "--npy-dir", str(out_dir), "--out-dir", str(out_dir)],
    )
    return rc == 0


def stage_elasticy(out_dir: Path) -> bool:
    """Stage -e: run elasticy Bluesim (Phase A + Phase B)."""
    print("\n[stage: elasticy]")
    hwsim_out = out_dir / "hwsim"
    packed_bsv = hwsim_out / "PackedConfigs.bsv"
    if not packed_bsv.exists():
        print(f"  error: {packed_bsv} missing (run -p first)", file=sys.stderr)
        return False

    elasticy_dir = REPO_ROOT / "elasticy"

    # Phase A: generate instructions.hex
    print("  Phase A: generating instructions.hex")
    rc = run(
        ["make", "lightning",
         f"TOPFILE={packed_bsv}",
         "TOPMODULE=mkPackedConfigsSmoke"],
        cwd=elasticy_dir,
        env={"LC_ALL": "C", "LANG": "C"},
    )
    if rc != 0:
        return False

    # Phase B: full system simulation
    print("  Phase B: full system simulation")
    rc = run(
        ["make", "b_sim",
         "TOPFILE=src/System/ModernHeteroSystem.bsv",
         "TOPMODULE=mkModernHeteroSystemTest"],
        cwd=elasticy_dir,
        env={"LC_ALL": "C", "LANG": "C"},
    )
    return rc == 0


def main() -> None:
    parser = argparse.ArgumentParser(
        description="End-to-end STeP → hwsim → elasticy flow",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=__doc__,
    )
    parser.add_argument("program", help="Module name under example/programs/")
    parser.add_argument("-c", action="store_true", help="compile: STeP → .pb + .npy")
    parser.add_argument("-s", action="store_true", help="simulate: step_perf golden sim")
    parser.add_argument("-p", action="store_true", help="pnr: hwsim place-and-route")
    parser.add_argument("-d", action="store_true", help="dfsim: DAM dataflow sim in PnR")
    parser.add_argument("-x", action="store_true", help="hex: .npy → .hex conversion")
    parser.add_argument("-e", action="store_true", help="elasticy: Bluesim simulation")
    parser.add_argument("--seed", type=int, default=42, help="RNG seed (default: 42)")
    parser.add_argument("--out-dir", type=Path, default=None, help="Output directory")
    args = parser.parse_args()

    out_dir = args.out_dir or (REPO_ROOT / "example" / "out" / args.program)

    # No flags = run all (except -d which is opt-in)
    run_all = not any([args.c, args.s, args.p, args.x, args.e])

    ok = True

    if run_all or args.c:
        ok = stage_compile(args.program, out_dir, args.seed) and ok

    if run_all or args.s:
        ok = stage_simulate(args.program, out_dir, args.seed) and ok

    if run_all or args.p:
        ok = stage_pnr(out_dir, dfsim=(run_all and args.d) or args.d) and ok

    if run_all or args.x:
        ok = stage_hex(out_dir) and ok

    if run_all or args.e:
        ok = stage_elasticy(out_dir) and ok

    if ok:
        print(f"\nAll stages completed successfully → {out_dir}")
    else:
        print("\nSome stages failed.", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
