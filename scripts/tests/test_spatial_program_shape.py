import importlib.util
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).parents[2] / 'step_tl' / 'src'))


def _load_program():
    path = str(Path(__file__).parents[2] / 'example' / 'programs'
               / 'tiny_linear_chiplet_spatial.py')
    spec = importlib.util.spec_from_file_location('tiny_linear_chiplet_spatial', path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def test_spatial_program_honors_m_dimension(monkeypatch):
    monkeypatch.setenv('CHIPLET_LINEAR_M', '1024')
    program = _load_program()
    graph = program.build_graph(seed=1)
    store = next(node for node in graph if type(node).__name__ == 'OffChipStore')
    assert store.get_untiled_shape() == (1024, 1024)


@pytest.mark.parametrize('rows,cols', [(4, 4), (2, 4), (1, 1)])
def test_spatial_shard_configuration_preserves_output(monkeypatch, rows, cols):
    monkeypatch.setenv('CHIPLET_LINEAR_M', '32')
    monkeypatch.setenv('CHIPLET_LINEAR_K', '128')
    monkeypatch.setenv('CHIPLET_LINEAR_N', '128')
    monkeypatch.setenv('CHIPLET_SPATIAL_ROWS', str(rows))
    monkeypatch.setenv('CHIPLET_SPATIAL_COLS', str(cols))
    graph = _load_program().build_graph(seed=1)
    owners = {node.chiplet_placement.shard for node in graph
              if getattr(node, 'chiplet_placement', None) is not None}
    assert owners == set(range(rows * cols))
    store = next(node for node in graph if type(node).__name__ == 'OffChipStore')
    assert store.get_untiled_shape() == (32, 128)


@pytest.mark.parametrize('rows,cols', [(0, 4), (4, 0), (3, 4), (4, 3)])
def test_invalid_spatial_shards_rejected(monkeypatch, rows, cols):
    monkeypatch.setenv('CHIPLET_SPATIAL_ROWS', str(rows))
    monkeypatch.setenv('CHIPLET_SPATIAL_COLS', str(cols))
    with pytest.raises(ValueError):
        _load_program().build_graph(seed=1)
