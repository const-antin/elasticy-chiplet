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

REQUIRED_RETILE_CHECKS = (
    "bp1d_128tiles_ok",
    "bp2d_4batches_ok",
    "bp_oc_1280tiles_ok",
    "splitcols_ok",
    "accumcols_ok",
    "accum2d_ok",
    "split2d_ok",
    "partial_end_ok",
    "unblock_gt16_ok",
    "bcnt128_ok",
    "ragged_end_ok",
)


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
                "reblock_32tiles_elements": 32 * 256,
                "reblock_32tiles_elem_per_cycle": round((32 * 256) / vals[0], 2) if vals[0] else None,
                "accum4_cycles": vals[2],
                "accum4_elements": (16 + 4) * 16,
                "accum4_elem_per_cycle": round(((16 + 4) * 16) / vals[2], 2) if vals[2] else None,
                "split8_cycles": vals[3],
                "split8_elements": 2 * 16 * 16,
                "split8_elem_per_cycle": round((2 * 16 * 16) / vals[3], 2) if vals[3] else None,
                "long2048_512tiles_cycles": vals[4],
                "long2048_gaps_gt1": vals[5],
                "long2048_512tiles_elements": 512 * 256,
                "long2048_512tiles_elem_per_cycle": round((512 * 256) / vals[4], 2) if vals[4] else None,
                "unblock2048_128tiles_cycles": vals[6],
                "unblock2048_gaps_gt1": vals[7],
                "unblock2048_128tiles_elements": 128 * 256,
                "unblock2048_128tiles_elem_per_cycle": round((128 * 256) / vals[6], 2) if vals[6] else None,
            }
            pass_line = text[m.start():].splitlines()[0]
            checks = {k: (v == "1") for k, v in re.findall(r"(\w+_ok)=([01])", pass_line)}
            if checks:
                metrics["retile_transpose"]["checks"] = checks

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
            moe_elems = 16 * 2048
            metrics["moe_ablation"] = {
                "elements": moe_elems,
                "old_split16to1_cycles": osplit,
                "old_split16to1_elem_per_cycle": round(moe_elems / osplit, 2) if osplit else None,
                "old_accum1to16_cycles": oaccum,
                "old_accum1to16_elem_per_cycle": round(moe_elems / oaccum, 2) if oaccum else None,
                "new_reblock_cycles": nreb,
                "new_reblock_elem_per_cycle": round(moe_elems / nreb, 2) if nreb else None,
                "new_unblock_cycles": nunb,
                "new_unblock_elem_per_cycle": round(moe_elems / nunb, 2) if nunb else None,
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
        moe_elems = ab.get("elements", 16 * 2048)
        for bar in b1:
            h = bar.get_height()
            epc = moe_elems / h if h else 0.0
            ax0.text(bar.get_x() + bar.get_width() / 2, h + 40, f"{int(h)} cyc\n({epc:.1f} elem/cyc)", ha="center", va="bottom", fontsize=8.3)
        for idx, bar in enumerate(b2):
            h = bar.get_height()
            sp = old_vals[idx] / h if h else 0.0
            epc = moe_elems / h if h else 0.0
            ax0.text(
                bar.get_x() + bar.get_width() / 2,
                h + 40,
                f"{int(h)} cyc\n{epc:.1f} elem/cyc\n({sp:.2f}×)",
                ha="center",
                va="bottom",
                fontsize=8.3,
                fontweight="bold",
                color="#0f6b4e",
            )
        ax0.set_xticks(x)
        ax0.set_xticklabels(labels, fontsize=9.5)
        ax0.set_ylabel("Cycles (lower is better)")
        ax0.set_title("MoE 16×2048 Retile Ablation", fontsize=11, fontweight="bold")
        ax0.set_ylim(0, max(old_vals) * 1.28)
        ax0.grid(axis="y", linestyle="--", alpha=0.35)
        ax0.legend(frameon=False, fontsize=8.5, loc="upper right")
    else:
        ax0.text(0.5, 0.5, "No MoE ablation data", ha="center", va="center")
        ax0.set_title("MoE 16×2048 Retile Ablation")

    # Panel 2: Per-mode PMU RetileTranspose cycle breakdown
    ax1 = axes[1]
    if rt:
        op_labels = [
            "Split 16→8\n(2→4 tiles)",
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
        op_epc = [
            rt.get("split8_elem_per_cycle", 0.0),
            rt.get("accum4_elem_per_cycle", 0.0),
            rt.get("reblock_32tiles_elem_per_cycle", 0.0),
            rt.get("unblock2048_128tiles_elem_per_cycle", 0.0),
            rt.get("long2048_512tiles_elem_per_cycle", 0.0),
        ]
        colors = ["#386cb0", "#7570b3", "#1b9e77", "#2b8cbe", "#0868ac"]
        y = np.arange(len(op_labels))
        bars = ax1.barh(y, op_cycles, color=colors, height=0.58)
        for bar, epc in zip(bars, op_epc):
            w_val = bar.get_width()
            ax1.text(
                w_val + max(op_cycles) * 0.02,
                bar.get_y() + bar.get_height() / 2,
                f"{int(w_val)} cyc ({epc:.1f} elem/cyc)",
                va="center",
                fontsize=8.3,
            )
        ax1.set_yticks(y)
        ax1.set_yticklabels(op_labels, fontsize=9)
        ax1.set_xlabel("Total Cycles")
        ax1.set_title("PMU RetileTranspose Latency & Throughput", fontsize=11, fontweight="bold")
        ax1.set_xlim(0, max(op_cycles) * 1.46)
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
            cyc = stream_specs[idx][3]
            e2e_epc = (tiles * 256) / cyc if cyc else 0.0
            steady_epc = 256.0 / eff_ii[idx]
            ax2.text(
                bar.get_x() + bar.get_width() / 2,
                pct + 1.5,
                f"{pct:.1f}% (II≈{eff_ii[idx]:.2f})\n"
                f"steady: {steady_epc:.0f} elem/cyc\n"
                f"e2e: {e2e_epc:.1f} elem/cyc",
                ha="center",
                va="bottom",
                fontsize=7.8,
                fontweight="bold",
            )
        ax2.set_xticks(x)
        ax2.set_xticklabels(s_labels, fontsize=9)
        ax2.set_ylabel("Beats at II = 1 (%)")
        ax2.set_ylim(0, 130)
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


def _draw_tile(ax, x0, y0, w, h, row_colors, empty_color="#eef0f3", border="#334155", label=None, st_badge=None):
    """Draw a miniature 2D HW tile divided horizontally into colored row bands."""
    import matplotlib.patches as patches

    n = len(row_colors)
    rh = h / n
    for idx, col in enumerate(row_colors):
        # Row 0 at top of tile
        ry = y0 + h - (idx + 1) * rh
        face = col if col is not None else empty_color
        hatch = "///" if col is None else None
        rect = patches.Rectangle(
            (x0, ry),
            w,
            rh,
            facecolor=face,
            edgecolor="#cbd5e1" if col is None else "#ffffff",
            linewidth=0.35,
            hatch=hatch,
        )
        ax.add_patch(rect)
    outer = patches.Rectangle((x0, y0), w, h, facecolor="none", edgecolor=border, linewidth=1.2)
    ax.add_patch(outer)
    if label:
        ax.text(x0 + w / 2, y0 - 0.16 * h, label, ha="center", va="top", fontsize=7.5, color="#334155")
    if st_badge:
        ax.text(
            x0 + w,
            y0 + h + 0.05 * h,
            st_badge,
            ha="right",
            va="bottom",
            fontsize=6.8,
            fontweight="bold",
            color="#b91c1c",
            bbox=dict(boxstyle="round,pad=0.15", facecolor="#fee2e2", edgecolor="#ef4444", linewidth=0.6),
        )


def render_transformations(metrics: dict, out_png: Path) -> None:
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    import matplotlib.patches as patches

    rt = metrics.get("retile_transpose", {})
    ab = metrics.get("moe_ablation", {})

    # Distinct palette for row/token groups
    pal = ["#2563eb", "#16a34a", "#ea580c", "#9333ea", "#0891b2", "#ca8a04", "#dc2626", "#4f46e5"]

    reblock_gaps = rt.get("reblock_32tiles_gaps_gt1", 0)
    reblock_ii = 1.0 + (reblock_gaps / 32.0)
    reblock_ii_str = "II=1.00" if reblock_gaps == 0 else f"II≈{reblock_ii:.2f}"
    unblock_gaps = rt.get("unblock2048_gaps_gt1", 0)
    unblock_ii = 1.0 + (unblock_gaps / 128.0)
    unblock_ii_str = "II=1.00" if unblock_gaps == 0 else f"II≈{unblock_ii:.2f}"

    rows_spec = [
        {
            "title": "1. Retile_Reblock (Dense Block Transpose / Repacking)",
            "subtitle": "Transposes 16-tile blocks of dense [16, 16] token tiles into hidden-major [16, 16] tiles",
            "in_desc": "Input stream: 128 dense [16, 16] tiles (16 tokens × 8 hidden tiles/token)",
            "out_desc": "Output stream: 128 dense [16, 16] tiles (8 hidden blocks × 16 transposed row-tiles)",
            "metric": (
                f"32T: {rt.get('reblock_32tiles_cycles', '?')} cyc · {rt.get('reblock_32tiles_elem_per_cycle', 0):.1f} elem/cyc ({reblock_ii_str})\n"
                f"2048: {ab.get('new_reblock_cycles', '?')} cyc · {ab.get('new_reblock_elem_per_cycle', 0):.1f} vs {ab.get('old_split16to1_elem_per_cycle', 0):.1f} elem/cyc ({ab.get('split_to_reblock_speedup', 0):.2f}×)"
            ),
            "in_tiles": [
                ([pal[0], pal[0], pal[0], pal[0]], "t0,h0", None),
                ([pal[0], pal[0], pal[0], pal[0]], "t0,h7", "st=1"),
                ([pal[1], pal[1], pal[1], pal[1]], "t1,h0", None),
                ([pal[1], pal[1], pal[1], pal[1]], "t1,h7", "st=1"),
                ([pal[2], pal[2], pal[2], pal[2]], "t2,h0", None),
                ([pal[3], pal[3], pal[3], pal[3]], "t15,h7", "st=2"),
            ],
            "out_tiles": [
                ([pal[0], pal[1], pal[2], pal[3]], "h0,r0\n[16×16]", None),
                ([pal[0], pal[1], pal[2], pal[3]], "h0,r15\n[16×16]", "st=1"),
                ([pal[0], pal[1], pal[2], pal[3]], "… h7,r15\n[16×16]", "st=2"),
            ],
            "in_ellipsis": True,
            "out_ellipsis": False,
        },
        {
            "title": "2. Retile_Unblock (Dense Block Transpose Back to Token-Major)",
            "subtitle": "Transposes hidden-major [16, 16] batch tiles back into dense [16, 16] token-major tiles",
            "in_desc": "Input stream: 128 dense [16, 16] tiles (8 hidden blocks × 16 row-tiles)",
            "out_desc": "Output stream: 128 dense [16, 16] tiles (token-major order across 8 hidden blocks)",
            "metric": (
                f"128T: {rt.get('unblock2048_128tiles_cycles', '?')} cyc · {rt.get('unblock2048_128tiles_elem_per_cycle', 0):.1f} elem/cyc ({unblock_ii_str})\n"
                f"vs old {ab.get('old_accum1to16_cycles', '?')} cyc · {ab.get('old_accum1to16_elem_per_cycle', 0):.1f} elem/cyc ({ab.get('accum_to_unblock_speedup', 0):.2f}×)"
            ),
            "in_tiles": [
                ([pal[0], pal[1], pal[2], pal[3]], "h0,r0", None),
                ([pal[0], pal[1], pal[2], pal[3]], "h0,r15", "st=1"),
                ([pal[0], pal[1], pal[2], pal[3]], "… h7,r15", "st=2"),
            ],
            "out_tiles": [
                ([pal[0], pal[0], pal[0], pal[0]], "t0,h0", None),
                ([pal[1], pal[1], pal[1], pal[1]], "t1,h0", None),
                ([pal[2], pal[2], pal[2], pal[2]], "t2,h0", None),
                ([pal[3], pal[3], pal[3], pal[3]], "t15,h0", "st=1"),
                ([pal[0], pal[0], pal[0], pal[0]], "t0,h1", None),
                ([pal[3], pal[3], pal[3], pal[3]], "t15,h7", "st=2"),
            ],
            "in_ellipsis": False,
            "out_ellipsis": True,
        },
        {
            "title": "3. Retile_AccumRows (G_in=4 → G_out=16 + Partial StopToken Flush)",
            "subtitle": "Stacks 4-row strips into full 16-row tiles; flushes partial tile early on st ≥ rank (rank=2)",
            "in_desc": "Input stream: four 4-row beats ([4, 16], st=2 on #3) + 1 partial beat with st=3",
            "out_desc": "Output stream: 1 packed [16, 16] tile (st=0) + 1 zero-padded partial tile (st=1)",
            "metric": f"Total: {rt.get('accum4_cycles', '?')} cyc · {rt.get('accum4_elem_per_cycle', 0):.1f} elem/cyc\n(slot-mode II=1 drain)",
            "in_tiles": [
                ([pal[0], None, None, None], "rows 0..3", None),
                ([pal[1], None, None, None], "rows 4..7", None),
                ([pal[2], None, None, None], "rows 8..11", None),
                ([pal[3], None, None, None], "rows 12..15", "st=2"),
                ([pal[4], None, None, None], "partial", "st=3"),
            ],
            "out_tiles": [
                ([pal[0], pal[1], pal[2], pal[3]], "full [16×16]", "st=0"),
                ([pal[4], None, None, None], "flushed [4×16]", "st=1"),
            ],
            "in_ellipsis": False,
            "out_ellipsis": False,
        },
        {
            "title": "4. Retile_SplitRows (G_in=16 → G_out=8)",
            "subtitle": "Slices each 16-row tile into two 8-row output tiles at 1 slice/cycle (II=1)",
            "in_desc": "Input stream: 2 dense [16, 16] tiles (st=2 on each input tile)",
            "out_desc": "Output stream: 4 sliced [8, 16] tiles (rows 8..15 zero-padded, st=0,2,0,2)",
            "metric": f"Total: {rt.get('split8_cycles', '?')} cyc · {rt.get('split8_elem_per_cycle', 0):.1f} elem/cyc\n(128 elem/beat out, II=1)",
            "in_tiles": [
                ([pal[0], pal[0], pal[2], pal[2]], "in0 [16×16]", "st=2"),
                ([pal[1], pal[1], pal[3], pal[3]], "in1 [16×16]", "st=2"),
            ],
            "out_tiles": [
                ([pal[0], pal[0], None, None], "in0 r0..7", "st=0"),
                ([pal[2], pal[2], None, None], "in0 r8..15", "st=2"),
                ([pal[1], pal[1], None, None], "in1 r0..7", "st=0"),
                ([pal[3], pal[3], None, None], "in1 r8..15", "st=2"),
            ],
            "in_ellipsis": False,
            "out_ellipsis": False,
        },
        {
            "title": "5. Retile_AccumRows 2D In-Place RMW (rank ≥ 3)",
            "subtitle": "Accumulates rows in-place into mem_bram[0..N-1] via RMW (16× less SRAM than full buffering)",
            "in_desc": "Input stream: row-strips × N cols (inner st ≥ 2, batch end st ≥ rank)",
            "out_desc": "Output stream: N dense [16, 16] tiles/batch (out_2d_st on final tile)",
            "metric": "SRAM: 128 vs 2048 tiles\n(16× footprint reduction,\nin-place RMW in mem_bram)",
            "in_tiles": [
                ([pal[0], None, None, None], "r0,c0", None),
                ([pal[0], None, None, None], "r0,c127", "st=2"),
                ([pal[1], None, None, None], "r1,c0", None),
                ([pal[1], None, None, None], "r1,c127", "st=2"),
                ([pal[3], None, None, None], "r15,c127", "st=5"),
            ],
            "out_tiles": [
                ([pal[0], pal[1], pal[2], pal[3]], "col 0\n[16×16]", None),
                ([pal[0], pal[1], pal[2], pal[3]], "col 1\n[16×16]", None),
                ([pal[0], pal[1], pal[2], pal[3]], "… col 127\n[16×16]", "st=4"),
            ],
            "in_ellipsis": True,
            "out_ellipsis": False,
        },
    ]

    fig, axes = plt.subplots(len(rows_spec), 1, figsize=(15.5, 13.5), dpi=160)
    fig.patch.set_facecolor("#ffffff")
    fig.suptitle(
        "PMU RetileTranspose — Tile-Stream Transformations (Before → PMU → After)",
        fontsize=14,
        fontweight="bold",
        y=0.985,
    )

    for ax, spec in zip(axes, rows_spec):
        ax.set_xlim(0, 16.0)
        ax.set_ylim(-0.35, 2.35)
        ax.axis("off")

        # Soft row background card
        card = patches.FancyBboxPatch(
            (0.05, -0.25),
            15.9,
            2.5,
            boxstyle="round,pad=0.06,rounding_size=0.14",
            facecolor="#f8fafc",
            edgecolor="#cbd5e1",
            linewidth=0.9,
        )
        ax.add_patch(card)

        # Header
        ax.text(0.3, 2.04, spec["title"], fontsize=10.5, fontweight="bold", color="#0f172a", va="center")
        ax.text(0.3, 1.74, spec["subtitle"], fontsize=8.4, color="#475569", va="center")

        # Input section header & tiles
        ax.text(0.3, 1.44, spec["in_desc"], fontsize=8.0, fontweight="bold", color="#1e3a8a", va="center")
        tw, th = 0.72, 0.88
        gap = 0.24
        x_cur = 0.35
        for rc, lbl, st in spec["in_tiles"]:
            _draw_tile(ax, x_cur, 0.16, tw, th, rc, label=lbl, st_badge=st)
            x_cur += tw + gap
        if spec["in_ellipsis"]:
            ax.text(x_cur - 0.05, 0.60, "⋯", fontsize=16, color="#64748b", va="center", ha="center")

        # Center PMU arrow + metrics box
        arrow = patches.FancyArrowPatch(
            (6.45, 0.60),
            (9.45, 0.60),
            arrowstyle="Simple,tail_width=4,head_width=11,head_length=10",
            facecolor="#0f766e",
            edgecolor="#0f766e",
        )
        ax.add_patch(arrow)
        ax.text(
            7.95,
            0.89,
            "PMU RetileTranspose",
            ha="center",
            va="bottom",
            fontsize=8.3,
            fontweight="bold",
            color="#0f766e",
        )
        ax.text(
            7.95,
            0.36,
            spec["metric"],
            ha="center",
            va="top",
            fontsize=7.8,
            color="#0f172a",
            bbox=dict(boxstyle="round,pad=0.25", facecolor="#ecfdf5", edgecolor="#10b981", linewidth=0.8),
        )

        # Output section header & tiles
        ax.text(9.8, 1.44, spec["out_desc"], fontsize=8.0, fontweight="bold", color="#065f46", va="center")
        x_cur = 9.85
        for rc, lbl, st in spec["out_tiles"]:
            _draw_tile(ax, x_cur, 0.16, tw, th, rc, label=lbl, st_badge=st)
            x_cur += tw + gap
        if spec["out_ellipsis"]:
            ax.text(x_cur - 0.05, 0.60, "⋯", fontsize=16, color="#64748b", va="center", ha="center")

    # Legend strip at bottom
    legend_handles = [
        patches.Patch(facecolor=pal[0], edgecolor="#334155", label="Token / Row-group 0"),
        patches.Patch(facecolor=pal[1], edgecolor="#334155", label="Token / Row-group 1"),
        patches.Patch(facecolor=pal[2], edgecolor="#334155", label="Token / Row-group 2"),
        patches.Patch(facecolor=pal[3], edgecolor="#334155", label="Token / Row-group 3 / 15"),
        patches.Patch(facecolor="#eef0f3", edgecolor="#94a3b8", hatch="///", label="Empty / zero-padded rows in 16×16 HW tile"),
        patches.Patch(facecolor="#fee2e2", edgecolor="#ef4444", label="StopToken (st) boundary"),
    ]
    fig.legend(
        handles=legend_handles,
        loc="lower center",
        ncol=6,
        frameon=True,
        facecolor="#ffffff",
        edgecolor="#cbd5e1",
        fontsize=8.3,
        bbox_to_anchor=(0.5, 0.008),
    )

    plt.tight_layout(rect=[0, 0.035, 1, 0.965])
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
    missing = []
    if not metrics["retile_transpose"]:
        missing.append(f"retile_transpose ({args.retile_log})")
    if not metrics["moe_ablation"]:
        missing.append(f"moe_ablation ({args.ablation_log})")
    if missing:
        print(f"ERROR: Failed to parse expected PASS metrics from: {', '.join(missing)}", file=sys.stderr)
        return 1
    checks = metrics["retile_transpose"].get("checks", {})
    missing_checks = [k for k in REQUIRED_RETILE_CHECKS if k not in checks]
    failed_checks = [k for k, ok in checks.items() if not ok]
    if missing_checks or failed_checks:
        if missing_checks:
            print(f"ERROR: RetileTranspose sub-checks missing: {', '.join(missing_checks)}", file=sys.stderr)
        if failed_checks:
            print(f"ERROR: RetileTranspose sub-checks failed: {', '.join(failed_checks)}", file=sys.stderr)
        return 1

    metrics_path = args.out_dir / "retile_perf_metrics.json"
    metrics_path.write_text(json.dumps(metrics, indent=2) + "\n", encoding="utf-8")

    perf_png = args.out_dir / "retile_transpose_performance.png"
    xform_png = args.out_dir / "retile_transpose_transformations.png"
    render_plots(metrics, perf_png)
    render_transformations(metrics, xform_png)
    print(f"Wrote {metrics_path}, {perf_png}, and {xform_png}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
