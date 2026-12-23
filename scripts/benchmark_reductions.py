#!/usr/bin/env python3
"""Measure STeP reductions through PnR, BSV encoding and placed Bluesim."""
import argparse
from contextlib import chdir
import json
import os
from pathlib import Path
import re
import subprocess
import sys

import torch
from networkx import MultiDiGraph

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / sub) for sub in
                ("step_tl/src", "step_tl/src/proto", "step_tl", "example", "scripts")]

from programs.masked_flash_decode import build_graph as masked_attention
from programs.reduce_flash_decode import build_flashdecode_reduce_tail, build_flashdecode_scan_tail
from reduction_ii import measure_intervals, require_flash_ii_one
from rewrite.broadcast import infer_broadcast
from run_flow import ChipletConfig, stage_elasticy
from sim.hwsim_ser import HWSimConfig, serialize
from step_py.functions import map_fn
from step_py.ops import BinaryMap, LinearOffChipLoad, OffChipStore, Reduce, Scan
from step_py.utility_ops import MetadataGen

CASES = ("sum-ordered", "sum", "max-ordered", "max", "prod-ordered", "prod",
         "sum+max-ordered", "sum+max", "flash-ordered", "flash", "masked", "scan")


def build(case, steps, batch, factor):
    if case == "masked":
        return masked_attention()
    graph = MultiDiGraph()

    def load():
        return LinearOffChipLoad(torch.ones(batch * steps * 16, 16),
                                 (steps, 1), (batch, steps), 16, 16, 1)

    if case == "scan":
        def add(g, state, elements):
            return BinaryMap(g, state[0], elements[0], map_fn.Add(), False, 256)

        counts = MetadataGen(torch.full((batch,), steps, dtype=torch.uint64))
        fold = Scan.from_body(graph, (load(),), add, init=0, ctr=counts, chunk_factor=factor)
        out = (fold, 0)
    elif case == "flash-scan":
        counts = MetadataGen(torch.full((batch,), steps, dtype=torch.uint64))
        out = build_flashdecode_scan_tail(
            graph, load(), load(), counts, group_id_attn=0, group_id_norm=0,
            chunk_factor=factor or 1)
    elif case in ("flash", "flash-ordered", "flash-tuple"):
        out = build_flashdecode_reduce_tail(
            graph, load(), load(), None, group_id_attn=0, group_id_norm=0,
            chunk_factor=factor, tuple_baseline=case == "flash-tuple")
    else:
        ops = {"sum": (map_fn.Add, 0.), "max": (map_fn.Max, -3.3895313892515355e38),
               "prod": (map_fn.Mul, 1.)}
        fields = [ops[name] for name in case.removesuffix("-ordered").split("+")]

        def body(g, state, elements):
            return tuple(BinaryMap(g, a, b, fn(), False, 256)
                         for a, b, (fn, _) in zip(state, elements, fields))

        result = Reduce.from_body(
            graph, tuple(load() for _ in fields), body, tuple(v for _, v in fields),
            commutative=True, chunk_factor=factor)
        out = (result, 0)
        for field in range(1, len(fields)):
            out = BinaryMap(graph, out, (result, field), map_fn.Add(), False, 256)
    OffChipStore(graph, out, 1, store_file_name="out")
    return infer_broadcast(graph)


def measure(case, args):
    design = "monolithic-n4-1x1" if case == "masked" else "monolithic-n2-1x1"
    chip = ChipletConfig(design=design)
    directory = args.output.resolve() / case
    step = directory / "step"
    step.mkdir(parents=True, exist_ok=True)
    compiler = directory / "compiler"
    factor = 1 if case.endswith("-ordered") else args.chunk_factor
    if case == "masked":
        factor = None  # The fixture has fixed runtime metadata.
    with chdir(step):
        serialize(build(case, args.steps, args.batch, factor), "program.pb", False,
                  HWSimConfig(16, 8, 32, 8))
    log = directory / "pnr.log"
    with log.open("w") as stream:
        subprocess.run([args.pnr.resolve(), "--pb", step / "program.pb", "--out-dir", compiler],
                       cwd=step, env={"HWSIM_ANNEAL_ITERS": "500", **os.environ, **chip.environment()},
                       stdout=stream, stderr=subprocess.STDOUT, check=True)
    text = log.read_text()
    config = (compiler / "graph/PackedConfigs.bsv").read_text()
    if case == "scan":
        # The scan fixture has one physical tile per logical state.
        decisions = re.findall(r"num_contexts: (\d+)", config)
    else:
        decisions = re.findall(r"^Reduce \d+: C=(\d+)", text, re.M)
    if case == "flash-scan":
        if decisions != ["1"]:
            raise ValueError(f"Expected a serial merge, see {log}")
        widths = sorted(map(int, re.findall(r"num_contexts: (\d+)", config)))
        if widths != [1] * 3 + [factor or 1] * 3:
            raise ValueError(f"Unexpected Scan and Reduce widths: {widths}")
        decisions = [widths[-1]]
    if len(decisions) != 1:
        raise ValueError(f"Expected one scheduling decision, see {log}")
    reservations = re.search(r"Scan PMU: (\d+) complete recurrences", text)
    if not reservations:
        raise ValueError(f"Missing PMU placement report, see {log}")
    report = dict(case=case, design=design, requested=factor, chunks=int(decisions[0]),
                  final_ports=config.count("emit_final: True"),
                  pmu_rings=int(reservations[1]))
    if case.removesuffix("-ordered") in ("flash", "flash-tuple"):
        # The local fold shares one scale. Only the tuple baseline forms
        # block weights and then rescales both of the summaries.
        report["exp_maps"] = config.count("opc: EXP_BF16")
        expected = (3 if case == "flash-tuple" else 2) + 2 * (report["chunks"] > 1)
        if report["exp_maps"] != expected:
            raise ValueError(f"Expected {expected} EXP_BF16 maps, saw {report['exp_maps']}")
    if case == "flash-scan":
        report["exp_maps"] = config.count("opc: EXP_BF16")
        if report["exp_maps"] != 4:
            raise ValueError(f"Expected two local and two merge exponentials, see {log}")
    if case == "masked" and report["chunks"] != 1:
        raise ValueError(f"Unexpected interleaving with runtime counts, see {log}")
    if factor is not None and report["chunks"] != factor:
        raise ValueError(f"Compiler did not honor chunk_factor={factor}, see {log}")
    if case != "masked":
        report.update(batch=args.batch, steps=args.steps)
    if not args.compile_only:
        runs = directory / "hwsim/dam"
        previous = set(runs.glob("run-*"))
        ok, output = stage_elasticy(directory, chiplets=chip, backend="dam",
                                    dam_scalar_bits=4, dam_opt_level=0, dam_max_cycles=args.max_cycles)
        if not ok:
            raise RuntimeError(f"Bluesim did not complete, see {output or compiler}")
        run, = set(runs.glob("run-*")) - previous
        hardware = json.loads((run / "report.json").read_text())
        report.update(cycles=hardware["execution_cycles"], quiet=hardware["observed_quiet_cycles"])
        if args.ii_window and case != "masked":
            with (run / "chip_0.log").open() as trace:
                report["ii"] = measure_intervals(config, trace, case, args.batch, args.steps,
                                                 *args.ii_window, chunks=report["chunks"])
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--case", action="append", choices=CASES + ("sum+max+max+sum", "flash-scan", "flash-tuple"))
    parser.add_argument("--chunk-factor", type=int,
                        help="Override automatic static cases. Ordered controls always use 1.")
    parser.add_argument("--steps", type=int, default=32)
    parser.add_argument("--batch", type=int, default=8)
    parser.add_argument("--output", type=Path, default=ROOT / "example/out/reductions")
    parser.add_argument("--pnr", type=Path, default=ROOT / "compiler/target/release/pnr")
    parser.add_argument("--max-cycles", type=int, default=30000,
                        help="Bluesim cycle limit per case, including long II measurements.")
    parser.add_argument("--ii-window", type=int, nargs=2, metavar=("FIRST", "LAST"),
                        help="Measure input and output spacing for static cases over inclusive "
                             "one-based invocation numbers. The masked case has variable lengths.")
    parser.add_argument("--require-ii-one", action="store_true",
                        help="Fail if any local feedback interval or normalized output gap "
                             "misses one cycle/block in the specified FlashDecode window.")
    parser.add_argument("--compile-only", action="store_true")
    args = parser.parse_args()
    if min(args.steps, args.batch, args.max_cycles) < 1:
        parser.error("steps, batch and max-cycles must be positive")
    if args.require_ii_one and (args.case != ["flash"] or not args.ii_window or args.steps < 4):
        parser.error("--require-ii-one needs --case flash, --ii-window and at least four steps")
    if args.ii_window:
        first, last = args.ii_window
        if args.compile_only or not 1 <= first < last <= args.batch or set(args.case or ()) == {"masked"}:
            parser.error("--ii-window needs a static simulation with 1 <= FIRST < LAST <= batch")
    if args.chunk_factor is not None:
        if not 1 <= args.chunk_factor <= 255 or args.steps % args.chunk_factor:
            parser.error("--chunk-factor must be in [1,255] and divide --steps")
        if args.case and all(c.endswith("-ordered") or c == "masked" for c in args.case):
            parser.error("--chunk-factor needs a static case without the -ordered suffix")
    args.output.mkdir(parents=True, exist_ok=True)
    os.environ["DAM_TRANSPORT_MODE"] = "legacy"
    # Control timing uses real generator metadata and synthetic tensor I/O.
    os.environ["DAM_MOCK_TENSOR_READS"] = "1"
    os.environ["DAM_MOCK_TENSOR_WRITES"] = "1"
    # DAM already splits the schedule. Avoid splitting it twice with fastbsc.
    os.environ.setdefault("BSC_SPLIT_MODEL_PARTS", "1")
    if any(c.isspace() for c in str(ROOT)):
        # Make dependency targets containing spaces are not escaped by gen_bsv_deps.
        os.environ.setdefault("DAM_PARALLEL_BSV", "0")
    results = []
    for case in args.case or CASES:
        try:
            result = measure(case, args)
            if args.require_ii_one:
                try:
                    require_flash_ii_one(result["ii"], args.steps)
                except ValueError as error:
                    result["error"] = str(error)
        except (OSError, ValueError, RuntimeError, subprocess.CalledProcessError) as error:
            result = dict(case=case, error=str(error))
        print(json.dumps(result), flush=True)
        results.append(result)
    (args.output / "summary.json").write_text(json.dumps(results, indent=2) + "\n")
    return int(any("error" in row for row in results))


if __name__ == "__main__":
    sys.exit(main())
