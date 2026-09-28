"""Offline volume-weighted placement probe; emits swaps, never edits configurations.
Only exchange same-type groups whose lifetimes occur in a single phase.
Uses exact trace tile volumes, not a simultaneous-rate or latency model.
"""
import argparse
import contextlib
import io
import json
from pathlib import Path
import runpy
import sys

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('placement', type=Path)
parser.add_argument('trace', type=Path)
parser.add_argument('--phase', required=True)
parser.add_argument('--steps', type=int, default=20)
parser.add_argument('--output', type=Path)
args = parser.parse_args()
sys.argv = ['propose_swap.py', str(args.placement), str(args.trace), '--phase', args.phase]
with contextlib.redirect_stdout(io.StringIO()):
    data = runpy.run_path(str(Path(__file__).with_name('propose_swap.py')))
positions = dict(data['pos'])
original = data['cost'](positions)
steps = []
movable = data['movable']
for _ in range(args.steps):
    current = data['cost'](positions)
    best = None
    for index, source in enumerate(movable):
        for target in movable[index + 1:]:
            if data['types'][positions[source]] != data['types'][positions[target]]:
                continue
            candidate = dict(positions)
            candidate[source], candidate[target] = candidate[target], candidate[source]
            score = data['cost'](candidate)
            if score[:2] < current[:2] and (best is None or score[:2] < best[0][:2]):
                best = (score, source, target, candidate)
    if best is None:
        break
    score, source, target, candidate = best
    steps.append({'groups': [source, target], 'positions_before': [positions[source], positions[target]],
                  'score_before': current, 'score_after': score})
    positions = candidate
result = {'scope': __doc__, 'phase': args.phase,
          'score_fields': ['max_link_tiles', 'tile_hops', 'max_logical_channels'],
          'baseline': original, 'final': data['cost'](positions), 'swaps': steps}
text = json.dumps(result, indent=2) + '\n'
if args.output:
    args.output.write_text(text)
else:
    print(text, end='')
