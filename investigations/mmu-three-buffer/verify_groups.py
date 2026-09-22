"""Check physical MMU buffer membership and wiring in emitted PackedConfigs."""
import argparse
import json
import re
from pathlib import Path


def check(path: Path, expected: int = 16) -> list[dict]:
    source = path.read_text()
    blocks = re.findall(r'ReconfigurableMATMUL_2BUF_1BUF_Config config_(\d+) = .*?\{\n(.*?)\n\s*\};', source, re.S)
    assert len(blocks) == expected, f'expected {expected} MMU groups, found {len(blocks)}'
    records = []
    for group_id, block in blocks:
        fields = dict(re.findall(r'^    (\w+): (.*),$', block, re.M))
        for name in ('pmu1', 'pmu2', 'pmu3'):
            assert fields[name].startswith('tagged Valid (tagged Tag_Bufferize'), (group_id, name)
            assert 'passthrough: False' in fields[name], (group_id, name, 'not a real buffer')
        assert fields['mmu1'].startswith('tagged Valid (tagged Tag_BinaryMap'), group_id
        assert fields['cu1'].startswith('tagged Valid (tagged Tag_Accum '), group_id

        def number(field, key):
            match = re.search(r'\b' + key + r': (\d+)', fields[field])
            assert match, (group_id, field, key)
            return int(match[1])

        # The two operands occupy distinct lanes at the MMU input boundary.
        operand_lanes = [number(name, 'data_output_idx') for name in ('pmu1', 'pmu2')]
        inputs = [int(x) for x in re.search(r'input_idx: vecFromListPad\(Cons\((\d+), Cons\((\d+), Nil\)\)', fields['mmu1']).groups()]
        assert len(set(operand_lanes)) == 2 and set(operand_lanes) == set(inputs), (group_id, operand_lanes, inputs)
        assert number('mmu1', 'output_idx') == number('cu1', 'input_idx'), group_id
        assert number('cu1', 'output_idx') == number('pmu3', 'data_input_idx'), group_id
        placement = re.search(r'placement: tagged Valid Location\s*\{\s*x:\s*fromInteger\((\d+)\),\s*y:\s*fromInteger\((\d+)\)', block)
        assert placement, f'group {group_id} lacks physical placement'
        records.append({'group_id': int(group_id), 'placement_xy': list(map(int, placement.groups())),
                        'input_buffer': 'pmu1' if operand_lanes[0] == inputs[0] else 'pmu2',
                        'weight_buffer': 'pmu2' if operand_lanes[1] == inputs[1] else 'pmu1',
                        'output_buffer': 'pmu3', 'stages': ['pmu1','pmu2','mmu1','cu1','pmu3'],
                        'operand_lanes': inputs, 'output_lane': number('pmu3', 'data_output_idx')})
    assert len({tuple(r['placement_xy']) for r in records}) == expected, 'MMUs time-share physical tiles'
    return records


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('configs', type=Path)
    parser.add_argument('--output', type=Path)
    args = parser.parse_args()
    result = {'pass': True, 'groups': check(args.configs)}
    data = json.dumps(result, indent=2) + '\n'
    if args.output:
        args.output.write_text(data)
    print(f"PASS: all {len(result['groups'])} MMUs have two input buffers, GEMM, Accum, and an output buffer with matching lanes")
