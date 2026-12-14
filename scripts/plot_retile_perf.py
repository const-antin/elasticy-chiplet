#!/usr/bin/env python3
"""Parse PMURetileTransposeTest & PMUMoEAblationTest Bluesim logs and render
performance visualizations (cycles, speedup, and streaming II) for CI artifacts.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path


def parse_logs(retile_log: Path, ablation_log: Path) -> dict:
    metrics: dict = {"retile_transpose": {}, "moe_ablation": {}}

    if retile_log.is_file():
        text = retile_log.read_text(errors="replace")
        m = re.search(
            r"PASS RETILE_TRANSPOSE"
            r"\s+reblock_32tiles_cycles=(\d+)"
            r"\s+gaps_gt1=(\d+)"
            r"\s+accum4_cycles=(\d+)"
            r"\s+split8_cycles=(\d+)"
            r"\s+long2048_512tiles_cycles=(\d+)"
            r"\s+long_gaps_gt1=(\d+)"
            r"\s+unblock2048_128tiles_cycles=(\d+)"
            r"\s+unblock_gaps_gt1=(\d+)",
            text,
        )
        if m:
            vals = list(map(int, m.groups()))
            metrics["retile_transpose"] = {
                "reblock_32tiles_cycles": vals[0],
                "reblock_32tiles_gaps_gt1": vals[1],
                "accum4_cycles": vals[2],
                "split8_cycles": vals[3],
                "long2048_512tiles_cycles": vals[4],
                "long2048_gaps_gt1": vals[5],
                "unblock2048_128tiles_cycles": vals[6],
                "unblock2048_gaps_gt1": vals[7],
            }

    if ablation_log.is_file():
        text = ablation_log.read_text(errors="replace")
        m = re.search(
            r"PASS MOE_ABLATION"
            r"\s+old_split16to1=(\d+)"
            r"\s+old_accum1to16=(\d+)"
            r"\s+new_reblock=(\d+)"
            r"\s+new_unblock=(\d+)",
            text,
        )
        if m:
            osplit, oaccum, nreb, nunb = map(int, m.groups())
            metrics["moe_ablation"] = {
                "old_split16to1_cycles": osplit,
                "old_accum1to16_cycles": oaccum,
                "new_reblock_cycles": nreb,
                "new_unblock_cycles": nunb,
                "split_to_reblock_speedup": round(osplit / nreb, 3) if nreb else None,
                "accum_to_unblock_speedup": round(oaccum / nunb, 3) if nunb else None,
            }

    return metrics


def render_plots(metrics: dict, out_png: Path) -> None:
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    import numpy as np

    rt = metrics.get("retile_transpose", {})
    ab = metrics.get("moe_ablation", {})

    fig, axes = plt.subplots(1, 3, figsize=(16.5, 5.2), dpi=160)
    fig.patch.set_facecolor("#ffffff")
    fig.suptitle(
        "Elasticy PMU Fast Transpose Buffer (RetileTranspose) — Bluesim Performance & II",
        fontsize=13,
        fontweight="bold",
        y=0.98,
    )

    # Panel 1: MoE Ablation (Old 1-row beat vs New Reblock/Unblock)
    ax0 = axes[0]
    if ab:
        labels = ["Split 16→1\nvs Reblock", "Accum 1→16\nvs Unblock"]
        old_vals = [ab["old_split16to1_cycles"], ab["old_accum1to16_cycles"]]
        new_vals = [ab["new_reblock_cycles"], ab["new_unblock_cycles"]]
        x = np.arange(len(labels))
        w = 0.34
        b1 = ax0.bar(x - w / 2, old_vals, w, label="Old (1-row beat)", color="#d95f02")
        b2 = ax0.bar(x + w / 2, new_vals, w, label="New (RetileTranspose)", color="#1b9e77")
        for bar in b1:
            h = bar.get_height()
            ax0.text(bar.get_x() + bar.get_width() / 2, h + 40, f"{int(h)}", ha="center", va="bottom", fontsize=9)
        for idx, bar in enumerate(b2):
            h = bar.get_height()
            sp = old_vals[idx] / h if h else 0.0
            ax0.text(
                bar.get_x() + bar.get_width() / 2,
                h + 40,
                f"{int(h)}\n({sp:.2f}×)",
                ha="center",
                va="bottom",
                fontsize=9,
                fontweight="bold",
                color="#0f6b4e",
            )
        ax0.set_xticks(x)
        ax0.set_xticklabels(labels, fontsize=9.5)
        ax0.set_ylabel("Cycles (lower is better)")
        ax0.set_title("MoE 16×2048 Retile Ablation", fontsize=11, fontweight="bold")
        ax0.set_ylim(0, max(old_vals) * 1.22)
        ax0.grid(axis="y", linestyle="--", alpha=0.35)
        ax0.legend(frameon=False, fontsize=8.5, loc="upper right")
    else:
        ax0.text(0.5, 0.5, "No MoE ablation data", ha="center", va="center")
        ax0.set_title("MoE 16×2048 Retile Ablation")

    # Panel 2: Per-mode PMU RetileTranspose cycle breakdown
    ax1 = axes[1]
    if rt:
        op_labels = [
            "Split 16→8\n(2 tiles)",
            "Accum 4→16\n(1+1 tiles)",
            "Reblock\n(32 tiles)",
            "Unblock 2048\n(128 tiles)",
            "Reblock 2048\n(512 tiles)",
        ]
        op_cycles = [
            rt["split8_cycles"],
            rt["accum4_cycles"],
            rt["reblock_32tiles_cycles"],
            rt["unblock2048_128tiles_cycles"],
            rt["long2048_512tiles_cycles"],
        ]
        colors = ["#386cb0", "#7570b3", "#1b9e77", "#2b8cbe", "#0868ac"]
        y = np.arange(len(op_labels))
        bars = ax1.barh(y, op_cycles, color=colors, height=0.58)
        for bar in bars:
            w_val = bar.get_width()
            ax1.text(w_val + max(op_cycles) * 0.02, bar.get_y() + bar.get_height() / 2, f"{int(w_val)} cyc", va="center", fontsize=9)
        ax1.set_yticks(y)
        ax1.set_yticklabels(op_labels, fontsize=9)
        ax1.set_xlabel("Total Cycles")
        ax1.set_title("PMU RetileTranspose Latency by Mode", fontsize=11, fontweight="bold")
        ax1.set_xlim(0, max(op_cycles) * 1.22)
        ax1.grid(axis="x", linestyle="--", alpha=0.35)
    else:
        ax1.text(0.5, 0.5, "No RetileTranspose data", ha="center", va="center")
        ax1.set_title("PMU RetileTranspose Latency by Mode")

    # Panel 3: Streaming Initiation Interval (II) & II=1 beat ratio
    ax2 = axes[2]
    if rt:
        stream_specs = [
            ("Reblock\n(32T)", 32, rt["reblock_32tiles_gaps_gt1"], rt["reblock_32tiles_cycles"]),
            ("Reblock 2048\n(512T)", 512, rt["long2048_gaps_gt1"], rt["long2048_512tiles_cycles"]),
            ("Unblock 2048\n(128T)", 128, rt["unblock2048_gaps_gt1"], rt["unblock2048_128tiles_cycles"]),
        ]
        s_labels = [s[0] for s in stream_specs]
        ii_one_pct = [100.0 * (tiles - gaps) / tiles for _, tiles, gaps, _ in stream_specs]
        # Steady-state output II ~= 1 + gaps / tiles (exact 1.0 when gaps == 0)
        eff_ii = [1.0 + (gaps / tiles) for _, tiles, gaps, _ in stream_specs]
        x = np.arange(len(s_labels))
        bars = ax2.bar(x, ii_one_pct, width=0.5, color=["#1b9e77", "#66a61e", "#2b8cbe"])
        ax2.axhline(100.0, color="#666666", linestyle=":", linewidth=1.2, label="Ideal II=1 (100%)")
        for idx, bar in enumerate(bars):
            pct = ii_one_pct[idx]
            gaps = stream_specs[idx][2]
            tiles = stream_specs[idx][1]
            ax2.text(
                bar.get_x() + bar.get_width() / 2,
                pct + 1.5,
                f"{pct:.1f}%\n(gaps={gaps}/{tiles}\nII≈{eff_ii[idx]:.2f})",
                ha="center",
                va="bottom",
                fontsize=8.2,
                fontweight="bold",
            )
        ax2.set_xticks(x)
        ax2.set_xticklabels(s_labels, fontsize=9)
        ax2.set_ylabel("Beats at II = 1 (%)")
        ax2.set_ylim(0, 126)
        ax2.set_title("Streaming Throughput & II=1 Efficiency", fontsize=11, fontweight="bold")
        ax2.grid(axis="y", linestyle="--", alpha=0.35)
        ax2.legend(frameon=True, facecolor="white", framealpha=0.9, fontsize=8.5, loc="lower center")
    else:
        ax2.text(0.5, 0.5, "No II data", ha="center", va="center")
        ax2.set_title("Streaming Throughput & II=1 Efficiency")

    plt.tight_layout(rect=[0, 0, 1, 0.93])
    out_png.parent.mkdir(parents=True, exist_ok=True)
    fig.savefig(out_png)
    plt.close(fig)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--retile-log", type=Path, required=True)
    ap.add_argument("--ablation-log", type=Path, required=True)
    ap.add_argument("--out-dir", type=Path, required=True)
    args = ap.parse_args()

    args.out_dir.mkdir(parents=True, exist_ok=True)
    metrics = parse_logs(args.retile_log, args.ablation_log)
    metrics_path = args.out_dir / "retile_perf_metrics.json"
    metrics_path.write_text(json.dumps(metrics, indent=2) + "\n", encoding="utf-8")

    png_path = args.out_dir / "retile_transpose_performance.png"
    render_plots(metrics, png_path)
    print(f"Wrote {metrics_path} and {png_path}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
