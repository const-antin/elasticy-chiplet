"""An output-weight reader per attention lane preserves the full result."""
from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / 'investigations/dflash-layer'),
                str(ROOT / 'investigations/mamba-dit-semantics')]
from config import Config
from layer import build, make_inputs
from validate import run
from step_py.ops import LinearOffChipLoad


def test_attention_weight_groups():
    c = Config(schedule='rolled-staged', dtype='float32', tensor_parallel=4,
               attention_parallel=2, attention_weight_groups=2,
               mlp_partition='intermediate', q_head_groups=4, kv_head_groups=4)
    graph = build(c, *make_inputs(c, 42))
    readers = [node for node in graph if isinstance(node, LinearOffChipLoad)
               and node.group_id == 6 and tuple(node.underlying.shape) == (2560, 2048)]
    assert len(readers) == 2
    with tempfile.TemporaryDirectory(prefix='dflash-attention-weights-') as temp:
        result = run(c, temp)
    assert result['passed']
    assert result['checks']['b0.output']['passed']
    for invalid in (0, -1, 3):
        try:
            Config(attention_parallel=2, attention_weight_groups=invalid)
        except ValueError:
            pass
        else:
            raise AssertionError('attention_weight_groups must be 1 or attention_parallel')


if __name__ == '__main__':
    test_attention_weight_groups()
