#!/usr/bin/env python3
"""Reproduce the selected Mamba and DFlash single-layer experiments.

Run stages in order; `all` runs the complete pipeline. Pinned graph/config
snapshots make the historical instruction stream reproducible even if a future
search chooses a different placement. A fresh hardware run uses current sources.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
PINS = Path(__file__).resolve().parent / "selected-models"
DEFAULT_OUT = ROOT / "artifacts/selected-model-reproduction"
EXPERIMENTAL_PLACEMENT_ENV = (
    "HWSIM_PMU_ONLY_MMU_CONTEXT", "HWSIM_REPLAY_MMU_CONTEXT",
    "HWSIM_REPLAY_MMU_COUNT", "HWSIM_PLACER_TRACE_VOLUMES",
    "HWSIM_PLACER_CARRY_TRAFFIC", "HWSIM_SEPARATE_META_CONTEXT",
    "HWSIM_PACK_CONTEXT_RESERVATIONS", "HWSIM_PACK_SNAPSHOT_OUT",
    "HWSIM_PACK_REPLAY_SNAPSHOT", "HWSIM_PACK_REPAIR_INCUMBENT",
)
MODELS = {
    "mamba": {
        "graph": "mamba_layer.pb",
        "sha_graph": "fe439179710cba34956ae74205e300d800c0e992e7ee910da9cb9a5ac2805e15",
        "sha_config": "afc152c557818e02415548a90e43daedb89d409c4f1d908d742f1711432c5c53",
        "max_cycles": 200000,
        "pack_iters": 200000,
    },
    "dflash": {
        "graph": "layer.pb",
        "sha_graph": "56419ae66f00d4e52a35c2aa3d7635b2104886252549eadb7a4a484d081af7e2",
        "sha_config": "24ab6cc03ab338bc12d09c596e958c448b794d3aa75db2856f1b0b7bff7528a2",
        "max_cycles": 800000,
        "pack_iters": 20000,
    },
}


def digest(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def cached_model_hashes(config: dict) -> dict[str, str]:
    """Include compiled Bluesim libraries hidden behind shell launchers."""
    hashes = {}
    for path in sorted({Path(node["model"]) for node in config["nodes"]}):
        hashes[str(path)] = digest(path)
        with path.open("rb") as stream:
            prefix = stream.read(4096)
        companion = Path(str(path) + ".so")
        references_companion = prefix.startswith(b"#!") and (
            b"$0.so" in prefix or b"${0}.so" in prefix)
        if references_companion or companion.is_file():
            # A missing library referenced by the launcher is an error.
            hashes[str(companion)] = digest(companion)
    return hashes


def checked(path: Path, expected: str, label: str) -> None:
    actual = digest(path)
    if actual != expected:
        raise RuntimeError(f"{label} SHA-256 mismatch: {actual} != {expected}: {path}")


def invoke(command: list[str], *, cwd: Path = ROOT, env: dict | None = None,
           log: Path | None = None, timeout: int | None = None) -> None:
    print("+", " ".join(command), flush=True)
    if log:
        log.parent.mkdir(parents=True, exist_ok=True)
        with log.open("w") as stream:
            subprocess.run(command, cwd=cwd, env=env, stdout=stream,
                           stderr=subprocess.STDOUT, check=True, timeout=timeout)
    else:
        subprocess.run(command, cwd=cwd, env=env, check=True, timeout=timeout)


def native_env(python: str) -> dict:
    env = os.environ.copy()
    step_tl_src = Path(env.get("STEP_TL_SRC", ROOT / "step_tl/src")).resolve()
    paths = [ROOT / "artifacts/step-perf-softplus/python", step_tl_src,
             step_tl_src / "proto", step_tl_src.parent]
    env["PYTHONPATH"] = os.pathsep.join(map(str, paths)) + os.pathsep + env.get("PYTHONPATH", "")
    env["MODEL_COMPUTE_TIMING"] = "tile"
    env["PYTHON"] = python
    return env


def generate(model: str, work: Path, python: str) -> None:
    out = work / "generated"
    out.mkdir(parents=True, exist_ok=True)
    if model == "mamba":
        args = [python, str(ROOT / "investigations/mamba-dit-semantics/mamba_layer.py"),
                "--out", str(out), "--length", "16", "--seed", "42",
                "--schedule", "scan", "--tensor-parallel", "4", "--state-parallel", "4",
                "--activation-parallel", "8", "--delta-parallel", "4", "--gate-parallel", "4",
                "--output-projection-parallel", "8", "--norm-parallel", "2",
                "--conv-parallel", "2", "--balanced-conv", "--defer-gating",
                "--precompute-update", "--projection-output-shards",
                "--separate-conv-activation", "--compact-loop-frames",
                "--no-state-diagnostics"]
    else:
        args = [python, str(ROOT / "investigations/dflash-layer/validate.py"),
                "--dtype", "float32", "--schedule", "rolled-staged",
                "--tensor-parallel", "4", "--attention-parallel", "2",
                "--mlp-partition", "intermediate", "--out", str(out)]
    args.extend(MODELS[model].get("generator_args", []))
    invoke(args, env=native_env(python), log=work / "generate.log")
    result = json.loads((out / "results.json").read_text())
    if not result.get("passed") or not all(v.get("passed") for v in result["checks"].values()):
        raise RuntimeError("native numerical checks failed; see generate.log/results.json")
    checked(out / MODELS[model]["graph"], MODELS[model]["sha_graph"], "generated graph")
    print(f"{model}: native numerical checks PASS; graph matches pinned SHA-256")


def graph_path(model: str, work: Path) -> Path:
    path = work / "generated" / MODELS[model]["graph"]
    checked(path, MODELS[model]["sha_graph"], "generated graph")
    return path


def strict(model: str, work: Path, pnr: str, python: str, timeout: int) -> None:
    pb = graph_path(model, work)
    env = native_env(python)
    env.update(HWSIM_DF_SIM_TIMEOUT_SECS=str(timeout), HWSIM_DFSIM_REAL_HEX="1")
    env.pop("HWSIM_DF_CHANNEL_CAPACITY", None)
    invoke([pnr, "--pb", str(pb), "--out-dir", str(work / "strict"), "--dfsim-only"],
           env=env, log=work / "strict.log", timeout=timeout + 30)
    if not (pb.parent / "dfsim_reader_hex_plan.json").is_file():
        raise RuntimeError("strict lowering did not emit reader plan")
    print(f"{model}: strict lowered DFSIM PASS")


def place(model: str, work: Path, pnr: str, timeout: int) -> None:
    pb = graph_path(model, work)
    env = os.environ.copy()
    env.update(HWSIM_DESIGN=str(ROOT / "designs/monolithic-n4-4x4.json"),
               HWSIM_PACK_SEED="2", HWSIM_PACK_ITERS=str(MODELS[model]["pack_iters"]),
               HWSIM_PLACER_SEED="42", HWSIM_ANNEAL_ITERS="10000")
    if model == "mamba":
        env.update(HWSIM_NO_UPSTREAM_BARRIER_SPLICE="1", HWSIM_BOUNDARY_MMU_CONTEXT="5")
    else:
        env.pop("HWSIM_NO_UPSTREAM_BARRIER_SPLICE", None)
        env.pop("HWSIM_BOUNDARY_MMU_CONTEXT", None)
    for key in EXPERIMENTAL_PLACEMENT_ENV:
        env.pop(key, None)
    env.update(MODELS[model].get("placement_env", {}))
    invoke([pnr, "--pb", str(pb), "--out-dir", str(work / "placement")],
           env=env, log=work / "placement.log", timeout=timeout)
    selected = work / "placement/graph/PackedConfigs.bsv"
    if not selected.is_file():
        raise RuntimeError("placement emitted no PackedConfigs.bsv")
    print(f"{model}: placement PASS; config SHA-256 {digest(selected)}")
    if digest(selected) != MODELS[model]["sha_config"]:
        print("Search chose a different valid config; encode defaults to pinned historical config.")


def encode(model: str, work: Path, bsc: str, python: str, timeout: int,
           use_placed: bool) -> None:
    pb = graph_path(model, work)
    plan = pb.parent / "dfsim_reader_hex_plan.json"
    if not plan.is_file():
        raise RuntimeError("missing reader plan; run strict first")
    data = work / "hardware/data"
    encoder = work / "hardware/encoder"
    data.mkdir(parents=True, exist_ok=True)
    encoder.mkdir(parents=True, exist_ok=True)
    for source in pb.parent.glob("*.npy"):
        destination = data / source.name
        if not destination.exists():
            destination.symlink_to(source.resolve())
    invoke([python, str(ROOT / "scripts/emit_dfsim_reader_hex.py"), "--out-dir", str(data),
            "--pb", str(pb), "--plan", str(plan), "--from-npy"],
           env=native_env(python), log=work / "reader-hex.log")
    for reader in json.loads(plan.read_text()):
        if not (data / f'{reader["file_path_id"]}.hex').is_file():
            raise RuntimeError(f'missing real reader sidecar {reader["file_path_id"]}.hex')
    config = (work / "placement/graph/PackedConfigs.bsv") if use_placed else (PINS / model / "PackedConfigs.bsv")
    if not use_placed:
        checked(config, MODELS[model]["sha_config"], "pinned config")
    copy = work / "hardware/PackedConfigs.bsv"
    shutil.copy2(config, copy)
    paths = sorted({str(f.parent) for part in ("src", "res", "bsc-contrib/Libraries")
                    for f in (ROOT / "elasticy" / part).rglob("*.bsv")})
    common = [bsc, "+RTS", "-K1G", "-RTS", "-sim", "-cpp", "-Xcpp",
              "-Wno-invalid-pp-token", "-D", "CHIPLET_SYSTEM", "-D", "CHIPLET_GRID_N=1",
              "-D", "CHIPLET_GRID_X=4", "-D", "CHIPLET_GRID_Y=4", "-D", "SIM_SCALAR_BITS=1",
              "-p", ":".join(["+", *paths]), "-bdir", str(encoder), "-simdir", str(encoder),
              "-info-dir", str(encoder)]
    env = os.environ.copy()
    env["LC_ALL"] = "C"
    invoke(common + ["-u", "-g", "mkPackedConfigsSmoke", str(copy)], cwd=encoder,
           env=env, log=work / "encode-compile.log", timeout=timeout)
    invoke(common + ["-e", "mkPackedConfigsSmoke", "-o", str(encoder / "encode")],
           cwd=encoder, env=env, log=work / "encode-link.log", timeout=timeout)
    invoke([str(encoder / "encode")], cwd=data, env=env,
           log=work / "encode-run.log", timeout=timeout)
    lines = (data / "instructions.hex").read_text().splitlines()
    if not lines:
        raise RuntimeError("encoder emitted empty instructions")
    if not use_placed and MODELS[model].get("sha_instructions"):
        checked(data / "instructions.hex", MODELS[model]["sha_instructions"], "encoded instructions")
    print(f"{model}: encoded {len(lines)} instructions; SHA-256 {digest(data / 'instructions.hex')}")


def hardware(model: str, work: Path, timeout: int, cached_runtime: Path | None,
             force_rebuild_nodes: bool, hardware_root: Path, transport_mode: str) -> None:
    data = work / "hardware/data"
    if not (data / "instructions.hex").is_file():
        raise RuntimeError("missing instructions; run encode first")
    run_dir = work / "hardware/run"
    if run_dir.exists() and any(run_dir.iterdir()):
        raise RuntimeError(f"run directory is not empty; choose a new --out: {run_dir}")
    run_dir.mkdir(parents=True, exist_ok=True)
    if cached_runtime:
        config = json.loads(cached_runtime.resolve().read_text())
        if force_rebuild_nodes:
            raise ValueError("cached runtime and force rebuild are mutually exclusive")
        if not config.get("nodes") or not config.get("links"):
            raise ValueError("cached runtime must include complete nodes and links")
    else:
        config = dict(transport_mode=transport_mode, scalar_bits=1, opt_level=2,
                      link_mode="ordinary", grid_x=4, grid_y=4, grid_n=1,
                      chiplet=False, credits=1, period=1, bypass=True,
                      epoch_cycles=256, quiet_cycles=20, design="monolithic-n4-4x4",
                      design_mode="non-chiplet")
    config.update(instructions=str(data / "instructions.hex"), data_dir=str(data),
                  run_dir=str(run_dir), max_cycles=MODELS[model]["max_cycles"],
                  offchip_read_refill=2, offchip_write_refill=1, offchip_refill_period=1)
    if config["scalar_bits"] != 1 or config["grid_n"] != 1 or config["grid_x"] != 4 or config["grid_y"] != 4:
        raise ValueError("runtime topology differs from selected design")
    runtime = work / "hardware/runtime-config.json"
    runtime.write_text(json.dumps(config, indent=2) + "\n")
    hardware_root = hardware_root.resolve()
    sys.path.insert(0, str(hardware_root / "sim/dam"))
    import backend  # type: ignore
    controlled = dict(DAM_MOCK_TENSOR_READS="1", DAM_MOCK_TENSOR_WRITES="1",
                      DAM_OFFCHIP_READ_REFILL="2", DAM_OFFCHIP_WRITE_REFILL="1",
                      DAM_OFFCHIP_REFILL_PERIOD="1")
    previous = {name: os.environ.get(name) for name in controlled}
    os.environ.update(controlled)
    try:
        if cached_runtime:
            before = cached_model_hashes(config)
            driver = backend.ensure_driver(hardware_root)
            driver_before = digest(driver)
            provenance = {"models_before": before, "driver": str(driver),
                          "driver_before": driver_before}
            provenance_path = run_dir / "cache-provenance.json"
            provenance_path.write_text(json.dumps(provenance, indent=2) + "\n")
            rc = None
            try:
                rc = backend.run_process([str(driver), "fabric", str(runtime)], data,
                                         run_dir / "driver.log", timeout)
            finally:
                after = cached_model_hashes(config)
                driver_after = digest(driver)
                provenance.update(models_after=after, driver_after=driver_after,
                                  return_code=rc,
                                  unchanged=before == after and driver_before == driver_after)
                provenance_path.write_text(json.dumps(provenance, indent=2) + "\n")
            errors = backend.merge_logs(run_dir, run_dir / "simulation.log", 16)
            success = rc == 0 and not errors and provenance["unchanged"]
            log = run_dir / "driver.log"
        else:
            success, log = backend.run_config(runtime, timeout_secs=timeout,
                                              elasticy_root=hardware_root,
                                              force_rebuild=force_rebuild_nodes)
    finally:
        for name, value in previous.items():
            if value is None: os.environ.pop(name, None)
            else: os.environ[name] = value
    if not success:
        raise RuntimeError(f"hardware replay failed; see {log}")
    report = json.loads((run_dir / "report.json").read_text())
    completion = (run_dir / "completion.log").read_text()
    markers = re.findall(r"^CHIPLET_EXECUTION_CYCLES=(\d+)\s*$", completion, re.MULTILINE)
    if (report["grid"] != [4, 4] or report["grid_n"] != 1
            or report["observed_quiet_cycles"] < config["quiet_cycles"]
            or report["global_done_cycle"] >= report["simulated_cycles"]
            or markers != [str(report["execution_cycles"])]
            or completion.splitlines().count("Chiplet test complete") != 1):
        raise RuntimeError(f"inconsistent hardware completion; see {run_dir}")
    print(f"{model}: hardware PASS, execution cycles {report['execution_cycles']}; {log}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("model", choices=MODELS)
    parser.add_argument("--stage", choices=["check", "generate", "strict", "place", "encode", "hardware", "all"], default="check")
    parser.add_argument("--out", type=Path, default=DEFAULT_OUT)
    parser.add_argument("--python", default="python3.11")
    parser.add_argument("--pnr", default=str(ROOT / "hwsim/target/release/pnr"))
    parser.add_argument("--bsc", default=os.environ.get("BSC", "bsc"))
    parser.add_argument("--strict-timeout", type=int, default=600)
    parser.add_argument("--placement-timeout", type=int, default=3600)
    parser.add_argument("--encoder-timeout", type=int, default=1200)
    parser.add_argument("--hardware-timeout", type=int, default=10800)
    parser.add_argument("--use-placed-config", action="store_true", help="encode current search result instead of pinned successful config")
    parser.add_argument("--cached-runtime", type=Path, help="use a complete prebuilt runtime configuration; provenance is caller's responsibility")
    parser.add_argument("--hardware-root", type=Path, default=ROOT / "elasticy",
                        help="elasticy source checkout for node/driver builds; defaults to this checkout")
    parser.add_argument("--force-rebuild-nodes", action="store_true")
    # The hybrid VC mesh is the standard fabric; "legacy" selects the
    # original end-to-end-credit VC interconnect.
    parser.add_argument("--transport-mode", choices=["legacy", "hybrid"], default="hybrid")
    args = parser.parse_args()
    spec = MODELS[args.model]
    checked(PINS / args.model / spec["graph"], spec["sha_graph"], "pinned graph")
    checked(PINS / args.model / "PackedConfigs.bsv", spec["sha_config"], "pinned config")
    if args.stage == "check":
        print(f"{args.model}: pinned graph and config SHA-256 PASS")
        return
    work = (args.out / args.model).resolve()
    work.mkdir(parents=True, exist_ok=True)
    stages = ["generate", "strict", "place", "encode", "hardware"] if args.stage == "all" else [args.stage]
    for stage in stages:
        if stage == "generate": generate(args.model, work, args.python)
        elif stage == "strict": strict(args.model, work, args.pnr, args.python, args.strict_timeout)
        elif stage == "place": place(args.model, work, args.pnr, args.placement_timeout)
        elif stage == "encode": encode(args.model, work, args.bsc, args.python, args.encoder_timeout, args.use_placed_config)
        elif stage == "hardware":
            if not args.use_placed_config and spec.get("sha_instructions"):
                checked(work / "hardware/data/instructions.hex", spec["sha_instructions"], "hardware instructions")
            hardware(args.model, work, args.hardware_timeout, args.cached_runtime, args.force_rebuild_nodes, args.hardware_root,
                     args.transport_mode)


if __name__ == "__main__":
    main()
