#!/usr/bin/env python3
"""Extract selected Mamba readout-join End arrival/completion from Tcl trace."""
import argparse
import json
import re
from pathlib import Path


def value(text):
    match = re.fullmatch(r"\d+'([hbd])([0-9a-fA-F]+)", text.strip('{}'))
    return int(match[2], {'h': 16, 'b': 2, 'd': 10}[match[1]]) if match else int(text, 0)


def extract(path):
    values = None
    result = {'group': 324, 'location': [1, 0], 'sid': 3,
              'lane_to_port': [0, 2, 3, 1], 'end_cycles': {},
              'join_completed_cycle': None}
    for line in path.read_text().splitlines():
        if line.startswith('# names '):
            names = line[8:].split()
            continue
        time, raw = line.split('\t', 1)
        tokens = raw.split()
        if values is None:
            values = tokens
        else:
            for i in range(0, len(tokens), 2):
                values[int(tokens[i])] = tokens[i + 1]
        cycle = int(time) // 10
        if not 9500 <= cycle <= 10220:
            continue
        data = dict(zip(names, values))
        loc = value(data['io_units_0.relocated_location'])
        assert loc >> 12 and ((loc >> 6) & 63, loc & 63) == (1, 0)
        for lane, port in enumerate(result['lane_to_port']):
            fifo = value(data[f'io_units_0.input_fifos_{port}_rv'])
            if (fifo >> 296) & 1 and (fifo >> 293) & 7 == 5:
                result['end_cycles'].setdefault(str(lane), cycle)
        if value(data['io_units_0.mu3_datapath_completed']):
            if result['join_completed_cycle'] is None:
                result['join_completed_cycle'] = cycle
    assert len(result['end_cycles']) == 4 and result['join_completed_cycle']
    return result


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('trace', type=Path)
    parser.add_argument('--output', type=Path)
    args = parser.parse_args()
    text = json.dumps(extract(args.trace), indent=2) + '\n'
    if args.output:
        args.output.write_text(text)
    else:
        print(text, end='')
