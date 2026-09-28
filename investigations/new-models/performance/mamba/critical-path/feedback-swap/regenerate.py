#!/usr/bin/env python3
"""Regenerate the rejected one-swap candidate from the selected early2 placement."""
import argparse
import hashlib
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[6]
SOURCE = '3c7f0a0dbeee4816039829e2adda8f785d8feed31de6863a3dd8a38ae7bbb004'
OUTPUT = '01437b6a88c97bd2d397aa2e5848e8d7ca5d683d891d61ae6f9c3d4e00404f3a'
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('placement', type=Path)
parser.add_argument('--output', type=Path, required=True)
args = parser.parse_args()
source = args.placement / 'graph/PackedConfigs.bsv'
assert hashlib.sha256(source.read_bytes()).hexdigest() == SOURCE, 'not the selected early2 config'
subprocess.run([sys.executable, str(ROOT / 'investigations/new-models/performance/packing/swap_configs.py'),
                str(args.placement), '291', '280', '--output', str(args.output)], check=True)
assert hashlib.sha256(args.output.read_bytes()).hexdigest() == OUTPUT, 'candidate differs from measured config'
