"""Evaluate the traced STeP prefix loops and the serial merge against dense attention."""
import os
from pathlib import Path
import re
import subprocess

from networkx import MultiDiGraph, topological_sort
import pytest
import torch

from programs.reduce_flash_decode import build_flashdecode_scan_tail
from step_py.kernels.online_softmax import reduce_blocks, reduce_block_partials
from rewrite.broadcast import infer_broadcast
from sim import serialize
from step_py.functions import map_fn
from step_py.ops import BinaryMap, Broadcast, LinearOffChipLoad, OffChipStore, Reduce, Scan, TakeLast
from step_py.utility_ops import MetadataGen


def program(batch, steps, chunks, rows=16, width=16, dim=16, variant="scan"):
    graph = MultiDiGraph()

    def load(height):
        return LinearOffChipLoad(torch.ones(batch * steps * height, width), (steps, 1),
                                 (batch, steps), height, width, 1)

    score, value = load(rows), load(dim)
    counts = MetadataGen(torch.full((batch,), steps, dtype=torch.uint64))
    if variant == "scan":
        output = build_flashdecode_scan_tail(graph, score, value, counts, chunk_factor=chunks,
                                             group_id_attn=0, group_id_norm=0)
    else:
        if variant == "fold":
            _, mass, numerator = reduce_blocks(graph, score, value, chunk_factor=chunks)
        else:
            _, mass, numerator = reduce_block_partials(
                graph, score, value, masked=True, chunk_factor=chunks)
        output = BinaryMap(graph, numerator, mass, map_fn.Div(), True, 256)
    OffChipStore(graph, output, 1)
    return infer_broadcast(graph), (score, value, counts), output


def evaluate_map(op, env):
    args = [env[x] for x in op.input_list]
    functions = {
        map_fn.Max: torch.maximum, map_fn.Add: torch.add, map_fn.Sub: torch.sub,
        map_fn.Exp: torch.exp, map_fn.Mul: torch.mul, map_fn.Div: torch.div,
        map_fn.RowWiseMax: lambda x: x.amax(-1, keepdim=True),
        map_fn.RowWiseSum: lambda x: x.sum(-1, keepdim=True),
    }
    if isinstance(op.fn, map_fn.Leq):
        return (args[0] <= args[1]).to(args[0].dtype)
    if isinstance(op.fn, map_fn.MulImmediate):
        return args[0] * op.fn.constant
    if isinstance(op.fn, map_fn.Matmul):
        a, b = args
        return a @ (b.transpose(-1, -2) if op.fn.weight_transposed else b)
    return functions[type(op.fn)](*args)


def evaluate_loop(op, env):
    """Run the actual body maps one round at a time, vectorizing across contexts."""
    it = op.fold if isinstance(op, Reduce) else op.iteration
    refs = op.inputs if isinstance(op, Reduce) else [x for x in (op.in1, op.in2) if x is not None]
    chunks = op.chunk_factor or 1
    streams = [env[x] for x in refs]
    if isinstance(op, Scan):
        assert (env[op.ctr] == streams[0].size(1)).all()
    state = tuple(streams[0].new_full((streams[0].size(0), chunks, *init.shape), init.value)
                  for init in it.initializers)
    operations = [x for x in topological_sort(it.graph) if x not in it.states + it.elements]
    prev, post = [], []
    for group in zip(*(s.split(chunks, dim=1) for s in streams), strict=True):
        values = dict(zip(it.states + it.elements, state + group, strict=True))
        for node in operations:
            values[node] = evaluate_map(node, values)
        prev.append(state[0])
        state = tuple(values[x] for x in it.outputs)
        post.append(state[0])
    if isinstance(op, Scan):
        env[op, 0], env[op, 1] = torch.cat(post, 1), torch.cat(prev, 1)
    else:
        if chunks > 1:
            merge = op.combine or op.fold
            partials = state
            state = tuple(streams[0].new_full((streams[0].size(0), 1, *init.shape), init.value)
                          for init in merge.initializers)
            for lane in range(chunks):
                right = tuple(t[:, lane:lane + 1] for t in partials)
                values = dict(zip(merge.states + merge.elements, state + right, strict=True))
                for node in topological_sort(merge.graph):
                    if node not in values:
                        values[node] = evaluate_map(node, values)
                state = tuple(values[x] for x in merge.outputs)
        for i, tensor in enumerate(state):
            env[op, i] = tensor[:, 0]


@pytest.mark.parametrize("steps,chunks", [
    (16, 1), (16, 4), (16, 16), (256, 8),
    (1024, 8), (1024, 16), (1024, 32), (1024, 64), (2048, 32),
])
@pytest.mark.parametrize("dtype", [torch.float64, torch.float32])
@pytest.mark.parametrize("variant", ["scan", "tuple", "fold"])
def test_online_softmax_matches_dense(steps, chunks, dtype, variant):
    batch, rows, width, dim = 2, 3, 5, 7
    graph, refs, output = program(batch, steps, chunks, rows, width, dim, variant)
    rng = torch.Generator().manual_seed(7)
    scores = torch.randn(batch, steps, rows, width, dtype=dtype, generator=rng)
    values = torch.randn(batch, steps, dim, width, dtype=dtype, generator=rng)
    # Different context maxima, large logits, negative-only rows, and empty
    # tiles (including an entirely masked context when C > 1).
    scores[0, :, 0] += 1000
    scores[0, :, 1] -= 50
    scores[1, 0, :] = -torch.inf
    if chunks > 1:
        scores[1, ::chunks] = -torch.inf
    scores[0, -1, 2, -1] = 900
    env = dict(zip(refs, (scores, values, torch.full((batch,), steps)), strict=True))
    for op in topological_sort(graph):
        if op in env or isinstance(op, OffChipStore):
            continue
        if isinstance(op, Broadcast):
            for i in range(op.num_consumers):
                env[op, i] = env[op.input]
        elif isinstance(op, (Scan, Reduce)):
            evaluate_loop(op, env)
        elif isinstance(op, TakeLast):
            assert op.stream.shape[-1] == chunks
            env[op] = env[op.input][:, -chunks:]
        else:
            env[op] = evaluate_map(op, env)
    dense_scores = scores.transpose(1, 2).flatten(2).double()
    dense_values = values.transpose(2, 3).flatten(1, 2).double()
    reference = dense_scores.softmax(-1) @ dense_values
    torch.testing.assert_close(env[output], reference.to(dtype))


@pytest.mark.parametrize("chunks", [1, 4, 16])
def test_scan_merge_graph(chunks, tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    graph, _, output = program(2, 16, chunks)
    assert output.stream.shape == (1, 2)
    assert sum(isinstance(x, Scan) for x in graph) == 3
    assert sum(isinstance(x, TakeLast) for x in graph) == 3
    assert sum(isinstance(x, BinaryMap) and isinstance(x.fn, map_fn.Div) for x in graph) == 1
    for scan in (x for x in graph if isinstance(x, Scan)):
        assert scan.chunk_factor == chunks
        assert all(not isinstance(getattr(n, "fn", None), map_fn.Exp) for n in scan.iteration.graph)
    merge, = (x for x in graph if isinstance(x, Reduce))
    assert merge.chunk_factor == 1 and merge.commutative and merge.associative
    assert all(x.stream.shape == (1, 2, chunks) for x in merge.inputs)
    serialize(graph, "program.pb", False)
    if "PNR" in os.environ:
        subprocess.run([os.environ["PNR"], "--pb", "program.pb", "--out-dir", "result"],
                       env=dict(os.environ, HWSIM_ANNEAL_ITERS="500"), capture_output=True,
                       check=True, timeout=180)
        config = Path("result/graph/PackedConfigs.bsv").read_text()
        assert config.count("opc: EXP_BF16") == 4
        assert config.count("Tag_TakeLast TakeLastConfig") == 3
        assert sorted(map(int, re.findall(r"num_contexts: (\d+)", config))) == [1] * 3 + [chunks] * 3
        assert config.count(f"invocation_count: {2 * chunks}, trip_count: {16 // chunks},") == 3
        assert config.count(f"invocation_count: 2, trip_count: {chunks},") == 3
