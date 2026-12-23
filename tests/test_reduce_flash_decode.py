"""Unit tests for the shape-generic STeP `CombineProgram` and `Reduce` frontend."""
import torch
from networkx import MultiDiGraph

try:
    import pytest
except ImportError:
    pytest = None

from step_py.ops import LinearOffChipLoad
from step_py.utility_ops import MetadataGen
from programs.reduce_op import CombineProgram, Reduce, add
from programs.reduce_flash_decode import (
    build_flashdecode_reduce_tail,
    build_spatial_flashdecode_reduce,
    online_softmax_combine,
)


def test_combine_program_is_shape_generic():
    prog = online_softmax_combine()
    assert prog.arity == 3
    assert prog.associative is True
    assert prog.commutative is True
    assert len(prog.outputs) == 3


def test_local_flashdecode_reduce_infers_shapes():
    g = MultiDiGraph()
    scores = LinearOffChipLoad(torch.zeros(32 * 16, 16), (16, 1), (2, 16), 16, 16, 1, group_id=2)
    values = LinearOffChipLoad(torch.zeros(32 * 64, 16), (16, 1), (2, 16), 64, 16, 1, group_id=2)
    ctr = MetadataGen(torch.tensor([16, 16], dtype=torch.uint64), group_id=2)
    out = build_flashdecode_reduce_tail(g, scores, values, ctr, chunk_factor="auto")
    assert tuple(out.stream.shape) == (1, 2)
    assert out.stream.stream_dtype.shape == (16, 64)
    reduces = [n for n in g if isinstance(n, Reduce)]
    assert len(reduces) == 1
    assert reduces[0].chunk_factor == "auto"


def test_spatial_flashdecode_reduce_shares_same_combine_program():
    for topology in ("tree", "linear", "gather"):
        g = MultiDiGraph()
        partials = []
        for _ in range(4):
            s = LinearOffChipLoad(torch.zeros(32 * 16, 16), (16, 1), (2, 16), 16, 16, 1, group_id=2)
            v = LinearOffChipLoad(torch.zeros(32 * 64, 16), (16, 1), (2, 16), 64, 16, 1, group_id=2)
            c = MetadataGen(torch.tensor([16, 16], dtype=torch.uint64), group_id=2)
            partials.append(build_flashdecode_reduce_tail(g, s, v, c, return_partial=True))
        out = build_spatial_flashdecode_reduce(g, partials, topology=topology)
        assert tuple(out.stream.shape) == (1, 2)
        assert out.stream.stream_dtype.shape == (16, 64)


def test_non_associative_rejects_chunking():
    g = MultiDiGraph()
    x = LinearOffChipLoad(torch.zeros(32 * 16, 16), (16, 1), (2, 16), 16, 16, 1, group_id=0)
    non_ac = CombineProgram.from_fn(
        lambda a, b: (add(a[0], b[0]),), arity=1, associative=False, commutative=True
    )
    try:
        Reduce(g, (x,), non_ac, (0.0,), chunk_factor=4)
    except ValueError as exc:
        assert "associative" in str(exc)
    else:
        raise AssertionError("expected ValueError for non-associative chunking")


if __name__ == "__main__":
    test_combine_program_is_shape_generic()
    test_local_flashdecode_reduce_infers_shapes()
    test_spatial_flashdecode_reduce_shares_same_combine_program()
    test_non_associative_rejects_chunking()
    print("PASS test_reduce_flash_decode")
