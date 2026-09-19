#!/usr/bin/env python3
"""Protocol-v4 peer for testing DAM epoch completion and failure propagation."""
import json
import os
from pathlib import Path
import socket
import struct

MAGIC = 0x43484C54
model = json.loads(Path(__file__).with_name('model.json').read_text())
lanes = model['lanes']
words = (lanes + 31) // 32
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
write([MAGIC, 4, lanes, 34, 64, model['width'], model['height']])
cycle = 0
started = False
location = None
mode = os.environ.get('FABRIC_FAKE_MODE', 'success')
sent_count = 0
received_count = 0
while True:
    opcode, count, inputs, mask_words = read(4)
    assert mask_words == words
    ready = read(words)
    config = read(count)
    accepted = [0] * words
    for _ in range(inputs):
        lane, *payload = read(35)
        assert payload[0] == received_count, (payload[0], received_count)
        received_count += 1
        accepted[lane // 32] |= 1 << (lane % 32)
    if opcode == 3:
        print(f'FAKE_NODE_RECEIVED={received_count}', flush=True)
        if mode == 'error_log':
            print('ERROR: intentional hardware error with successful exit', flush=True)
        raise SystemExit(0)
    status = 1 | (2 if started and mode != 'never_done' else 0)
    if opcode == 4:
        assert cycle == 0
        assert len(config) == 4
        location = config[:2]
        print(f"TOPOLOGY node={location} corner={config[2:]}", flush=True)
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
    lane = model['height']
    if mode == 'traffic' and location == (0, 0) and opcode == 0 and started and sent_count < 40:
        if ready[lane // 32] & (1 << (lane % 32)):
            outgoing = [lane, sent_count] + [0] * 33
            sent_count += 1
    write([MAGIC, cycle, 0, status, words, int(bool(outgoing))] + accepted + outgoing)
    cycle += 1
