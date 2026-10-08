#!/usr/bin/env python3
"""Compare declared storage in generated PMU RTL; this is not mapped area."""
import argparse
from collections import Counter
import hashlib
import json
from pathlib import Path
import re

MODULES = ('mkSynthBSV_PMU', 'mkPMUVPFreeList', 'mkPMUOnChipFreeList', 'mkPMUOffChipFreeList')


def inventory(directory):
    instances, hashes = [], {}
    for module in MODULES:
        path = directory / (module + '.v')
        source = path.read_text()
        hashes[path.name] = hashlib.sha256(path.read_bytes()).hexdigest()
        pattern = r'\b(RegFile|BRAM2|SizedFIFO|FIFO1|FIFO2)\s*#\s*\((.*?)\)\s+(\w+)\s*\('
        for match in re.finditer(pattern, source, re.S):
            kind, parameters, name = match.groups()
            params = dict(re.findall(r'\.(\w+)\(([^)]*)\)', parameters))

            def number(key):
                literal = params.get(key, '0').strip()
                sized = re.fullmatch(r"\d+'([dhb])([0-9a-fA-F]+)", literal)
                return int(sized[2], {'d': 10, 'h': 16, 'b': 2}[sized[1]]) if sized else int(literal)

            if kind == 'RegFile':
                width, depth = number('data_width'), number('hi') - number('lo') + 1
            elif kind == 'BRAM2':
                width, depth = number('DATA_WIDTH'), number('MEMSIZE')
            elif kind == 'SizedFIFO':
                width, depth = number('p1width'), number('p2depth')
            else:
                width, depth = number('width'), 1 if kind == 'FIFO1' else 2
            instances.append(dict(module=module, instance=name, primitive=kind,
                                  width=width, depth=depth, bits=width * depth))
        # BSC labels state registers explicitly. Unlabelled reg declarations
        # include combinational temporaries and must not be counted as flops.
        registers = re.finditer(r'// register ([\w$]+)\s*\n\s*reg\s+(?:\[(\d+)\s*:\s*(\d+)\]\s+)?([\w$]+)\s*;', source)
        for match in registers:
            label, high, low, name = match.groups()
            if label != name:
                raise ValueError(f'{path}: mismatched BSC register label {label}/{name}')
            width = abs(int(high) - int(low)) + 1 if high else 1
            instances.append(dict(module=module, instance=name, primitive='StateRegister',
                                  width=width, depth=1, bits=width))
    totals = Counter()
    for entry in instances:
        totals[entry['primitive']] += entry['bits']
    return dict(instances=instances, primitive_bits=dict(totals), file_sha256=hashes)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--baseline', type=Path, required=True)
    parser.add_argument('--candidate', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    result = dict(baseline=inventory(args.baseline), candidate=inventory(args.candidate),
                  interpretation='Declared bits only. FIFO internal registers/counters, muxes, macro overhead and mapped area are excluded. BRAM mapping must be verified downstream.')
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(result, indent=2) + '\n')
    print(json.dumps({side: result[side]['primitive_bits'] for side in ['baseline', 'candidate']}))


if __name__ == '__main__':
    main()
