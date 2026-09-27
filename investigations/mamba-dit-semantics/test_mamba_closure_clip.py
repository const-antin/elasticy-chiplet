"""The model-authored closure clip changes control rank, never tensor shape."""
import unittest
import torch
from phase_support import PhasedStep
from mamba_parallel import clip_global_closure
from step_py.ops import get_stream, Flatten

class ClosureClipTest(unittest.TestCase):
    def test_shape_and_dtype_retained_with_one_implicit_rank(self):
        s = PhasedStep(); s.begin(1, 'closure fixture')
        value = s.load(torch.arange(12, dtype=torch.float32).reshape(3, 4))
        original = get_stream(value)
        clipped = clip_global_closure(s, value)
        self.assertIsInstance(clipped, Flatten)
        self.assertEqual(get_stream(clipped), original)
        self.assertEqual(clipped.min_rank, original.rank)
        self.assertEqual(clipped.max_rank, original.rank + 1)
        self.assertIs(clipped.input, value)
        self.assertEqual(clipped.group_id, s.phase)

if __name__ == '__main__': unittest.main()
