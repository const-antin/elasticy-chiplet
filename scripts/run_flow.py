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
  -e  elasticy   Run hardware simulation (Phase A: instructions.hex, Phase B: selected backend)
  --elasticy-backend dam  Compose cached Bluesim chiplets in DAM; requires --chiplets.
                  Mesh dimensions and bandwidth are runtime inputs. A new local
                  GRID_N or changed hardware sources builds and caches a model once.
  -a  analysis   Cross-sim IO report (analyze_cross_sim_io → analysis/analysis_report.json)
                 plus roofline HTML (analysis/roofline.html);
                 included in the default no-flag flow (use explicit flags to skip it)
  -v  visualize  Cross-sim visualizations (timeline, heatmap, waterfall, roofline → analysis/*.html);
                 included in the default no-flag flow
  -g  fpga-collect  (--fpga only) Generate + install the cl_elasticy_nohbm FPGA artifacts:
                 1. instructions.hex (Phase A, reused when -e already ran this invocation),
                 2. the AXI-Lite replay trace (TRACE_ONLY build of mkTopFPGAFSMTest →
                    example/out/<program>/fpga/trace.txt, installed to
                    elasticy_fpga/cl_elasticy_nohbm/software/vectors/trace.txt —
                    last-write-wins across programs),
                 3. the program-independent mkFPGATop Verilog (bsc v_compile with
                    -D FPGA -D SYNTHESIS, staged in cl_elasticy_nohbm/build/rtl_gen/,
                    pruned + prims collected, installed to design/elasticy_rtl/).
                 Joins the default no-flag flow only when --fpga is set. Requires -p
                 output (PackedConfigs.bsv). Absorbs the former
                 design/scripts/rtl_collection.mk and software/Makefile recipes.
  --fabric PATH   fabric JSON file for the compiler stages, e.g. designs/monolithic-n2-1x1.json. (default: designs/monolithic-n4-4x4.json)
  --chiplets      Use a chiplet fabric. --chiplet-grid-x/y/n set chiplet columns,
                  rows and local GRID_N (defaults 2/2/1), for both PnR and Bluesim.
                  --chiplet-traffic-cost sets legacy placement cost (default 5;
                  ignored by the default physical-link overlap objective).
                  --chiplet-credits/period set runtime bandwidth (default 1/1);
                  --chiplet-bypass disables throttling. Incompatible with --fpga/--fabric.
  --fpga          FPGA cycle-count shell: implies --fabric designs/monolithic-n2-1x1.json and builds
                  elasticy with BSC_DEFS="-D FPGA" (GRID_N=2 → 5x6, TILE_SIZE=1, SCALAR_W=8),
                  Phase B running mkTopFPGAFSMTest. Mirrors elasticy's `make test_topfpgafsm_fpga`.
                  Requires a separate legacy elasticy checkout on its `fpga` branch
                  (aborts if hardware/ has uncommitted changes on another branch).
                  -c/-s/-d/-p are unchanged; -a/-v are skipped because get_time() is 0 under
                  -D FPGA, so [AW_TRACE] cycles are all 0 (see TopFPGAFSM's cycle_count).
  Gantt charts (step/step_perf_gantt.html, hwsim/dfsim_gantt.html) are built automatically
  after -s / -d when trace JSON exists, and refreshed on -a / -v / default full flow.

Examples:
  python3 scripts/run_flow.py tiny_linear          # full flow (c+s+d+p+x+e+a+v)
  python3 scripts/run_flow.py tiny_linear -cs      # compile + simulate only (no dfsim)
  python3 scripts/run_flow.py tiny_linear -cspxea  # through analysis, skip dfsim
  python3 scripts/run_flow.py tiny_linear -pe      # PnR + elasticy only
  python3 scripts/run_flow.py tiny_linear -cspdxeav # all stages named explicitly
  python3 scripts/run_flow.py tiny_linear -csda    # compile + sim + dfsim + analysis
  python3 scripts/run_flow.py tiny_linear -cspxe --fpga  # mini fabric + FPGA elasticy build
  python3 scripts/run_flow.py tiny_linear --fpga         # full FPGA flow incl. -g (skips -a/-v)
  python3 scripts/run_flow.py tiny_linear -cpxg --fpga   # trace + RTL install, no Bluesim run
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
import shutil
import subprocess
import sys
import math
from dataclasses import dataclass
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
_SCRIPTS = Path(__file__).resolve().parent
if str(_SCRIPTS) not in sys.path:
    sys.path.insert(0, str(_SCRIPTS))

from example_out_layout import analysis_dir, fpga_dir, compiler_dir, step_dir

_log_file = None


@dataclass(frozen=True)
class ChipletConfig:
    """A multi-node fabric: one chip cut into DAM nodes, or separate chiplets.

    `separate` picks between the two. The default is one chip, whose node seams
    are cuts through on-chip wiring: placement sees a flat fabric, boundaries
    are never throttled, and the composite is the monolithic fabric rather than
    a replicated tile. See designs/README.md.
    """
    grid_x: int = 2
    grid_y: int = 2
    grid_n: int = 1
    traffic_cost: float = 5.0
    credits: int = 1
    period: int = 1
    latency_cycles: int = 1
    bypass: bool = False
    separate: bool = False
    design: str | None = None
    dam_grid: tuple[int, int] = (1, 1)
    hierarchical: bool | None = None

    def __post_init__(self):
        if any(type(n) is not int or n <= 0 for n in (self.grid_x, self.grid_y, self.grid_n, *self.dam_grid)):
            raise ValueError('chiplet grid dimensions must be positive integers')
        if type(self.latency_cycles) is not int or not (1 <= self.latency_cycles <= 128):
            raise ValueError('chiplet latency_cycles must be an integer in 1..128')
        if not math.isfinite(self.traffic_cost) or self.traffic_cost < 0:
            raise ValueError('chiplet traffic cost must be finite and nonnegative')
        if self.dam_grid != (1, 1) and not self.separate and not self.design:
            raise ValueError('--chiplet-dam-grid requires --separate-chiplets (or --design)')
        if self.hierarchical is None and not self.design:
            object.__setattr__(self, 'hierarchical', self.separate)
        design, _ = self.resolved_design()   # Validate the fabric before anything is built.
        if self.design:
            object.__setattr__(self, 'separate', design.mode == 'chiplet')
            object.__setattr__(self, 'grid_x', design.grid_x)
            object.__setattr__(self, 'grid_y', design.grid_y)
            object.__setattr__(self, 'grid_n', (design.generator or {}).get('grid_n', self.grid_n))
            object.__setattr__(self, 'hierarchical', design.is_hierarchical())
            ic = design.inter_chiplet or {}
            if 'credits' in ic and self.credits == 1:
                object.__setattr__(self, 'credits', ic['credits'])
            if 'period' in ic and self.period == 1:
                object.__setattr__(self, 'period', ic['period'])
            if 'latency_cycles' in ic and self.latency_cycles == 1:
                object.__setattr__(self, 'latency_cycles', ic['latency_cycles'])
            if 'bypass' in ic and self.bypass is False:
                object.__setattr__(self, 'bypass', ic['bypass'])
        if not self.separate and self.bypass is False and (self.credits, self.period) != (1, 1):
            raise ValueError('one-chip node seams are on-chip wires and are never throttled; '
                             'pass --separate-chiplets to study boundary bandwidth')
        self.bandwidth_hex()     # Validate hardware table size and C/P bounds early.

    def resolved_design(self):
        """(Design, path) for this fabric, generating one if none is checked in."""
        # Resolved from this file, not REPO_ROOT: designs/ belongs to the
        # checkout, and REPO_ROOT is redirected by tests.
        designs = Path(__file__).resolve().parent.parent / 'designs'
        if str(designs) not in sys.path:
            sys.path.insert(0, str(designs))
        import resolve as design_resolve
        return design_resolve.resolve(grid_n=self.grid_n, grid_x=self.grid_x,
                                      grid_y=self.grid_y, chiplet=self.separate,
                                      name=self.design, hierarchical=self.hierarchical,
                                      dam_grid=self.dam_grid)

    def environment(self):
        if self.separate and not self.design and self.dam_grid == (1, 1):
            env = {'HWSIM_CHIPLET_MODE': '1',
                   'HWSIM_CHIPLET_GRID_X': str(self.grid_x),
                   'HWSIM_CHIPLET_GRID_Y': str(self.grid_y),
                   'HWSIM_CHIPLET_GRID_N': str(self.grid_n),
                   'HWSIM_INTERCHIP_TRAFFIC_COST': str(self.traffic_cost)}
            if self.hierarchical:
                env['HWSIM_HIERARCHICAL'] = '1'
            return env
        # Design-driven: hwsim loads the tile map and (for chiplet mode) the
        # physical chiplet boundaries directly from the design file.
        env = {'HWSIM_DESIGN': str(self.resolved_design()[1]),
               'HWSIM_INTERCHIP_TRAFFIC_COST': str(self.traffic_cost if self.separate else 0)}
        if self.hierarchical:
            env['HWSIM_HIERARCHICAL'] = '1'
        return env

    def build_args(self):
        return [f'BSC_DEFS=-D CHIPLET_SYSTEM -D CHIPLET_GRID_X={self.grid_x} '
                f'-D CHIPLET_GRID_Y={self.grid_y} -D CHIPLET_GRID_N={self.grid_n}']

    def bandwidth_hex(self):
        from chiplet_bandwidth import encode_bandwidth
        # A one-chip fabric has no package boundary to throttle.
        return encode_bandwidth(self.grid_x, self.grid_y, credits=self.credits,
                                period=self.period, bypass=self.bypass or not self.separate)


def add_chiplet_arguments(parser):
    group = parser.add_argument_group('chiplet fabric')
    group.add_argument('--chiplets', action='store_true', help='Use a chiplet fabric (default 2x2, local GRID_N=1)')
    for name, help_text in (
        ('grid-x', 'Number of chiplet columns'), ('grid-y', 'Number of chiplet rows'),
        ('grid-n', 'Local ModernHeteroSystem GRID_N in each chiplet'),
        ('credits', 'Runtime data grants per period, per side/direction (default 1)'),
        ('period', 'Runtime grant period in cycles (default 1)'),
        ('latency-cycles', 'Inter-chiplet one-way latency in hardware cycles (1..128, default 1)'),
    ):
        group.add_argument('--chiplet-' + name, type=int, default=None, help=help_text)
    group.add_argument('--chiplet-traffic-cost', type=float, default=None,
                       help='Legacy annealing cost per inter-chiplet hop and traffic unit (default 5; ignored by the default physical overlap objective)')
    group.add_argument('--chiplet-bypass', action='store_true', help='Bypass runtime inter-chiplet bandwidth throttling')
    group.add_argument('--separate-chiplets', action='store_true',
                       help='Simulate genuinely separate chiplets -- per-chiplet IO rings, '
                            'off-chip credit pools and throttled boundaries -- instead of '
                            'one chip cut into DAM nodes (the default)')
    group.add_argument('--design', help='Fabric design name or path (designs/README.md); '
                                        'overrides the grid options')
    group.add_argument('--chiplet-dam-grid', default=None,
                       help='DAM contexts per chiplet (e.g. 2x2 with --separate-chiplets)')
    group.add_argument('--hierarchical', action=argparse.BooleanOptionalAction, default=None,
                       help='Use hierarchical hybrid interconnect with a COMM node per chiplet '
                            '(default: on for --separate-chiplets)')


def resolve_chiplets(args, parser):
    fields = ('grid_x', 'grid_y', 'grid_n', 'traffic_cost', 'credits', 'period', 'latency_cycles')
    values = {key: getattr(args, 'chiplet_' + key) for key in fields
              if getattr(args, 'chiplet_' + key) is not None}
    dam_grid = (1, 1)
    if args.chiplet_dam_grid is not None:
        try:
            dx, dy = (int(v) for v in args.chiplet_dam_grid.lower().split('x'))
            dam_grid = (dx, dy)
        except ValueError:
            parser.error('--chiplet-dam-grid must look like 2x2')
    if not (args.chiplets or values or args.chiplet_bypass or args.separate_chiplets
            or args.design or args.chiplet_dam_grid is not None or args.hierarchical is not None):
        return None
    if args.fpga or args.fabric is not None or os.environ.get('HWSIM_FABRIC'):
        parser.error('chiplet options cannot be combined with --fpga, --fabric or HWSIM_FABRIC')
    try:
        return ChipletConfig(**values, bypass=args.chiplet_bypass,
                             separate=args.separate_chiplets, design=args.design,
                             dam_grid=dam_grid, hierarchical=args.hierarchical)
    except ValueError as exc:
        parser.error(str(exc))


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


def _on_apple_silicon() -> bool:
    """True on Apple Silicon hardware, even when running under Rosetta
    (e.g. an x86_64 conda env), where platform.machine() lies."""
    if sys.platform != "darwin":
        return False
    try:
        out = subprocess.run(["sysctl", "-n", "hw.optional.arm64"],
                             capture_output=True, text=True).stdout.strip()
        return out == "1"
    except OSError:
        return False


def native_make() -> list[str]:
    """Command prefix for `make` targeting the Bluespec toolchain.

    The bsc/Bluesim libraries are arm64-only; when the flow runs inside an
    x86_64 conda env under Rosetta, a bare `make` inherits x86_64 and clang
    emits x86_64 objects that fail to link ("symbol(s) not found for
    architecture x86_64"). `arch -arm64` re-execs make natively; it is a
    no-op when already native.
    """
    if _on_apple_silicon():
        return ["arch", "-arm64", "make"]
    return ["make"]


def pnr_python_env() -> dict:
    """Make pnr's helper-script invocations use THIS interpreter.

    pnr shells out to `python3` for emit_dfsim_reader_hex.py (honoring the
    PYTHON env var). The bare `python3` can resolve to an interpreter whose
    numpy was built for the other architecture (arm64 user-site numpy under
    an x86_64 Rosetta process), which aborts the dfsim reader-hex/trace
    generation. sys.executable is arch-consistent by construction and has
    numpy (the compile stage already needs it).
    """
    return {"PYTHON": sys.executable}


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


def report_dfsim_errors(out_dir: Path) -> int:
    """Surface dfsim's `dir":"error"` records, which otherwise only land in the trace.

    dfsim already detects the class of defect that costs the most time here:
    a BinaryMap whose two operands carry different stop tokens. On the fabric
    that is a hard $fatal with NO terminator line, so it reads as a deadlock at
    a low cycle count and invites hours of capacity/buffering experiments. dfsim
    reports it in seconds -- but as a non-fatal record in dfsim_trace.jsonl that
    nobody greps. Print it loudly instead.
    """
    trace_file = compiler_dir(out_dir) / "dfsim_trace.jsonl"
    if not trace_file.exists():
        return 0
    counts: dict = {}
    with trace_file.open() as fh:
        for ln in fh:
            if '"dir":"error"' not in ln and '"dir": "error"' not in ln:
                continue
            try:
                rec = json.loads(ln)
            except Exception:
                continue
            if rec.get("dir") != "error":
                continue
            key = (rec.get("code", "?"), rec.get("graph_node_id"), rec.get("detail", ""))
            counts[key] = counts.get(key, 0) + 1
    if not counts:
        return 0
    print(f"  [dfsim] {len(counts)} DATAFLOW ERROR(S) -- these become fabric $fatals:",
          file=sys.stderr)
    for (code, node, detail), n in sorted(counts.items(), key=lambda kv: -kv[1]):
        print(f"    {code}  node={node}  {detail}  (x{n})", file=sys.stderr)
    if any(k[0] == "binary_map_tile_meta_mismatch" for k in counts):
        print("    -> a BinaryMap zips streams with unrelated stop-token numbering.",
              file=sys.stderr)
        print("       Set st_from_input on that node to declare which side is canonical.",
              file=sys.stderr)
    return len(counts)


def refresh_dfsim_viz(out_dir: Path) -> bool:
    """Build hwsim/dfsim_viz.html from existing dfsim_graph.json + dfsim_trace.jsonl."""
    hwsim_out = compiler_dir(out_dir)
    trace_file = hwsim_out / "dfsim_trace.jsonl"
    graph_file = hwsim_out / "dfsim_graph.json"
    viz_script = REPO_ROOT / "rustsim" / "tools" / "visualize_df_sim.py"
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
    fabric: Path | None = None,
    real_hex: bool = False,
    skip_fabric_capacity_check: bool = False,
    chiplets: ChipletConfig | None = None,
    backend: str | None = None,
) -> bool:
    """Stage -d: DAM dataflow simulation (graph load + downtile + passes + dfsim, no PnR).

    *timeout_secs* sets ``HWSIM_DF_SIM_TIMEOUT_SECS`` for the pnr child: wall-clock seconds
    before dfsim stops and keeps the trace (Rust default 15 if unset). Use ``0`` for no deadline.
    If *timeout_secs* is None, the environment variable is left as-is (if set) or Rust default applies.

    *fabric* pins the CGRA fabric JSON. dfsim itself does not place, but the
    FabricCapacityCheck ahead of it does, so passing it keeps that check
    consistent with the fabric the -p stage will place onto.

    *real_hex* sets ``HWSIM_DFSIM_REAL_HEX=1`` so dfsim loads tensor / SelectGen sidecars
    instead of random AddressReader placeholders.
    """
    print("\n[stage: dfsim]")
    pb_path = _resolve_pb(out_dir)
    if pb_path is None:
        return False

    hwsim_out = compiler_dir(out_dir)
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
        **pnr_python_env(),
    }
    selected_backend = backend or os.environ.get("HWSIM_DFSIM_BACKEND", "software")
    hardware = selected_backend in ("bluesim", "hardware")
    if hardware:
        dfsim_env["HWSIM_DFSIM_BACKEND"] = "bluesim"
        dfsim_env["HWSIM_OPERATOR_DIR"] = os.environ.get(
            "HWSIM_OPERATOR_DIR", str(hwsim_out / "operator-dfsim")
        )
        print(f"  [dfsim] backend: bluesim OOC operators → {dfsim_env['HWSIM_OPERATOR_DIR']}")
    else:
        dfsim_env["HWSIM_DFSIM_BACKEND"] = "software"
    if timeout_secs is not None:
        dfsim_env["HWSIM_DF_SIM_TIMEOUT_SECS"] = str(timeout_secs)
    if chiplets:
        dfsim_env.update(chiplets.environment())
    if real_hex:
        dfsim_env["HWSIM_DFSIM_REAL_HEX"] = "1"
        print("  [dfsim] real hex: loading .npy sidecars (SelectGen + tensors)")

    cmd = [
        "cargo", "run", "--bin", "pnr", "-p", "compiler", "--",
        "--pb", str(pb_path),
        "--out-dir", str(hwsim_out),
        "--dfsim-only",
    ]
    if fabric is not None:
        cmd += ["--fabric", str(fabric)]
    if skip_fabric_capacity_check:
        cmd += ["--skip-fabric-capacity-check"]

    from parallel_kernel_contract import compiler_environment
    dfsim_env.update(compiler_environment(pb_path, dfsim_env))
    rc = run(cmd, cwd=REPO_ROOT / "compiler", env=dfsim_env)
    if rc == 0 and hardware:
        print(f"  [dfsim] hardware results: {dfsim_env['HWSIM_OPERATOR_DIR']}")
    if rc == 0 and not hardware:
        for f in (trace_file, graph_file):
            if f.exists():
                print(f"  [dfsim] wrote {f}")
        # Loud BEFORE the viz noise: a dataflow error here predicts a fabric
        # $fatal that presents as a low-cycle "deadlock" with no terminator.
        report_dfsim_errors(out_dir)
        refresh_dfsim_viz(out_dir)

    return rc == 0


def stage_pnr(out_dir: Path, dfsim: bool, *, fabric: Path | None = None,
             skip_fabric_capacity_check: bool = False,
             chiplets: ChipletConfig | None = None) -> bool:
    """Stage -p: hwsim place-and-route.

    *fabric* pins the CGRA fabric JSON that groups are placed onto. When None,
    hwsim auto-sizes a synthetic fabric to fit the packed tile demand.
    """
    print("\n[stage: place-and-route]")
    pb_path = _resolve_pb(out_dir)
    if pb_path is None:
        return False

    hwsim_out = compiler_dir(out_dir)
    hwsim_out.mkdir(parents=True, exist_ok=True)

    cmd = [
        "cargo", "run", "--bin", "pnr", "-p", "compiler", "--",
        "--pb", str(pb_path),
        "--out-dir", str(hwsim_out),
    ]
    if fabric is not None:
        cmd += ["--fabric", str(fabric)]
    if dfsim:
        cmd.append("--dfsim")
    if skip_fabric_capacity_check:
        cmd.append("--skip-fabric-capacity-check")

    from parallel_kernel_contract import compiler_environment
    pnr_env = {**pnr_python_env(), **(chiplets.environment() if chiplets else {})}
    pnr_env.update(compiler_environment(pb_path, pnr_env))
    rc = run(cmd, cwd=REPO_ROOT / "compiler", env=pnr_env)
    if rc == 0:
        from parallel_kernel_contract import verify_fifo_report
        verify_fifo_report(pb_path, hwsim_out / "io-prefetch.json")
        from placement_svg import render_directory
        viewer = render_directory(hwsim_out)
        if viewer:
            print(f'  [pnr] phase-selectable placement viewer → {viewer}')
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


def emit_hybrid_ctx_demand_sidecar(out_dir: Path, run_dir: Path, chiplets=None) -> Path | None:
    """Emit hybrid_ctx_demand.hex into run_dir from PackedConfigs.bsv if present."""
    dest = run_dir / 'hybrid_ctx_demand.hex'
    packed = compiler_dir(out_dir) / 'graph' / 'PackedConfigs.bsv'
    if not packed.is_file():
        if dest.exists():
            dest.unlink()
        return None
    import importlib.util
    spec = importlib.util.spec_from_file_location(
        'elasticy_hybrid_ctx_demand',
        REPO_ROOT / 'hardware' / 'res' / 'hybrid_ctx_demand.py',
    )
    ctx_mod = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = ctx_mod
    spec.loader.exec_module(ctx_mod)
    hierarchical = os.environ.get('HWSIM_HIERARCHICAL') == '1'
    local_w, local_h = 9, 10
    if chiplets is not None:
        design, _ = chiplets.resolved_design()
        hierarchical = bool(design.is_hierarchical() or hierarchical)
        if design.chiplets():
            chip0 = design.chiplets()[0]
            local_w, local_h = chip0.width, chip0.height
        else:
            local_w, local_h = 2 * chiplets.grid_n + 1, 2 * chiplets.grid_n + 2
    ctx_mod.emit_ctx_demand_hex_from_packed_configs(
        packed,
        dest,
        hierarchical=hierarchical,
        local_width=local_w,
        local_height=local_h,
    )
    return dest


def prepare_bluesim_data(out_dir: Path) -> Path:
    # Keep current instructions and program sidecars beside the simulation,
    # with Bluesim outputs separate from dfsim's files.
    run_dir = compiler_dir(out_dir) / 'bluesim_data'
    run_dir.mkdir(parents=True, exist_ok=True)
    for path in step_dir(out_dir).glob('*.hex'):
        if path.name != 'instructions.hex':
            shutil.copy2(path, run_dir / path.name)
    shutil.copy2(REPO_ROOT / 'hardware/instructions.hex', run_dir / 'instructions.hex')
    return run_dir


def stage_analysis(out_dir: Path, physical_tile: str,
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
        "--physical tile",
        physical_tile,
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
    hd = compiler_dir(out_dir)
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


def _elasticy_branch() -> str:
    """Current branch of the elasticy submodule ('HEAD' when detached)."""
    return subprocess.run(
        ["git", "rev-parse", "--abbrev-ref", "HEAD"],
        cwd=REPO_ROOT / "hardware", capture_output=True, text=True,
    ).stdout.strip()


def ensure_elasticy_branch(branch: str) -> bool:
    """Check out *branch* in the elasticy submodule if it is not already there.

    The FPGA flow builds against elasticy's ``fpga`` branch (TopFPGAFSM shell,
    mini-fabric Parameters.bsv arm), so --fpga runs must not build whatever
    commit the submodule happens to be pinned at. Refuses to switch a dirty
    working tree rather than risk clobbering local edits.
    """
    component = (REPO_ROOT / "hardware").resolve()
    git_root = subprocess.run(
        ["git", "rev-parse", "--show-toplevel"],
        cwd=component, capture_output=True, text=True,
    )
    if git_root.returncode or Path(git_root.stdout.strip()).resolve() != component:
        print(
            "[run_flow] error: elasticy is integrated into the monorepo; "
            "automatic FPGA branch switching is unavailable. Use a separate "
            "legacy FPGA checkout for this flow.",
            file=sys.stderr,
        )
        return False
    current = _elasticy_branch()
    if current == branch:
        print(f"[run_flow] elasticy already on '{branch}'")
        return True

    dirty = subprocess.run(
        ["git", "status", "--porcelain"],
        cwd=REPO_ROOT / "hardware", capture_output=True, text=True,
    ).stdout.strip()
    if dirty:
        print(
            f"[run_flow] error: elasticy is on '{current}' with uncommitted changes; "
            f"refusing to checkout '{branch}'. Commit or stash in elasticy/ first.",
            file=sys.stderr,
        )
        return False

    print(f"[run_flow] elasticy: '{current}' → checking out '{branch}'")
    return run(["git", "checkout", branch], cwd=REPO_ROOT / "hardware") == 0


def encode_instructions(packed_bsv, output_dir, build_args, env):
    """Serialize typed BSV constants without compiling a program-sized selector."""
    from encode_packed_chunks import encode
    defs = next((arg.partition('=')[2] for arg in build_args
                 if arg.startswith('BSC_DEFS=')), '')
    try:
        encoded = encode(packed_bsv, output_dir, defs, make_cmd=native_make(), env=env,
                         backend=os.environ.get('ELASTICY_ENCODER_BACKEND', 'constants'))
        shutil.copy2(encoded, REPO_ROOT / 'hardware/instructions.hex')
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        print(f'  instruction encoding failed: {exc}; logs: {output_dir}', file=sys.stderr)
        return 1
    return 0


def stage_elasticy(out_dir: Path, fpga: bool = False,
                   chiplets: ChipletConfig | None = None, backend: str = 'bluesim',
                   dam_max_cycles: int = 1_000_000,
                   dam_timeout_secs: float = 600, dam_scalar_bits: int = 1,
                   dam_opt_level: int = 2, dam_link_mode: str = 'ordinary',
                   dam_force_rebuild: bool = False,
                   cache_memory: bool = False,
                   pipeline_alus: bool = False) -> tuple[bool, Path | None]:
    """Stage -e: run elasticy Bluesim (Phase A + Phase B).

    Returns (success, bluesim_log_path).  The log is written to
    ``hwsim/elasticy_bluesim.log`` so the analysis stage can parse it
    for [AW_TRACE …] lines.  Bluesim sometimes exits 0 despite
    simulation errors, so we also scan the log for ``ERROR:`` lines.

    *fpga* builds both phases with ``BSC_DEFS="-D FPGA"`` and swaps Phase B to
    the TopFPGAFSM deployment shell, mirroring elasticy's ``test_topfpgafsm_fpga``
    target.  ``-D FPGA`` selects the mini-fabric / narrow-datapath arm of
    hardware/src/Parameters.bsv (GRID_N=2, TILE_SIZE=1, SCALAR_W=8), so the
    fabric hwsim placed onto must be the matching mini fabric.

    Phase B uses ``b_sim`` (run the already-built binary) in the default mode,
    but ``lightning`` (build + run) under --fpga: build dirs are keyed by
    BSC_DEFS (hardware/res/Include_Makefile.mk), so the FPGA configuration
    lives in its own tree and has to be compiled rather than reused.
    """
    print("\n[stage: elasticy]" + ("  (FPGA mode)" if fpga else ""))
    if fpga and cache_memory:
        print('  error: cache backend is supported in simulation, not the FPGA shell', file=sys.stderr)
        return False, None
    if backend not in ('bluesim', 'dam') or (backend == 'dam' and (fpga or chiplets is None)):
        print('  error: DAM backend requires chiplet mode and cannot run FPGA', file=sys.stderr)
        return False, None
    hwsim_out = compiler_dir(out_dir)
    packed_bsv = hwsim_out / "graph" / "PackedConfigs.bsv"
    if not packed_bsv.exists():
        print(f"  error: {packed_bsv} missing (run -p first)", file=sys.stderr)
        return False, None

    elasticy_dir = REPO_ROOT / "hardware"
    bluesim_log = hwsim_out / "elasticy_bluesim.log"
    defs = ['BSC_DEFS=-D FPGA'] if fpga else []
    if chiplets:
        defs = chiplets.build_args()

    if backend == 'dam':
        defs = [arg + f' -D SIM_SCALAR_BITS={dam_scalar_bits}' if arg.startswith('BSC_DEFS=') else arg for arg in defs]
    # Phase A: generate instructions.hex
    print("  Phase A: generating instructions.hex")
    encoder_env = {"LC_ALL": "C", "LANG": "C"}
    if chiplets:
        # The program validator checks placements against the fabric. Point it at
        # the same design the placer used, so the three fabric models (BSV, hwsim,
        # validator) cannot drift apart.
        encoder_env["ELASTICY_DESIGN"] = str(chiplets.resolved_design()[1])
    # The encoder writes elasticy/instructions.hex, shared by every run in this
    # tree. Hold a lock from encoding until this run has its own copy, or a
    # parallel run's program (same length, different tiles) silently replaces it.
    import fcntl
    with open(elasticy_dir / 'instructions.hex.lock', 'w') as encode_lock:
        fcntl.flock(encode_lock, fcntl.LOCK_EX)
        rc = encode_instructions(packed_bsv, hwsim_out / 'encoder', defs, encoder_env)
        if rc == 0 and backend == 'dam':
            (out_dir / 'step').mkdir(parents=True, exist_ok=True)
            shutil.copy2(elasticy_dir / 'instructions.hex', out_dir / 'step' / 'instructions.hex.encoded')
    if rc != 0:
        return False, None

    if backend == 'dam':
        import dam_backend
        try:
            return dam_backend.run(out_dir, chiplets, repo_root=REPO_ROOT,
                                   max_cycles=dam_max_cycles, timeout_secs=dam_timeout_secs,
                                   scalar_bits=dam_scalar_bits, opt_level=dam_opt_level, link_mode=dam_link_mode,
                                   force_rebuild=dam_force_rebuild,
                                   cache_memory=cache_memory)
        except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as exc:
            print(f'  [dam] failed: {exc}', file=sys.stderr)
            bluesim_log.write_text(f'ERROR: DAM backend: {exc}\n')
            return False, bluesim_log

    cache_defs = [f'MEMORY_BACKEND={"cache" if cache_memory else "pmu"}']
    if pipeline_alus:
        cache_defs += ['PIPELINE_ALUS=1']
    if cache_memory:
        cache_cfg = os.environ.get('CACHE_CFG', 'CACHE_CFG_PMU_MATCH CACHE_NO_FETCH_WA')
        cache_defs += ['BSC_DEFS=' + ' '.join('-D ' + name for name in cache_cfg.replace(',', ' ').split()),
                       'BSC_COMP_FLAGS=-aggressive-conditions -no-warn-action-shadowing -steps 400000000 -steps-max-intervals 80 +RTS -K3G -RTS -cpp']


    if chiplets:
        # Run from the program directory: both instructions and metadata are local.
        # Compile the production model; experimental generated patches are never used.
        tag = f'chiplets_{chiplets.grid_x}x{chiplets.grid_y}_n{chiplets.grid_n}_{"cache" if cache_memory else "pmu"}{"_pipelined" if pipeline_alus else ""}'
        binary_dir = elasticy_dir / 'build' / 'bin' / tag
        build = [*native_make(), 'b_compile', 'b_link',
                 'TOPFILE=src/System/ChipletSystem.bsv', 'TOPMODULE=mkChipletSystemTest',
                 *[arg for arg in defs if not arg.startswith('BSC_DEFS=')],
                 *[arg for arg in cache_defs if not arg.startswith('BSC_DEFS=')],
                 'BSC_DEFS=' + ' '.join(arg.split('=', 1)[1] for arg in defs + cache_defs if arg.startswith('BSC_DEFS=')),
                 f'B_SIM_BUILD_DIR=build/bluesim/{tag}', f'BIN_DIR={binary_dir}']
        if run(build, cwd=elasticy_dir, env={'LC_ALL': 'C', 'LANG': 'C'}) != 0:
            return False, None
        run_dir = prepare_bluesim_data(out_dir)
        (run_dir / 'chiplet_bandwidth.hex').write_text(chiplets.bandwidth_hex())
        emit_hybrid_ctx_demand_sidecar(out_dir, run_dir, chiplets)
        rc = run([str(binary_dir / 'mkChipletSystemTest_b_sim')], cwd=run_dir,
                 capture_file=bluesim_log)
        from sweep_chiplet_bandwidth import completed_cycles
        try:
            cycles = completed_cycles(bluesim_log.read_text(), rc)
        except (ValueError, OSError) as exc:
            print(f'  [elasticy] chiplet run failed: {exc}', file=sys.stderr)
            return False, bluesim_log
        print(f'  [elasticy] chiplet execution cycles: {cycles}')
        return True, bluesim_log

    # Phase B: full system simulation — capture output for [AW_TRACE …] parsing.
    # `make b_sim` only RUNS the binary, so the default arm builds first
    # (incremental no-op when up to date, required after a clean build tree).
    # The --fpga arm uses `lightning`, which compiles as part of the same target.
    # Make keys artifacts by backend and all preprocessor definitions.

    if not fpga:
        print("  Phase B: building full system simulator"
              + (" (cache memory backend)" if cache_memory else ""))
        # b_compile_mono for the cache backend, b_compile otherwise. b_compile
        # builds each .bsv separately with BSC_SINGLE, which has no -u, so it
        # cannot chase an import it has no .bo for; L2Cache and OffChipMemory
        # pull in bsc-contrib's AMBA/Semi_FIFOF, which gen_bsv_deps.py does not
        # scan, and the build dies with S0003 "Cannot find the binary file".
        # b_compile_mono uses one invocation with -u and compiles them on
        # demand. See the note above the cache_elab_* targets in
        # hardware/Makefile.
        compile_target = "b_compile_mono" if cache_memory else "b_compile"
        rc = run(
            [*native_make(), compile_target, "b_link",
             "TOPFILE=src/System/ModernHeteroSystem.bsv",
             "TOPMODULE=mkModernHeteroSystemTest",
             *cache_defs],
            cwd=elasticy_dir,
            env={"LC_ALL": "C", "LANG": "C"},
        )
        if rc != 0:
            return False, None

    if fpga:
        print("  Phase B: full system simulation (TopFPGAFSM shell)")
        phase_b = [*native_make(), "lightning",
                   "TOPFILE=test/System/TopFPGAFSMTest.bsv",
                   "TOPMODULE=mkTopFPGAFSMTest",
                   *defs]
    else:
        print("  Phase B: full system simulation")
        phase_b = [*native_make(), "b_sim",
                   "TOPFILE=src/System/ModernHeteroSystem.bsv",
                   "TOPMODULE=mkModernHeteroSystemTest",
                   *cache_defs]
    run_dir = prepare_bluesim_data(out_dir)
    emit_hybrid_ctx_demand_sidecar(out_dir, run_dir, chiplets)
    phase_b.append(f"SIM_WORK_DIR={run_dir}")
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


CL_NOHBM_DIR = REPO_ROOT / "elasticy_fpga" / "cl_elasticy_nohbm"

# bsc flags for the mkFPGATop Verilog generation (formerly rtl_collection.mk's
# BSC_VERILOG_FLAGS). -D FPGA is passed separately via BSC_DEFS: on the fpga
# branch it selects the mini-fabric Parameters.bsv arm and compiles out the
# sim-only InstructionDecoder — without it bsc elaborates the full-size fabric.
_RTL_BSC_VERILOG_FLAGS = (
    "-aggressive-conditions -no-warn-action-shadowing -show-range-conflict "
    "-steps-max-intervals 100000000000 +RTS -K3G -RTS -cpp -D SYNTHESIS"
)


def _bsc_root() -> Path | None:
    """BSC install root: BSC_ROOT from elasticy_fpga/config.local.mk, else via PATH."""
    cfg = REPO_ROOT / "elasticy_fpga" / "config.local.mk"
    if cfg.exists():
        m = re.search(r"^export\s+BSC_ROOT=(\S+)", cfg.read_text(), re.MULTILINE)
        if m:
            root = Path(m.group(1)).expanduser()
            if (root / "lib" / "Verilog").is_dir():
                return root
    bsc = shutil.which("bsc")
    if bsc:
        root = Path(bsc).resolve().parent.parent
        if (root / "lib" / "Verilog").is_dir():
            return root
    return None


def stage_fpga_collect(out_dir: Path, program: str, phase_a_done: bool) -> bool:
    """Stage -g: generate + install the cl_elasticy_nohbm FPGA artifacts.

    Two products, both built from the elasticy submodule's ``fpga`` branch
    (already enforced by the flow's branch guard):

    * **trace.txt** — the per-program AXI-Lite write replay. Built with
      ``-D FPGA -D TRACE_ONLY -D TRACE_DUMP`` so mkTopFPGAFSMTest finishes right
      after the START write (seconds, no run-to-completion). Requires
      instructions.hex, which Phase A of the -e stage produces; when -e did not
      run in this invocation (*phase_a_done* False) it is rebuilt here from the
      -p stage's PackedConfigs.bsv. Copied to example/out/<program>/fpga/ and
      installed to the CL's software/vectors/trace.txt (a singleton —
      last-write-wins across programs).
    * **design/elasticy_rtl/** — the program-independent mkFPGATop Verilog (the
      program arrives at runtime through the trace; nothing is baked in).
      Generated into cl_elasticy_nohbm/build/rtl_gen/ with a persistent bsc
      build dir, so an unchanged submodule recompiles in seconds; stamp.json
      there records provenance only and is never a rebuild-skip condition.
      Pruning (unreachable modules) and bsc-primitive collection run on the
      installed copy, keeping the staging vdir intact for incrementality.
    """
    print("\n[stage: fpga-collect]")
    elasticy_dir = REPO_ROOT / "hardware"
    packed_bsv = compiler_dir(out_dir) / "graph" / "PackedConfigs.bsv"
    if not packed_bsv.exists():
        print(f"  error: {packed_bsv} missing (run -p first)", file=sys.stderr)
        return False

    bsc_root = _bsc_root()
    if bsc_root is None:
        print("  error: BSC_ROOT not found — set it in elasticy_fpga/config.local.mk "
              "or put bsc on PATH", file=sys.stderr)
        return False

    env = {"LC_ALL": "C", "LANG": "C"}

    if phase_a_done:
        print("  Phase A already ran in this invocation (-e); reusing instructions.hex")
    else:
        print("  Phase A: generating instructions.hex")
        import fcntl
        with open(elasticy_dir / 'instructions.hex.lock', 'w') as encode_lock:
            fcntl.flock(encode_lock, fcntl.LOCK_EX)
            rc = encode_instructions(packed_bsv, compiler_dir(out_dir) / 'encoder',
                                     ['BSC_DEFS=-D FPGA'], env)
        if rc != 0:
            return False

    print("  trace: TRACE_ONLY build of mkTopFPGAFSMTest")
    trace_src = elasticy_dir / "topfpgafsm_trace.txt"
    if trace_src.exists():
        trace_src.unlink()
    rc = run(
        ["make", "lightning", "TOPFILE=test/System/TopFPGAFSMTest.bsv",
         "TOPMODULE=mkTopFPGAFSMTest",
         "BSC_DEFS=-D FPGA -D TRACE_ONLY -D TRACE_DUMP"],
        cwd=elasticy_dir, env=env,
    )
    if rc != 0 or not trace_src.exists():
        if rc == 0:
            print(f"  error: {trace_src} was not produced", file=sys.stderr)
        return False

    fpga_out = fpga_dir(out_dir)
    fpga_out.mkdir(parents=True, exist_ok=True)
    trace_out = fpga_out / "trace.txt"
    shutil.copy2(trace_src, trace_out)
    writes = sum(1 for ln in trace_out.read_text().splitlines() if ln.startswith("W "))
    print(f"  [fpga] wrote {trace_out} ({writes} writes)")

    vectors_trace = CL_NOHBM_DIR / "software" / "vectors" / "trace.txt"
    vectors_trace.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(trace_src, vectors_trace)
    print(f"  [fpga] installed trace -> {vectors_trace}")
    print(f"  [fpga] the CL now replays program '{program}' (last-write-wins)")

    print("  rtl: bsc v_compile mkFPGATop (-D FPGA, -D SYNTHESIS)")
    rtl_gen = CL_NOHBM_DIR / "build" / "rtl_gen"
    rtl_stage = rtl_gen / "rtl"
    for d in (rtl_stage, rtl_gen / "bdir", rtl_gen / "bin"):
        d.mkdir(parents=True, exist_ok=True)
    rc = run(
        ["make", "v_compile",
         "TOPFILE=src/FPGATop.bsv", "TOPMODULE=mkFPGATop", "BDPI=0",
         f"V_BUILD_DIR={rtl_gen / 'bdir'}",
         f"V_RTL_DIR={rtl_stage}",
         f"BIN_DIR={rtl_gen / 'bin'}",
         f"BSC_VERILOG_FLAGS={_RTL_BSC_VERILOG_FLAGS}",
         "BSC_DEFS=-D FPGA"],
        cwd=elasticy_dir, env=env,
    )
    if rc != 0:
        return False

    # Install first, then prune/collect the installed copy — the staging vdir
    # must keep every generated .v so bsc's incremental rebuild stays valid.
    rtl_out = CL_NOHBM_DIR / "design" / "elasticy_rtl"
    if rtl_out.exists():
        shutil.rmtree(rtl_out)
    rtl_out.mkdir(parents=True)
    for v in sorted(rtl_stage.glob("*.v")):
        shutil.copy2(v, rtl_out / v.name)

    scripts_dir = CL_NOHBM_DIR / "design" / "scripts"
    rc = run([sys.executable, str(scripts_dir / "prune_unused_rtl.py"),
              str(rtl_out), "--top", "mkFPGATop"])
    if rc != 0:
        return False
    rc = run([sys.executable, str(scripts_dir / "collect_bsc_prims.py"),
              str(rtl_out),
              "--output-dir", str(rtl_out / "bsc_prims"),
              "--bsc-vivado-dir", str(bsc_root / "lib" / "Verilog.Vivado"),
              "--bsc-verilog-dir", str(bsc_root / "lib" / "Verilog")])
    if rc != 0:
        return False

    n_top = len(list(rtl_out.glob("*.v")))
    n_prim = len(list((rtl_out / "bsc_prims").glob("*.v")))
    print(f"  [fpga] installed {n_top} .v + {n_prim} bsc prims -> {rtl_out}")

    head = subprocess.run(["git", "rev-parse", "HEAD"], cwd=elasticy_dir,
                          capture_output=True, text=True).stdout.strip()
    dirty = bool(subprocess.run(["git", "status", "--porcelain"], cwd=elasticy_dir,
                                capture_output=True, text=True).stdout.strip())
    stamp = {
        "elasticy_commit": head,
        "elasticy_branch": _elasticy_branch(),
        "elasticy_dirty": dirty,
        "trace_program": program,
        "generated_at": datetime.datetime.now().isoformat(timespec="seconds"),
    }
    (rtl_gen / "stamp.json").write_text(json.dumps(stamp, indent=2) + "\n")

    status = subprocess.run(
        ["git", "status", "--short", "--",
         "cl_elasticy_nohbm/design/elasticy_rtl", "cl_elasticy_nohbm/software/vectors"],
        cwd=REPO_ROOT / "elasticy_fpga", capture_output=True, text=True,
    ).stdout
    print("  [fpga] elasticy_fpga working-tree changes:")
    if status.strip():
        for ln in status.splitlines():
            print(f"    {ln}")
    else:
        print("    (none — installed artifacts identical to committed)")
    return True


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
        "-g",
        action="store_true",
        help=(
            "fpga-collect: generate + install cl_elasticy_nohbm artifacts (replay trace "
            "and mkFPGATop Verilog). Requires --fpga and -p output; joins the default "
            "no-flag flow only under --fpga."
        ),
    )
    parser.add_argument(
        "--physical tile",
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
            "running the TopFPGAFSM shell. Implies --fabric designs/monolithic-n2-1x1.json. "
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
            "CGRA fabric JSON for the pnr/dfsim stages (e.g. designs/monolithic-n2-1x1.json). "
            "Omit to let hwsim auto-size a fabric to fit the packed tile demand. "
            "Must match elasticy's GRID_N or the emitted PackedConfigs.bsv will reference "
            "tiles that do not exist in the elaborated hardware."
        ),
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
        "--dfsim-backend",
        choices=("software", "bluesim"),
        default=None,
        help=(
            "dfsim backend for -d: 'software' (default, Rust DAM dataflow simulator) or "
            "'bluesim' (independent unplaced Bluesim operators wrapped in DAM contexts; "
            "can also be selected via HWSIM_DFSIM_BACKEND=bluesim)"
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
        "--pipeline-alus",
        action="store_true",
        help=(
            "Enable pipelined BF16 matmul and BF16 row/column reductions "
            "(-D PIPELINE_ALUS / DAM_PIPELINE_ALUS=1). Off by default."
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
    add_chiplet_arguments(parser)
    parser.add_argument('--memory-backend', choices=('pmu', 'cache'), default=None,
                        help='Memory implementation to compile and run (default: pmu). Cache uses nonblocking L1 and banked L2.')
    parser.add_argument('--cache-memory', action='store_true',
                        help='Build every PMU tile with the cache memory backend (CachePMU + '
                             'the chip-wide L2) instead of the linked-storage PMU. Uses a '
                             'separate build tree and binary so it cannot collide with a PMU build.')
    parser.add_argument('--elasticy-backend', choices=('bluesim', 'dam'), default='bluesim',
                        help='Hardware simulation backend (default: bluesim; dam requires chiplets)')
    parser.add_argument('--dam-force-rebuild', action='store_true',
                        help='Rebuild the DAM chiplet model and instruction encoder even when cached')
    parser.add_argument('--dam-scalar-bits', type=int, choices=(1, 4), default=1,
                        help='DAM scalar width; 1 is a speed configuration, 4 preserves the original width')
    parser.add_argument('--dam-opt-level', type=int, choices=range(4), default=2)
    parser.add_argument('--dam-link-mode', choices=('ordinary', 'symbolic'), default='ordinary')
    parser.add_argument('--dam-max-cycles', type=int, default=1_000_000,
                        help='DAM logical cycle limit; incomplete runs fail (default: 1000000)')
    parser.add_argument('--dam-timeout-secs', type=float, default=600,
                        help='DAM wall timeout, including worker startup (default: 600)')
    args = parser.parse_args()
    if args.cache_memory and args.memory_backend == 'pmu':
        parser.error('--cache-memory conflicts with --memory-backend pmu')
    args.cache_memory = args.cache_memory or args.memory_backend == 'cache'
    chiplets = resolve_chiplets(args, parser)
    if args.elasticy_backend == 'dam' and (chiplets is None or args.fpga):
        parser.error('--elasticy-backend dam requires --chiplets and cannot be combined with --fpga')
    if args.dam_force_rebuild and args.elasticy_backend != 'dam':
        parser.error('--dam-force-rebuild requires --elasticy-backend dam')
    if args.dam_max_cycles <= 0 or not math.isfinite(args.dam_timeout_secs) or args.dam_timeout_secs <= 0:
        parser.error('DAM cycle and wall-clock limits must be positive and finite')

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
    flags = "".join(f for f in "cspdxeavg" if getattr(args, f))
    mode = "fpga" if args.fpga else "sim"
    print(f"[run_flow] {timestamp}  program={args.program}  flags=-{flags or '(all)'}  "
          f"seed={args.seed}  mode={mode}")
    if args.detailed_step_perf:
        print("[run_flow] step_perf: detailed (functional_sim=True)")
    if args.skip_fabric_capacity_check:
        print("[run_flow] skipping fabric capacity check")
    print(f"[run_flow] log → {log_path}")
    if chiplets:
        design, design_file = chiplets.resolved_design()
        print(f'[run_flow] {chiplets.grid_x}x{chiplets.grid_y} nodes, local motif n={chiplets.grid_n}, '
              f'design {design.name} ({design.mode}) from {design_file}')
        if chiplets.separate:
            print(f'[run_flow] chiplet boundaries: traffic cost={chiplets.traffic_cost}, '
                  f'bandwidth={chiplets.credits}/{chiplets.period}, bypass={chiplets.bypass}')
        else:
            print('[run_flow] one chip: flat placement, node seams unthrottled')

    # -g builds fpga-branch artifacts (mini fabric, -D FPGA); outside --fpga the
    # placement and branch it needs are not set up, so refuse rather than imply.
    if args.g and not args.fpga:
        print("[run_flow] error: -g (fpga-collect) requires --fpga", file=sys.stderr)
        sys.exit(1)

    # --fpga pins the mini fabric: elasticy's -D FPGA arm elaborates GRID_N=2
    # (a 5x6 grid), so placing onto anything else would emit configs addressing
    # tiles the hardware does not have.
    fabric = args.fabric
    if args.fpga:
        mini = REPO_ROOT / "designs" / "monolithic-n2-1x1.json"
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
    run_all = not any([args.c, args.s, args.p, args.d, args.x, args.e, args.a,
                       args.v, args.g])

    # --fpga builds against elasticy's 'fpga' branch; switch the submodule
    # before any stage runs so a checkout failure aborts early. Only needed
    # when a stage that builds elasticy (-e or -g) is part of this run.
    if args.fpga and (run_all or args.e or args.g):
        if not ensure_elasticy_branch("fpga"):
            sys.exit(1)
    elif not args.fpga and (run_all or args.e) and _elasticy_branch() == "fpga":
        print(
            "[run_flow] warning: elasticy is on the 'fpga' branch but --fpga was not "
            "given; the non-FPGA build may not match. Checkout main in elasticy/ if "
            "this is unintended.",
            file=sys.stderr,
        )

    ok = True
    elasticy_log: Path | None = None
    elasticy_ok = False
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

    if args.pipeline_alus:
        os.environ["DAM_PIPELINE_ALUS"] = "1"
    if run_all or args.d:
        ran_dfsim = True
        ok = stage_dfsim(
            out_dir,
            timeout_secs=args.dfsim_timeout_secs,
            fabric=fabric,
            real_hex=args.dfsim_real_hex,
            skip_fabric_capacity_check=args.skip_fabric_capacity_check,
            chiplets=chiplets,
            backend=args.dfsim_backend,
        ) and ok
        if ok:
            stage_gantt(out_dir)

    if run_all or args.p:
        ok = stage_pnr(
            out_dir,
            dfsim=False,
            fabric=fabric,
            skip_fabric_capacity_check=args.skip_fabric_capacity_check,
            chiplets=chiplets,
        ) and ok

    if run_all or args.x:
        ok = stage_hex(out_dir) and ok

    if run_all or args.e:
        e_ok, elasticy_log = stage_elasticy(out_dir, fpga=args.fpga, chiplets=chiplets,
                                            cache_memory=args.cache_memory,
            backend=args.elasticy_backend, dam_max_cycles=args.dam_max_cycles,
            dam_timeout_secs=args.dam_timeout_secs, dam_scalar_bits=args.dam_scalar_bits,
            dam_opt_level=args.dam_opt_level, dam_link_mode=args.dam_link_mode,
            dam_force_rebuild=args.dam_force_rebuild,
            pipeline_alus=args.pipeline_alus)
        ok = e_ok and ok
        elasticy_ok = e_ok

    # When -a runs without -e, reuse the bluesim log saved by a previous -e
    # run so elasticy checks still participate in the comparison.
    if elasticy_log is None:
        saved_log = compiler_dir(out_dir) / "elasticy_bluesim.log"
        if saved_log.exists():
            elasticy_log = saved_log

    # -g needs instructions.hex built with -D FPGA: reuse -e's Phase A only when
    # that stage fully succeeded in this same invocation, never from mtimes.
    if args.fpga and (run_all or args.g):
        ok = stage_fpga_collect(out_dir, args.program,
                                phase_a_done=elasticy_ok) and ok

    # Cross-sim analysis correlates per-event cycle counts, but elasticy's
    # get_time() is hardwired to 0 under -D FPGA (hardware/src/DebugFlags.bsv),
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
            ok = stage_analysis(out_dir, args.physical_tile, elasticy_log=elasticy_log,
                                ignore_performance=args.ignore_performance) and ok

        # Visualizations (roofline, etc.) run with -a or -v, per full-decoder.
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
