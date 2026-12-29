#!/usr/bin/env python3
"""CI runner & roofline-over-time visualizer for TP=2 4096x4096x16 GEMV on GRID_N=2.

Modes:
  - ooc-unrestricted : Unplaced Bluesim DAM operators, unrestricted off-chip credits
  - ooc-2credits     : Unplaced Bluesim DAM operators, 2 read credits/cycle
  - placed-credits   : Placed monolithic GRID_N=2 (2x2 GRID_N=1 DAM nodes), 2R/1W credits/cycle
  - placed-hbm2      : Placed 1x1 GRID_N=2 with Ramulator2 HBM2 (307.2 GB/s)
  - summarize        : Combine per-mode result JSONs & traces into a unified HTML/MD report

Every simulation mode enforces `--min-roofline-pct` (default 90.0%) and emits:
  - <result-json>            : structured cycle count + roofline metrics + pass/fail status
  - roofline_over_time.json  : binned instantaneous & cumulative roofline utilization series
  - roofline_over_time.svg   : vector chart of roofline utilization over time
  - roofline_over_time.html  : standalone HTML dashboard embedding the chart & metrics
"""
from __future__ import annotations

import argparse
from collections import deque
from contextlib import contextmanager
import fcntl
import html
import json
import os
import re
import select
import shutil
import subprocess
import sys
import time
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]

# Workload constants for 4096x4096x16 BF16 TP=2 GEMV (16x16 physical tiles = 512 B)
M_DIM, K_DIM, N_DIM = 16, 4096, 4096
TP_DEGREE = 2
TILE_BYTES = 16 * 16 * 2  # 512 B (BF16)
TOTAL_FLOPS = 2 * M_DIM * K_DIM * N_DIM  # 536,870,912
TOTAL_MATMUL_TILES = (M_DIM // 16) * (K_DIM // 16) * (N_DIM // 16)  # 65,536
IDEAL_READ_TILES = (K_DIM // 16) * (N_DIM // 16) + (M_DIM // 16) * (K_DIM // 16)  # 65,792
IDEAL_WRITE_TILES = (M_DIM // 16) * (N_DIM // 16)  # 256
IDEAL_READ_BYTES = IDEAL_READ_TILES * TILE_BYTES  # 33,685,504
HBM2_PEAK_BYTES_PER_CYCLE = 307.2  # HBM2_8Gb @ 2400 Mbps, 8 ch * 128b @ 1 GHz

IDEAL_ROOFLINE_CYCLES = {
    "ooc-unrestricted": TOTAL_MATMUL_TILES / TP_DEGREE,            # 32,768 (compute)
    "ooc-2credits": IDEAL_READ_TILES / 2.0,                        # 32,896 (2 read credits/cyc)
    "placed-credits": IDEAL_READ_TILES / 2.0,                      # 32,896 (2 read credits/cyc)
    "placed-hbm2": IDEAL_READ_BYTES / HBM2_PEAK_BYTES_PER_CYCLE,   # 109,653.33 (HBM2 read)
}

ROOFLINE_LABEL = {
    "ooc-unrestricted": "Compute roofline (2 MMUs @ 1 tile/cyc = 32,768 cyc)",
    "ooc-2credits": "Memory roofline (2 read credits/cyc = 32,896 cyc)",
    "placed-credits": "Memory roofline (2 read credits/cyc = 32,896 cyc)",
    "placed-hbm2": "HBM2 read roofline (307.2 GB/s @ 1 GHz = 109,653 cyc)",
}

MODE_DISPLAY = {
    "ooc-unrestricted": "OOC Elasticy (Unrestricted)",
    "ooc-2credits": "OOC Elasticy (2 Read Credits/cyc)",
    "placed-credits": "Placed Elasticy GRID_N=2 (2R/1W Credits)",
    "placed-hbm2": "Placed Elasticy GRID_N=2 (HBM2 Ramulator2)",
}


def ensure_step_tl_protos() -> None:
    proto_out = REPO_ROOT / "step_tl" / "src" / "proto"
    proto_dir = REPO_ROOT / "step_tl" / "step_perf_ir" / "proto"
    proto_out.mkdir(parents=True, exist_ok=True)
    has_grpc_protoc = (
        subprocess.run(
            [sys.executable, "-c", "import grpc_tools.protoc"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        ).returncode
        == 0
    )
    if has_grpc_protoc:
        cmd = [
            sys.executable, "-m", "grpc_tools.protoc",
            "-I.", f"--python_out={proto_out}",
            "graph.proto", "ops.proto", "datatype.proto", "func.proto",
        ]
    else:
        cmd = [
            "protoc", "--experimental_allow_proto3_optional",
            f"--python_out={proto_out}",
            "graph.proto", "ops.proto", "datatype.proto", "func.proto",
        ]
    subprocess.run(cmd, cwd=proto_dir, check=True)


@contextmanager
def symbolica_lock():
    """Serialize pnr invocations across parallel runners on the same host."""
    lock_dir = Path(os.environ.get("TMPDIR", "/tmp"))
    lock_dir.mkdir(parents=True, exist_ok=True)
    lock_path = lock_dir / "symbolica-pnr.lock"
    with open(lock_path, "w") as fh:
        fcntl.flock(fh.fileno(), fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(fh.fileno(), fcntl.LOCK_UN)


def run_cmd(cmd: list[str], *, env: dict[str, str], timeout: int, cwd: Path = REPO_ROOT) -> tuple[int, str]:
    print(f"+ {' '.join(cmd)}", flush=True)
    proc = subprocess.Popen(
        cmd, cwd=cwd, env=env,
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
    )
    lines: deque[str] = deque(maxlen=4000)
    assert proc.stdout is not None
    fd = proc.stdout.fileno()
    buf = ""
    start = time.monotonic()
    try:
        while True:
            remaining = timeout - (time.monotonic() - start)
            if remaining <= 0:
                proc.kill()
                proc.wait()
                raise subprocess.TimeoutExpired(cmd, timeout)
            ready, _, _ = select.select([fd], [], [], min(1.0, remaining))
            if ready:
                chunk = os.read(fd, 4096)
                if not chunk:
                    break
                text = chunk.decode("utf-8", errors="replace")
                sys.stdout.write(text)
                sys.stdout.flush()
                buf += text
                while "\n" in buf:
                    line, buf = buf.split("\n", 1)
                    lines.append(line + "\n")
            elif proc.poll() is not None:
                # Drain any remaining bytes after process exit
                while True:
                    ready_drain, _, _ = select.select([fd], [], [], 0.0)
                    if not ready_drain:
                        break
                    chunk = os.read(fd, 4096)
                    if not chunk:
                        break
                    text = chunk.decode("utf-8", errors="replace")
                    sys.stdout.write(text)
                    sys.stdout.flush()
                    buf += text
                break
        if buf:
            lines.append(buf)
        remaining = max(1.0, timeout - (time.monotonic() - start))
        rc = proc.wait(timeout=remaining)
    except subprocess.TimeoutExpired:
        proc.kill()
        proc.wait()
        raise
    return rc, "".join(lines)


def ensure_pnr_binary(env: dict[str, str]) -> Path:
    target_dir = Path(env["CARGO_TARGET_DIR"]) if env.get("CARGO_TARGET_DIR") else (REPO_ROOT / "compiler" / "target")
    # Touch step_perf_ir .proto files so compiler/build.rs always regenerates
    # OUT_DIR/step_perf_ir.rs for this checkout even when CARGO_TARGET_DIR is
    # shared across runners/branches with different submodule revisions.
    proto_dir = REPO_ROOT / "compiler" / "step_perf_ir" / "proto"
    if proto_dir.is_dir():
        for proto in proto_dir.glob("*.proto"):
            proto.touch()
    # Always run cargo build (incremental when up-to-date) because CARGO_TARGET_DIR
    # is shared across branches on self-hosted runners; reusing a stale pnr built
    # from another branch can emit BSV configs incompatible with this checkout.
    rc, _ = run_cmd(
        ["cargo", "build", "--release", "--bin", "pnr"],
        env=env, timeout=1800, cwd=REPO_ROOT / "compiler",
    )
    if rc != 0:
        raise RuntimeError(f"cargo build --release --bin pnr failed with exit code {rc}")
    return target_dir / "release" / "pnr"


def compile_gemv_pb(out_dir: Path, seed: int = 42) -> Path:
    ensure_step_tl_protos()
    sys.path.insert(0, str(REPO_ROOT / "step_tl" / "src"))
    sys.path.insert(0, str(REPO_ROOT / "step_tl" / "src" / "proto"))
    sys.path.insert(0, str(REPO_ROOT))
    from sim import serialize  # noqa: PLC0415
    from example.programs.gemv_4kx4kx16_tp2 import build_graph  # noqa: PLC0415

    pb_path = out_dir / "gemv_4kx4kx16_tp2.pb"
    graph = build_graph(seed=seed)
    serialize(graph, str(pb_path), False)
    return pb_path


def generate_design(out_dir: Path, mode: str, env: dict[str, str]) -> Path:
    design_path = out_dir / f"design-{mode}.json"
    if mode == "placed-hbm2":
        cmd = [
            sys.executable, str(REPO_ROOT / "designs" / "generate.py"),
            "--mode", "non-chiplet", "--grid-n", "2", "--chips", "1x1",
            "--offchip-backend", "ramulator", "--ramulator-preset", "hbm2",
            "--name", "monolithic-n2-1x1-hbm2", "-o", str(design_path),
        ]
    else:
        cmd = [
            sys.executable, str(REPO_ROOT / "designs" / "generate.py"),
            "--mode", "non-chiplet", "--grid-n", "1", "--chips", "2x2",
            "--offchip-backend", "credits",
            "--offchip-read-refill", "2", "--offchip-write-refill", "1", "--offchip-refill-period", "1",
            "--name", "monolithic-n2-2x2-credits", "-o", str(design_path),
        ]
    rc, _ = run_cmd(cmd, env=env, timeout=120)
    if rc != 0:
        raise RuntimeError(f"designs/generate.py failed ({rc})")
    return design_path


def run_pnr_stage(pb_path: Path, pnr_out: Path, design_path: Path, env: dict[str, str], *, export_ooc: bool) -> Path:
    pnr_bin = ensure_pnr_binary(env)
    run_env = dict(env)
    run_env["HWSIM_FABRIC"] = str(design_path)
    cmd = [str(pnr_bin), "--pb", str(pb_path), "--out-dir", str(pnr_out)]
    if export_ooc:
        # Export operator-dfsim/graph.json without running software dfsim or operator runtime
        ooc_dir = pnr_out.parent / "operator-dfsim"
        ooc_dir.mkdir(parents=True, exist_ok=True)
        run_env["HWSIM_DFSIM_BACKEND"] = "bluesim"
        run_env["HWSIM_OPERATOR_DIR"] = str(ooc_dir)
        run_env["HWSIM_OPERATOR_EXPORT_ONLY"] = "1"
        cmd.append("--dfsim-only")
    with symbolica_lock():
        rc, _ = run_cmd(cmd, env=run_env, timeout=600)
    if rc != 0 and not (export_ooc and (pnr_out.parent / "operator-dfsim" / "graph.json").is_file()):
        raise RuntimeError(f"pnr failed with exit code {rc}")
    return pnr_out


def export_ooc_graph(pb_path: Path, out_dir: Path, design_path: Path, env: dict[str, str]) -> Path:
    """Export operator-dfsim/graph.json via pnr (downtile + operator_dfsim export)."""
    pnr_bin = ensure_pnr_binary(env)
    pnr_out = out_dir / "pnr_out"
    pnr_out.mkdir(parents=True, exist_ok=True)
    ooc_dir = out_dir / "operator-dfsim"
    ooc_dir.mkdir(parents=True, exist_ok=True)
    run_env = dict(env)
    run_env["HWSIM_FABRIC"] = str(design_path)
    run_env["HWSIM_DFSIM_BACKEND"] = "bluesim"
    run_env["HWSIM_OPERATOR_DIR"] = str(ooc_dir)
    run_env["HWSIM_OPERATOR_EXPORT_ONLY"] = "1"
    graph_json = ooc_dir / "graph.json"
    if not graph_json.is_file():
        with symbolica_lock():
            rc, _ = run_cmd(
                [str(pnr_bin), "--pb", str(pb_path), "--out-dir", str(pnr_out), "--dfsim-only"],
                env=run_env, timeout=180,
            )
        if rc != 0:
            raise RuntimeError(f"pnr operator export failed with exit code {rc}")
    if not graph_json.is_file():
        raise RuntimeError(f"Expected {graph_json} to be exported by pnr")
    return graph_json


# ---------------------------------------------------------------------------
# Roofline-over-time extraction & SVG/HTML visualization (zero dependencies)
# ---------------------------------------------------------------------------

def bin_events_to_series(
    event_cycles: list[int],
    total_cycles: int,
    peak_events_per_cycle: float,
    window: int,
) -> list[dict]:
    """Bin per-cycle tile events into [start, end) windows with inst & cum roofline %."""
    if total_cycles <= 0:
        return []
    n_bins = max(1, (total_cycles + window - 1) // window)
    counts = [0] * n_bins
    for c in event_cycles:
        if 0 <= c < total_cycles:
            counts[c // window] += 1
        elif c >= total_cycles:
            counts[-1] += 1
    series = []
    cum_events = 0
    for i, cnt in enumerate(counts):
        c0 = i * window
        c1 = min(total_cycles, (i + 1) * window)
        dt = max(1, c1 - c0)
        cum_events += cnt
        inst_pct = 100.0 * cnt / (peak_events_per_cycle * dt)
        cum_pct = 100.0 * cum_events / (peak_events_per_cycle * c1)
        series.append({
            "cycle_start": c0,
            "cycle_end": c1,
            "cycle_mid": 0.5 * (c0 + c1),
            "events": cnt,
            "inst_roofline_pct": round(inst_pct, 2),
            "cum_roofline_pct": round(cum_pct, 2),
        })
    return series


def extract_ooc_series(run_dir: Path, mode: str, total_cycles: int, window: int = 512) -> tuple[list[dict], str]:
    rt = json.loads((run_dir / "runtime.json").read_text())
    if mode == "ooc-unrestricted":
        target_ids = {n["id"] for n in rt["nodes"] if n.get("kind") == "Matmul"}
        peak_per_cyc = float(TP_DEGREE)  # 2 MMUs @ 1 tile/cycle
        metric_desc = "Compute utilization (Matmul tiles / 2 MMUs per cycle)"
    else:
        target_ids = {n["id"] for n in rt["nodes"] if n.get("kind") == "AddressStream" and not n.get("inputs")}
        peak_per_cyc = 2.0  # 2 read credits/cycle
        metric_desc = "Off-chip read utilization (Read tiles / 2 credits per cycle)"

    event_cycles: list[int] = []
    trace_path = run_dir / "trace.jsonl"
    if trace_path.is_file():
        with trace_path.open("r", encoding="utf-8") as fh:
            for line in fh:
                if '"dir":"send"' not in line:
                    continue
                d = json.loads(line)
                if d.get("node") in target_ids:
                    event_cycles.append(int(d["cycle"]))
    return bin_events_to_series(event_cycles, total_cycles, peak_per_cyc, window), metric_desc


_PLACED_DATA_RE = re.compile(
    r"\[CC:\s*(\d+)\]\s+CU -> VC Interconnect\b.*tagged Tag_Data <tagged Tag_Tile\b.*ComputeType_MMU"
)


def extract_placed_series(sim_log: Path, mode: str, total_cycles: int, window: int = 1024) -> tuple[list[dict], str]:
    event_cycles: list[int] = []
    if sim_log.is_file():
        with sim_log.open("r", encoding="utf-8", errors="replace") as fh:
            for line in fh:
                if "ComputeType_MMU" in line and "Tag_Tile" in line and "CU -> VC Interconnect" in line:
                    m = _PLACED_DATA_RE.search(line)
                    if m:
                        event_cycles.append(int(m.group(1)))
    if mode == "placed-hbm2":
        peak_per_cyc = HBM2_PEAK_BYTES_PER_CYCLE / TILE_BYTES  # 0.6 tiles/cycle = 307.2 B/cycle
        metric_desc = "HBM2 read utilization (IO->MMU tiles * 512 B / 307.2 B/cyc)"
        window = max(window, 2048)
    else:
        peak_per_cyc = 2.0  # 2 read credits/cycle
        metric_desc = "Off-chip read utilization (IO->MMU tiles / 2 credits per cycle)"
    return bin_events_to_series(event_cycles, total_cycles, peak_per_cyc, window), metric_desc


def render_svg_chart(
    series: list[dict],
    *,
    title: str,
    subtitle: str,
    overall_pct: float,
    min_pct: float,
    total_cycles: int,
    width: int = 960,
    height: int = 420,
) -> str:
    ml, mr, mt, mb = 72, 32, 62, 56
    pw = width - ml - mr
    ph = height - mt - mb
    y_max = max(110.0, max((p["inst_roofline_pct"] for p in series), default=100.0) * 1.05)
    y_max = min(130.0, max(110.0, y_max))
    x_max = max(1, total_cycles)

    def sx(c: float) -> float:
        return ml + (c / x_max) * pw

    def sy(pct: float) -> float:
        clamped = max(0.0, min(y_max, pct))
        return mt + ph - (clamped / y_max) * ph

    inst_pts = " ".join(f"{sx(p['cycle_mid']):.1f},{sy(p['inst_roofline_pct']):.1f}" for p in series)
    cum_pts = " ".join(f"{sx(p['cycle_end']):.1f},{sy(p['cum_roofline_pct']):.1f}" for p in series)
    area_pts = (
        f"{sx(0):.1f},{sy(0):.1f} " + inst_pts + f" {sx(total_cycles):.1f},{sy(0):.1f}"
        if series else ""
    )

    grid_lines = []
    for pct in (0, 20, 40, 60, 80, 100):
        if pct <= y_max:
            y = sy(pct)
            grid_lines.append(
                f'<line x1="{ml}" y1="{y:.1f}" x2="{width - mr}" y2="{y:.1f}" '
                f'stroke="#2a3142" stroke-width="1"/>'
                f'<text x="{ml - 10}" y="{y + 4:.1f}" text-anchor="end" '
                f'fill="#9aa6bf" font-size="11">{pct}%</text>'
            )

    x_ticks = []
    for i in range(6):
        c = int(round(x_max * i / 5))
        x = sx(c)
        x_ticks.append(
            f'<line x1="{x:.1f}" y1="{mt}" x2="{x:.1f}" y2="{mt + ph}" '
            f'stroke="#232938" stroke-width="1"/>'
            f'<text x="{x:.1f}" y="{mt + ph + 20}" text-anchor="middle" '
            f'fill="#9aa6bf" font-size="11">{c:,}</text>'
        )

    y_thresh = sy(min_pct)
    y_overall = sy(overall_pct)
    badge_col = "#22c55e" if overall_pct >= min_pct else "#ef4444"

    return f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {width} {height}" width="{width}" height="{height}" style="font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, sans-serif; background:#0f1420; border-radius:10px;">
  <text x="{ml}" y="28" fill="#f1f5f9" font-size="17" font-weight="600">{html.escape(title)}</text>
  <text x="{ml}" y="47" fill="#94a3b8" font-size="12">{html.escape(subtitle)}</text>
  <rect x="{width - 215}" y="14" width="185" height="30" rx="6" fill="#182032" stroke="{badge_col}" stroke-width="1.5"/>
  <text x="{width - 122}" y="34" text-anchor="middle" fill="{badge_col}" font-size="13" font-weight="700">Overall: {overall_pct:.2f}% (min {min_pct:.0f}%)</text>

  {"".join(grid_lines)}
  {"".join(x_ticks)}

  <line x1="{ml}" y1="{y_thresh:.1f}" x2="{width - mr}" y2="{y_thresh:.1f}" stroke="#f59e0b" stroke-width="1.8" stroke-dasharray="6,4"/>
  <text x="{width - mr - 4}" y="{y_thresh - 6:.1f}" text-anchor="end" fill="#f59e0b" font-size="11" font-weight="600">CI Threshold ({min_pct:.0f}%)</text>

  <line x1="{ml}" y1="{y_overall:.1f}" x2="{width - mr}" y2="{y_overall:.1f}" stroke="{badge_col}" stroke-width="1.2" stroke-dasharray="3,4" opacity="0.8"/>

  {f'<polygon points="{area_pts}" fill="#38bdf8" opacity="0.14"/>' if area_pts else ''}
  {f'<polyline fill="none" stroke="#38bdf8" stroke-width="2" points="{inst_pts}"/>' if inst_pts else ''}
  {f'<polyline fill="none" stroke="#a78bfa" stroke-width="2.2" points="{cum_pts}"/>' if cum_pts else ''}

  <rect x="{ml}" y="{mt}" width="{pw}" height="{ph}" fill="none" stroke="#334155" stroke-width="1.2"/>
  <text x="{ml + pw / 2:.1f}" y="{height - 14}" text-anchor="middle" fill="#cbd5e1" font-size="12">Simulation Cycle</text>
  <text x="18" y="{mt + ph / 2:.1f}" text-anchor="middle" fill="#cbd5e1" font-size="12" transform="rotate(-90 18 {mt + ph / 2:.1f})">Roofline Utilization (%)</text>

  <g transform="translate({ml + 12}, {mt + 12})">
    <rect width="275" height="24" rx="4" fill="#0f1420" opacity="0.82"/>
    <line x1="8" y1="12" x2="26" y2="12" stroke="#38bdf8" stroke-width="2.5"/>
    <text x="32" y="16" fill="#e2e8f0" font-size="11">Windowed Inst. (%)</text>
    <line x1="145" y1="12" x2="163" y2="12" stroke="#a78bfa" stroke-width="2.5"/>
    <text x="169" y="16" fill="#e2e8f0" font-size="11">Cumulative (%)</text>
  </g>
</svg>
"""


def write_mode_visualization(
    out_dir: Path,
    result: dict,
    series: list[dict],
    metric_desc: str,
) -> tuple[Path, Path, Path]:
    series_json = out_dir / "roofline_over_time.json"
    svg_path = out_dir / "roofline_over_time.svg"
    html_path = out_dir / "roofline_over_time.html"

    series_json.write_text(json.dumps({
        "mode": result["mode"],
        "metric": metric_desc,
        "total_cycles": result["cycles"],
        "ideal_roofline_cycles": result["ideal_roofline_cycles"],
        "roofline_utilization_pct": result["roofline_utilization_pct"],
        "min_roofline_pct": result["min_roofline_pct"],
        "series": series,
    }, indent=2) + "\n")

    svg = render_svg_chart(
        series,
        title=f"GEMV 4kx4kx16 TP=2 — {MODE_DISPLAY.get(result['mode'], result['mode'])}",
        subtitle=f"{metric_desc} | {ROOFLINE_LABEL.get(result['mode'], '')}",
        overall_pct=result["roofline_utilization_pct"],
        min_pct=result["min_roofline_pct"],
        total_cycles=result["cycles"],
    )
    svg_path.write_text(svg, encoding="utf-8")

    passed = result["status"] == "pass"
    badge = "PASS" if passed else "FAIL"
    badge_bg = "#14532d" if passed else "#7f1d1d"
    badge_fg = "#86efac" if passed else "#fca5a5"
    doc = f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8"/>
<title>GEMV Roofline CI — {html.escape(result['mode'])}</title>
<style>
  body {{ background:#0b0f19; color:#e2e8f0; font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,sans-serif; margin:28px auto; max-width:1020px; padding:0 16px; }}
  .cards {{ display:grid; grid-template-columns:repeat(4,1fr); gap:12px; margin:18px 0 22px; }}
  .card {{ background:#131a2a; border:1px solid #24304a; border-radius:10px; padding:14px 16px; }}
  .label {{ color:#94a3b8; font-size:12px; text-transform:uppercase; letter-spacing:0.04em; }}
  .val {{ font-size:22px; font-weight:700; margin-top:4px; }}
  .badge {{ display:inline-block; padding:3px 10px; border-radius:999px; font-size:12px; font-weight:700; background:{badge_bg}; color:{badge_fg}; }}
</style>
</head>
<body>
  <h1>GEMV 4096×4096×16 (TP=2) — {html.escape(MODE_DISPLAY.get(result['mode'], result['mode']))} <span class="badge">{badge}</span></h1>
  <div class="cards">
    <div class="card"><div class="label">Total Cycles</div><div class="val">{result['cycles']:,}</div></div>
    <div class="card"><div class="label">Ideal Roofline</div><div class="val">{result['ideal_roofline_cycles']:,.0f}</div></div>
    <div class="card"><div class="label">Roofline Utilization</div><div class="val">{result['roofline_utilization_pct']:.2f}%</div></div>
    <div class="card"><div class="label">Required Minimum</div><div class="val">&ge; {result['min_roofline_pct']:.1f}%</div></div>
  </div>
  {svg}
</body>
</html>
"""
    html_path.write_text(doc, encoding="utf-8")
    return series_json, svg_path, html_path


def run_ooc_mode(args, env: dict[str, str], out_dir: Path) -> tuple[int, Path, str]:
    pb_path = compile_gemv_pb(out_dir)
    design_path = generate_design(out_dir, args.mode, env)
    graph_json = export_ooc_graph(pb_path, out_dir, design_path, env)

    data_dir = out_dir / "data"
    data_dir.mkdir(parents=True, exist_ok=True)

    run_py = REPO_ROOT / "hardware" / "sim" / "operators" / "run.py"
    rc, output = run_cmd(
        [
            sys.executable, str(run_py), str(graph_json),
            "--data-dir", str(data_dir),
            "--scalar-bits", "1",
            "--tensor-io", "mock",
            "--threads", str(args.threads),
            "--max-cycles", "200000",
            "--timeout-secs", str(args.timeout_secs),
        ],
        env=env, timeout=args.timeout_secs + 7200,
    )
    if rc != 0:
        raise RuntimeError(f"ooc-elasticy run.py failed ({rc})")

    runs_root = graph_json.parent / "runs"
    run_dirs = sorted([p for p in runs_root.iterdir() if p.is_dir()], key=lambda p: p.stat().st_mtime)
    base_run = run_dirs[-1]

    if args.mode == "ooc-unrestricted":
        res = json.loads((base_run / "result.json").read_text())
        if res.get("status") != "complete":
            raise RuntimeError(f"ooc-unrestricted did not complete: {res}")
        return int(res["cycles"]), base_run, ""

    # ooc-2credits: patch runtime.json with 1 chiplet, 2 read credits/cycle and re-run native binary
    dst_run = runs_root / "ooc_2credits"
    if dst_run.exists():
        shutil.rmtree(dst_run)
    dst_run.mkdir(parents=True)
    shutil.copytree(base_run / "data", dst_run / "data")
    rt = json.loads((base_run / "runtime.json").read_text())
    rt["run_dir"] = str(dst_run)
    rt["data_dir"] = str(dst_run / "data")
    rt["read_chiplets"] = 1
    rt["read_credits"] = 2
    for n in rt["nodes"]:
        if n.get("kind") in ("AddressStream", "Bufferize"):
            n["read_client"] = {"chiplet": 0, "phase": 0}
    (dst_run / "runtime.json").write_text(json.dumps(rt))

    target_dir = Path(env["CARGO_TARGET_DIR"]) if env.get("CARGO_TARGET_DIR") else (
        REPO_ROOT / "hardware" / "sim" / "operators" / "runtime" / "target"
    )
    runtime_bin = target_dir / "release" / "elasticy-operators"
    if not runtime_bin.is_file():
        runtime_bin = REPO_ROOT / "hardware" / "sim" / "operators" / "runtime" / "target" / "release" / "elasticy-operators"
    rc, _ = run_cmd([str(runtime_bin), str(dst_run / "runtime.json")], env=env, timeout=args.timeout_secs)
    if rc != 0:
        raise RuntimeError(f"ooc-2credits elasticy-operators failed ({rc})")
    res = json.loads((dst_run / "result.json").read_text())
    if res.get("status") != "complete":
        raise RuntimeError(f"ooc-2credits did not complete: {res}")
    return int(res["cycles"]), dst_run, ""


def encode_instructions_s1(packed_bsv: Path, out_dir: Path, env: dict[str, str]) -> Path:
    sys.path.insert(0, str(REPO_ROOT / "scripts"))
    sys.path.insert(0, str(REPO_ROOT / "hardware" / "res"))
    from encode_packed_chunks import encode  # noqa: PLC0415

    enc_dir = out_dir / "encode_out"
    enc_dir.mkdir(parents=True, exist_ok=True)
    enc_env = dict(env, LC_ALL="C", LANG="C")
    defs = "-D SIM_SCALAR_BITS=1 -D DAM_CONFIG_BITS=8192 -D CHIPLET_SYSTEM -D CHIPLET_GRID_N=2"
    return encode(packed_bsv, enc_dir, defs, make_cmd=["make"], env=enc_env, backend="constants")


def ensure_ramulator_and_hbm2_gate(out_dir: Path, env: dict[str, str]) -> tuple[Path, Path, Path]:
    ram_root = Path(os.environ.get("RAMULATOR_ROOT") or (out_dir / "ramulator2")).resolve()
    if not (ram_root / "libramulator.so").is_file() and not (ram_root / "libramulator.dylib").is_file():
        rc, _ = run_cmd(
            [sys.executable, str(REPO_ROOT / "hardware" / "sim" / "ramulator_io" / "build_ramulator.py"),
             "--root", str(ram_root), "--jobs", str(os.cpu_count() or 8)],
            env=env, timeout=1800,
        )
        if rc != 0:
            raise RuntimeError(f"build_ramulator.py failed ({rc})")

    gate_dir = Path(os.environ.get("HBM2_GATE_DIR") or (out_dir / "hbm2_gate")).resolve()
    gate_json = gate_dir / "gate.json"
    hbm2_json = gate_dir / "hbm2.json"
    gate_env = dict(env, GHCRTS=env.get("GHCRTS", "-M12G -K3G -A16M -c0"))
    rc, _ = run_cmd(
        [sys.executable, str(REPO_ROOT / "hardware" / "sim" / "ramulator_io" / "run_tests.py"),
         "--ramulator", str(ram_root), "--out", str(gate_dir), "--preset", "hbm2", "--reuse-bsv"],
        env=gate_env, timeout=1800,
    )
    if rc != 0 or not gate_json.is_file():
        raise RuntimeError(f"HBM2 qualification gate failed ({rc})")
    return ram_root, gate_json, hbm2_json


def run_placed_mode(args, env: dict[str, str], out_dir: Path) -> tuple[int, Path]:
    pb_path = compile_gemv_pb(out_dir)
    design_path = generate_design(out_dir, args.mode, env)
    pnr_out = out_dir / "pnr_out"
    run_pnr_stage(pb_path, pnr_out, design_path, env, export_ooc=False)

    packed_bsv = pnr_out / "graph" / "PackedConfigs.bsv"
    instr = encode_instructions_s1(packed_bsv, out_dir, env)
    data_dir = out_dir / "data"
    data_dir.mkdir(parents=True, exist_ok=True)
    shutil.copy2(instr, data_dir / "instructions.hex")

    sim_dir = out_dir / f"sim_{args.mode}"
    dam_cfg_path = out_dir / f"run_{args.mode}.json"
    sim_env = dict(env, DAM_MOCK_TENSOR_WRITES="1")

    if args.mode == "placed-credits":
        sim_env["DAM_MOCK_TENSOR_READS"] = "1"
        dam_cfg = {
            "design": str(design_path),
            "grid_n": 1, "grid_x": 2, "grid_y": 2,
            "opt_level": args.opt_level, "scalar_bits": 1,
            "link_mode": "ordinary", "transport_mode": "legacy",
            "instructions": str(instr),
            "data_dir": str(data_dir),
            "run_dir": str(sim_dir),
            "max_cycles": 500000,
        }
    else:
        ram_root, gate_json, hbm2_json = ensure_ramulator_and_hbm2_gate(out_dir, env)
        layout_path = out_dir / "io_layout.json"
        layout = {
            "schema": 1,
            "scope": "IO reads only; BF16 tensor traffic; synthetic tensor payload",
            "allocated_bytes": {"0": IDEAL_READ_BYTES},
            "regions": [
                {"chiplet": 0, "file_id": 0, "base": 0, "size": 131072,
                 "simulation_scalar_bits": 1, "metadata": False, "synthetic": True,
                 "path": str((data_dir / "0.hex").resolve())},
                {"chiplet": 0, "file_id": 2, "base": 131072, "size": 16777216,
                 "simulation_scalar_bits": 1, "metadata": False, "synthetic": True,
                 "path": str((data_dir / "2.hex").resolve())},
                {"chiplet": 0, "file_id": 4, "base": 131072 + 16777216, "size": 16777216,
                 "simulation_scalar_bits": 1, "metadata": False, "synthetic": True,
                 "path": str((data_dir / "4.hex").resolve())},
            ],
        }
        layout_path.write_text(json.dumps(layout, indent=2) + "\n")
        sim_env.update({
            "DAM_IO_RAMULATOR": "1",
            "RAMULATOR_ROOT": str(ram_root),
            "ELASTICY_RAMULATOR_GATE": str(gate_json),
            "ELASTICY_RAMULATOR_CONFIG": str(hbm2_json),
            "ELASTICY_IO_LAYOUT": str(layout_path),
        })
        dam_cfg = {
            "design": str(design_path),
            "grid_n": 2, "grid_x": 1, "grid_y": 1,
            "opt_level": args.opt_level, "scalar_bits": 1,
            "link_mode": "ordinary", "transport_mode": "legacy",
            "instructions": str(instr),
            "data_dir": str(data_dir),
            "run_dir": str(sim_dir),
            "max_cycles": 500000,
        }

    dam_cfg_path.write_text(json.dumps(dam_cfg, indent=2) + "\n")
    rc, output = run_cmd(
        [sys.executable, str(REPO_ROOT / "hardware" / "sim" / "dam" / "cli.py"),
         "run", str(dam_cfg_path), "--timeout-secs", str(args.timeout_secs)],
        env=sim_env, timeout=args.timeout_secs + 10800,
    )
    if rc != 0:
        raise RuntimeError(f"DAM {args.mode} simulation failed ({rc})")

    m = re.search(r"CHIPLET_EXECUTION_CYCLES=(\d+)", (sim_dir / "completion.log").read_text())
    if not m:
        raise RuntimeError(f"Could not parse CHIPLET_EXECUTION_CYCLES from {sim_dir / 'completion.log'}")
    return int(m.group(1)), sim_dir / "simulation.log"


def run_summarize(results_dir: Path, out_html: Path) -> int:
    modes = ("ooc-unrestricted", "ooc-2credits", "placed-credits", "placed-hbm2")
    rows = []
    svg_blocks = []
    all_ok = True

    for mode in modes:
        p = results_dir / f"{mode}-result.json"
        if not p.is_file():
            continue
        d = json.loads(p.read_text())
        ok = d.get("status") == "pass"
        all_ok = all_ok and ok
        rows.append(d)
        svg_file = results_dir / f"{mode}-roofline_over_time.svg"
        if svg_file.is_file():
            svg_blocks.append(f'<div style="margin:24px 0;">{svg_file.read_text(encoding="utf-8")}</div>')

    if not rows:
        print("ERROR: No GEMV roofline result JSONs found", file=sys.stderr)
        return 1

    md = [
        "## GEMV 4096×4096×16 (TP=2, GRID_N=2) Roofline CI Summary",
        "",
        "| Mode | Status | Total Cycles | Ideal Roofline | Roofline Util | Min Required | Wall Time |",
        "|---|---|---:|---:|---:|---:|---:|",
    ]
    for d in rows:
        st = "✅ pass" if d.get("status") == "pass" else "❌ fail"
        cyc = f"{d['cycles']:,}" if d.get("cycles") is not None else "n/a"
        ideal = f"{d['ideal_roofline_cycles']:,.0f}" if d.get("ideal_roofline_cycles") is not None else "n/a"
        pct = f"{d['roofline_utilization_pct']:.2f}%" if d.get("roofline_utilization_pct") is not None else "n/a"
        req = f"≥ {d.get('min_roofline_pct', 90.0):.0f}%"
        wall = f"{d.get('wall_secs', 0.0):.1f}s"
        md.append(f"| `{d['mode']}` | {st} | `{cyc}` | `{ideal}` | **{pct}** | {req} | {wall} |")
    text = "\n".join(md) + "\n"
    print(text)
    if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(summary, "a", encoding="utf-8") as fh:
            fh.write(text)

    table_row_parts = []
    for d in rows:
        cyc_str = f"{d['cycles']:,}" if d.get("cycles") is not None else "n/a"
        ideal_str = f"{d['ideal_roofline_cycles']:,.0f}" if d.get("ideal_roofline_cycles") is not None else "n/a"
        pct_str = f"{d['roofline_utilization_pct']:.2f}%" if d.get("roofline_utilization_pct") is not None else "n/a"
        req_val = d.get("min_roofline_pct")
        req_str = f"{req_val:.0f}%" if req_val is not None else "90%"
        table_row_parts.append(
            f"<tr><td>{html.escape(MODE_DISPLAY.get(d['mode'], d['mode']))}</td>"
            f"<td>{'PASS' if d.get('status') == 'pass' else 'FAIL'}</td>"
            f"<td>{cyc_str}</td>"
            f"<td>{ideal_str}</td>"
            f"<td><strong>{pct_str}</strong></td>"
            f"<td>&ge; {req_str}</td></tr>"
        )
    table_rows = "".join(table_row_parts)
    out_html.parent.mkdir(parents=True, exist_ok=True)
    out_html.write_text(
        f"""<!doctype html><html lang="en"><head><meta charset="utf-8"/>
<title>GEMV 4kx4kx16 TP=2 Roofline CI Report</title>
<style>
  body {{ background:#0b0f19; color:#e2e8f0; font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,sans-serif; margin:28px auto; max-width:1020px; padding:0 16px; }}
  table {{ width:100%; border-collapse:collapse; margin:18px 0 24px; background:#131a2a; border-radius:10px; overflow:hidden; }}
  th, td {{ padding:10px 14px; border-bottom:1px solid #24304a; text-align:right; }}
  th:first-child, td:first-child, th:nth-child(2), td:nth-child(2) {{ text-align:left; }}
  th {{ color:#94a3b8; font-size:12px; text-transform:uppercase; }}
</style></head><body>
<h1>GEMV 4096×4096×16 (TP=2, GRID_N=2) Roofline CI Report</h1>
<table><thead><tr><th>Mode</th><th>Status</th><th>Total Cycles</th><th>Ideal Roofline</th><th>Roofline Util</th><th>Threshold</th></tr></thead>
<tbody>{table_rows}</tbody></table>
{"".join(svg_blocks)}
</body></html>\n""",
        encoding="utf-8",
    )
    return 0 if all_ok else 1


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--mode", required=True,
                   choices=("ooc-unrestricted", "ooc-2credits", "placed-credits", "placed-hbm2", "summarize"))
    p.add_argument("--out-dir", type=Path, required=True)
    p.add_argument("--result-json", type=Path)
    p.add_argument("--min-roofline-pct", type=float, default=90.0)
    p.add_argument("--threads", type=int, default=8)
    p.add_argument("--opt-level", type=int, choices=range(4), default=2)
    p.add_argument("--timeout-secs", type=int, default=7200)
    p.add_argument("--visualize-only-run-dir", type=Path,
                   help="Skip simulation and generate roofline-over-time artifacts from an existing run dir / simulation.log")
    p.add_argument("--visualize-only-cycles", type=int,
                   help="Cycle count to pair with --visualize-only-run-dir (optional for OOC)")
    args = p.parse_args()

    if args.mode == "summarize":
        return run_summarize(args.out_dir, args.out_dir / "gemv_roofline_summary.html")

    out_dir = args.out_dir.resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    result_json = (args.result_json or (out_dir / f"{args.mode}-result.json")).resolve()

    env = dict(os.environ)
    env.setdefault("PYO3_USE_ABI3_FORWARD_COMPATIBILITY", "1")
    t0 = time.monotonic()

    ideal_cycles = IDEAL_ROOFLINE_CYCLES[args.mode]
    cycles: int | None = None
    series: list[dict] = []
    metric_desc = ""
    error_msg: str | None = None

    try:
        if args.visualize_only_run_dir is not None:
            src = args.visualize_only_run_dir.resolve()
            if args.mode.startswith("ooc-"):
                res_file = src / "result.json"
                cycles = args.visualize_only_cycles or int(json.loads(res_file.read_text())["cycles"])
                series, metric_desc = extract_ooc_series(src, args.mode, cycles)
            else:
                sim_log = src if src.is_file() else (src / "simulation.log")
                if args.visualize_only_cycles is not None:
                    cycles = args.visualize_only_cycles
                else:
                    comp = sim_log.parent / "completion.log"
                    m = re.search(r"CHIPLET_EXECUTION_CYCLES=(\d+)", comp.read_text())
                    if not m:
                        raise RuntimeError(f"Could not parse cycles from {comp}")
                    cycles = int(m.group(1))
                series, metric_desc = extract_placed_series(sim_log, args.mode, cycles)
        elif args.mode.startswith("ooc-"):
            cycles, run_dir, _ = run_ooc_mode(args, env, out_dir)
            series, metric_desc = extract_ooc_series(run_dir, args.mode, cycles)
        else:
            cycles, sim_log = run_placed_mode(args, env, out_dir)
            series, metric_desc = extract_placed_series(sim_log, args.mode, cycles)
    except Exception as exc:
        error_msg = str(exc)
        print(f"[ci_gemv_roofline] ERROR: {error_msg}", file=sys.stderr, flush=True)

    wall_secs = round(time.monotonic() - t0, 2)
    util_pct = (100.0 * ideal_cycles / cycles) if cycles and cycles > 0 else 0.0
    passed = (error_msg is None) and (cycles is not None) and (util_pct >= args.min_roofline_pct)
    if error_msg is None and not passed:
        error_msg = f"Roofline utilization {util_pct:.2f}% is below required minimum {args.min_roofline_pct:.1f}%"
        print(f"[ci_gemv_roofline] FAIL: {error_msg}", file=sys.stderr, flush=True)

    result = {
        "mode": args.mode,
        "program": "gemv_4kx4kx16_tp2",
        "status": "pass" if passed else "fail",
        "cycles": cycles,
        "ideal_roofline_cycles": round(ideal_cycles, 2),
        "roofline_utilization_pct": round(util_pct, 2),
        "min_roofline_pct": args.min_roofline_pct,
        "wall_secs": wall_secs,
        "error": error_msg,
    }
    result_json.parent.mkdir(parents=True, exist_ok=True)
    result_json.write_text(json.dumps(result, indent=2) + "\n")

    if cycles is not None:
        _, svg_path, html_path = write_mode_visualization(out_dir, result, series, metric_desc)
        # Also copy mode-prefixed artifacts beside result_json for clean CI artifact upload
        shutil.copy2(svg_path, result_json.parent / f"{args.mode}-roofline_over_time.svg")
        shutil.copy2(html_path, result_json.parent / f"{args.mode}-roofline_over_time.html")
        shutil.copy2(out_dir / "roofline_over_time.json", result_json.parent / f"{args.mode}-roofline_over_time.json")

    print(
        f"[ci_gemv_roofline] mode={args.mode} status={result['status']} "
        f"cycles={cycles} ideal={ideal_cycles:.0f} util={util_pct:.2f}% "
        f"(min {args.min_roofline_pct:.1f}%)",
        flush=True,
    )
    return 0 if passed else 1


if __name__ == "__main__":
    raise SystemExit(main())
