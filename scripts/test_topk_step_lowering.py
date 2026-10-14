#!/usr/bin/env python3
"""Export real Python STeP programs, lower them in hwsim, check dfsim masks.

Pass the hwsim library test executable produced by `cargo test --lib --no-run`.
Requires the local step_tl Python package and torch. Optional second argument
retains exported protobufs, sidecars and simulation logs in that directory.
"""
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

import numpy as np
import torch
from networkx import MultiDiGraph

root = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(root / 'step_tl/src'), str(root / 'step_tl/src/proto')]
from step_py.functions.map_fn import TopKMultihot
from step_py.ops import LinearOffChipLoad, Flatten, UnaryMap
from step_py.utility_ops import ConsumerContext
from sim import serialize


def check(binary, out, name, rows, cols, width, k, mock=False):
    directory = out / name
    directory.mkdir(parents=True, exist_ok=True)
    # Exact BF16 integers: descending, ascending and tied vectors. Includes
    # winners at index 255, and poison outside the eligible prefix.
    scores = torch.stack((torch.arange(rows*cols).float(),
                          torch.arange(rows*cols-1, -1, -1).float(),
                          torch.ones(rows*cols)))
    scores[:, width:] = float('nan')
    expected = [sum(1 << i for i in torch.argsort(v[:width], descending=True, stable=True)[:k].tolist())
                for v in scores]
    if mock:
        expected = [sum(1 << ((i + j*7) % width) for i in range(k)) for j in range(3)]
        (directory / '499.hex').write_text(''.join(f'{m:064x}\n' for m in expected))
    previous = Path.cwd()
    try:
        os.chdir(directory)
        graph = MultiDiGraph()
        load = LinearOffChipLoad(scores.reshape(3*rows, cols), (1,1), (3,1), rows, cols, 4)
        vectors = Flatten(graph, load, 0, 1)
        selection = UnaryMap(graph, vectors, TopKMultihot(k, width, mock_file=499 if mock else None), False, 16)
        ConsumerContext(graph, selection)
        serialize(graph, 'program.pb', True)
        # Model physical memory input from the actual exported numpy sidecar.
        saved = torch.from_numpy(np.load(f'LinearOffChipLoad_{load.instance_id}.npy')).reshape(3, rows, cols)
        bits = saved.to(torch.bfloat16).view(torch.uint16)
        tiles = []
        for vector in bits:
            if rows == 1:
                for start in range(0, cols, 16):
                    tiles.append(sum(int(v) << (16*i) for i,v in enumerate(vector[0,start:start+16])))
            else:
                tiles.append(sum(int(v) << (16*i) for i,v in enumerate(vector.flatten())))
        Path(f'{load.instance_id}.hex').write_text(''.join(f'{v:01024x}\n' for v in tiles))
        result = subprocess.run([str(binary), '--exact',
            'simple_step_perf_parser::topk_tests::topk_exported_step_program_lowers_and_runs',
            '--ignored', '--nocapture'], env=dict(os.environ,
                TOPK_EXPORTED_PROGRAM=str(directory/'program.pb'),
                TOPK_EXPECT_GATHERS=str(int(rows == 1))),
            text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
        Path('dfsim.log').write_text(result.stdout)
        assert result.returncode == 0, result.stdout
        printed = [line for line in result.stdout.splitlines() if '[hwsim-df Printer]' in line]
        actual = []
        for line in printed:
            match = re.search(r'data: (\d+), upper: (\d+)', line)
            if match:
                actual.append(int(match[1]) | (int(match[2]) << 128))
        assert actual == expected, (name, actual, expected, result.stdout)
        assert len(printed) == 4 and printed[-1].endswith('End'), result.stdout
        for i, line in enumerate(printed[:-1]):
            # Flatten removes one stream boundary; tensor stop retains it.
            assert f'st: {int(i == 2)}, t_st: {1 + int(i == 2)}' in line, line
        print(f'PASS {name}: exported STeP → hardware lowering/config → dfsim ({len(actual)} masks)', flush=True)
    finally:
        os.chdir(previous)


def main():
    binary = Path(sys.argv[1]).resolve()
    with tempfile.TemporaryDirectory(prefix='topk-step-export-') as temporary:
        out = Path(sys.argv[2]).resolve() if len(sys.argv) > 2 else Path(temporary)
        for args in [('row60',1,60,60,4), ('padded64',1,64,60,4),
                     ('row256',1,256,256,4), ('dense256',16,16,256,4),
                     ('mock60',1,60,60,4,True), ('mock256',16,16,256,4,True)]:
            check(binary, out, *args)


if __name__ == '__main__':
    main()
