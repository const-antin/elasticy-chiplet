"""Iteration graph round trips. Set PNR to run the compiled codegen checks."""
import os
import re
from pathlib import Path
import subprocess

from networkx import MultiDiGraph, topological_sort
import pytest
import torch

from programs.reduce_flash_decode import (
    build_flashdecode_reduce_tail, build_spatial_flashdecode_reduce,
)
from rewrite.broadcast import infer_broadcast
from sim import serialize
from step_py.functions import init_fn, map_fn
from step_py.ops import BinaryMap, LinearOffChipLoad, OffChipStore, Reduce, Scan
from step_py.utility_ops import MetadataGen


def load(rows=16):
    return LinearOffChipLoad(torch.zeros(32 * rows, 16), (16, 1),
                             (2, 16), rows, 16, 1, group_id=2)


def build(mode, chunk_factor=None):
    g = MultiDiGraph()
    x = load()
    ctr = MetadataGen(torch.tensor([16, 16], dtype=torch.uint64))
    if mode == "scan":
        t = x.stream.stream_dtype
        scan = Scan.from_body(
            g, (x,), lambda g, s, e: BinaryMap(g, s[0], e[0], map_fn.Add(), False, 256),
            init_fn.Zero(t.shape, t.tile_dtype), ctr=ctr, chunk_factor=chunk_factor,
        )
        out = (scan, 0)
    elif mode in ("tree", "linear"):
        partials = [build_flashdecode_reduce_tail(g, load(), load(64), None,
                                                  return_partial=True) for _ in range(4)]
        out = build_spatial_flashdecode_reduce(g, partials, topology=mode)
    else:
        out = build_flashdecode_reduce_tail(g, x, load(64), ctr if mode == "count" else None,
                                             chunk_factor=chunk_factor)
        assert tuple(out.stream.shape) == (1, 2)
        assert out.stream.stream_dtype.shape == (16, 64)
    OffChipStore(g, out, 1)
    return infer_broadcast(g)


@pytest.mark.parametrize("mode", ["static", "count", "scan", "tree", "linear"])
def test_scoped_body(mode, tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    graph = serialize(build(mode), None, False)
    assert not any(op.HasField("iteration_body_arg") for op in graph.operators)
    ops = [op for op in graph.operators if op.HasField("reduce") or op.HasField("scan")]
    assert len(ops) == (4 if mode in ("tree", "linear") else 1)
    for op in ops:
        it = op.scan.iteration if mode == "scan" else op.reduce.fold
        ids = {x.id for x in it.body_ops}
        args = {x.id for x in it.body_ops if x.HasField("iteration_body_arg")}
        assert args == ({x.body_arg_id for x in it.inputs} |
                        {x.body_state_in_id for x in it.states})
        assert all(x.body_state_out_id in ids for x in it.states)
        assert len(it.states) == (1 if mode == "scan" else 3)
        assert len(it.body_ops) == (3 if mode == "scan" else 17)
        if mode != "scan":
            assert len(it.inputs) == 2
            assert op.reduce.HasField("combine")
            combine = op.reduce.combine
            assert len(combine.inputs) == len(combine.states) == 3
            assert all(not x.HasField("outer_stream_idx") and not x.outer_id for x in combine.inputs)
            assert all(x.body_arg_id in {n.id for n in combine.body_ops} for x in combine.inputs)
            assert op.reduce.HasField("ctr_id") == (mode == "count")
            assert op.reduce.associative and op.reduce.commutative
        assert not (op.scan if mode == "scan" else op.reduce).HasField("chunk_factor")


@pytest.mark.parametrize("contexts", [1, 2, 4])
def test_native_maps_match_dense_attention(contexts):
    # Evaluate the actual frontend body, including a neutral padding tile.
    g = build("static")
    it = next(n.combine for n in g if isinstance(n, Reduce))
    generator = torch.Generator().manual_seed(7)
    scores = torch.randn(3, 35, generator=generator, dtype=torch.float64) - 25
    values = torch.randn(35, 13, generator=generator, dtype=torch.float64)
    empty = (torch.full((3, 1), -3.3895313892515355e38, dtype=scores.dtype),
             torch.zeros(3, 1, dtype=scores.dtype), torch.zeros(3, 13, dtype=scores.dtype))
    parts = [empty]
    for s, v in zip(scores.split(16, 1), values.split(16)):
        maximum = s.amax(1, keepdim=True)
        weights = (s - maximum).exp()
        parts.append((maximum, weights.sum(1, keepdim=True), weights @ v))
    functions = {map_fn.Max: torch.maximum, map_fn.Mul: torch.mul, map_fn.Exp: torch.exp,
                 map_fn.Add: torch.add, map_fn.Sub: torch.sub}

    def merge(state, part):
        env = dict(zip(it.states + it.elements, state + part))
        for node in topological_sort(it.graph):
            if node not in env:
                env[node] = functions[type(node.fn)](*(env[x] for x in node.input_list))
        return tuple(env[x] for x in it.outputs)

    # Reuse the traced maps in both the strided loop and its serial epilogue.
    partials = [empty] * contexts
    for i, part in enumerate(parts):
        slot = i % contexts
        partials[slot] = merge(partials[slot], part)
    state = partials[0]
    for part in partials[1:]:
        state = merge(state, part)
    torch.testing.assert_close(state[2] / state[1], scores.softmax(1) @ values)


def test_invalid_iteration_contracts():
    g, x = MultiDiGraph(), load()
    with pytest.raises(ValueError, match="associative"):
        Reduce(g, (x,), None, (0,), associative=False)
    with pytest.raises(ValueError, match="rank"):
        Reduce(g, (x,), None, (0,), rank=4)
    with pytest.raises(ValueError, match="result"):
        Reduce(g, (x,), lambda g, a, b: (), (0,))
    with pytest.raises(ValueError, match="rank"):
        Reduce(g, (x,), None, (0,), rank=0)


@pytest.mark.skipif("PNR" not in os.environ, reason="set PNR to the compiled pnr binary")
@pytest.mark.parametrize("mode", ["static", "count", "scan", "masked", "tree", "linear"])
def test_serialized_graph_to_bsv(mode, tmp_path, monkeypatch):
    pnr = Path(os.environ["PNR"]).resolve()
    monkeypatch.chdir(tmp_path)
    if mode == "masked":
        from programs.masked_flash_decode import build_graph
        graph = build_graph()
    else:
        graph = build(mode)
    serialize(graph, "program.pb", False)
    env = dict(os.environ, HWSIM_ANNEAL_ITERS="100")
    if mode in ("tree", "linear"):
        env.update(HWSIM_CHIPLET_MODE="1", HWSIM_CHIPLET_GRID_N="4")
    result = subprocess.run([pnr, "--pb", "program.pb", "--out-dir", "result"],
                            env=env,
                            capture_output=True, text=True, timeout=180)
    assert result.returncode == 0, result.stdout + result.stderr
    config = Path("result/graph/PackedConfigs.bsv").read_text()
    assert "SelectConfig" in config
    expected = {"scan": 0, "static": 5, "count": 5, "masked": 5,
                "tree": 24, "linear": 24}
    assert config.count("emit_final: True") == expected[mode]
    if mode in ("count", "masked"):
        folds = [int(f) for f in re.findall(r"ragged_tile_fold: (\d+)", config)]
        assert sum(f > 0 for f in folds) == 3, f"expected 3 ragged stage-1 Selects, got {folds}"
    if mode == "static":
        assert "3 complete recurrences reserved" in result.stderr


@pytest.mark.skipif("PNR" not in os.environ, reason="set PNR to the compiled pnr binary")
@pytest.mark.parametrize("mode", ["scan", "static"])
@pytest.mark.parametrize("factor", [1, 4])
def test_chunk_override_reaches_bsv(mode, factor, tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    serialize(build(mode, chunk_factor=factor), "program.pb", False)
    result = subprocess.run([os.environ["PNR"], "--pb", "program.pb", "--out-dir", "result"],
                            env=dict(os.environ, HWSIM_ANNEAL_ITERS="100"),
                            capture_output=True, text=True, timeout=180)
    assert result.returncode == 0, result.stdout + result.stderr
    config = Path("result/graph/PackedConfigs.bsv").read_text()
    contexts = sorted(int(c) for c in re.findall(r"num_contexts: (\d+)", config))
    if mode == "scan":
        assert contexts == [factor]
        assert f"invocation_count: {2 * factor}, trip_count: {16 // factor}," in config
    else:
        assert f"C={factor} " in result.stdout
        # The numerator spans four physical tiles. The serial epilogue
        # uses the same tile shapes with one logical context.
        expected = [factor, factor, 4 * factor]
        if factor > 1:
            expected.extend([1, 1, 4])
        assert contexts == sorted(expected)


@pytest.mark.skipif("PNR" not in os.environ, reason="set PNR to the compiled pnr binary")
def test_online_fold_schedule_and_bad_partial_type(tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    graph = MultiDiGraph()
    output = build_flashdecode_reduce_tail(graph, load(), load(), None,
                                            group_id_attn=0, group_id_norm=0)
    OffChipStore(graph, output, 1)
    pb = serialize(infer_broadcast(graph), None, False)
    Path("graph.pb").write_bytes(pb.SerializeToString())
    red, = (op.reduce for op in pb.operators if op.HasField("reduce"))
    assert not red.HasField("chunk_factor")

    def compile_graph(directory):
        return subprocess.run([os.environ["PNR"], "--pb", "graph.pb", "--out-dir", directory],
                              env=dict(os.environ, HWSIM_ANNEAL_ITERS="500"),
                              capture_output=True, text=True, timeout=180)

    result = compile_graph("scheduled")
    assert result.returncode == 0, result.stdout + result.stderr
    assert "fold_cycles=29 combine_cycles=25 feedforward_ii=1" in result.stdout
    config = Path("scheduled/graph/PackedConfigs.bsv").read_text()
    assert config.count("opc: EXP_BF16") == 4
    assert "Tag_TakeLast" not in config
    assert config.count("emit_final: True") == 5
    # Binding a numerator as a scalar must fail before lowering, even if the
    # topology is well formed and the number of fields happens to match.
    a, b = red.combine.inputs[0], red.combine.inputs[2]
    a.body_arg_id, b.body_arg_id = b.body_arg_id, a.body_arg_id
    Path("graph.pb").write_bytes(pb.SerializeToString())
    result = compile_graph("invalid")
    assert result.returncode != 0 and "combine element type mismatch" in result.stderr


@pytest.mark.skipif("PNR" not in os.environ, reason="set PNR to the compiled pnr binary")
def test_long_online_fold_packs_both_recurrences(tmp_path, monkeypatch):
    from collections import Counter
    import json
    from types import SimpleNamespace
    from scripts.reduction_ii import _busiest_link
    from scripts.benchmark_reductions import measure

    monkeypatch.setenv("HWSIM_ANNEAL_ITERS", "20000")
    args = SimpleNamespace(steps=1024, batch=4, chunk_factor=None, compile_only=True,
                           output=tmp_path, pnr=Path(os.environ["PNR"]))
    report = measure("flash", args)
    assert report["chunks"] == 32
    assert report["pmu_rings"] == 6
    # Check the final routes, independent of how the placer found them.
    placement, = (tmp_path / "flash/compiler").glob("graph_phase_*_placement.json")
    data = json.loads(placement.read_text())
    sites = {g["id"]: (g["col"], g["row"]) for g in data["final"]["groups"]}
    routes = Counter()
    for edge in data["connections"]:
        routes[sites[edge["src"]] + sites[edge["dst"]]] += edge["weight"]
    assert _busiest_link(routes, 32)["flits_per_step"] == 1
    config = (tmp_path / "flash/compiler/graph/PackedConfigs.bsv").read_text()
    assert sorted(map(int, re.findall(r"num_contexts: (\d+)", config))) == [1, 1, 1, 32, 32, 32]
    assert "Tag_TakeLast" not in config
