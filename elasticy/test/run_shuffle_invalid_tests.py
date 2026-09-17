#!/usr/bin/env python3
"""Check Shuffle stream validation against a real file-driven Bluesim binary."""
import argparse
from pathlib import Path
import subprocess
from run_shuffle_tests import ROOT, write_hex


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--wrapper', action='store_true')
    parser.add_argument('--case')
    parser.add_argument('--generate-only', action='store_true')
    args = parser.parse_args()
    binary = ROOT / 'build/bin' / ('mkPMUShuffleWrapperTest_b_sim' if args.wrapper else 'mkPMUShuffleTest_b_sim')
    # Physical rank 3, logical rank 1: a logical tile has one physical beat.
    # Entries are payload, logical stop. Index stops are scalar (no downtiling).
    cases = [
        ('out_of_window_group', [(1, 1)], [(1 << 128, 1)], 'entirely empty shuffle groups'),
        ('empty_group', [(1, 1)], [(0, 1)], 'entirely empty shuffle groups'),
        ('misaligned', [(1, 1)], [(1, 0)], 'input and index stop levels do not match'),
        ('truncated_item', [], [(1, 1)], 'input ended before selected item was complete'),
        ('missing_index', [(1, 1)], [], 'input outlived index stream'),
        ('unclosed_group', [(1, 0)], [(1, 0)], 'input ended before a group boundary'),
        ('unclosed_dropped_group', [(1, 0)], [(0, 0)], 'input ended before a group boundary'),
        ('stop_overflow', [(1, 13)], [(1, 13)], 'shuffle stop level overflow'),
        ('bucket_width', [(1, 1)], [(2, 1)], 'mask exceeds configured bucket count'),
    ]
    for name, tiles, masks, diagnostic in cases:
        if args.case and name != args.case:
            continue
        directory = ROOT / 'build' / ('shuffle-invalid-wrapper' if args.wrapper else 'shuffle-invalid') / name
        directory.mkdir(parents=True, exist_ok=True)
        write_hex(directory / 'shuffle_input.hex', [(st << 132) | ((st + 2) << 128) | value for value, st in tiles], 34)
        write_hex(directory / 'shuffle_masks.hex', [(st << 516) | (st << 512) | value for value, st in masks], 130)
        write_hex(directory / 'shuffle_expected.hex', [], 34)
        write_hex(directory / 'shuffle_expected_masks.hex', [], 42)
        words = [len(tiles), len(masks), 0, 1 | (3 << 16) | (1 << 24), 0, 0, 0, 0, 0]
        write_hex(directory / 'shuffle_config.hex', [sum(v << (32 * i) for i, v in enumerate(words))], 72)
        if args.generate_only:
            continue
        run = subprocess.run([str(binary)], cwd=directory, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=120)
        (directory / 'simulation.log').write_text(run.stdout)
        if diagnostic not in run.stdout:
            raise AssertionError(f'{name}: expected rejection {diagnostic!r}; see {directory / "simulation.log"}')
        print(f'PASS rejects {name}')


if __name__ == '__main__':
    main()
