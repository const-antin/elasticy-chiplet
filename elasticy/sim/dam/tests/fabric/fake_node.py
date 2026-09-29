#!/usr/bin/env python3
"""Protocol-v6/v7 peer for testing DAM epoch completion and failure propagation."""
import json
import os
from pathlib import Path
import socket
import struct

MAGIC = 0x43484C54
model = json.loads(Path(__file__).with_name('model.json').read_text())
lanes = model['lanes']
words = (lanes + 31) // 32
version = model['protocol_version']
data_words = model['data_words']
stream = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
stream.connect(os.environ['DAM_NODE_SOCKET'])

def read(count):
    data = bytearray()
    while len(data) < count * 4:
        part = stream.recv(count * 4 - len(data))
        if not part:
            raise SystemExit(2)
        data.extend(part)
    return struct.unpack('<' + 'I' * count, data)

def write(values):
    stream.sendall(struct.pack('<' + 'I' * len(values), *values))

print(f'FAKE_NODE_PID={os.getpid()}', flush=True)
# v6 hello: the legacy transport descriptor follows the fixed seven words;
# v7 appends the spill slice.
descriptor = ['transport_mode', 'data_bits', 'control_bits', 'data_vcs', 'data_depth',
              'control_depth', 'skid_slots', 'grid_x', 'grid_y']
if version >= 7:
    descriptor += ['spill_width', 'spill_height']
write([MAGIC, version, lanes, data_words, model['config_words'],
       model['width'], model['height'], *[model[key] for key in descriptor]])
# First spill lane on the right edge (NoC plane) when the model has spill lanes.
transport_lanes = (10 if model['transport_mode'] == 1 else 4) * (model['width'] + model['height'])
spill_lane = transport_lanes + model.get('spill_height', 0)
cycle = 0
started = False
location = None
mode = os.environ.get('FABRIC_FAKE_MODE', 'success')
sent_count = 0
received_count = 0
refused = None
refusals = 0
read_grants = 0
write_grants = 0
step_frames = 0
while True:
    opcode, count, inputs, mask_words, grants = read(5)
    assert mask_words == words
    if mode == 'offchip_saturate':
        # Two readers and one writer that never stop asking, so the achieved
        # rate is the pool's rate rather than anything about this workload.
        read_grants += bin(grants & 0xFF).count('1')
        write_grants += bin((grants >> 8) & 0xFF).count('1')
        assert grants & ~0x3FF == 0, grants
        assert grants & 0xFF & ~0b11 == 0, 'granted a client that never asked'
    else:
        # This peer reports no off-chip wants, so the chip-wide pool owes it none.
        assert grants == 0, grants
    ready = read(words)
    config = read(count)
    accepted = [0] * words
    for _ in range(inputs):
        lane, *payload = read(1 + data_words)
        assert payload[0] == received_count, (payload[0], received_count)
        # Refuse each spill flit on its first offer: it must be offered again,
        # neither lost nor duplicated.
        if mode == 'spill_refuse' and lane >= transport_lanes and refused != payload[0]:
            refused = payload[0]
            refusals += 1
            continue
        received_count += 1
        accepted[lane // 32] |= 1 << (lane % 32)
    if opcode == 3:
        print(f'FAKE_NODE_RECEIVED={received_count}', flush=True)
        print(f'FAKE_NODE_REFUSED={refusals}', flush=True)
        print(f'FAKE_NODE_OFFCHIP={read_grants} {write_grants} {step_frames}', flush=True)
        if mode == 'error_log':
            print('ERROR: intentional hardware error with successful exit', flush=True)
        raise SystemExit(0)
    status = 1 | (2 if started and mode != 'never_done' else 0)
    if opcode == 4:
        assert cycle == 0
        assert len(config) == (7 if version >= 7 else 4)
        location = config[:2]
        print(f"TOPOLOGY node={location} corner={config[2:4]}", flush=True)
        if version >= 7:
            print(f"SPILL origin={config[4:6]} peers={config[6]}", flush=True)
        status = 32
    elif opcode == 1:
        status |= 8
    elif opcode == 2:
        started = True
        status |= 16
    if mode == 'fail_one' and location == (0, 0) and cycle == 19:
        print('FAKE_NODE_FAILURE', flush=True)
        raise SystemExit(2)
    outgoing = []
    spilling = mode in ('spill_traffic', 'spill_refuse')
    lane = spill_lane if spilling else model['height']
    sender = (0, 0) if mode == 'traffic' else (3, 4)
    if (mode == 'traffic' or spilling) and location == sender and opcode == 0 and started and sent_count < 40:
        if ready[lane // 32] & (1 << (lane % 32)):
            # A spill payload may use the whole envelope: set its top word.
            top = [1 << 31] if spilling else [0]
            outgoing = [lane, sent_count] + [0] * (data_words - 2) + top
            sent_count += 1
    if mode == 'offchip_saturate':
        # Wants ride spare status bits: 8..15 reads, 16..23 writes. Raised on
        # every frame, not just steps, so the frame count is exactly the number
        # of pool rounds in which credit was actually asked for.
        step_frames += 1
        status |= 0b11 << 8 | 0b1 << 16
    write([MAGIC, cycle, 0, status, words, int(bool(outgoing))] + accepted + outgoing)
    cycle += 1
