import importlib.util
import sys
from pathlib import Path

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
