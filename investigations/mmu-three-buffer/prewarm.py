"""Build node classes from the opposite end while the main runner builds forward.

The backend cache locks prevent duplicate builds. Select distinct --class-index values to parallelize required builds; cache
locks prevent duplicate model construction.
"""
from pathlib import Path
import argparse
import sys
import time

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'elasticy/sim/dam'))
sys.path.insert(0, str(ROOT / 'designs'))
import backend
from design import Design

design_path = ROOT / 'designs/monolithic-n4-4x4.json'
design = Design.load(design_path)
classes = list(design.node_classes())
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--class-index', type=int, action='append', help='zero-based model class; repeatable')
args = parser.parse_args()
if args.class_index and any(i < 0 or i >= len(classes) for i in args.class_index):
    parser.error('class index outside design')
selected = [classes[i] for i in args.class_index] if args.class_index else list(reversed(classes))
for node_class in selected:
    started = time.time()
    print(f'START class={node_class} unix={started}', flush=True)
    backend.ensure_model(ROOT / 'elasticy', 1, 0, 1, 'ordinary',
                         design_path=design_path, node_class=node_class,
                         grid_x=4, grid_y=4)

    print(f'DONE class={node_class} elapsed_seconds={time.time()-started:.1f}', flush=True)
