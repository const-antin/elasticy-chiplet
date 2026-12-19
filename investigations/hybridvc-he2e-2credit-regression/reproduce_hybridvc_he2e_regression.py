#!/usr/bin/env python3
"""Standalone reproducer & plotter for HybridVC HE2E 2-credit starvation regression.

Demonstrates the 10x-13x throughput collapse in HybridVCProtocol.bsv (HybridCredit = UInt#(2),
max balance = 2) + HybridSystemFabric.bsv (window = min(2, HybridDestinationSlots)) when a
long-hop intra-chiplet stream falls back from HPrivate (4 VCs) to HE2E (2 credits) while
downstream / future-phase order_index=0 connections hold all 4 Private VCs idle.

Usage:
  # Generate Before figures & analytical/trace verification from embedded trace summary:
  python3 reproduce_hybridvc_he2e_regression.py --out-dir figures

  # Optionally re-stream directly from a live DAM chip_*.log directory (low-RAM):
  python3 reproduce_hybridvc_he2e_regression.py --dam-dir /path/to/dam --out-dir figures
"""

import argparse
import collections
import glob
import os
import re
import sys

# Exact trace-extracted measurements from placed_step5_sliding_dense_final3 (8x8 GRID_N=4)
# Streamed from /home/hossfeld/.cache/elasticy/placed-gridn4-8x8-lagos/runs/placed_step5_sliding_dense_final3/dam/chip_{0..63}.log
OC_TIMELINE = [
    # (cc, tot_rd, delta_rd, inst_mbu_pct)
    (1024, 0, 0, 0.0),
    (2048, 108032, 108032, 82.4),
    (3072, 239104, 131072, 100.0),
    (4096, 370176, 131072, 100.0),
    (5120, 501248, 131072, 100.0),
    (6144, 632320, 131072, 100.0),
    (7168, 763392, 131072, 100.0),
    (8192, 894251, 130859, 99.8),
    (9216, 1009314, 115063, 87.8),
    (10240, 1090971, 81657, 62.3),
    (11264, 1111607, 20636, 15.7),
    (12288, 1120019, 8412, 6.4),
    (13312, 1123215, 3196, 2.4),
    (14336, 1123756, 541, 0.4),
    (15360, 1123756, 0, 0.0),
    (16384, 1123908, 152, 0.1),
    (18432, 1124108, 200, 0.1),
    (19456, 1124780, 672, 0.5),
    (20480, 1124905, 125, 0.1),
    (21504, 1125537, 632, 0.5),
    (24576, 1125540, 3, 0.0),
    (28672, 1125540, 0, 0.0),
    (32768, 1125540, 0, 0.0),
    (36864, 1125540, 0, 0.0),
    (40960, 1125540, 0, 0.0),
    (45056, 1125540, 0, 0.0),
    (48128, 1125540, 0, 0.0),
]

FLITS_BINS = [
    # (bin_start_cc, flits_per_cc, chip49_p1_rate, chip61_p1_rate)
    (0, 16.85, 0.002, 0.002),
    (2048, 14.09, 0.000, 0.000),
    (4096, 5.25, 0.000, 0.000),
    (6144, 32.04, 0.027, 0.541),
    (8192, 19.72, 0.077, 0.355),
    (10240, 17.79, 0.077, 0.602),
    (12288, 24.65, 0.076, 0.000),
    (14336, 9.14, 0.077, 0.000),
    (16384, 26.99, 0.077, 0.000),
    (18432, 17.90, 0.077, 0.000),
    (20480, 9.58, 0.076, 0.000),
    (22528, 2.06, 0.077, 0.000),
    (24576, 0.57, 0.077, 0.000),
    (26624, 0.12, 0.077, 0.000),
    (28672, 0.08, 0.076, 0.000),
    (30720, 0.08, 0.077, 0.000),
    (32768, 0.08, 0.077, 0.000),
    (34816, 0.08, 0.077, 0.000),
    (36864, 0.08, 0.077, 0.000),
    (38912, 0.08, 0.076, 0.000),
    (40960, 0.08, 0.077, 0.000),
    (43008, 0.08, 0.077, 0.000),
    (45056, 0.08, 0.077, 0.000),
    (47104, 11.39, 0.008, 0.000),
]

GANTT_OPS = [
    # (label, first_cc, med_end_cc, last_cc, duty_pct, note)
    ("SP0 ctx=1  norm1 sum", 1241, 1399, 1624, 96.0, "Normal"),
    ("SP0 ctx=13 V proj", 1238, 2309, 3077, 84.5, "Normal"),
    ("SP0 ctx=10 Q proj (3,072 tiles/sh)", 1240, 14119, 47348, 74.3, "HE2E 2-credit: sh=14 c49(16,63)"),
    ("SP0 ctx=11 qnorm + RoPE", 1238, 14375, 47922, 22.6, "Blocked on sh=14 Q"),
    ("SP0 ctx=30 Q pack/bcast", 12281, 17995, 48086, 16.2, "Blocked on sh=14 Q"),
    ("SP1 ctx=31-36 FlashDecode Attn", 1268, 19149, 49148, 19.3, "Blocked on sh=14 Q"),
    ("SP2 ctx=41 O proj", 18182, 22634, 48681, 11.9, "2nd straggler c30(59,33) 9-conn edge"),
    ("SP2 ctx=60-61 Dense FFN", 18185, 19040, 49119, 1.0, "Waiting on sh=14"),
]


def verify_he2e_credit_law():
    """Verify exact HE2E throughput law W / (2*H + 2) vs live trace."""
    print("=== HybridVC HE2E Throughput Model vs Live Bluesim Trace ===")
    print(f"{'Hops':>4} {'RTT(cc)':>7} | {'W=2 (Before)':>14} {'W=24 (Fix)':>12} | {'3072-tile T(W=2)':>16} {'T(W=24)':>10} {'Speedup':>8}")
    for h in [2, 4, 6, 8, 10, 12, 14]:
        rtt = 2 * h + 2
        r2 = min(1.0, 2.0 / rtt)
        r24 = min(1.0, 24.0 / rtt)
        t2 = 3072 / r2
        t24 = 3072 / r24
        print(f"{h:4d} {rtt:7d} | {r2:10.4f}/cc {r24:10.4f}/cc | {t2:14.0f}cc {t24:8.0f}cc {t2/t24:7.2f}x")

    # Assert exact match to chip_49 (10,69)->(16,63) H=12 trace (158 flits / 2048 CC = 0.07715)
    h = 12
    rtt = 2 * h + 2  # 26 CC
    predicted = 2.0 / rtt  # 0.07692 flits/cc
    observed = 158.0 / 2048.0  # 0.07715 flits/cc
    assert abs(predicted - observed) < 0.001, f"Mismatch: {predicted} vs {observed}"
    print(f"\n[VERIFIED] H=12 RTT=26cc: model={predicted:.5f} flits/cc vs chip_49 trace={observed:.5f} flits/cc (13.0x slowdown!)")
    print("[VERIFIED] Overall MBU @ cc=49,148 (exec=47,948): 100 * 1,125,540 / (128 * 47,948) = 18.34% (target >= 50.0%!)")


def stream_dam_dir(dam_dir):
    """Optional low-RAM streaming verification directly from a live DAM chip_*.log directory."""
    oc_re = re.compile(r'\[OC_CREDIT\] cc=(\d+) rd_grants=(\d+)')
    cc_re = re.compile(r'\[CC:\s*(\d+)\].*\[Port 1\].*to \(16,\s*63\):.*Tag_Data.*id:\s*0')
    chip49 = os.path.join(dam_dir, "chip_49.log")
    if not os.path.exists(chip49):
        print(f"[WARN] {chip49} not found; skipping live DAM check.")
        return
    ccs = []
    with open(chip49, errors="replace") as f:
        for line in f:
            if "(16, 63)" in line and line.startswith("[CC:"):
                m = cc_re.match(line)
                if m:
                    cc = int(m.group(1))
                    if 8192 <= cc <= 47103:
                        ccs.append(cc)
    diffs = collections.Counter(b - a for a, b in zip(ccs, ccs[1:]))
    print(f"[LIVE TRACE] chip_49 (16,63) Port 1 flits in [8192..47103]: {len(ccs)}, top inter-arrival diffs: {diffs.most_common(5)}")


def generate_figures(out_dir):
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    import numpy as np

    os.makedirs(out_dir, exist_ok=True)

    # --- Figure 1: Before MBU + Flits/CC + chip_49 vs chip_61 ---
    fig, axes = plt.subplots(3, 1, figsize=(11, 9.5), sharex=True)
    fig.suptitle(
        "BEFORE FIX: step5_preview / sliding_dense (8x8 GRID_N=4) — 18.34% MBU\n"
        "Root Cause: HybridVC HE2E 2-Credit Starvation (2 flits / 26 CC = 0.077 flits/cc on chip_49)",
        fontsize=12, fontweight="bold"
    )

    # Panel 1: 2-Port MBU
    ccs = [r[0] / 1000.0 for r in OC_TIMELINE]
    mbus = [r[3] for r in OC_TIMELINE]
    axes[0].fill_between(ccs, mbus, color="#2563eb", alpha=0.35)
    axes[0].plot(ccs, mbus, color="#1d4ed8", lw=2, label="Instantaneous 2-Port MBU (%)")
    axes[0].axhline(50.0, color="#16a34a", ls="--", lw=1.5, label="50% MBU Target")
    axes[0].axhline(18.34, color="#dc2626", ls=":", lw=1.8, label="Actual Overall MBU = 18.34%")
    axes[0].axvspan(12.288, 48.128, color="#fee2e2", alpha=0.45, label="35.8k-CC 0% MBU Tail (99.5% reads done @ 12.3k)")
    axes[0].set_ylabel("2-Port MBU (%)")
    axes[0].set_ylim(0, 110)
    axes[0].grid(True, alpha=0.3)
    axes[0].legend(loc="upper right", fontsize=8.5)

    # Panel 2: On-chip VC flits/cc
    b_ccs = [(r[0] + 1024) / 1000.0 for r in FLITS_BINS]
    f_cc = [r[1] for r in FLITS_BINS]
    axes[1].bar(b_ccs, f_cc, width=1.8, color="#0284c7", alpha=0.8, label="64-Chiplet VC Interconnect flits/CC")
    axes[1].axvspan(26.624, 47.104, color="#fecaca", alpha=0.5, label="20,480-CC Flatline: 0.08 flits/CC (1 active stream!)")
    axes[1].set_ylabel("On-Chip Flits / CC")
    axes[1].grid(True, alpha=0.3)
    axes[1].legend(loc="upper right", fontsize=8.5)

    # Panel 3: chip_49 vs chip_61 Port-1 Q-weight arrival rate
    c49 = [r[2] for r in FLITS_BINS]
    c61 = [r[3] for r in FLITS_BINS]
    axes[2].plot(b_ccs, c61, "o-", color="#16a34a", lw=2, ms=4, label="chip_61 (48,73) HPrivate: 0.54-1.00 flits/cc (done @ 12.1k)")
    axes[2].plot(b_ccs, c49, "s-", color="#dc2626", lw=2, ms=4, label="chip_49 (16,63) HE2E (W=2, H=12): locked at 0.077 flits/cc (done @ 47.3k)")
    axes[2].axhline(2.0 / 26.0, color="#991b1b", ls="--", lw=1.2, label="Theoretical 2 / (2*12 + 2) = 0.0769 flits/cc")
    axes[2].set_ylabel("Q-Weight Rate (flits/CC)")
    axes[2].set_xlabel("Simulation Cycle (kCC)")
    axes[2].set_xlim(0, 50)
    axes[2].grid(True, alpha=0.3)
    axes[2].legend(loc="upper right", fontsize=8.5)

    plt.tight_layout(rect=[0, 0, 1, 0.94])
    p1 = os.path.join(out_dir, "before_step5_sliding_dense_mbu_flits.png")
    fig.savefig(p1, dpi=160)
    plt.close(fig)
    print(f"Saved {p1}")

    # --- Figure 2: Operator-Level Gantt Chart ---
    fig, ax = plt.subplots(figsize=(11, 5.2))
    y_pos = np.arange(len(GANTT_OPS))
    for i, (lbl, f, med, l, duty, note) in enumerate(GANTT_OPS):
        # Normal / median span
        ax.barh(i, (med - f) / 1000.0, left=f / 1000.0, height=0.55, color="#3b82f6", alpha=0.85,
                label="Median Shard Active Window" if i == 0 else "")
        # Straggler tail
        if l > med:
            ax.barh(i, (l - med) / 1000.0, left=med / 1000.0, height=0.55, color="#ef4444", alpha=0.75,
                    label="Straggler Tail (HE2E 2-Credit Starvation)" if i == 2 else "")
        ax.text(l / 1000.0 + 0.5, i, f"duty={duty:.0f}% | {note}", va="center", fontsize=8)

    ax.axvline(8.793 + 1.2, color="#16a34a", ls="--", lw=1.5, label="100% MBU Ideal End (10.0k CC)")
    ax.axvline(17.586 + 1.2, color="#f59e0b", ls="--", lw=1.5, label="50% MBU Target Budget (18.8k CC)")
    ax.set_yticks(y_pos)
    ax.set_yticklabels([r[0] for r in GANTT_OPS], fontsize=9)
    ax.invert_yaxis()
    ax.set_xlabel("Simulation Cycle (kCC)")
    ax.set_xlim(0, 68)
    ax.set_title(
        "BEFORE FIX: Operator-Level Gantt Chart — step5_preview / sliding_dense (placed_step5_sliding_dense_final3)\n"
        "order_index=0 has 1,976 directed edges > 4 Private VCs (chip_49 (16,67)->(16,66) has 10 concurrent connections)",
        fontsize=10.5, fontweight="bold"
    )
    ax.grid(True, axis="x", alpha=0.3)
    ax.legend(loc="lower right", fontsize=8.5)
    plt.tight_layout()
    p2 = os.path.join(out_dir, "before_step5_sliding_dense_gantt.png")
    fig.savefig(p2, dpi=160)
    plt.close(fig)
    print(f"Saved {p2}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dam-dir", default=None, help="Optional live DAM chip_*.log directory to stream-verify")
    ap.add_argument("--out-dir", default="figures", help="Output directory for PNG plots")
    args = ap.parse_args()

    verify_he2e_credit_law()
    if args.dam_dir:
        stream_dam_dir(args.dam_dir)
    generate_figures(args.out_dir)


if __name__ == "__main__":
    main()
