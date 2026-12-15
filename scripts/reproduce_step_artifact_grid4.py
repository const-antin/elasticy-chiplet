#!/usr/bin/env python3
"""Master reproduction script for the 4 STeP Artifact workloads on Elasticy grid_n=4.

Reproduces placed & routed cycle-accurate DAM Bluesim evaluations for:
  1. single_linear   (Slide 49 & 57: input [M, 256], weight [256, 128], M in 64..8192)
  2. two_linear      (Slide 58 & 61: input [M, 256], w1 [256, 128], w2 [128, 128], M in 64..8192)
  3. gated_mlp       (Slide 62 & 64: input [M, 256], w_gate/up [256, 512], w_down [512, 256], M in 64..1024)
  4. attention_core  (Slide 65 & 67: Q [B, 4, 64], K/V [B, 64, 64], B in 2..4096)

Target Elasticy hardware:
  - Design: monolithic-n4-2x2 (1 chiplet, composite GRID_N=4, 2x2 DAM contexts)
  - Off-chip credits: 2 read credits/cycle, 1 write credit/cycle (refill_period=1)
  - PMU init removal: DAM_MIN_START_CYCLE=1200 (past 1152-cycle TOTAL_VP_SPACE init)
  - Hybrid EDO mode (--edo): local -c/-p (serialized via /tmp/elasticy_symbolica.lock)
    + remote -e on EDO with DAM_BUILD_JOBS=16, unset BLUESPECDIR, CXX=/usr/bin/clang++,
    PATH=/home/hossfeld/gptoss4-prefetch-ab-20261119/tools/bsc/bin:/home/hossfeld/.cargo/bin:/usr/bin:/bin

Examples:
  # Merge existing per-workload CSVs into results/step_artifact_grid4/all_results.csv and audit:
  python3 scripts/reproduce_step_artifact_grid4.py --merge-only

  # Reproduce all 4 workloads in parallel on EDO (reusing local PnR):
  python3 scripts/reproduce_step_artifact_grid4.py --edo --reuse-pnr --min-start-cycle 1200

  # Reproduce a subset locally:
  python3 scripts/reproduce_step_artifact_grid4.py --workloads single_linear two_linear --min-start-cycle 1200
"""

from __future__ import annotations

import argparse
import csv
import os
import re
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path

WORKLOAD_ORDER = ("single_linear", "two_linear", "gated_mlp", "attention_core")

CANONICAL_COLUMNS = [
    "workload",
    "sweep_param",
    "sweep_value",
    "shapes",
    "tile_config",
    "design",
    "read_credits",
    "write_credits",
    "status",
    "cycles",
    "pnr_wirelength",
    "pnr_secs",
    "sim_wall_secs",
    "offchip_read_grants",
    "offchip_write_grants",
    "notes",
]

DEFAULT_EDO_SOCK = "/tmp/codex-edo-isca-padded.sock"
DEFAULT_EDO_HOST = "hossfeld@edo-rhel8.stanford.edu"
DEFAULT_EDO_REPO = "/tmp/hossfeld-step-artifact-grid4"
DEFAULT_EDO_BSC_BIN = "/home/hossfeld/gptoss4-prefetch-ab-20261119/tools/bsc/bin"
DEFAULT_EDO_PYTHON = "/usr/bin/python3.12"

# Per-workload runner CLI flag mappings (each runner uses slightly different flag names)
RUNNER_SPEC = {
    "single_linear": {
        "script": "scripts/eval_step_artifact_single_linear.py",
        "sock_flag": "--edo-socket",
        "has_edo_python": True,
    },
    "two_linear": {
        "script": "scripts/eval_step_artifact_two_linear.py",
        "sock_flag": "--edo-sock",
        "has_edo_python": True,
    },
    "gated_mlp": {
        "script": "scripts/eval_step_artifact_gated_mlp.py",
        "sock_flag": "--edo-sock",
        "has_edo_python": True,
    },
    "attention_core": {
        "script": "scripts/eval_step_artifact_attention_core.py",
        "sock_flag": "--ssh-sock",
        "has_edo_python": False,
    },
}


def find_repo_root() -> Path:
    return Path(__file__).resolve().parent.parent


def resolve_python(repo_root: Path) -> str:
    venv_py = repo_root / ".venv" / "bin" / "python"
    if venv_py.exists():
        return str(venv_py)
    return sys.executable


def build_runner_cmd(workload: str, repo_root: Path, python_bin: str, args: argparse.Namespace) -> list[str]:
    spec = RUNNER_SPEC[workload]
    cmd = [python_bin, str(repo_root / spec["script"])]
    cmd += ["--min-start-cycle", str(args.min_start_cycle)]
    cmd += ["--dam-timeout-secs", str(args.dam_timeout_secs)]
    if args.reuse_pnr:
        cmd.append("--reuse-pnr")
    if args.resume:
        cmd.append("--resume")
    if args.edo:
        cmd += [
            "--edo",
            spec["sock_flag"],
            args.edo_sock,
            "--edo-host",
            args.edo_host,
            "--edo-repo",
            args.edo_repo,
            "--edo-bsc-bin",
            args.edo_bsc_bin,
        ]
        if spec["has_edo_python"]:
            cmd += ["--edo-python", args.edo_python]
    return cmd


def run_workload(workload: str, repo_root: Path, python_bin: str, args: argparse.Namespace) -> tuple[str, int, float]:
    cmd = build_runner_cmd(workload, repo_root, python_bin, args)
    env = os.environ.copy()
    env["PYO3_USE_ABI3_FORWARD_COMPATIBILITY"] = "1"
    env["DAM_MIN_START_CYCLE"] = str(args.min_start_cycle)
    env["DAM_OFFCHIP_READ_REFILL"] = str(args.read_credits)
    env["DAM_OFFCHIP_WRITE_REFILL"] = str(args.write_credits)
    env["DAM_OFFCHIP_REFILL_PERIOD"] = str(args.refill_period)
    env["DAM_MOCK_TENSOR_READS"] = "1"
    env["DAM_MOCK_TENSOR_WRITES"] = "1"
    if args.edo:
        env["DAM_BUILD_JOBS"] = str(args.edo_build_jobs)
    t0 = time.monotonic()
    print(f"[reproduce] launching {workload}: {' '.join(cmd)}", flush=True)
    proc = subprocess.run(cmd, cwd=repo_root, env=env)
    elapsed = time.monotonic() - t0
    print(f"[reproduce] finished {workload}: rc={proc.returncode} ({elapsed:.1f}s)", flush=True)
    return workload, proc.returncode, elapsed


def merge_and_audit(results_dir: Path, out_csv: Path, workloads: list[str], expected_min_start: int) -> bool:
    merged_rows: list[dict[str, str]] = []
    per_workload_counts: dict[str, int] = {}
    status_counts: dict[str, int] = {}
    audit_errors: list[str] = []

    for wl in workloads:
        src = results_dir / f"{wl}.csv"
        if not src.is_file():
            audit_errors.append(f"Missing CSV: {src}")
            continue
        with src.open(newline="", encoding="utf-8") as fh:
            reader = csv.DictReader(fh)
            wl_rows = []
            for row in reader:
                norm = {col: (row.get(col) or "").strip() for col in CANONICAL_COLUMNS}
                wl_rows.append(norm)
            wl_rows.sort(key=lambda r: int(r["sweep_value"]) if r["sweep_value"].isdigit() else 0)
            per_workload_counts[wl] = len(wl_rows)
            merged_rows.extend(wl_rows)

    out_csv.parent.mkdir(parents=True, exist_ok=True)
    with out_csv.open("w", newline="", encoding="utf-8") as fh:
        writer = csv.DictWriter(fh, fieldnames=CANONICAL_COLUMNS)
        writer.writeheader()
        writer.writerows(merged_rows)

    start_re = re.compile(r"(?:start_cycle|start)\s*=\s*(\d+)")
    for row in merged_rows:
        st = row["status"]
        status_counts[st] = status_counts.get(st, 0) + 1
        if st != "ok":
            continue
        label = f"{row['workload']}({row['sweep_param']}={row['sweep_value']})"
        if row["design"] != "monolithic-n4-2x2":
            audit_errors.append(f"{label}: unexpected design={row['design']!r}")
        if row["read_credits"] != "2" or row["write_credits"] != "1":
            audit_errors.append(f"{label}: unexpected credits={row['read_credits']}/{row['write_credits']}")
        for col in ("cycles", "offchip_read_grants", "offchip_write_grants"):
            if not row[col].isdigit() or int(row[col]) <= 0:
                audit_errors.append(f"{label}: invalid {col}={row[col]!r}")
        m = start_re.search(row["notes"])
        if not m or int(m.group(1)) != expected_min_start:
            audit_errors.append(
                f"{label}: expected start_cycle={expected_min_start} in notes, got {row['notes']!r}"
            )

    print(f"\n[merge] wrote {len(merged_rows)} rows -> {out_csv}")
    print(f"[audit] per-workload counts: {per_workload_counts}")
    print(f"[audit] status breakdown:    {status_counts}")
    if audit_errors:
        print(f"[audit] FAILED with {len(audit_errors)} error(s):", file=sys.stderr)
        for err in audit_errors:
            print(f"  - {err}", file=sys.stderr)
        return False
    print("[audit] ALL CHECKS PASSED")
    return True


def parse_args() -> argparse.Namespace:
    p = argparse.ArgumentParser(
        description="Reproduce and/or merge all 4 STeP Artifact workloads on Elasticy grid_n=4 (monolithic-n4-2x2).",
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    p.add_argument(
        "--workloads",
        nargs="+",
        choices=WORKLOAD_ORDER,
        default=list(WORKLOAD_ORDER),
        help="Subset of workloads to run/merge (default: all 4)",
    )
    p.add_argument("--merge-only", action="store_true", help="Only merge existing per-workload CSVs and audit")
    p.add_argument("--sequential", action="store_true", help="Run selected workloads sequentially instead of in parallel")
    p.add_argument("--edo", action="store_true", help="Hybrid mode: local -c/-p + remote -e on EDO")
    p.add_argument("--edo-sock", default=DEFAULT_EDO_SOCK, help=f"SSH ControlMaster socket (default: {DEFAULT_EDO_SOCK})")
    p.add_argument("--edo-host", default=DEFAULT_EDO_HOST, help=f"EDO SSH target (default: {DEFAULT_EDO_HOST})")
    p.add_argument("--edo-repo", default=DEFAULT_EDO_REPO, help=f"Remote repo on EDO (default: {DEFAULT_EDO_REPO})")
    p.add_argument("--edo-bsc-bin", default=DEFAULT_EDO_BSC_BIN, help=f"Remote bsc bin dir (default: {DEFAULT_EDO_BSC_BIN})")
    p.add_argument("--edo-python", default=DEFAULT_EDO_PYTHON, help=f"Remote Python 3.12 path (default: {DEFAULT_EDO_PYTHON})")
    p.add_argument("--edo-build-jobs", type=int, default=16, help="DAM_BUILD_JOBS on EDO for node-cache hit (default: 16)")
    p.add_argument("--min-start-cycle", type=int, default=1200, help="DAM_MIN_START_CYCLE (default: 1200)")
    p.add_argument("--read-credits", type=int, default=2, help="DAM_OFFCHIP_READ_REFILL (default: 2)")
    p.add_argument("--write-credits", type=int, default=1, help="DAM_OFFCHIP_WRITE_REFILL (default: 1)")
    p.add_argument("--refill-period", type=int, default=1, help="DAM_OFFCHIP_REFILL_PERIOD (default: 1)")
    p.add_argument("--dam-timeout-secs", type=int, default=600, help="Per-point DAM timeout in seconds (default: 600)")
    p.add_argument("--reuse-pnr", action="store_true", help="Skip local -c/-p when PackedConfigs.bsv exists")
    p.add_argument("--resume", action="store_true", help="Preserve already-completed ok rows in per-workload CSVs")
    p.add_argument(
        "--results-dir",
        type=Path,
        default=None,
        help="Directory holding per-workload CSVs (default: <repo>/results/step_artifact_grid4)",
    )
    p.add_argument(
        "--out-csv",
        type=Path,
        default=None,
        help="Merged output CSV path (default: <results-dir>/all_results.csv)",
    )
    return p.parse_args()


def main() -> int:
    args = parse_args()
    repo_root = find_repo_root()
    results_dir = args.results_dir or (repo_root / "results" / "step_artifact_grid4")
    out_csv = args.out_csv or (results_dir / "all_results.csv")
    python_bin = resolve_python(repo_root)

    run_ok = True
    if not args.merge_only:
        if args.sequential or len(args.workloads) == 1:
            for wl in args.workloads:
                _, rc, _ = run_workload(wl, repo_root, python_bin, args)
                run_ok = run_ok and (rc == 0)
        else:
            with ThreadPoolExecutor(max_workers=len(args.workloads)) as pool:
                futures = {pool.submit(run_workload, wl, repo_root, python_bin, args): wl for wl in args.workloads}
                for fut in as_completed(futures):
                    _, rc, _ = fut.result()
                    run_ok = run_ok and (rc == 0)

    audit_ok = merge_and_audit(results_dir, out_csv, args.workloads, expected_min_start=args.min_start_cycle)
    return 0 if (run_ok and audit_ok) else 1


if __name__ == "__main__":
    raise SystemExit(main())
