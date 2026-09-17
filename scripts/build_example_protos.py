#!/usr/bin/env python3
"""
Compile every STeP program under example/programs/*.py to Protocol Buffers using
step_tl's sim.serialize (same IR as simulate(..., protobuf_file=...)).

Usage (from repository root, with dependencies from step_tl/environment.yml):

  export PYTHONPATH="$(pwd)/step_tl/src:$(pwd)/step_tl/src/step_py:$(pwd)/step_tl/src/sim:$(pwd)/step_tl/src/proto:${PYTHONPATH:-}"
  python3 scripts/build_example_protos.py

Or: make example-protos

Each program is written to <out-dir>/<module>/step/<stem>.pb (same layout as run_flow).
"""

from __future__ import annotations

import argparse
import importlib
import pkgutil
import sys
from pathlib import Path


def _repo_root() -> Path:
    return Path(__file__).resolve().parent.parent


_scripts = Path(__file__).resolve().parent
if str(_scripts) not in sys.path:
    sys.path.insert(0, str(_scripts))

from example_out_layout import step_dir  # noqa: E402


def _ensure_step_tl_paths() -> Path:
    root = _repo_root()
    st = root / "step_tl" / "src"
    if not st.is_dir():
        print(
            "error: step_tl/src not found; run ./scripts/bootstrap.sh to initialize the step_tl submodule",
            file=sys.stderr,
        )
        sys.exit(1)
    proto_dir = st / "proto"
    if not proto_dir.is_dir() or not any(proto_dir.glob("*_pb2.py")):
        print(
            "error: step_tl/src/proto is missing or has no *_pb2.py.\n"
            "  From the repo root run: make step-tl-proto\n"
            "  (needs protoc and a full step_tl checkout with step_perf_ir/proto).",
            file=sys.stderr,
        )
        sys.exit(1)
    st_root = root / "step_tl"
    for p in (st, st / "step_py", st / "sim", st / "proto", st_root):
        s = str(p)
        if s not in sys.path:
            sys.path.insert(0, s)
    return root


def _iter_program_modules():
    import programs as programs_pkg  # noqa: PLC0415 — after sys.path fix

    for mod in pkgutil.iter_modules(programs_pkg.__path__):
        if mod.ispkg or mod.name.startswith("_"):
            continue
        yield mod.name


def main() -> None:
    parser = argparse.ArgumentParser(description="Build example/*.pb from example/programs")
    parser.add_argument(
        "--out-dir",
        type=Path,
        default=None,
        help="Output directory (default: <repo>/example/out)",
    )
    parser.add_argument(
        "--only",
        action="append",
        default=[],
        metavar="MODULE",
        help="Build only this program module name (repeatable), e.g. tiny_linear",
    )
    parser.add_argument(
        "--functional",
        action="store_true",
        help="Pass functional_sim=True to serialize (writes companion .npy tensors)",
    )
    args = parser.parse_args()

    root = _ensure_step_tl_paths()
    example_dir = root / "example"
    sys.path.insert(0, str(example_dir))

    out_dir = args.out_dir if args.out_dir is not None else example_dir / "out"
    out_dir.mkdir(parents=True, exist_ok=True)

    from sim import serialize  # noqa: PLC0415 — after step_tl path setup

    only = set(args.only) if args.only else None
    built = 0
    for name in sorted(_iter_program_modules()):
        if only is not None and name not in only:
            continue
        mod = importlib.import_module(f"programs.{name}")
        if not hasattr(mod, "build_graph"):
            print(f"skip {name}: no build_graph()", file=sys.stderr)
            continue
        stem = getattr(mod, "OUTPUT_STEM", name)
        sd = step_dir(out_dir / name)
        sd.mkdir(parents=True, exist_ok=True)
        out_pb = sd / f"{stem}.pb"
        graph = mod.build_graph()
        phase_names = getattr(mod, "PHASE_NAMES", None)
        serialize(graph, str(out_pb), args.functional, phases=phase_names)
        print(f"wrote {out_pb}")
        built += 1

    if built == 0:
        print("error: no programs built (check --only / example/programs)", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
