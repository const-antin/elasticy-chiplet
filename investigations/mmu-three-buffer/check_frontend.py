"""Numerically validate the existing spatial kernel on a small instance."""
from pathlib import Path
import os
import sys

ROOT = Path(__file__).resolve().parents[2]
for path in (ROOT / 'step_tl/src', ROOT / 'step_tl/src/proto', ROOT / 'example/programs'):
    sys.path.insert(0, str(path))
import numpy as np
import torch
from sim import simulate, HBMConfig, SimConfig
from mmu_three_buffer_spatial import build_graph

size = int(os.environ.get('MMU_GEMM_SIZE', '128'))
os.environ['MMU_GEMM_SIZE'] = str(size)
output = ROOT / 'example/out/mmu-three-buffer/frontend-check'
output.mkdir(parents=True, exist_ok=True)
os.chdir(output)
graph = build_graph(42)
simulate(graph, False, HBMConfig(64, 32, 2, 2, 1, 14),
         SimConfig(channel_depth=2, functional_sim=True), 'spatial.pb')
generator = torch.Generator().manual_seed(42)
x = torch.randn(size, size, generator=generator)
w = torch.randn(size, size, generator=generator) * size**-0.5
actual = torch.from_numpy(np.load('output.npy')).reshape(size, size)
torch.testing.assert_close(actual, x @ w.T, atol=2e-5, rtol=2e-4)
print(f'PASS: {size}^3 shared-weight-reader spatial4x4 matches torch')
