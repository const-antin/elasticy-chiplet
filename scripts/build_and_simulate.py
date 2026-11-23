#!/usr/bin/env python3
"""
Compile a STeP program to protobuf and (optionally) run step_perf simulation.

Called by run_flow.py for stages -c (compile) and -s (simulate).

Usage:
  python3 scripts/build_and_simulate.py tiny_linear --out-dir example/out/tiny_linear
  # Writes under <out-dir>/step/ (see scripts/example_out_layout.py).
  python3 scripts/build_and_simulate.py tiny_linear --out-dir ... --simulate --seed 42
"""

from __future__ import annotations

import argparse
import importlib
import json
import os
import sys
import time
from pathlib import Path

_scripts = Path(__file__).resolve().parent
if str(_scripts) not in sys.path:
    sys.path.insert(0, str(_scripts))

from example_out_layout import step_dir, step_graph_dir


def _repo_root() -> Path:
    return Path(__file__).resolve().parent.parent


def _ensure_step_tl_paths() -> None:
    root = _repo_root()
    step_tl_root = root / "step_tl"
    st = step_tl_root / "src"
    if not st.is_dir():
        print(
            "error: step_tl/src not found; run ./scripts/bootstrap.sh to initialize the step_tl submodule",
            file=sys.stderr,
        )
        sys.exit(1)
    proto_dir = st / "proto"
    if not proto_dir.is_dir() or not any(proto_dir.glob("*_pb2.py")):
        print(
            "error: step_tl/src/proto missing or empty.\n"
            "  Run: make step-tl-proto",
            file=sys.stderr,
        )
        sys.exit(1)
    for p in (str(step_tl_root), st, st / "step_py", st / "sim", st / "proto"):
        s = str(p)
        if s not in sys.path:
            sys.path.insert(0, s)


def compile_program(program_name: str, out_dir: Path, seed: int) -> Path:
    """Build graph and serialize to .pb (+ .npy when functional=True)."""
    example_dir = _repo_root() / "example"
    if str(example_dir) not in sys.path:
        sys.path.insert(0, str(example_dir))

    # Convert slash-separated path to dot-separated module path
    module_path = program_name.replace("/", ".")
    mod = importlib.import_module(f"programs.{module_path}")
    if not hasattr(mod, "build_graph"):
        print(f"error: programs.{module_path} has no build_graph()", file=sys.stderr)
        sys.exit(1)

    stem = getattr(mod, "OUTPUT_STEM", program_name)
    out_dir.mkdir(parents=True, exist_ok=True)
    sd = step_dir(out_dir)
    sd.mkdir(parents=True, exist_ok=True)
    graph_dir = step_graph_dir(out_dir)
    graph_dir.mkdir(parents=True, exist_ok=True)

    prev_cwd = os.getcwd()
    os.chdir(str(sd))
    try:
        import inspect
        sig = inspect.signature(mod.build_graph)
        if "seed" in sig.parameters:
            graph = mod.build_graph(seed=seed)
        else:
            graph = mod.build_graph()

        from sim import serialize  # noqa: PLC0415
        pb_path = sd / f"{stem}.pb"
        phase_names = getattr(mod, "PHASE_NAMES", None)
        if phase_names is not None:
            if not isinstance(phase_names, dict) or not all(
                isinstance(k, int) and isinstance(v, str) for k, v in phase_names.items()
            ):
                raise TypeError(
                    f"PHASE_NAMES in programs.{program_name} must be dict[int, str]; "
                    f"got {phase_names!r}"
                )
        serialize(graph, str(pb_path), True, phases=phase_names)
        if hasattr(mod, "finalize_compile"):
            mod.finalize_compile(pb_path)
        print(
            f"[compile] wrote {pb_path}"
            + (f"  (phases: {list(phase_names.values())})" if phase_names else "")
        )

        from utils.draw_graph import save_graph_format  # noqa: PLC0415
        save_graph_format(graph, str(graph_dir / stem), ["svg", "dot"])
    finally:
        os.chdir(prev_cwd)

    config = {"program": program_name, "seed": seed, "stem": stem}

    if phase_names:
        config["phases"] = [
            {"group_id": gid, "name": name} for gid, name in phase_names.items()
        ]

    tile_info = _extract_tile_info(graph)
    if tile_info:
        config.update(tile_info)

    config_path = sd / "config.json"
    config_path.write_text(json.dumps(config, indent=2) + "\n")
    return pb_path


def _json_safe_dim(dim) -> int | str:
    """Tile dims may be int or DynDim; config.json must be JSON-serializable."""
    if isinstance(dim, int):
        return dim
    try:
        return int(dim)
    except (TypeError, ValueError):
        return str(dim)


def _extract_tile_info(graph) -> dict:
    """Walk graph nodes to find BinaryMapAccum → extract tile sizes and compute_bw."""
    from step_py.ops import BinaryMapAccum, get_stream  # noqa: PLC0415

    for node, _data in graph.nodes(data=True):
        if not isinstance(node, BinaryMapAccum):
            continue
        info: dict = {"compute_bw": node.compute_bw}
        try:
            in1_shape = get_stream(node.in1).stream_dtype.shape  # (m, k)
            in2_shape = get_stream(node.in2).stream_dtype.shape  # (k, n)
            info["step_tile_sizes"] = {
                "m": _json_safe_dim(in1_shape[0]),
                "k": _json_safe_dim(in1_shape[1]),
                "n": _json_safe_dim(in2_shape[1]),
            }
        except Exception:
            pass
        return info
    return {}


def simulate_program(pb_path: Path, out_dir: Path, *, detailed_step_perf: bool = False) -> None:
    """Run step_perf simulation and write golden.json."""
    try:
        import step_perf  # noqa: F401, PLC0415
    except ImportError:
        print(
            "error: step_perf not importable.\n"
            "  Build it: cd step_tl/step-perf && cargo build && maturin develop",
            file=sys.stderr,
        )
        sys.exit(1)

    from sim import HBMConfig, SimConfig  # noqa: PLC0415
    import step_perf  # noqa: PLC0415

    # Peak off-chip BW ≈ channel_num * (addr_offset / per_channel_init_interval) B/cycle.
    # 48 * (64/2) = 1536, aligned with elasticy roofline (1024 B/c read + 512 B/c write).
    hbm_config = HBMConfig(
        addr_offset=64,
        channel_num=48,
        per_channel_latency=2,
        per_channel_init_interval=2,
        per_channel_outstanding=1,
        per_channel_start_up_time=14,
    )
    functional_sim = detailed_step_perf
    sim_config = SimConfig(channel_depth=1, functional_sim=functional_sim, mock_bf16=False)
    mode = "detailed (functional_sim=True)" if functional_sim else "fast (functional_sim=False)"
    print(f"[simulate] step_perf mode: {mode}")

    sd = step_dir(out_dir)
    aw_trace = sd / "step_perf_aw_trace.jsonl"
    full_trace = sd / "step_perf_trace.jsonl"
    prev_cwd = os.getcwd()
    graph_json = sd / "step_perf_graph.json"
    trace_keys = (
        "STEP_PERF_AW_TRACE_FILE",
        "STEP_PERF_TRACE",
        "STEP_PERF_TRACE_FILE",
        "STEP_PERF_GRAPH_JSON",
    )
    prev_trace_env = {k: os.environ.get(k) for k in trace_keys}
    os.chdir(str(sd))
    os.environ["STEP_PERF_AW_TRACE_FILE"] = str(aw_trace.resolve())
    os.environ["STEP_PERF_TRACE"] = "jsonl"
    os.environ["STEP_PERF_TRACE_FILE"] = str(full_trace.resolve())
    os.environ["STEP_PERF_GRAPH_JSON"] = str(graph_json.resolve())
    try:
        t0 = time.time()
        result, cycles, duration_ms, duration_s = step_perf.run_graph(
            str(pb_path), False, hbm_config, sim_config, None
        )
        elapsed = time.time() - t0
    finally:
        for k, v in prev_trace_env.items():
            if v is None:
                os.environ.pop(k, None)
            else:
                os.environ[k] = v
        os.chdir(prev_cwd)

    golden = {
        "result": result,
        "cycles": cycles,
        "duration_ms": duration_ms,
        "duration_s": duration_s,
        "host_elapsed_s": elapsed,
        "functional_sim": functional_sim,
    }
    golden_path = sd / "golden.json"
    golden_path.write_text(json.dumps(golden, indent=2) + "\n")
    if not result:
        raise RuntimeError(f"step_perf simulation failed; see {golden_path}")
    print(f"[simulate] cycles={cycles}  duration={duration_ms:.2f}ms  → {golden_path}")

    viz_script = _repo_root() / "scripts" / "visualize_step_perf.py"
    full_trace = Path(os.environ.get("STEP_PERF_TRACE_FILE", str(sd / "step_perf_trace.jsonl")))
    if viz_script.is_file() and full_trace.is_file():
        import subprocess

        viz_html = sd / "step_perf_viz.html"
        rc = subprocess.run(
            [sys.executable, str(viz_script), "--pb", str(pb_path), "--trace", str(full_trace), "-o", str(viz_html)],
            check=False,
        ).returncode
        if rc == 0:
            print(f"[simulate] wrote {viz_html}")


def main() -> None:
    parser = argparse.ArgumentParser(description="Compile and/or simulate a STeP program")
    parser.add_argument("program", help="Module name under example/programs/")
    parser.add_argument("--out-dir", type=Path, required=True)
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument("--simulate", action="store_true", help="Also run step_perf simulation")
    parser.add_argument(
        "--detailed-step-perf",
        action="store_true",
        help="Numerical golden checking in step_perf (default: perf-only)",
    )
    args = parser.parse_args()

    _ensure_step_tl_paths()
    pb_path = compile_program(args.program, args.out_dir, args.seed)

    if args.simulate:
        simulate_program(pb_path, args.out_dir, detailed_step_perf=args.detailed_step_perf)


if __name__ == "__main__":
    main()
