#!/usr/bin/env python3
"""
End-to-end flow orchestrator for STeP → hwsim → elasticy.

Artifacts under --out-dir (default example/out/<program>/): step/ (STeP .pb, .npy,
sim outputs, graph viz), hex/ (npy_to_hex), hwsim/ (PnR/dfsim). See scripts/example_out_layout.py.

Flags (combine freely, no flags = run full pipeline including dfsim):
  -c  compile    STeP program → graph.pb + .npy tensors
  -s  simulate   Run step_perf golden simulation → golden.json
  -p  pnr        hwsim place-and-route → PackedConfigs.bsv
  -d  dfsim      DAM dataflow simulation (downtile + passes only, no PnR).
                 Writes dfsim_graph.json / dfsim_trace.jsonl; refreshes `{id}.hex`
                 from LinearOffChipLoad_{id}.npy next to the .pb (needs prior -c).
                 Runs by default with no flags; use explicit stage flags to omit it.
                 Wall-clock cap: env HWSIM_DF_SIM_TIMEOUT_SECS (default 15 in Rust), or
                 0 for no deadline; or pass --dfsim-timeout-secs from this script.
  -x  hex        Convert .npy → .hex for elasticy IO
  -e  elasticy   Run Bluesim (Phase A: instructions.hex, Phase B: full system)
  -a  analysis   Cross-sim IO report (analyze_cross_sim_io → analysis/analysis_report.json);
                 included in the default no-flag flow (use explicit flags to skip it)
  -v  visualize  Cross-sim visualizations (timeline, heatmap, waterfall, roofline → analysis/*.html);
                 included in the default no-flag flow
  --fabric PATH   fabric JSON file for the hwsim stages, e.g. hwsim/fabrics/mini_fabric.json. (default: hwsim/fabrics/default.json)
  --fpga          FPGA cycle-count shell: implies --fabric mini_fabric.json and builds
                  elasticy with BSC_DEFS="-D FPGA" (GRID_N=2 → 5x6, TILE_SIZE=1, SCALAR_W=8),
                  Phase B running mkTopFPGAFSMTest. Mirrors elasticy's `make test_topfpgafsm_fpga`.
                  -c/-s/-d/-p are unchanged; -a/-v are skipped because get_time() is 0 under
                  -D FPGA, so [AW_TRACE] cycles are all 0 (see TopFPGAFSM's cycle_count).

Examples:
  python3 scripts/run_flow.py tiny_linear          # full flow (c+s+d+p+x+e+a+v)
  python3 scripts/run_flow.py tiny_linear -cs      # compile + simulate only (no dfsim)
  python3 scripts/run_flow.py tiny_linear -cspxea  # through analysis, skip dfsim
  python3 scripts/run_flow.py tiny_linear -pe      # PnR + elasticy only
  python3 scripts/run_flow.py tiny_linear -cspdxeav # all stages named explicitly
  python3 scripts/run_flow.py tiny_linear -csda    # compile + sim + dfsim + analysis
  python3 scripts/run_flow.py tiny_linear -cspxe --fpga  # mini fabric + FPGA elasticy build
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

from example_out_layout import analysis_dir, hex_dir, hwsim_dir, step_dir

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


def stage_simulate(program: str, out_dir: Path, seed: int) -> bool:
    """Stage -s: run step_perf golden simulation."""
    print("\n[stage: simulate]")
    trace_file = step_dir(out_dir) / "step_perf_aw_trace.jsonl"
    env = step_tl_env()
    env["STEP_PERF_AW_TRACE_FILE"] = str(trace_file)
    rc = run(
        [sys.executable, str(REPO_ROOT / "scripts" / "build_and_simulate.py"),
         program, "--out-dir", str(out_dir), "--seed", str(seed), "--simulate"],
        env=env,
    )
    if rc == 0 and trace_file.exists():
        print(f"  [simulate] wrote {trace_file}")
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


def stage_dfsim(out_dir: Path, timeout_secs: int | None = None,
                fabric: Path | None = None) -> bool:
    """Stage -d: DAM dataflow simulation (graph load + downtile + passes + dfsim, no PnR).

    *timeout_secs* sets ``HWSIM_DF_SIM_TIMEOUT_SECS`` for the pnr child: wall-clock seconds
    before dfsim stops and keeps the trace (Rust default 15 if unset). Use ``0`` for no deadline.
    If *timeout_secs* is None, the environment variable is left as-is (if set) or Rust default applies.

    *fabric* pins the CGRA fabric JSON. dfsim itself does not place, but the
    FabricCapacityCheck ahead of it does, so passing it keeps that check
    consistent with the fabric the -p stage will place onto.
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

    cmd = [
        "cargo", "run", "--bin", "pnr", "-p", "hwsim", "--",
        "--pb", str(pb_path),
        "--out-dir", str(hwsim_out),
        "--dfsim-only",
    ]
    if fabric is not None:
        cmd += ["--fabric", str(fabric)]

    rc = run(cmd, cwd=REPO_ROOT / "hwsim", env=dfsim_env)
    if rc == 0:
        for f in (trace_file, graph_file):
            if f.exists():
                print(f"  [dfsim] wrote {f}")

        viz_script = REPO_ROOT / "hwsim" / "tools" / "visualize_df_sim.py"
        viz_html = hwsim_out / "dfsim_viz.html"
        if viz_script.exists() and trace_file.exists() and graph_file.exists():
            print("  [dfsim] generating visualization …")
            rc_viz = run(
                [sys.executable, str(viz_script),
                 "--graph", str(graph_file),
                 "--trace", str(trace_file),
                 "-o", str(viz_html)],
            )
            if rc_viz == 0 and viz_html.exists():
                print(f"  [dfsim] wrote {viz_html}")

    return rc == 0


def stage_pnr(out_dir: Path, dfsim: bool, fabric: Path | None = None) -> bool:
    """Stage -p: hwsim place-and-route.

    *fabric* pins the CGRA fabric JSON that groups are placed onto. When None,
    hwsim auto-sizes a synthetic fabric to fit the packed tile demand.
    """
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
    if fabric is not None:
        cmd += ["--fabric", str(fabric)]
    if dfsim:
        cmd.append("--dfsim")

    rc = run(cmd, cwd=REPO_ROOT / "hwsim")
    return rc == 0


def stage_hex(out_dir: Path) -> bool:
    """Stage -x: convert .npy to .hex."""
    print("\n[stage: hex-convert]")
    sd = step_dir(out_dir)
    hd = hex_dir(out_dir)
    hd.mkdir(parents=True, exist_ok=True)
    rc = run(
        [sys.executable, str(REPO_ROOT / "scripts" / "npy_to_hex.py"),
         "--npy-dir", str(sd), "--out-dir", str(hd)],
    )
    return rc == 0


def stage_analysis(out_dir: Path, hw_tile: str,
                   elasticy_log: Path | None = None) -> bool:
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
    rc = run(cmd)
    if rc == 0 and report_path.exists():
        print(f"  [analysis] wrote {report_path}")
    return rc == 0


def stage_visualize(out_dir: Path) -> bool:
    """Stage -v: cross-simulator visualizations (timeline, heatmap, waterfall, roofline)."""
    print("\n[stage: visualize]")
    rc = run(
        [sys.executable,
         str(REPO_ROOT / "scripts" / "visualize_cross_sim.py"),
         "--out-dir", str(out_dir)],
    )
    return rc == 0


_BLUESIM_ERROR_RE = re.compile(r"^ERROR:\s*(.+)", re.MULTILINE)


def stage_elasticy(out_dir: Path, fpga: bool = False) -> tuple[bool, Path | None]:
    """Stage -e: run elasticy Bluesim (Phase A + Phase B).

    Returns (success, bluesim_log_path).  The log is written to
    ``hwsim/elasticy_bluesim.log`` so the analysis stage can parse it
    for [AW_TRACE …] lines.  Bluesim sometimes exits 0 despite
    simulation errors, so we also scan the log for ``ERROR:`` lines.

    *fpga* builds both phases with ``BSC_DEFS="-D FPGA"`` and swaps Phase B to
    the TopFPGAFSM deployment shell, mirroring elasticy's ``test_topfpgafsm_fpga``
    target.  ``-D FPGA`` selects the mini-fabric / narrow-datapath arm of
    elasticy/src/Parameters.bsv (GRID_N=2, TILE_SIZE=1, SCALAR_W=8), so the
    fabric hwsim placed onto must be the matching mini fabric.

    Phase B uses ``b_sim`` (run the already-built binary) in the default mode,
    but ``lightning`` (build + run) under --fpga: build dirs are keyed by
    BSC_DEFS (elasticy/res/Include_Makefile.mk), so the FPGA configuration
    lives in its own tree and has to be compiled rather than reused.
    """
    print("\n[stage: elasticy]" + ("  (FPGA mode)" if fpga else ""))
    hwsim_out = hwsim_dir(out_dir)
    packed_bsv = hwsim_out / "graph" / "PackedConfigs.bsv"
    if not packed_bsv.exists():
        print(f"  error: {packed_bsv} missing (run -p first)", file=sys.stderr)
        return False, None

    elasticy_dir = REPO_ROOT / "elasticy"
    bluesim_log = hwsim_out / "elasticy_bluesim.log"
    defs = ['BSC_DEFS=-D FPGA'] if fpga else []

    # Phase A: generate instructions.hex
    print("  Phase A: generating instructions.hex")
    rc = run(
        ["make", "lightning",
         f"TOPFILE={packed_bsv}",
         "TOPMODULE=mkPackedConfigsSmoke",
         *defs],
        cwd=elasticy_dir,
        env={"LC_ALL": "C", "LANG": "C"},
    )
    if rc != 0:
        return False, None

    # Phase B: full system simulation — capture output for [AW_TRACE …] parsing
    if fpga:
        print("  Phase B: full system simulation (TopFPGAFSM shell)")
        phase_b = ["make", "lightning",
                   "TOPFILE=test/System/TopFPGAFSMTest.bsv",
                   "TOPMODULE=mkTopFPGAFSMTest",
                   *defs]
    else:
        print("  Phase B: full system simulation")
        phase_b = ["make", "b_sim",
                   "TOPFILE=src/System/ModernHeteroSystem.bsv",
                   "TOPMODULE=mkModernHeteroSystemTest"]
    rc = run(
        phase_b,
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
    parser.add_argument("-x", action="store_true", help="hex: .npy → .hex conversion")
    parser.add_argument("-e", action="store_true", help="elasticy: Bluesim simulation")
    parser.add_argument(
        "-a",
        action="store_true",
        help="analysis: analyze_cross_sim_io (default when no stage flags; needs -s; full flow refreshes dfsim for correlation)",
    )
    parser.add_argument(
        "-v",
        action="store_true",
        help="visualize: cross-sim visualizations (timeline, heatmap, waterfall, roofline)",
    )
    parser.add_argument(
        "--hw-tile",
        type=str,
        default="16,16",
        help="PR,PC for analysis shape normalization (analysis stage; default: 16,16)",
    )
    parser.add_argument(
        "--fpga",
        action="store_true",
        help=(
            "FPGA mode: place onto the mini fabric and build elasticy with "
            "BSC_DEFS='-D FPGA' (GRID_N=2, TILE_SIZE=1, SCALAR_W=8), with Phase B "
            "running the TopFPGAFSM shell. Implies --fabric hwsim/fabrics/mini_fabric.json. "
            "Skips -a/-v: under -D FPGA get_time() is 0, so [AW_TRACE] cycles are all 0 "
            "and cross-sim correlation would be silently wrong."
        ),
    )
    parser.add_argument(
        "--fabric",
        type=Path,
        default=None,
        metavar="PATH",
        help=(
            "CGRA fabric JSON for the pnr/dfsim stages (e.g. hwsim/fabrics/mini_fabric.json). "
            "Omit to let hwsim auto-size a fabric to fit the packed tile demand. "
            "Must match elasticy's GRID_N or the emitted PackedConfigs.bsv will reference "
            "tiles that do not exist in the elaborated hardware."
        ),
    )
    parser.add_argument("--seed", type=int, default=42, help="RNG seed (default: 42)")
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
    args = parser.parse_args()

    global _log_file
    out_dir = args.out_dir or (REPO_ROOT / "example" / "out" / args.program)
    out_dir.mkdir(parents=True, exist_ok=True)

    log_path = out_dir / "run_flow.log"
    _log_file = open(log_path, "w")
    _original_stdout = sys.stdout
    _original_stderr = sys.stderr
    sys.stdout = _TeeStream(_original_stdout, _log_file)
    sys.stderr = _TeeStream(_original_stderr, _log_file)

    timestamp = datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    flags = "".join(f for f in "cspdxeav" if getattr(args, f))
    mode = "fpga" if args.fpga else "sim"
    print(f"[run_flow] {timestamp}  program={args.program}  flags=-{flags or '(all)'}  "
          f"seed={args.seed}  mode={mode}")
    print(f"[run_flow] log → {log_path}")

    # --fpga pins the mini fabric: elasticy's -D FPGA arm elaborates GRID_N=2
    # (a 5x6 grid), so placing onto anything else would emit configs addressing
    # tiles the hardware does not have.
    fabric = args.fabric
    if args.fpga:
        mini = REPO_ROOT / "hwsim" / "fabrics" / "mini_fabric.json"
        if fabric is not None and fabric.expanduser().resolve() != mini:
            print(
                f"[run_flow] error: --fpga requires {mini} but --fabric {fabric} was given.\n"
                "  Drop --fabric, or drop --fpga if you meant to place onto a different fabric.",
                file=sys.stderr,
            )
            sys.exit(1)
        fabric = mini

    if fabric is not None:
        fabric = fabric.expanduser().resolve()
        if not fabric.is_file():
            print(f"[run_flow] error: --fabric {fabric} not found", file=sys.stderr)
            sys.exit(1)
        print(f"[run_flow] fabric → {fabric}")

    # No flags = run all stages (including dfsim)
    run_all = not any([args.c, args.s, args.p, args.d, args.x, args.e, args.a, args.v])

    ok = True
    elasticy_log: Path | None = None

    if run_all or args.c:
        ok = stage_compile(args.program, out_dir, args.seed) and ok

    if run_all or args.s:
        ok = stage_simulate(args.program, out_dir, args.seed) and ok

    if run_all or args.d:
        ok = stage_dfsim(out_dir, timeout_secs=args.dfsim_timeout_secs,
                         fabric=fabric) and ok

    if run_all or args.p:
        ok = stage_pnr(out_dir, dfsim=False, fabric=fabric) and ok

    if run_all or args.x:
        ok = stage_hex(out_dir) and ok

    if run_all or args.e:
        e_ok, elasticy_log = stage_elasticy(out_dir, fpga=args.fpga)
        ok = e_ok and ok

    # Cross-sim analysis correlates per-event cycle counts, but elasticy's
    # get_time() is hardwired to 0 under -D FPGA (elasticy/src/DebugFlags.bsv),
    # so every [AW_TRACE] line reports CC:0. The report would not error, it
    # would just be uniformly wrong — skip it rather than emit a bad one.
    # FPGA cycle counts live in TopFPGAFSM's cycle_count register instead.
    if args.fpga and (run_all or args.a or args.v):
        print("\n[run_flow] skipping -a/-v: [AW_TRACE] cycles are all 0 under -D FPGA "
              "(see TopFPGAFSM cycle_count for FPGA timing)")
    else:
        # Analysis is a reporting stage: run it even when elasticy crashed so
        # the report captures what went wrong.
        if run_all or args.a:
            ok = stage_analysis(out_dir, args.hw_tile, elasticy_log=elasticy_log) and ok

        if run_all or args.v:
            ok = stage_visualize(out_dir) and ok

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
