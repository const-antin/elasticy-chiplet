#!/usr/bin/env python3
"""
End-to-end flow orchestrator for STeP → hwsim → elasticy.

Artifacts under --out-dir (default example/out/<program>/): step/ (STeP .pb, .npy,
sim outputs, graph viz, step_perf_gantt.html, dfsim reader {id}.hex), hwsim/ (PnR/dfsim,
dfsim_gantt.html). See scripts/example_out_layout.py.

Flags (combine freely, no flags = run full pipeline including dfsim):
  -c  compile    STeP program → graph.pb + .npy tensors
  -s  simulate   Run step_perf golden simulation → golden.json + step_perf_viz.html
  -p  pnr        hwsim place-and-route → PackedConfigs.bsv
  -d  dfsim      DAM dataflow simulation (downtile + passes only, no PnR).
                 Writes dfsim_graph.json / dfsim_trace.jsonl; refreshes `{id}.hex`
                 from LinearOffChipLoad_{id}.npy next to the .pb (needs prior -c).
                 Default dfsim hex uses random f32 placeholders for AddressReaders.
                 Pass --dfsim-real-hex to load compile-time .npy sidecars (including
                 SelectGen multihot masks and MetadataGen idx/seq_len/offset tensors)
                 instead — required for MoE routing / dynamic-attention graphs.
                 Pass --skip-fabric-capacity-check to bypass pre-pack fabric validation.
                 Runs by default with no flags; use explicit stage flags to omit it.
                 Wall-clock cap: env HWSIM_DF_SIM_TIMEOUT_SECS (default 15 in Rust), or
                 0 for no deadline; or pass --dfsim-timeout-secs from this script.
  -x  hex        Refresh dfsim reader {id}.hex sidecars from real .npy tensors
                 (step/, from dfsim_reader_hex_plan.json; needs prior -d)
  -e  elasticy   Run Bluesim (Phase A: instructions.hex, Phase B: full system)
  -a  analysis   Cross-sim IO report (analyze_cross_sim_io → analysis/analysis_report.json)
                 plus roofline HTML (analysis/roofline.html);
                 included in the default no-flag flow (use explicit flags to skip it)
  -v  visualize  Roofline plot only (analysis/roofline.html); same as -a today
  Gantt charts (step/step_perf_gantt.html, hwsim/dfsim_gantt.html) are built automatically
  after -s / -d when trace JSON exists, and refreshed on -a / -v / default full flow.

Examples:
  python3 scripts/run_flow.py tiny_linear          # full flow (c+s+d+p+x+e+a+v)
  python3 scripts/run_flow.py tiny_linear -cs      # compile + simulate only (no dfsim)
  python3 scripts/run_flow.py tiny_linear -cspxea  # through analysis, skip dfsim
  python3 scripts/run_flow.py tiny_linear -pe      # PnR + elasticy only
  python3 scripts/run_flow.py tiny_linear -cspdxeav # all stages named explicitly
  python3 scripts/run_flow.py tiny_linear -csda    # compile + sim + dfsim + analysis (+ roofline)
  python3 scripts/run_flow.py tiny_linear -cs -dv --dfsim-timeout-secs 60
  python3 scripts/run_flow.py tiny_linear -cs -dv --dfsim-timeout-secs 60 --detailed-step-perf
"""

from __future__ import annotations

import argparse
import datetime
import json
import os
import re
import subprocess
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
_SCRIPTS = Path(__file__).resolve().parent
if str(_SCRIPTS) not in sys.path:
    sys.path.insert(0, str(_SCRIPTS))

from example_out_layout import analysis_dir, hwsim_dir, step_dir

_log_file = None


class _TeeStream:
    """Write to multiple streams simultaneously."""

    def __init__(self, *streams):
        self.streams = streams

    def write(self, data: str) -> int:
        for s in self.streams:
            s.write(data)
            s.flush()
        return len(data)

    def flush(self) -> None:
        for s in self.streams:
            s.flush()

    def fileno(self):
        return self.streams[0].fileno()

    def isatty(self) -> bool:
        return False


def run(cmd: list[str], cwd: Path | None = None, env: dict | None = None,
        capture_file: Path | None = None) -> int:
    """Run a subprocess, streaming output to both terminal and log file. Returns exit code.

    If *capture_file* is given, subprocess output is additionally written there.
    """
    merged_env = {**os.environ, **(env or {})}
    print(f"  $ {' '.join(cmd)}")
    cap = open(capture_file, "w") if capture_file else None
    try:
        proc = subprocess.Popen(
            cmd, cwd=cwd, env=merged_env,
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            text=True, bufsize=1,
        )
        for line in proc.stdout:
            sys.stdout.write(line)
            if cap:
                cap.write(line)
        proc.wait()
    finally:
        if cap:
            cap.close()
    if proc.returncode != 0:
        print(f"  FAILED (exit {proc.returncode})", file=sys.stderr)
    return proc.returncode


def step_tl_env() -> dict:
    """Extra env vars for step_tl Python imports."""
    st = REPO_ROOT / "step_tl" / "src"
    paths = [str(st), str(st / "step_py"), str(st / "sim"), str(st / "proto")]
    existing = os.environ.get("PYTHONPATH", "")
    return {"PYTHONPATH": ":".join(paths + ([existing] if existing else []))}


def stage_compile(program: str, out_dir: Path, seed: int) -> bool:
    """Stage -c: compile STeP program to .pb + .npy."""
    print("\n[stage: compile]")
    rc = run(
        [sys.executable, str(REPO_ROOT / "scripts" / "build_and_simulate.py"),
         program, "--out-dir", str(out_dir), "--seed", str(seed)],
        env=step_tl_env(),
    )
    return rc == 0


def stage_simulate(
    program: str,
    out_dir: Path,
    seed: int,
    *,
    detailed_step_perf: bool = False,
) -> bool:
    """Stage -s: run step_perf golden simulation."""
    print("\n[stage: simulate]")
    trace_file = step_dir(out_dir) / "step_perf_aw_trace.jsonl"
    full_trace_file = step_dir(out_dir) / "step_perf_trace.jsonl"
    graph_json_file = step_dir(out_dir) / "step_perf_graph.json"
    env = step_tl_env()
    env["STEP_PERF_AW_TRACE_FILE"] = str(trace_file)
    env["STEP_PERF_TRACE"] = "jsonl"
    env["STEP_PERF_TRACE_FILE"] = str(full_trace_file)
    env["STEP_PERF_GRAPH_JSON"] = str(graph_json_file)
    cmd = [
        sys.executable,
        str(REPO_ROOT / "scripts" / "build_and_simulate.py"),
        program,
        "--out-dir",
        str(out_dir),
        "--seed",
        str(seed),
        "--simulate",
    ]
    if detailed_step_perf:
        cmd.append("--detailed-step-perf")
    rc = run(cmd, env=env)
    if rc == 0:
        if trace_file.exists():
            print(f"  [simulate] wrote {trace_file}")
        if full_trace_file.exists():
            n = sum(1 for _ in open(full_trace_file))
            print(f"  [simulate] wrote {full_trace_file} ({n} lines)")

    if rc == 0:
        pb_path = _resolve_pb(out_dir)
        viz_script = REPO_ROOT / "scripts" / "visualize_step_perf.py"
        viz_html = step_dir(out_dir) / "step_perf_viz.html"
        if viz_script.exists() and pb_path is not None and pb_path.exists():
            print("  [simulate] generating step_perf visualization …")
            rc_viz = run(
                [sys.executable, str(viz_script), "--out-dir", str(out_dir)],
            )
            if rc_viz == 0 and viz_html.exists():
                print(f"  [simulate] wrote {viz_html}")

    return rc == 0


def _resolve_pb(out_dir: Path) -> Path | None:
    """Return the .pb path from config.json, or None on error."""
    sd = step_dir(out_dir)
    config_path = sd / "config.json"
    if not config_path.exists():
        print(f"  error: {config_path} missing (run -c first)", file=sys.stderr)
        return None
    config = json.loads(config_path.read_text())
    pb_path = sd / f"{config['stem']}.pb"
    if not pb_path.exists():
        print(f"  error: {pb_path} missing (run -c first)", file=sys.stderr)
        return None
    return pb_path


def refresh_dfsim_viz(out_dir: Path) -> bool:
    """Build hwsim/dfsim_viz.html from existing dfsim_graph.json + dfsim_trace.jsonl."""
    hwsim_out = hwsim_dir(out_dir)
    trace_file = hwsim_out / "dfsim_trace.jsonl"
    graph_file = hwsim_out / "dfsim_graph.json"
    viz_script = REPO_ROOT / "hwsim" / "tools" / "visualize_df_sim.py"
    viz_html = hwsim_out / "dfsim_viz.html"

    if not viz_script.exists():
        print("  [dfsim-viz] skipped: visualize_df_sim.py not found", file=sys.stderr)
        return False
    if not trace_file.exists() or not graph_file.exists():
        print(
            "  [dfsim-viz] skipped: missing dfsim_trace.jsonl or dfsim_graph.json "
            f"(run -d / dfsim stage for {out_dir.name})",
            file=sys.stderr,
        )
        return False

    print("  [dfsim-viz] generating visualization …")
    rc_viz = run(
        [
            sys.executable,
            str(viz_script),
            "--graph",
            str(graph_file),
            "--trace",
            str(trace_file),
            "-o",
            str(viz_html),
        ],
    )
    if rc_viz == 0 and viz_html.exists():
        print(f"  [dfsim-viz] wrote {viz_html}")
        return True
    print("  [dfsim-viz] visualization failed", file=sys.stderr)
    return False


def stage_dfsim(
    out_dir: Path,
    timeout_secs: int | None = None,
    *,
    real_hex: bool = False,
    skip_fabric_capacity_check: bool = False,
) -> bool:
    """Stage -d: DAM dataflow simulation (graph load + downtile + passes + dfsim, no PnR).

    *timeout_secs* sets ``HWSIM_DF_SIM_TIMEOUT_SECS`` for the pnr child: wall-clock seconds
    before dfsim stops and keeps the trace (Rust default 15 if unset). Use ``0`` for no deadline.
    If *timeout_secs* is None, the environment variable is left as-is (if set) or Rust default applies.

    *real_hex* sets ``HWSIM_DFSIM_REAL_HEX=1`` so dfsim loads tensor / SelectGen sidecars
    instead of random AddressReader placeholders.
    """
    print("\n[stage: dfsim]")
    pb_path = _resolve_pb(out_dir)
    if pb_path is None:
        return False

    hwsim_out = hwsim_dir(out_dir)
    hwsim_out.mkdir(parents=True, exist_ok=True)

    trace_file = hwsim_out / "dfsim_trace.jsonl"
    graph_file = hwsim_out / "dfsim_graph.json"

    for f in (trace_file, graph_file):
        if f.exists():
            f.unlink()

    dfsim_env: dict[str, str] = {
        "HWSIM_DF_TRACE": "jsonl",
        "HWSIM_DF_TRACE_FILE": str(trace_file),
        "HWSIM_DF_GRAPH_JSON": str(graph_file),
    }
    if timeout_secs is not None:
        dfsim_env["HWSIM_DF_SIM_TIMEOUT_SECS"] = str(timeout_secs)
    if real_hex:
        dfsim_env["HWSIM_DFSIM_REAL_HEX"] = "1"
        print("  [dfsim] real hex: loading .npy sidecars (SelectGen + tensors)")

    rc = run(
        ["cargo", "run", "--bin", "pnr", "-p", "hwsim", "--",
         "--pb", str(pb_path),
         "--out-dir", str(hwsim_out),
         "--dfsim-only"] + (["--skip-fabric-capacity-check"] if skip_fabric_capacity_check else []),
        cwd=REPO_ROOT / "hwsim",
        env=dfsim_env,
    )
    if rc == 0:
        for f in (trace_file, graph_file):
            if f.exists():
                print(f"  [dfsim] wrote {f}")
        refresh_dfsim_viz(out_dir)

    return rc == 0


def stage_pnr(out_dir: Path, dfsim: bool, *, skip_fabric_capacity_check: bool = False) -> bool:
    """Stage -p: hwsim place-and-route."""
    print("\n[stage: place-and-route]")
    pb_path = _resolve_pb(out_dir)
    if pb_path is None:
        return False

    hwsim_out = hwsim_dir(out_dir)
    hwsim_out.mkdir(parents=True, exist_ok=True)

    cmd = [
        "cargo", "run", "--bin", "pnr", "-p", "hwsim", "--",
        "--pb", str(pb_path),
        "--out-dir", str(hwsim_out),
    ]
    if dfsim:
        cmd.append("--dfsim")
    if skip_fabric_capacity_check:
        cmd.append("--skip-fabric-capacity-check")

    rc = run(cmd, cwd=REPO_ROOT / "hwsim")
    return rc == 0


def stage_hex(out_dir: Path) -> bool:
    """Stage -x: generate dfsim reader hex files (numeric names in step/) from .npy sidecars."""
    print("\n[stage: hex-convert]")
    sd = step_dir(out_dir)

    pb_file = _resolve_pb(out_dir)
    if pb_file is None:
        return False
    plan_path = Path(pb_file).parent / "dfsim_reader_hex_plan.json"
    if not plan_path.exists():
        print(f"  [hex-convert] skipped: {plan_path} missing (run -d first)", file=sys.stderr)
        return True

    rc = run(
        [sys.executable, str(REPO_ROOT / "scripts" / "emit_dfsim_reader_hex.py"),
         "--out-dir", str(sd),
         "--pb", str(pb_file),
         "--plan", str(plan_path),
         "--from-npy"],
    )
    return rc == 0


def stage_analysis(out_dir: Path, hw_tile: str,
                   elasticy_log: Path | None = None,
                   ignore_performance: bool = False) -> bool:
    """Stage -a: cross-simulator IO analysis (step_perf + dfsim + elasticy)."""
    print("\n[stage: cross-sim analysis]")
    report_path = analysis_dir(out_dir) / "analysis_report.json"
    cmd = [
        sys.executable,
        str(REPO_ROOT / "scripts" / "analyze_cross_sim_io.py"),
        "--out-dir",
        str(out_dir),
        "--hw-tile",
        hw_tile,
        "--report-json",
        str(report_path),
    ]
    if elasticy_log and elasticy_log.exists():
        cmd += ["--elasticy-log", str(elasticy_log)]
    if ignore_performance:
        cmd.append("--ignore-performance")
    rc = run(cmd)
    if rc == 0 and report_path.exists():
        print(f"  [analysis] wrote {report_path}")
    return rc == 0


def stage_visualize(out_dir: Path) -> bool:
    """Stage -v: cross-simulator roofline plot (analysis/roofline.html)."""
    print("\n[stage: visualize]")
    rc = run(
        [sys.executable,
         str(REPO_ROOT / "scripts" / "visualize_cross_sim.py"),
         "--out-dir", str(out_dir)],
    )
    return rc == 0


def stage_gantt(out_dir: Path) -> bool:
    """Build filtered Gantt HTML from step_perf / dfsim trace JSONL (non-fatal if traces missing)."""
    print("\n[stage: gantt]")
    script = REPO_ROOT / "scripts" / "gantt_from_trace.py"
    if not script.is_file():
        print("  [gantt] skipped: gantt_from_trace.py not found", file=sys.stderr)
        return True

    sd = step_dir(out_dir)
    hd = hwsim_dir(out_dir)
    has_step = (sd / "step_perf_trace.jsonl").is_file() and (sd / "step_perf_graph.json").is_file()
    has_dfsim = (hd / "dfsim_trace.jsonl").is_file() and (hd / "dfsim_graph.json").is_file()
    if not has_step and not has_dfsim:
        print("  [gantt] skipped: no trace/graph JSON (run -s and/or -d first)")
        return True

    rc = run(
        [sys.executable, str(script), "--out-dir", str(out_dir)],
    )
    if rc == 0:
        if has_step and (sd / "step_perf_gantt.html").is_file():
            print(f"  [gantt] wrote {sd / 'step_perf_gantt.html'}")
        if has_dfsim and (hd / "dfsim_gantt.html").is_file():
            print(f"  [gantt] wrote {hd / 'dfsim_gantt.html'}")
    return rc == 0


_BLUESIM_ERROR_RE = re.compile(r"^ERROR:\s*(.+)", re.MULTILINE)


def stage_elasticy(out_dir: Path) -> tuple[bool, Path | None]:
    """Stage -e: run elasticy Bluesim (Phase A + Phase B).

    Returns (success, bluesim_log_path).  The log is written to
    ``hwsim/elasticy_bluesim.log`` so the analysis stage can parse it
    for [AW_TRACE …] lines.  Bluesim sometimes exits 0 despite
    simulation errors, so we also scan the log for ``ERROR:`` lines.
    """
    print("\n[stage: elasticy]")
    hwsim_out = hwsim_dir(out_dir)
    packed_bsv = hwsim_out / "graph" / "PackedConfigs.bsv"
    if not packed_bsv.exists():
        print(f"  error: {packed_bsv} missing (run -p first)", file=sys.stderr)
        return False, None

    elasticy_dir = REPO_ROOT / "elasticy"
    bluesim_log = hwsim_out / "elasticy_bluesim.log"

    # Phase A: generate instructions.hex
    print("  Phase A: generating instructions.hex")
    rc = run(
        ["make", "lightning",
         f"TOPFILE={packed_bsv}",
         "TOPMODULE=mkPackedConfigsSmoke"],
        cwd=elasticy_dir,
        env={"LC_ALL": "C", "LANG": "C"},
    )
    if rc != 0:
        return False, None

    # Phase B: full system simulation — capture output for [AW_TRACE …] parsing.
    # `make b_sim` only RUNS the binary; build it first (incremental no-op
    # when up to date, and required after a clean build tree).
    print("  Phase B: building full system simulator")
    rc = run(
        ["make", "b_compile", "b_link",
         "TOPFILE=src/System/ModernHeteroSystem.bsv",
         "TOPMODULE=mkModernHeteroSystemTest"],
        cwd=elasticy_dir,
        env={"LC_ALL": "C", "LANG": "C"},
    )
    if rc != 0:
        return False, None

    print("  Phase B: full system simulation")
    rc = run(
        ["make", "b_sim",
         "TOPFILE=src/System/ModernHeteroSystem.bsv",
         "TOPMODULE=mkModernHeteroSystemTest"],
        cwd=elasticy_dir,
        env={"LC_ALL": "C", "LANG": "C"},
        capture_file=bluesim_log,
    )

    ok = rc == 0
    if bluesim_log.exists():
        errors = _BLUESIM_ERROR_RE.findall(bluesim_log.read_text())
        if errors:
            ok = False
            print(f"  [elasticy] Bluesim reported {len(errors)} error(s):", file=sys.stderr)
            for e in errors[:5]:
                print(f"    ERROR: {e}", file=sys.stderr)
        print(f"  [elasticy] wrote {bluesim_log}")

    return ok, bluesim_log


def main() -> None:
    parser = argparse.ArgumentParser(
        description="End-to-end STeP → hwsim → elasticy flow",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=__doc__,
    )
    parser.add_argument("program", help="Module name under example/programs/")
    parser.add_argument("-c", action="store_true", help="compile: STeP → .pb + .npy")
    parser.add_argument("-s", action="store_true", help="simulate: step_perf golden sim")
    parser.add_argument("-p", action="store_true", help="pnr: hwsim place-and-route")
    parser.add_argument(
        "-d",
        action="store_true",
        help="dfsim: DAM dataflow sim (downtile only, no PnR); also runs in default no-flag flow",
    )
    parser.add_argument("-x", action="store_true", help="hex: refresh dfsim reader {id}.hex from .npy sidecars")
    parser.add_argument("-e", action="store_true", help="elasticy: Bluesim simulation")
    parser.add_argument(
        "-a",
        action="store_true",
        help="analysis: analyze_cross_sim_io + roofline HTML (default when no stage flags; needs -s for step_perf roofline point)",
    )
    parser.add_argument(
        "-v",
        action="store_true",
        help="visualize: roofline plot (analysis/roofline.html)",
    )
    parser.add_argument(
        "--hw-tile",
        type=str,
        default="16,16",
        help="PR,PC for analysis shape normalization (analysis stage; default: 16,16)",
    )
    parser.add_argument("--seed", type=int, default=42, help="RNG seed (default: 42)")
    parser.add_argument(
        "--detailed-step-perf",
        action="store_true",
        help=(
            "With -s: step_perf numerical golden checking (slow). "
            "Without this flag, -s uses perf-only step_perf (functional_sim=False)."
        ),
    )
    parser.add_argument("--out-dir", type=Path, default=None, help="Output directory")
    parser.add_argument(
        "--dfsim-timeout-secs",
        type=int,
        default=None,
        metavar="N",
        help=(
            "dfsim wall-clock cap (sets HWSIM_DF_SIM_TIMEOUT_SECS for pnr). "
            "0 = run until the graph finishes (no deadline). Omit for Rust default (15)."
        ),
    )
    parser.add_argument(
        "--dfsim-real-hex",
        action="store_true",
        help=(
            "dfsim: emit {id}.hex from compile-time .npy sidecars (SelectGen multihot + "
            "tensor loads) instead of random AddressReader placeholders"
        ),
    )
    parser.add_argument(
        "--skip-fabric-capacity-check",
        action="store_true",
        help=(
            "Skip pre-pack fabric capacity validation in hwsim pnr/dfsim "
            "(for graphs that exceed default_fabric() but still need dfsim)"
        ),
    )
    parser.add_argument(
        "--ignore-performance",
        action="store_true",
        help="Analysis: do not fail on cross-simulator cycle-span drift",
    )
    args = parser.parse_args()

    global _log_file
    out_dir = (args.out_dir or (REPO_ROOT / "example" / "out" / args.program)).resolve()
    out_dir.mkdir(parents=True, exist_ok=True)

    log_path = out_dir / "run_flow.log"
    _log_file = open(log_path, "w")
    _original_stdout = sys.stdout
    _original_stderr = sys.stderr
    sys.stdout = _TeeStream(_original_stdout, _log_file)
    sys.stderr = _TeeStream(_original_stderr, _log_file)

    timestamp = datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    flags = "".join(f for f in "cspdxeav" if getattr(args, f))
    print(f"[run_flow] {timestamp}  program={args.program}  flags=-{flags or '(all)'}  seed={args.seed}")
    if args.detailed_step_perf:
        print("[run_flow] step_perf: detailed (functional_sim=True)")
    print(f"[run_flow] log → {log_path}")

    if args.skip_fabric_capacity_check:
        print("[run_flow] skipping fabric capacity check")

    # No flags = run all stages (including dfsim)
    run_all = not any([args.c, args.s, args.p, args.d, args.x, args.e, args.a, args.v])

    ok = True
    elasticy_log: Path | None = None
    ran_dfsim = False

    if run_all or args.c:
        ok = stage_compile(args.program, out_dir, args.seed) and ok

    if run_all or args.s:
        ok = stage_simulate(
            args.program,
            out_dir,
            args.seed,
            detailed_step_perf=args.detailed_step_perf,
        ) and ok
        if ok:
            stage_gantt(out_dir)

    if run_all or args.d:
        ran_dfsim = True
        ok = stage_dfsim(
            out_dir,
            timeout_secs=args.dfsim_timeout_secs,
            real_hex=args.dfsim_real_hex,
            skip_fabric_capacity_check=args.skip_fabric_capacity_check,
        ) and ok
        if ok:
            stage_gantt(out_dir)

    if run_all or args.p:
        ok = stage_pnr(
            out_dir,
            dfsim=False,
            skip_fabric_capacity_check=args.skip_fabric_capacity_check,
        ) and ok

    if run_all or args.x:
        ok = stage_hex(out_dir) and ok

    if run_all or args.e:
        e_ok, elasticy_log = stage_elasticy(out_dir)
        ok = e_ok and ok

    # Analysis is a reporting stage: run it even when elasticy crashed so
    # the report captures what went wrong.
    if run_all or args.a:
        ok = stage_analysis(
            out_dir,
            args.hw_tile,
            elasticy_log=elasticy_log,
            ignore_performance=args.ignore_performance,
        ) and ok

  # Visualizations (roofline, etc.) run with -a or -v, or in the default full flow.
    if run_all or args.a or args.v:
        ok = stage_visualize(out_dir) and ok

    # Gantt charts from trace JSONL; refresh when -a/-v without re-running -s/-d.
    if run_all or args.a or args.v:
        stage_gantt(out_dir)

    # dfsim_viz.html is only written by visualize_df_sim.py (not -a/-v roofline).
    # Refresh when trace exists but this run did not re-run dfsim (e.g. -a only after
    # editing the visualizer, or opening another program's stale HTML).
    if not ran_dfsim and (run_all or args.a or args.v):
        print("\n[stage: dfsim-viz refresh]")
        refresh_dfsim_viz(out_dir)

    if ok:
        print(f"\nAll stages completed successfully → {out_dir}")
    else:
        print("\nSome stages failed.", file=sys.stderr)

    print(f"[run_flow] full log saved → {log_path}")
    sys.stdout = _original_stdout
    sys.stderr = _original_stderr
    _log_file.close()

    if not ok:
        sys.exit(1)


if __name__ == "__main__":
    main()
