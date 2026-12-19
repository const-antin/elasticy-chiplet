#!/usr/bin/env python3
"""Standalone reproduction & trace audit for BSV_PMU neighbor-PMU stop-and-wait regression.

Checks:
  1. Static RTL check on hardware/src/SMU/BSV_PMU.bsv for:
     - `shared_remote_read` single-neighbor stop-and-wait guard (serializes
       multi-neighbor QueuedIOPrefetch reads to 4 flits / 19-29 CC = 0.15-0.21 fl/cc).
  2. Optional streaming trace audit on a placed 8x8 DAM run directory (`--run-dir`),
     computing 2-port peak MBU (`100 * rd_grants / (128 * exec_cycles)`),
     `neighbor_store_tiles` spill ratio, and local->neighbor burst-gap collapse.

Usage:
  python3 scripts/reproduce_pmu_shared_remote_read_regression.py
  python3 scripts/reproduce_pmu_shared_remote_read_regression.py \\
      --run-dir /home/hossfeld/.cache/elasticy/placed-gridn4-8x8-edo/runs/placed_mimo26_global_dense_final4
"""

import argparse
import json
import os
import re
import sys
from pathlib import Path


def check_rtl(repo_root: Path) -> bool:
    pmu_path = repo_root / "hardware" / "src" / "SMU" / "BSV_PMU.bsv"
    if not pmu_path.exists():
        print(f"[ERROR] Missing {pmu_path}", file=sys.stderr)
        return False

    text = pmu_path.read_text(errors="replace")
    has_same_page_guard = "vpLocSamePage(sharedRemoteAddress(shared_issue),shared_expected.first)" in text
    has_same_xy_guard = (
        "sharedRemoteAddress(shared_issue).x==shared_expected.first.x" in text
        and "sharedRemoteAddress(shared_issue).y==shared_expected.first.y" in text
    )
    has_single_dest_guard = has_same_page_guard or has_same_xy_guard
    print(f"[RTL] {pmu_path}")
    print(
        f"  shared_remote_read stop-and-wait guard "
        f"(same_page={has_same_page_guard}, same_xy={has_same_xy_guard}): "
        f"{'PRESENT (REGRESSION)' if has_single_dest_guard else 'FIXED (PIPELINED ROB)'}"
    )
    return has_single_dest_guard


def audit_run_dir(run_dir: Path) -> None:
    report_path = run_dir / "dam" / "report.json"
    report = json.loads(report_path.read_text())
    exec_cycles = int(report["execution_cycles"])
    oc_re = re.compile(r"\[OC_CREDIT\] cc=(\d+) rd_grants=(\d+) rd_stalls=(\d+)")

    total_rd = 0
    neigh_store = 0
    local_store = 0
    evictions = 0
    for idx in range(64):
        log_path = run_dir / "dam" / f"chip_{idx}.log"
        if not log_path.exists():
            continue
        last_rd = 0
        with log_path.open("r", errors="replace") as f:
            for line in f:
                if line.startswith("[OC_CREDIT]"):
                    m = oc_re.match(line)
                    if m:
                        last_rd = int(m.group(2))
                elif line.startswith("MEMORY_TRAFFIC "):
                    try:
                        d = json.loads(line[15:])
                        neigh_store += int(d.get("neighbor_store_tiles", 0))
                        local_store += int(d.get("local_store_tiles", 0))
                        evictions += int(d.get("evictions", 0))
                    except Exception:
                        pass
        total_rd += last_rd

    mbu = 100.0 * total_rd / (128.0 * exec_cycles) if exec_cycles > 0 else 0.0
    ideal_cc = total_rd / 128.0
    spill_pct = 100.0 * neigh_store / max(1, neigh_store + local_store)
    print(f"\n[TRACE] {run_dir}")
    print(f"  exec_cycles          = {exec_cycles:,} (ideal 100% MBU = {ideal_cc:,.0f} cc)")
    print(f"  total_rd_grants      = {total_rd:,}")
    print(f"  2-port MBU           = {mbu:.2f}% (target >= 50.00%)")
    print(
        f"  neighbor_store_tiles = {neigh_store:,} ({spill_pct:.1f}% of buffered tiles; "
        f"local_store={local_store:,}, evictions={evictions:,})"
    )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--run-dir", type=Path, default=None, help="Optional DAM run directory to stream-audit")
    args = parser.parse_args()

    repo_root = Path(__file__).resolve().parent.parent
    regression_present = check_rtl(repo_root)
    if args.run_dir is not None:
        audit_run_dir(args.run_dir)
    return 1 if regression_present else 0


if __name__ == "__main__":
    sys.exit(main())
