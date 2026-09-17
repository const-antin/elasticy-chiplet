"""The flow examples must exercise actual Shuffle routing and reassembly."""

import importlib

import pytest

from step_py.ops import Shuffle
from sim import serialize
from proto import graph_pb2


@pytest.mark.parametrize("program", ["tiny_shuffle_moe", "mixtral_shuffle_static"])
def test_flow_program_exports_three_shuffles(program, tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    module = importlib.import_module(f"programs.{program}")
    graph = module.build_graph(seed=5)
    assert sum(isinstance(op, Shuffle) for op in graph) == 3
    assert not any(type(op).__name__ in ("FlatPartition", "FlatReassemble", "EagerMerge")
                   for op in graph)
    path = tmp_path / "graph.pb"
    serialize(graph, str(path), True)
    program_pb = graph_pb2.ProgramGraph.FromString(path.read_bytes())
    shuffles = [op for op in program_pb.operators if op.HasField("shuffle")]
    assert len(shuffles) == 3
    assert all(op.shuffle.rank == 1 for op in shuffles)
    # The compiler must see the bucket-selection output used for weight addresses.
    assert any(op.HasField("unarymap") and op.unarymap.input_id == shuffles[0].id
               and op.unarymap.stream_idx == 1 for op in program_pb.operators)
