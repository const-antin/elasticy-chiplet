#!/usr/bin/env python3
"""Small protocol-v4 peer for Rust NodeWorker integration tests."""
import os
import socket
import struct
import time

case = os.path.basename(__file__)
hybrid = 'hybrid' in case or 'feedback' in case
lanes, words = (190, 43) if hybrid else (76, 34)
hello = [0x43484c54, 5, lanes, words, 64, 9, 10,
         1 if hybrid else 0, 1364 if hybrid else 1088,
         472 if hybrid else 30, 4 if hybrid else 0,
         2 if hybrid else 0, 2 if hybrid else 0,
         4 if hybrid else 0, 2, 2]
if case == 'bad_lanes':
    hello[2] += 1
if case == 'bad_grid':
    hello[14] = 0
if case == 'bad_envelope':
    hello[3] += 1
if case == 'bad_mode':
    hello[7] = 2
if case == 'bad_zero_width':
    hello[8] = 0
if case == 'bad_grid_product':
    hello[14] = 65
if case == 'bad_legacy_vcs':
    hello[10] = 4
if case == 'bad_hybrid_skid':
    hello[13] = 3
if case == 'valid_hybrid_alt':
    hello[10:16] = [2, 1, 3, 2, 1, 2]

sock = socket.socket(socket.AF_UNIX)
sock.connect(os.environ['DAM_NODE_SOCKET'])


def send(values):
    sock.sendall(struct.pack(f'<{len(values)}I', *values))


def read(count):
    data = b''
    while len(data) < 4 * count:
        piece = sock.recv(4 * count - len(data))
        if not piece:
            raise EOFError('peer closed')
        data += piece
    return struct.unpack(f'<{count}I', data)


send(hello)
mask_words = (lanes + 31) // 32
cycle = 0
while True:
    opcode, count, input_count, masks = read(4)
    assert masks == mask_words
    ready = read(masks)
    if opcode == 3:
        break
    config = read(count)
    records = [(read(1)[0], read(words)) for _ in range(input_count)]
    received = [0] * masks
    outputs = []
    for lane, payload in records:
        if case != 'unacked_hybrid':
            received[lane // 32] |= 1 << (lane % 32)
        if ready[lane // 32] & (1 << (lane % 32)):
            payload = list(payload)
            if case == 'bad_feedback_padding' and lane == 152:
                payload[0] |= 1 << 7
            if case == 'bad_legacy_padding' and lane == 38:
                payload[1] = 1
            outputs += [lane] + payload
    status = {1: 8, 2: 16, 4: 32}.get(opcode, 1)
    send([0x43484c54, cycle, 0, status, masks,
          len(outputs) // (words + 1)] + received + outputs)
    cycle += 1
time.sleep(0.01)
