#!/usr/bin/env python3
"""Generate CGRA placement visualizations for multi-context overlap tests."""

import re
import sys
from collections import defaultdict

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import matplotlib.patches as mpatches
from matplotlib.patches import FancyBboxPatch
import numpy as np

FABRIC = [
    ["SW", "IO", "SW", "IO", "SW", "IO", "SW", "IO", "SW"],
    ["IO","MMU","PMU","MMU","PMU","MMU","PMU","MMU","PMU"],
    ["SW", "MU", "CU", "MU", "CU", "MU", "CU", "MU", "CU"],
    ["IO","MMU","PMU","MMU","PMU","MMU","PMU","MMU","PMU"],
    ["SW", "MU", "CU", "MU", "CU", "MU", "CU", "MU", "CU"],
    ["IO","MMU","PMU","MMU","PMU","MMU","PMU","PMU","PMU"],
    ["SW", "MU", "CU", "MU", "CU", "MU", "CU", "MU", "CU"],
    ["IO","MMU","PMU","MMU","PMU","MMU","PMU","MMU","PMU"],
    ["SW", "MU", "CU", "MU", "CU", "MU", "CU", "MU", "CU"],
    ["SW", "IO","PMU", "IO","PMU", "IO","PMU", "IO","PMU"],
]
ROWS = len(FABRIC)
COLS = len(FABRIC[0])

TILE_COLORS = {
    "IO":  "#d4e6f1",
    "PMU": "#fdebd0",
    "MMU": "#e8daef",
    "MU":  "#d5f5e3",
    "CU":  "#fadbd8",
    "SW":  "#eaecee",
}

PG_ROLE_MAP = {}

def parse_data(filepath):
    """Parse group info and placement positions from grep output."""
    groups = {}
    positions = {}

    with open(filepath) as f:
        for line in f:
            m = re.match(
                r"\s*Group (\d+): template=(\w+), context=Some\((\d+)\), placement_group=Some\((\d+)\)",
                line,
            )
            if m:
                gid = int(m.group(1))
                template = m.group(2)
                ctx = int(m.group(3))
                pg = int(m.group(4))
                groups[gid] = {"template": template, "ctx": ctx, "pg": pg}
                continue

            m = re.match(
                r"\s*pg=(\d+) ordinal=(\d+): .* ctx\d+@Some\(\((\d+), (\d+)\)\).* => (OK|MISMATCH)",
                line,
            )
            if m:
                pg = int(m.group(1))
                ordinal = int(m.group(2))
                row = int(m.group(3))
                col = int(m.group(4))
                positions[(pg, ordinal)] = (row, col)

    return groups, positions


def build_tile_occupation(groups, positions):
    """Build a mapping: (row, col) -> list of (ctx, pg, template) tuples."""
    gid_to_pos = {}
    pg_ordinal_counter = defaultdict(lambda: defaultdict(int))

    sorted_gids = sorted(groups.keys())
    pg_ctx_gids = defaultdict(list)
    for gid in sorted_gids:
        g = groups[gid]
        pg_ctx_gids[(g["pg"], g["ctx"])].append(gid)

    tile_occ = defaultdict(list)
    for (pg, ordinal), (row, col) in positions.items():
        ctxs_at_pos = set()
        templates_at_pos = set()
        for gid in sorted_gids:
            g = groups[gid]
            if g["pg"] == pg:
                ctxs_at_pos.add(g["ctx"])
                templates_at_pos.add(g["template"])
        for ctx in sorted(ctxs_at_pos):
            tmpl = list(templates_at_pos)[0] if templates_at_pos else "?"
            tile_occ[(row, col)].append({"ctx": ctx, "pg": pg, "template": tmpl, "ordinal": ordinal})

    for gid in sorted_gids:
        g = groups[gid]
        found = False
        for (pg, ordinal), (row, col) in positions.items():
            if pg == g["pg"]:
                found = True
                break
        if not found:
            pass

    return tile_occ


def classify_template(template):
    if "IO" in template:
        return "IO"
    elif "MATMUL" in template:
        return "GEMM"
    elif "PMU" in template:
        return "PMU"
    elif "COMPUTE" in template:
        return "CU"
    elif "META" in template:
        return "META"
    else:
        return template[:4]


def pg_to_role(pg, groups):
    """Infer a human-readable role from the placement group."""
    templates = set()
    for g in groups.values():
        if g["pg"] == pg:
            templates.add(g["template"])
    if any("IO" in t for t in templates):
        return "IO"
    if any("MATMUL" in t for t in templates):
        return "MM"
    if any("PMU" in t for t in templates):
        return "PMU"
    if any("COMPUTE" in t for t in templates):
        return "CU"
    return "?"


CTX_COLORS = {
    1: "#3498db",
    2: "#e67e22",
    3: "#2ecc71",
    4: "#e74c3c",
}


def plot_placement(title, groups, positions, output_path):
    fig, ax = plt.subplots(1, 1, figsize=(14, 16))
    ax.set_xlim(-0.5, COLS - 0.5)
    ax.set_ylim(ROWS - 0.5, -0.5)
    ax.set_aspect("equal")
    ax.set_title(title, fontsize=16, fontweight="bold", pad=20)

    tile_occ = build_tile_occupation(groups, positions)

    for r in range(ROWS):
        for c in range(COLS):
            tt = FABRIC[r][c]
            bg = TILE_COLORS.get(tt, "#ffffff")

            rect = FancyBboxPatch(
                (c - 0.45, r - 0.45), 0.9, 0.9,
                boxstyle="round,pad=0.02",
                facecolor=bg, edgecolor="#888888", linewidth=0.5,
            )
            ax.add_patch(rect)

            occ = tile_occ.get((r, c), [])
            ctxs_here = sorted(set(entry["ctx"] for entry in occ))

            if len(ctxs_here) == 0:
                ax.text(c, r, tt, ha="center", va="center",
                        fontsize=7, color="#aaaaaa", style="italic")
            elif len(ctxs_here) == 1:
                ctx = ctxs_here[0]
                color = CTX_COLORS.get(ctx, "#999999")
                inner = FancyBboxPatch(
                    (c - 0.40, r - 0.40), 0.80, 0.80,
                    boxstyle="round,pad=0.02",
                    facecolor=color, edgecolor="white", linewidth=1.5, alpha=0.6,
                )
                ax.add_patch(inner)
                pgs = sorted(set(entry["pg"] for entry in occ))
                label = f"pg{pgs[0]}" if len(pgs) == 1 else f"pg{pgs[0]}+"
                ax.text(c, r - 0.12, f"ctx{ctx}", ha="center", va="center",
                        fontsize=6, fontweight="bold", color="white")
                ax.text(c, r + 0.15, label, ha="center", va="center",
                        fontsize=6, color="white")
            else:
                n = len(ctxs_here)
                stripe_h = 0.80 / n
                for i, ctx in enumerate(ctxs_here):
                    color = CTX_COLORS.get(ctx, "#999999")
                    y0 = r - 0.40 + i * stripe_h
                    stripe = plt.Rectangle(
                        (c - 0.40, y0), 0.80, stripe_h,
                        facecolor=color, edgecolor="white", linewidth=0.5, alpha=0.65,
                    )
                    ax.add_patch(stripe)
                    ax.text(c, y0 + stripe_h / 2, f"ctx{ctx}",
                            ha="center", va="center", fontsize=5.5,
                            fontweight="bold", color="white")

                pgs = sorted(set(entry["pg"] for entry in occ))
                pg_str = f"pg{pgs[0]}" if len(pgs) == 1 else f"pg{pgs[0]}+"
                ax.text(c, r + 0.42, pg_str, ha="center", va="top",
                        fontsize=5, color="#333333")

    ax.set_xticks(range(COLS))
    ax.set_yticks(range(ROWS))
    ax.set_xticklabels([f"c{c}" for c in range(COLS)], fontsize=8)
    ax.set_yticklabels([f"r{r}" for r in range(ROWS)], fontsize=8)
    ax.xaxis.set_ticks_position("top")
    ax.xaxis.set_label_position("top")
    ax.grid(False)

    all_ctxs = sorted(set(g["ctx"] for g in groups.values()))
    handles = []
    for ctx in all_ctxs:
        color = CTX_COLORS.get(ctx, "#999999")
        handles.append(mpatches.Patch(facecolor=color, alpha=0.6, edgecolor="white",
                                       label=f"Context {ctx}"))
    handles.append(mpatches.Patch(facecolor="#eaecee", edgecolor="#888888",
                                   label="Empty / Switch"))

    n_groups = len(groups)
    n_shared = len([pos for pos, occ in tile_occ.items() if len(set(e["ctx"] for e in occ)) > 1])
    n_ctx1_only = len([pos for pos, occ in tile_occ.items() if set(e["ctx"] for e in occ) == {min(all_ctxs)}])
    total_tiles = len(tile_occ)

    info_text = (
        f"{n_groups} packed groups  |  {total_tiles} tiles used  |  "
        f"{n_shared} shared across contexts"
    )
    ax.text(COLS / 2, ROWS + 0.2, info_text, ha="center", va="top",
            fontsize=9, style="italic", color="#555555")

    ax.legend(handles=handles, loc="lower center", ncol=len(handles),
              fontsize=9, frameon=True, bbox_to_anchor=(0.5, -0.06))

    plt.tight_layout()
    fig.savefig(output_path, dpi=150, bbox_inches="tight")
    plt.close(fig)
    print(f"Saved: {output_path}")


def main():
    tests = [
        ("/tmp/lin_lin_data.txt", "Lin+Lin over Lin+Lin  (par=2, 64x64)",
         "examples/lin_lin_over_lin_lin_placement.png"),
        ("/tmp/lin_over_lin_data.txt", "Lin over Lin  (par=4, 128x128)",
         "examples/lin_over_lin_placement.png"),
        ("/tmp/lin_square_data.txt", "Lin+Square over Lin+Lin  (par=2, 128x128)",
         "examples/lin_square_over_lin_lin_placement.png"),
    ]

    for data_path, title, out_path in tests:
        print(f"\nProcessing: {title}")
        groups, positions = parse_data(data_path)
        print(f"  {len(groups)} groups, {len(positions)} placed positions")
        plot_placement(title, groups, positions, out_path)


if __name__ == "__main__":
    main()
