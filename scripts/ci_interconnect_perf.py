#!/usr/bin/env python3
"""Build, run, and visualize the Elasticy private-link interconnect benchmark.

Uses production Elasticy router/transport/upper-router modules
(mkHybridSystemTransport, mkHybridSystemTransportBypass,
mkHybridVCMeshConnections, mkHybridUpperVCNodeWithSetup,
mkHybridRegisteredEdge) compiled with HYBRID_VC + HYBRID_HIERARCHICAL, sends
2000 tiles (+ EndToken) across four topological settings, and generates:
  - private_link_perf.json        (machine-readable metrics)
  - private_link_perf.svg         (two-panel Latency + Throughput/II chart)
  - private_link_perf_summary.md  (Markdown topology + table + Mermaid charts)
When GITHUB_STEP_SUMMARY is set, the Markdown summary is appended directly so
GitHub Actions renders the overview and charts inline on the run summary page.
Exits non-zero if any setting's steady-state throughput is below
--min-steady-throughput (default: 0.95 tiles/CC).
"""

from __future__ import annotations

import argparse
import html
import json
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

SETTING_META = {
    0: {
        "short": "(0) Self-loop",
        "label": "(0) Same chip: self-loopback (unit -> itself)",
        "route": "Chip0 (1,0) -> Chip0 (1,0)",
    },
    1: {
        "short": "(1) Neighbor",
        "label": "(1) Same chip: direct neighbor (1 hop)",
        "route": "Chip0 (1,0) -> Chip0 (2,0)",
    },
    2: {
        "short": "(2) Distant (6h)",
        "label": "(2) Same chip: distant grid (6 hops)",
        "route": "Chip0 (0,1) -> Chip0 (5,0)",
    },
    3: {
        "short": "(3) Cross-chip",
        "label": "(3) Cross-chip: hierarchical interconnect",
        "route": "Chip0 (1,0) -> Chip1 (7,0) via upper router",
    },
}

PERF_RE = re.compile(
    r"PRIVATELINK_PERF\s+"
    r"setting=(\d+)\s+"
    r"src=(\d+),(\d+)\s+"
    r"dst=(\d+),(\d+)\s+"
    r"hops=(\d+)\s+"
    r"tiles=(\d+)\s+"
    r"open_cc=(\d+)\s+"
    r"first_send_cc=(\d+)\s+"
    r"first_recv_cc=(\d+)\s+"
    r"last_recv_cc=(\d+)\s+"
    r"end_recv_cc=(\d+)\s+"
    r"setup_and_first_lat=(\d+)\s+"
    r"data_lat=(\d+)\s+"
    r"steady_span=(\d+)\s+"
    r"total_span=(\d+)"
)


def find_bsc(explicit: str | None) -> str:
    if explicit:
        return explicit
    found = shutil.which("bsc")
    if found:
        return found
    for candidate in (
        Path.home() / ".local/opt/bsc/bin/bsc",
        Path("/usr/local/bin/bsc"),
    ):
        if candidate.is_file():
            return str(candidate)
    raise SystemExit("ERROR: bsc not found on PATH (pass --bsc /path/to/bsc)")


def collect_bsv_paths(repo_root: Path, bsc_contrib: Path | None) -> str:
    hw = repo_root / "hardware"
    dirs: set[str] = set()
    for base in (hw / "src", hw / "test" / "Interconnect", hw / "res"):
        if base.is_dir():
            dirs.add(str(base))
            for p in base.rglob("*"):
                if p.is_dir():
                    dirs.add(str(p))
    contrib = bsc_contrib.resolve() if bsc_contrib else (hw / "bsc-contrib")
    lib_root = contrib / "Libraries" if (contrib / "Libraries").is_dir() else contrib
    if lib_root.is_dir():
        dirs.add(str(lib_root))
        for p in lib_root.rglob("*"):
            if p.is_dir():
                dirs.add(str(p))
    return "+:" + ":".join(sorted(dirs))


def run_cmd(argv: list[str], cwd: Path, log_path: Path, timeout: int) -> str:
    env = dict(os.environ, LC_ALL="C")
    t0 = time.monotonic()
    try:
        with log_path.open("w", encoding="utf-8") as log:
            proc = subprocess.run(
                argv,
                cwd=cwd,
                env=env,
                stdout=log,
                stderr=subprocess.STDOUT,
                text=True,
                timeout=timeout,
            )
    except subprocess.TimeoutExpired:
        text = log_path.read_text(encoding="utf-8", errors="replace") if log_path.exists() else ""
        tail = "\n".join(text.splitlines()[-60:])
        raise SystemExit(
            f"Command timed out after {timeout}s: {' '.join(argv)}\n"
            f"Log: {log_path}\n{tail}"
        )
    elapsed = time.monotonic() - t0
    text = log_path.read_text(encoding="utf-8", errors="replace")
    if proc.returncode != 0:
        tail = "\n".join(text.splitlines()[-60:])
        raise SystemExit(
            f"Command failed (rc={proc.returncode}, {elapsed:.1f}s): {' '.join(argv)}\n"
            f"Log: {log_path}\n{tail}"
        )
    print(f"[interconnect-perf] Done in {elapsed:.1f}s (log: {log_path.name})", flush=True)
    return text


def parse_results(
    sim_output: str, expected_tiles: int, min_steady_throughput: float
) -> list[dict]:
    if "PASS mkPrivateLinkPerfTest" not in sim_output:
        raise SystemExit("ERROR: simulation did not report PASS mkPrivateLinkPerfTest")

    rows: list[dict] = []
    for m in PERF_RE.finditer(sim_output):
        setting = int(m.group(1))
        src_x, src_y = int(m.group(2)), int(m.group(3))
        dst_x, dst_y = int(m.group(4)), int(m.group(5))
        hops = int(m.group(6))
        tiles = int(m.group(7))
        open_cc = int(m.group(8))
        first_send_cc = int(m.group(9))
        first_recv_cc = int(m.group(10))
        last_recv_cc = int(m.group(11))
        end_recv_cc = int(m.group(12))
        setup_and_first_lat = int(m.group(13))
        data_lat = int(m.group(14))
        steady_span = int(m.group(15))
        total_span = int(m.group(16))

        if tiles != expected_tiles:
            raise SystemExit(
                f"ERROR: setting {setting} sent {tiles} tiles, expected {expected_tiles}"
            )
        steady_ii = steady_span / max(1, tiles - 1)
        steady_throughput = (tiles - 1) / max(1, steady_span)
        effective_ii = total_span / max(1, tiles)
        passed = steady_throughput >= min_steady_throughput
        meta = SETTING_META[setting]
        rows.append(
            {
                "setting": setting,
                "short": meta["short"],
                "label": meta["label"],
                "route": meta["route"],
                "src": [src_x, src_y],
                "dst": [dst_x, dst_y],
                "hops": hops,
                "tiles": tiles,
                "open_cc": open_cc,
                "first_send_cc": first_send_cc,
                "first_recv_cc": first_recv_cc,
                "last_recv_cc": last_recv_cc,
                "end_recv_cc": end_recv_cc,
                "setup_overhead_cc": first_send_cc - open_cc,
                "data_latency_cc": data_lat,
                "setup_and_first_latency_cc": setup_and_first_lat,
                "steady_span_cc": steady_span,
                "total_span_cc": total_span,
                "steady_ii": round(steady_ii, 4),
                "steady_throughput": round(steady_throughput, 4),
                "effective_ii": round(effective_ii, 4),
                "passed": passed,
            }
        )

    rows.sort(key=lambda r: r["setting"])
    if [r["setting"] for r in rows] != [0, 1, 2, 3]:
        raise SystemExit(
            f"ERROR: expected settings [0, 1, 2, 3], got {[r['setting'] for r in rows]}"
        )
    return rows


def render_svg(rows: list[dict], out_svg: Path, min_steady_throughput: float) -> None:
    width, height = 1140, 495
    panel_y = 95
    panel_h = 275
    panel_w = 480
    left_x = 72
    right_x = 620

    max_lat = max(
        max(r["setup_and_first_latency_cc"], r["data_latency_cc"]) for r in rows
    )
    lat_top = max(10, int(((max_lat * 1.18) + 4) // 5 * 5))
    tp_top = 1.15

    all_pass = all(r["passed"] for r in rows)
    badge_bg = "#dcfce7" if all_pass else "#fee2e2"
    badge_fg = "#166534" if all_pass else "#991b1b"
    badge_txt = "PASS" if all_pass else "FAIL"

    parts: list[str] = [
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="{height}" viewBox="0 0 {width} {height}">',
        "<style>",
        "  text { font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Helvetica, Arial, sans-serif; }",
        "  .title { font-size: 19px; font-weight: 700; fill: #0f172a; }",
        "  .subtitle { font-size: 12px; fill: #475569; }",
        "  .panel-title { font-size: 14px; font-weight: 600; fill: #1e293b; }",
        "  .axis { stroke: #94a3b8; stroke-width: 1.2; }",
        "  .grid { stroke: #e2e8f0; stroke-width: 1; }",
        "  .tick { font-size: 11px; fill: #475569; }",
        "  .cat { font-size: 11px; font-weight: 600; fill: #1e293b; }",
        "  .val { font-size: 11px; font-weight: 700; fill: #0f172a; }",
        "  .subval { font-size: 10px; fill: #475569; }",
        "  .legend { font-size: 11px; fill: #334155; }",
        "  .footer { font-size: 11px; fill: #64748b; }",
        "</style>",
        f'<rect width="{width}" height="{height}" rx="10" fill="#ffffff" stroke="#e2e8f0" stroke-width="1"/>',
        '<text x="28" y="34" class="title">Elasticy Private-Link Interconnect Performance (2000 Tiles / Setting)</text>',
        f'<rect x="{width - 104}" y="16" width="76" height="24" rx="12" fill="{badge_bg}"/>',
        f'<text x="{width - 66}" y="32" text-anchor="middle" font-size="12" font-weight="700" fill="{badge_fg}">{badge_txt}</text>',
        '<text x="28" y="54" class="subtitle">Production HybridVC + Hierarchical Upper Router + Registered Chiplet Links | Threshold: steady-state throughput &gt;= '
        f"{min_steady_throughput:.2f} tiles/CC</text>",
    ]

    # --- Left panel: Latency (CC) ---
    parts.append(
        f'<text x="{left_x}" y="{panel_y - 16}" class="panel-title">Latency (Clock Cycles)</text>'
    )
    parts.append(
        f'<rect x="{left_x + 215}" y="{panel_y - 28}" width="12" height="12" rx="2" fill="#2563eb"/>'
    )
    parts.append(
        f'<text x="{left_x + 232}" y="{panel_y - 18}" class="legend">Data Latency</text>'
    )
    parts.append(
        f'<rect x="{left_x + 325}" y="{panel_y - 28}" width="12" height="12" rx="2" fill="#93c5fd"/>'
    )
    parts.append(
        f'<text x="{left_x + 342}" y="{panel_y - 18}" class="legend">Setup + First Tile</text>'
    )

    for step in range(6):
        val = lat_top * step / 5.0
        y = panel_y + panel_h - (panel_h * step / 5.0)
        parts.append(
            f'<line x1="{left_x}" y1="{y:.1f}" x2="{left_x + panel_w}" y2="{y:.1f}" class="grid"/>'
        )
        parts.append(
            f'<text x="{left_x - 8}" y="{y + 4:.1f}" text-anchor="end" class="tick">{int(round(val))}</text>'
        )
    parts.append(
        f'<line x1="{left_x}" y1="{panel_y}" x2="{left_x}" y2="{panel_y + panel_h}" class="axis"/>'
    )
    parts.append(
        f'<line x1="{left_x}" y1="{panel_y + panel_h}" x2="{left_x + panel_w}" y2="{panel_y + panel_h}" class="axis"/>'
    )

    slot_w = panel_w / len(rows)
    bar_w = 34
    for i, r in enumerate(rows):
        cx = left_x + slot_w * (i + 0.5)
        h_data = (r["data_latency_cc"] / lat_top) * panel_h
        h_cold = (r["setup_and_first_latency_cc"] / lat_top) * panel_h
        y_data = panel_y + panel_h - h_data
        y_cold = panel_y + panel_h - h_cold
        parts.append(
            f'<rect x="{cx - bar_w - 3:.1f}" y="{y_data:.1f}" width="{bar_w}" height="{h_data:.1f}" rx="3" fill="#2563eb"/>'
        )
        parts.append(
            f'<text x="{cx - bar_w / 2 - 3:.1f}" y="{y_data - 5:.1f}" text-anchor="middle" class="val">{r["data_latency_cc"]}</text>'
        )
        parts.append(
            f'<rect x="{cx + 3:.1f}" y="{y_cold:.1f}" width="{bar_w}" height="{h_cold:.1f}" rx="3" fill="#93c5fd"/>'
        )
        parts.append(
            f'<text x="{cx + bar_w / 2 + 3:.1f}" y="{y_cold - 5:.1f}" text-anchor="middle" class="val">{r["setup_and_first_latency_cc"]}</text>'
        )
        parts.append(
            f'<text x="{cx:.1f}" y="{panel_y + panel_h + 20}" text-anchor="middle" class="cat">{html.escape(r["short"])}</text>'
        )

    # --- Right panel: Steady-State Throughput (tiles/CC) + II label ---
    parts.append(
        f'<text x="{right_x}" y="{panel_y - 16}" class="panel-title">Steady-State Throughput (tiles/CC) &amp; II</text>'
    )
    parts.append(
        f'<rect x="{right_x + 285}" y="{panel_y - 28}" width="12" height="12" rx="2" fill="#0d9488"/>'
    )
    parts.append(
        f'<text x="{right_x + 302}" y="{panel_y - 18}" class="legend">Pass</text>'
    )
    parts.append(
        f'<line x1="{right_x + 345}" y1="{panel_y - 22}" x2="{right_x + 365}" y2="{panel_y - 22}" stroke="#dc2626" stroke-width="1.6" stroke-dasharray="4,3"/>'
    )
    parts.append(
        f'<text x="{right_x + 370}" y="{panel_y - 18}" class="legend">Min ({min_steady_throughput:.2f})</text>'
    )

    for step in range(6):
        val = tp_top * step / 5.0
        y = panel_y + panel_h - (panel_h * step / 5.0)
        parts.append(
            f'<line x1="{right_x}" y1="{y:.1f}" x2="{right_x + panel_w}" y2="{y:.1f}" class="grid"/>'
        )
        parts.append(
            f'<text x="{right_x - 8}" y="{y + 4:.1f}" text-anchor="end" class="tick">{val:.2f}</text>'
        )
    y_min = panel_y + panel_h - (min_steady_throughput / tp_top) * panel_h
    parts.append(
        f'<line x1="{right_x}" y1="{y_min:.1f}" x2="{right_x + panel_w}" y2="{y_min:.1f}" '
        f'stroke="#dc2626" stroke-width="1.6" stroke-dasharray="5,4"/>'
    )
    parts.append(
        f'<line x1="{right_x}" y1="{panel_y}" x2="{right_x}" y2="{panel_y + panel_h}" class="axis"/>'
    )
    parts.append(
        f'<line x1="{right_x}" y1="{panel_y + panel_h}" x2="{right_x + panel_w}" y2="{panel_y + panel_h}" class="axis"/>'
    )

    bar_w_tp = 52
    for i, r in enumerate(rows):
        cx = right_x + slot_w * (i + 0.5)
        h_tp = min(panel_h, (r["steady_throughput"] / tp_top) * panel_h)
        y_tp = panel_y + panel_h - h_tp
        fill = "#0d9488" if r["passed"] else "#dc2626"
        parts.append(
            f'<rect x="{cx - bar_w_tp / 2:.1f}" y="{y_tp:.1f}" width="{bar_w_tp}" height="{h_tp:.1f}" rx="3" fill="{fill}"/>'
        )
        parts.append(
            f'<text x="{cx:.1f}" y="{y_tp - 17:.1f}" text-anchor="middle" class="val">{r["steady_throughput"]:.3f}</text>'
        )
        parts.append(
            f'<text x="{cx:.1f}" y="{y_tp - 5:.1f}" text-anchor="middle" class="subval">II={r["steady_ii"]:.3f}</text>'
        )
        parts.append(
            f'<text x="{cx:.1f}" y="{panel_y + panel_h + 20}" text-anchor="middle" class="cat">{html.escape(r["short"])}</text>'
        )

    footer_lines = [
        f'{r["short"]} [{"PASS" if r["passed"] else "FAIL"}]: {r["route"]} | '
        f'data_lat={r["data_latency_cc"]} CC, setup+first={r["setup_and_first_latency_cc"]} CC, '
        f'II={r["steady_ii"]:.3f} CC/tile, throughput={r["steady_throughput"]:.3f} tiles/CC, total={r["total_span_cc"]} CC'
        for r in rows
    ]
    for idx, line in enumerate(footer_lines):
        parts.append(
            f'<text x="28" y="{422 + idx * 16}" class="footer">{html.escape(line)}</text>'
        )

    parts.append("</svg>\n")
    out_svg.write_text("\n".join(parts), encoding="utf-8")


def render_markdown(rows: list[dict], min_steady_throughput: float) -> str:
    labels = ", ".join(f'"{r["short"]}"' for r in rows)
    data_lats = ", ".join(str(r["data_latency_cc"]) for r in rows)
    cold_lats = ", ".join(str(r["setup_and_first_latency_cc"]) for r in rows)
    tps = ", ".join(f'{r["steady_throughput"]:.4f}' for r in rows)
    thresh_line = ", ".join(f"{min_steady_throughput:.2f}" for _ in rows)
    max_lat = max(r["setup_and_first_latency_cc"] for r in rows)
    lat_top = max(10, int(((max_lat * 1.2) + 4) // 5 * 5))
    all_pass = all(r["passed"] for r in rows)
    status_badge = "PASS" if all_pass else "FAIL"

    r0, r1, r2, r3 = rows
    lines = [
        f"## Private-Link Interconnect Performance — {status_badge} ({r0['tiles']} Tiles / Setting)",
        "",
        f"Fabric: production `HybridVC` (`HYBRID_VC` + `HYBRID_HIERARCHICAL`, `mkHybridSystemTransport`/`Bypass`, `mkHybridUpperVCNodeWithSetup`, `mkHybridRegisteredEdge`).  ",
        f"CI Gate: **Steady-State Throughput >= {min_steady_throughput:.2f} tiles/CC** (`II <= {1.0 / min_steady_throughput:.3f} CC/tile`).",
        "",
        "### Results Summary",
        "",
        "| Status | Setting | Route | Hops | Data Latency (CC) | Setup + First Tile (CC) | Steady-State II (CC/tile) | Steady-State Throughput (tiles/CC) | Total Span (CC) |",
        "| :---: | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |",
    ]
    for r in rows:
        icon = "✅ PASS" if r["passed"] else "❌ FAIL"
        lines.append(
            f'| {icon} | {r["label"]} | `{r["route"]}` | {r["hops"]} '
            f'| **{r["data_latency_cc"]}** | {r["setup_and_first_latency_cc"]} '
            f'| **{r["steady_ii"]:.3f}** | **{r["steady_throughput"]:.4f}** | {r["total_span_cc"]} |'
        )
    lines += [
        "",
        "### Test Topology & Measured Paths",
        "",
        "```mermaid",
        "flowchart LR",
        '    subgraph C0["Chip 0 (6x2 Local Mesh)"]',
        '        N10["(1,0)"]',
        '        N20["(2,0)"]',
        '        N01["(0,1)"]',
        '        N50["(5,0)"]',
        '        GW0["Gateway (0,0)"]',
        f'        N10 -- "(0) Self: {r0["data_latency_cc"]} CC / II={r0["steady_ii"]:.2f}" --> N10',
        f'        N10 -- "(1) Neighbor 1h: {r1["data_latency_cc"]} CC / II={r1["steady_ii"]:.2f}" --> N20',
        f'        N01 -- "(2) Distant 6h: {r2["data_latency_cc"]} CC / II={r2["steady_ii"]:.2f}" --> N50',
        '        N10 -. "(3) Cross-chip" .-> GW0',
        "    end",
        '    U0["Upper Router 0"]',
        '    U1["Upper Router 1"]',
        '    subgraph C1["Chip 1 (2x1 Local Mesh)"]',
        '        GW1["Gateway (6,0)"]',
        '        N70["(7,0)"]',
        "        GW1 -.-> N70",
        "    end",
        '    GW0 -. "RegLink" .-> U0',
        f'    U0 -. "(3) {r3["data_latency_cc"]} CC / II={r3["steady_ii"]:.2f}" .-> U1',
        '    U1 -. "RegLink" .-> GW1',
        "```",
        "",
        "### Latency (CC) — Setup + First Tile (left) & Data Latency (right)",
        "",
        "```mermaid",
        "xychart-beta",
        f'    title "Private-Link Latency (CC) — {r0["tiles"]} Tiles"',
        f"    x-axis [{labels}]",
        f'    y-axis "Clock Cycles (CC)" 0 --> {lat_top}',
        f"    bar [{cold_lats}]",
        f"    bar [{data_lats}]",
        "```",
        "",
        "### Steady-State Throughput (tiles / CC) vs. 0.95 Gate",
        "",
        "```mermaid",
        "xychart-beta",
        f'    title "Steady-State Throughput (tiles/CC) — Gate >= {min_steady_throughput:.2f}"',
        f"    x-axis [{labels}]",
        '    y-axis "Throughput (tiles / CC)" 0 --> 1.1',
        f"    bar [{tps}]",
        f"    line [{thresh_line}]",
        "```",
        "",
    ]
    return "\n".join(lines)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out-dir", type=Path, required=True)
    parser.add_argument(
        "--build-dir", type=Path, help="Optional persistent bsc build cache directory"
    )
    parser.add_argument("--tiles", type=int, default=2000)
    parser.add_argument(
        "--min-steady-throughput",
        type=float,
        default=0.95,
        help="Fail CI if any setting's steady-state throughput (tiles/CC) falls below this threshold",
    )
    parser.add_argument("--bsc", help="Explicit path to bsc binary")
    parser.add_argument(
        "--bsc-contrib", type=Path, help="Explicit path to bsc-contrib directory"
    )
    parser.add_argument("--compile-timeout", type=int, default=2400)
    parser.add_argument("--sim-timeout", type=int, default=1200)
    parser.add_argument(
        "--link-jobs",
        type=int,
        default=min(os.cpu_count() or 1, 16),
        help="Parallel C++ compile jobs for bsc -parallel-sim-link",
    )
    args = parser.parse_args()

    repo_root = Path(__file__).resolve().parents[1]
    out_dir = args.out_dir.resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    build_dir = args.build_dir.resolve() if args.build_dir else (out_dir / "build")
    build_dir.mkdir(parents=True, exist_ok=True)

    bsc = find_bsc(args.bsc)
    bsv_paths = collect_bsv_paths(repo_root, args.bsc_contrib)
    test_bsv = repo_root / "hardware/test/Interconnect/PrivateLinkPerfTest.bsv"
    sim_exe = build_dir / "sim_private_link_perf"

    defines = [
        "-D", "HYBRID_VC",
        "-D", "HYBRID_HIERARCHICAL",
        "-D", "DAM_SPLIT_LOWER",
        "-D", "CHIPLET_SYSTEM",
        "-D", "CHIPLET_GRID_N=2",
        "-D", "CHIPLET_GRID_X=2",
        "-D", "CHIPLET_GRID_Y=1",
        "-D", "HYBRID_LOCAL_WIDTH=6",
        "-D", "HYBRID_LOCAL_HEIGHT=6",
        "-D", "SIM_SCALAR_BITS=1",
        "-D", f"PERF_NUM_TILES={args.tiles}",
    ]
    common = [
        bsc,
        "+RTS", "-K1G", "-RTS",
        "-sim", "-cpp", "-Xcpp", "-Wno-invalid-pp-token",
        "-bdir", str(build_dir),
        "-simdir", str(build_dir),
        "-info-dir", str(build_dir),
        "-p", bsv_paths,
        *defines,
    ]
    link_flags = [
        "-parallel-sim-link", str(max(1, args.link_jobs)),
        "-Xc++", "-O0",
    ]
    if sys.platform.startswith("linux") and shutil.which("ld.lld"):
        link_flags += ["-Xl", "-fuse-ld=lld"]

    print(
        f"[interconnect-perf] Compiling {test_bsv.name} (tiles={args.tiles})...",
        flush=True,
    )
    run_cmd(
        [*common, "-u", "-g", "mkPrivateLinkPerfTest", str(test_bsv)],
        cwd=build_dir,
        log_path=out_dir / "bsc_compile.log",
        timeout=args.compile_timeout,
    )

    print(
        f"[interconnect-perf] Linking Bluesim executable (jobs={max(1, args.link_jobs)}, -O0)...",
        flush=True,
    )
    run_cmd(
        [*common, *link_flags, "-e", "mkPrivateLinkPerfTest", "-o", str(sim_exe)],
        cwd=build_dir,
        log_path=out_dir / "bsc_link.log",
        timeout=args.compile_timeout,
    )

    print("[interconnect-perf] Running Bluesim...", flush=True)
    sim_out = run_cmd(
        [str(sim_exe)],
        cwd=build_dir,
        log_path=out_dir / "sim.log",
        timeout=args.sim_timeout,
    )

    rows = parse_results(
        sim_out,
        expected_tiles=args.tiles,
        min_steady_throughput=args.min_steady_throughput,
    )

    json_path = out_dir / "private_link_perf.json"
    svg_path = out_dir / "private_link_perf.svg"
    md_path = out_dir / "private_link_perf_summary.md"

    failures = [r for r in rows if not r["passed"]]
    payload = {
        "fabric": "HybridVC + Hierarchical Upper Router + Registered Chiplet Links",
        "defines": [
            "HYBRID_VC",
            "HYBRID_HIERARCHICAL",
            "DAM_SPLIT_LOWER",
            "CHIPLET_SYSTEM",
            "CHIPLET_GRID_N=2",
            "CHIPS=2x1",
        ],
        "tiles_per_setting": args.tiles,
        "min_steady_throughput": args.min_steady_throughput,
        "all_passed": not failures,
        "results": rows,
    }
    json_path.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")
    render_svg(rows, svg_path, args.min_steady_throughput)
    summary_md = render_markdown(rows, args.min_steady_throughput)
    md_path.write_text(summary_md, encoding="utf-8")

    gh_summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if gh_summary:
        with open(gh_summary, "a", encoding="utf-8") as fh:
            fh.write(summary_md + "\n")

    print("\n" + summary_md)
    print(f"[interconnect-perf] Wrote {json_path}, {svg_path}, {md_path}")

    if failures:
        details = ", ".join(
            f"{r['short']}={r['steady_throughput']:.4f} (II={r['steady_ii']:.4f})"
            for r in failures
        )
        raise SystemExit(
            f"FAIL: steady-state throughput below {args.min_steady_throughput:.2f} tiles/CC: {details}"
        )


if __name__ == "__main__":
    main()
