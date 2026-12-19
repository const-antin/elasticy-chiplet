#!/usr/bin/env python3
"""Strictly line-streaming (<20 MB RAM) repro & characterization analyzer for:
  1. Neighbor-spill read-back cliff (BSV_PMU.bsv sharedReadSlots=4 + vpLocSamePage)
  2. Unconstrained HBM prefetch starvation of critical-path readers (OffChipCredit / ChipletReadFabric)
  3. Duplicate neighbor eviction membership panic (BSV_PMU.bsv phase5_noc_receive_store)

Usage:
  python3 scripts/repro_pmu_spill_and_hbm_arb.py /path/to/chip_0.log [--rmu "RMU[6,0]"]
"""

import argparse
import re
import sys

OC_RE = re.compile(r"\[OC_CREDIT\]\s+cc=(\d+)\s+rd_grants=(\d+)\s+rd_stalls=(\d+)\s+wr_grants=(\d+)")
RMU_RE = re.compile(r"(RMU\[\d+,\d+\]).*DATA_OUT.*?cc=(\d+)|^\[(\d+)\].*(RMU\[\d+,\d+\]).*DATA_OUT")
DUP_EVICT_RE = re.compile(r"duplicate neighbor eviction membership", re.IGNORECASE)


def analyze(log_path: str, target_rmu: str) -> None:
    rmu_ccs: list[int] = []
    last_oc = None
    first_nonzero_oc = None
    dup_evict_hits = 0

    with open(log_path, "r", errors="replace") as fh:
        for line in fh:
            if DUP_EVICT_RE.search(line):
                dup_evict_hits += 1
            if "[OC_CREDIT]" in line:
                m = OC_RE.search(line)
                if m:
                    rec = tuple(int(m.group(i)) for i in range(1, 5))
                    if first_nonzero_oc is None and rec[1] > 0:
                        first_nonzero_oc = rec
                    last_oc = rec
            if target_rmu in line and "DATA_OUT" in line:
                m = RMU_RE.search(line)
                if m:
                    cc = int(m.group(2)) if m.group(2) else int(m.group(3)) // 10
                    rmu_ccs.append(cc)

    print(f"=== Repro Characterization: {log_path} (target={target_rmu}) ===")
    if first_nonzero_oc and last_oc:
        print(f"OC_CREDIT first nonzero: cc={first_nonzero_oc[0]} rd_grants={first_nonzero_oc[1]}")
        print(f"OC_CREDIT final:         cc={last_oc[0]} rd_grants={last_oc[1]} rd_stalls={last_oc[2]} wr_grants={last_oc[3]}")
    print(f"Duplicate neighbor eviction membership errors: {dup_evict_hits}")
    print(f"{target_rmu} DATA_OUT tiles observed: {len(rmu_ccs)}")

    if len(rmu_ccs) >= 10:
        print(f"  First tile cc: {rmu_ccs[0]}, tile #5 cc: {rmu_ccs[4]}")
    if len(rmu_ccs) >= 1024:
        local_dt = max(1, rmu_ccs[1023] - rmu_ccs[4])
        print(f"  Regime 2 (local SRAM tiles #5..#1023): {1019} tiles / {local_dt} cc = {1019 / local_dt:.3f} tiles/cc")
    if len(rmu_ccs) > 1024:
        spill_n = len(rmu_ccs) - 1024
        spill_dt = max(1, rmu_ccs[-1] - rmu_ccs[1023])
        print(f"  Regime 3 (neighbor spill tiles #1024..#{len(rmu_ccs)-1}): {spill_n} tiles / {spill_dt} cc = {spill_n / spill_dt:.3f} tiles/cc")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("log_path", help="Path to Placed DAM chip_0.log")
    ap.add_argument("--rmu", default="RMU[6,0]", help="Target RMU tag (default: RMU[6,0])")
    args = ap.parse_args()
    analyze(args.log_path, args.rmu)
    return 0


if __name__ == "__main__":
    sys.exit(main())
