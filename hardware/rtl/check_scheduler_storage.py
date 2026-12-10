#!/usr/bin/env python3
"""Check the emitted GRID_N4 scheduler memories against the compact profile."""
import argparse
import hashlib
import json
from pathlib import Path
import re


def check(directory):
    manifest = json.loads((directory / 'manifest.json').read_text())
    rows = []
    for kind, width, copies in [('IO', 2224, 12), ('CU', 571, 16),
                                ('MMU', 640, 16), ('PMU', 1333, 36)]:
        module = f'mk{kind}Scheduler'
        path = directory / f'{module}.v'
        record = next(f for f in manifest['files'] if f['file'] == path.name)
        assert hashlib.sha256(path.read_bytes()).hexdigest() == record['output_sha256'], path
        assert manifest['instance_counts'][module] == copies, module
        instances = {}
        for primitive, params, name in re.findall(
                r'\b(BRAM1|RegFile)\s*#\((.*?)\)\s*(\w+)\s*\(', path.read_text(), re.S):
            values = {}
            for key, base, digits in re.findall(r"\.(\w+)\(\d+'([dhb])([0-9a-fA-F]+)\)", params):
                values[key] = int(digits, {'d': 10, 'h': 16, 'b': 2}[base])
            instances[name] = (primitive, values)
        primitive, config = instances['sc_configs']
        assert primitive == 'BRAM1' and config == {
            'PIPELINED': 0, 'ADDR_WIDTH': 5, 'DATA_WIDTH': width, 'MEMSIZE': 20}, (module, config)
        banks = [name for name in instances if name.startswith('sc_pending_request_')]
        assert len(banks) == 4, (module, banks)
        for name in banks:
            primitive, pending = instances[name]
            assert primitive == 'RegFile' and pending == {
                'addr_width': 5, 'data_width': 23, 'lo': 0, 'hi': 19}, (module, name, pending)
        for name in ['sc_marked_as_ready', 'sc_sid_order_index']:
            _, params = instances[name]
            assert params['lo'] == 0 and params['hi'] == 19, (module, name, params)
        rows.append({'module': module, 'copies': copies, 'config_width': width,
                     'config_depth': 20, 'pending_banks': 4, 'pending_width': 23, 'pending_depth': 20})
    return {'status': 'passed', 'schedulers': rows,
            'fabric_configuration_bits': sum(x['copies'] * x['config_width'] * 20 for x in rows),
            'fabric_pending_bits': sum(x['copies'] * 4 * 23 * 20 for x in rows)}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', nargs='?', type=Path, default=Path(__file__).parent / 'generated')
    args = parser.parse_args()
    print(json.dumps(check(args.directory), indent=2))
