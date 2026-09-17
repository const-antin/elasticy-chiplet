"""Ownership survives the real serializer independently of execution context."""
import pytest
import torch
from networkx import MultiDiGraph
from step_py import ops
from sim import serialize
from proto import graph_pb2


def load():
    return ops.LinearOffChipLoad(torch.zeros(16, 16), (1, 1), (1, 1),
                                16, 16, 1, group_id=23)


@pytest.mark.parametrize('placement', [None, (0, 0), (0, 1), (7, 2), (2**32-1, 2**32-1)])
def test_serialized_ownership_is_optional_and_preserves_context(tmp_path, placement):
    op = load()
    if placement is not None:
        assert op.on_chiplet(domain=placement[0], shard=placement[1]) is op
    graph = MultiDiGraph()
    graph.add_node(op)
    path = tmp_path / 'graph.pb'
    serialize(graph, str(path), functional=False)
    encoded = graph_pb2.ProgramGraph.FromString(path.read_bytes()).operators[0]
    assert encoded.group_id == 23
    assert encoded.HasField('chiplet_placement') == (placement is not None)
    if placement is not None:
        assert (encoded.chiplet_placement.domain, encoded.chiplet_placement.shard) == placement


@pytest.mark.parametrize('value', [-1, 2**32, True, 1.5, '1', None])
@pytest.mark.parametrize('field', ['domain', 'shard'])
def test_invalid_ids_rejected_before_annotation(value, field):
    op = load()
    with pytest.raises(ValueError):
        op.on_chiplet(**{'domain': 0, 'shard': 1, field: value})
    assert op.chiplet_placement is None


def test_conflicting_reannotation_rejected_but_same_annotation_is_idempotent():
    op = load().on_chiplet(domain=7, shard=2)
    assert op.on_chiplet(domain=7, shard=2) is op
    for domain, shard in [(7, 3), (8, 2)]:
        with pytest.raises(ValueError):
            op.on_chiplet(domain=domain, shard=shard)
    assert op.chiplet_placement == ops.ChipletPlacement(7, 2)
