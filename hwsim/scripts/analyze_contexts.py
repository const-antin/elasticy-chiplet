#!/usr/bin/env python3
"""Analyze what's inside each placement_group per context across all overlap tests."""

import re
from collections import defaultdict, Counter

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import matplotlib.patches as mpatches
import numpy as np


def parse_groups(filepath):
    groups = {}
    positions = {}
    with open(filepath) as f:
        for line in f:
            m = re.match(
                r"\s*Group (\d+): template=(\w+), context=Some\((\d+)\), placement_group=Some\((\d+)\)",
                line,
            )
            if m:
                gid, tmpl, ctx, pg = int(m.group(1)), m.group(2), int(m.group(3)), int(m.group(4))
                groups[gid] = {"template": tmpl, "ctx": ctx, "pg": pg}
            m = re.match(
                r"\s*pg=(\d+) ordinal=(\d+): .* ctx\d+@Some\(\((\d+), (\d+)\)\).* => (OK|MISMATCH)",
                line,
            )
            if m:
                positions[(int(m.group(1)), int(m.group(2)))] = (int(m.group(3)), int(m.group(4)))
    return groups, positions


def template_short(t):
    return {"IO_3META": "IO", "PMU_3META_COMPUTE": "PMU", "MATMUL_0PRE_0POST": "MMU",
            "COMPUTE_DIRECT": "CU", "META_CHAIN_3": "META"}.get(t, t)


def reverse_pg(pg, par_factor):
    """Reverse the downtiler formula: pg = original_pg * par_factor + lane"""
    return pg // par_factor, pg % par_factor


def analyze_test(name, filepath, par_factor, user_pg_map):
    """
    user_pg_map: dict mapping (ctx, original_pg) -> human-readable role
    e.g. {(1,0): "x (AR)", (1,1): "wa (AR)", ...}
    """
    print(f"\n{'='*80}")
    print(f"  {name}  (par_factor={par_factor})")
    print(f"{'='*80}")

    groups, positions = parse_groups(filepath)
    if not groups:
        print("  (no data)")
        return groups, positions

    all_ctxs = sorted(set(g["ctx"] for g in groups.values()))
    all_pgs = sorted(set(g["pg"] for g in groups.values()))

    # Show the pg → (original_pg, lane) reverse mapping
    print(f"\n  Downtiler reverse mapping (pg = orig_pg * {par_factor} + lane):")
    print(f"  {'pg':>4}  →  orig_pg={'{'}pg // {par_factor}{'}'}, lane={'{'}pg % {par_factor}{'}'}")
    print(f"  {'----':>4}     {'--------':>8}  {'-----':>5}")
    for pg in all_pgs:
        orig, lane = reverse_pg(pg, par_factor)
        roles = set()
        for ctx in all_ctxs:
            key = (ctx, orig)
            if key in user_pg_map:
                roles.add(user_pg_map[key])
        role_str = " / ".join(sorted(roles)) if roles else "?"
        print(f"  {pg:>4}  →  orig={orig}, lane={lane}   [{role_str}]")

    # For each pg, show the template signature per context
    print(f"\n  Per-pg template breakdown by context:")
    print(f"  (groups with same pg across contexts should have the SAME template signature)")
    print()

    shared_pgs = []
    ctx1_only_pgs = []
    ctx2_only_pgs = []

    for pg in all_pgs:
        ctx_templates = {}
        for ctx in all_ctxs:
            templates = sorted(
                [template_short(g["template"]) for g in groups.values()
                 if g["pg"] == pg and g["ctx"] == ctx]
            )
            if templates:
                ctx_templates[ctx] = templates

        if len(ctx_templates) > 1:
            shared_pgs.append(pg)
        elif len(ctx_templates) == 1:
            ctx = list(ctx_templates.keys())[0]
            if ctx == min(all_ctxs):
                ctx1_only_pgs.append(pg)
            else:
                ctx2_only_pgs.append(pg)

        orig, lane = reverse_pg(pg, par_factor)
        roles = set()
        for ctx in all_ctxs:
            if (ctx, orig) in user_pg_map:
                roles.add(user_pg_map[(ctx, orig)])
        role_str = " / ".join(sorted(roles)) if roles else "?"

        sigs = []
        for ctx in sorted(ctx_templates):
            sig = Counter(ctx_templates[ctx])
            sig_str = ", ".join(f"{count}×{t}" for t, count in sorted(sig.items()))
            sigs.append(f"ctx{ctx}: [{sig_str}]")

        match = ""
        if len(ctx_templates) > 1:
            vals = list(ctx_templates.values())
            if all(v == vals[0] for v in vals):
                match = " ✓ MATCH"
            else:
                match = " ✗ MISMATCH!"

        print(f"    pg={pg:>3} (orig={orig}, lane={lane}) [{role_str}]")
        for s in sigs:
            print(f"      {s}")
        if match:
            print(f"      {match}")
        print()

    print(f"  Summary:")
    print(f"    Shared pgs (both contexts):  {shared_pgs}")
    print(f"    Context {min(all_ctxs)} only:              {ctx1_only_pgs}")
    if ctx2_only_pgs:
        print(f"    Context {max(all_ctxs)} only:              {ctx2_only_pgs}")
    print(f"    Total packed groups:         {len(groups)}")
    print(f"    Total placed positions:      {len(positions)}")

    return groups, positions


def plot_pg_comparison(name, filepath, par_factor, user_pg_map, output_path):
    """Generate a visual comparison of pg contents across contexts."""
    groups, positions = parse_groups(filepath)
    if not groups:
        return

    all_ctxs = sorted(set(g["ctx"] for g in groups.values()))
    all_pgs = sorted(set(g["pg"] for g in groups.values()))

    shared_pgs = []
    for pg in all_pgs:
        ctxs_with_pg = set(g["ctx"] for g in groups.values() if g["pg"] == pg)
        if len(ctxs_with_pg) > 1:
            shared_pgs.append(pg)

    if not shared_pgs:
        return

    tmpl_colors = {
        "IO": "#3498db", "PMU": "#e67e22", "MMU": "#8e44ad",
        "CU": "#e74c3c", "META": "#2ecc71",
    }

    n_pgs = len(shared_pgs)
    fig, axes = plt.subplots(1, 1, figsize=(max(14, n_pgs * 1.2), 8))
    ax = axes

    bar_width = 0.35
    x = np.arange(n_pgs)

    for ci, ctx in enumerate(all_ctxs):
        bottoms = np.zeros(n_pgs)
        tmpl_counts_all = defaultdict(lambda: np.zeros(n_pgs))

        for pi, pg in enumerate(shared_pgs):
            templates = [template_short(g["template"]) for g in groups.values()
                         if g["pg"] == pg and g["ctx"] == ctx]
            for t, count in Counter(templates).items():
                tmpl_counts_all[t][pi] = count

        for tmpl in sorted(tmpl_counts_all.keys()):
            counts = tmpl_counts_all[tmpl]
            color = tmpl_colors.get(tmpl, "#95a5a6")
            offset = -bar_width / 2 if ci == 0 else bar_width / 2
            ax.bar(x + offset, counts, bar_width, bottom=bottoms,
                   color=color, edgecolor="white", linewidth=0.5,
                   label=f"{tmpl}" if ci == 0 else None,
                   alpha=0.8 if ci == 0 else 0.6)
            bottoms += counts

    xlabels = []
    for pg in shared_pgs:
        orig, lane = reverse_pg(pg, par_factor)
        roles = set()
        for ctx in all_ctxs:
            if (ctx, orig) in user_pg_map:
                roles.add(user_pg_map[(ctx, orig)])
        role = list(roles)[0] if len(roles) == 1 else "/".join(sorted(roles)) if roles else "?"
        xlabels.append(f"pg{pg}\n(orig={orig},L{lane})\n{role}")

    ax.set_xticks(x)
    ax.set_xticklabels(xlabels, fontsize=7, ha="center")
    ax.set_ylabel("# packed groups", fontsize=10)
    ax.set_title(f"{name}\nShared placement_groups: ctx{all_ctxs[0]} (left bar) vs ctx{all_ctxs[1]} (right bar)",
                 fontsize=12, fontweight="bold")

    handles = [mpatches.Patch(facecolor=tmpl_colors.get(t, "#95a5a6"), label=t)
               for t in sorted(tmpl_colors.keys())]
    handles.append(mpatches.Patch(facecolor="white", edgecolor="black", label=f"Left=ctx{all_ctxs[0]}"))
    handles.append(mpatches.Patch(facecolor="white", edgecolor="black", label=f"Right=ctx{all_ctxs[1]}", alpha=0.6))
    ax.legend(handles=handles, loc="upper right", fontsize=8)
    ax.grid(axis="y", alpha=0.3)

    plt.tight_layout()
    fig.savefig(output_path, dpi=150, bbox_inches="tight")
    plt.close(fig)
    print(f"\n  Chart saved: {output_path}")


# ========== User-assigned pg → role mappings ==========
# These are the ORIGINAL pgs before downtiling

lin_lin_roles = {}
for ctx in [1, 2]:
    lin_lin_roles.update({
        (ctx, 0): "x (AR)", (ctx, 1): "wa (AR)", (ctx, 2): "wa_rpt",
        (ctx, 3): "wb (AR)", (ctx, 4): "wb_rpt",
        (ctx, 5): "mm_a (GEMM)", (ctx, 6): "mm_b (GEMM)", (ctx, 7): "aw (AW)",
    })

lin_over_lin_roles = {}
for ctx in [1, 2]:
    lin_over_lin_roles.update({
        (ctx, 0): "x (AR)", (ctx, 1): "wa (AR)", (ctx, 2): "wa_rpt",
        (ctx, 3): "mm (GEMM)", (ctx, 4): "aw (AW)",
    })

lin_square_roles = {
    (1, 0): "x (AR)", (1, 1): "wa (AR)", (1, 2): "wa_rpt",
    (1, 3): "mm_a (GEMM)", (1, 4): "broadcast", (1, 5): "square (GEMM)", (1, 6): "aw (AW)",
    (2, 0): "x (AR)", (2, 1): "wa (AR)", (2, 2): "wa_rpt",
    (2, 3): "mm_a (GEMM)", (2, 5): "mm_b (GEMM)", (2, 6): "aw (AW)",
    (2, 7): "wb (AR)", (2, 8): "wb_rpt",
}


def main():
    tests = [
        ("Lin+Lin over Lin+Lin (par=2)", "/tmp/lin_lin_data.txt", 2,
         lin_lin_roles, "examples/lin_lin_over_lin_lin_pg_analysis.png"),
        ("Lin over Lin (par=4)", "/tmp/lin_over_lin_data.txt", 4,
         lin_over_lin_roles, "examples/lin_over_lin_pg_analysis.png"),
        ("Lin+Square over Lin+Lin (par=2)", "/tmp/lin_square_data.txt", 2,
         lin_square_roles, "examples/lin_square_over_lin_lin_pg_analysis.png"),
    ]

    for name, path, par, roles, out in tests:
        groups, positions = analyze_test(name, path, par, roles)
        if groups:
            plot_pg_comparison(name, path, par, roles, out)


if __name__ == "__main__":
    main()
