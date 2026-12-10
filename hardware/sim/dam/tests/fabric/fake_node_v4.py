#!/usr/bin/env python3
"""Strict v4 worker peer: one sequence per plane, exact ACKs, cycle traces."""
import json
import os
from pathlib import Path
import socket
import struct

model = json.loads(Path(__file__).with_name('model.json').read_text())
sock = socket.socket(socket.AF_UNIX)
sock.connect(os.environ['DAM_NODE_SOCKET'])

def read(count):
    data = bytearray()
    while len(data) < count*4:
        part = sock.recv(count*4-len(data))
        if not part:
            raise SystemExit(2)
        data.extend(part)
    return struct.unpack(f'<{count}I', data)

def write(values):
    sock.sendall(struct.pack(f'<{len(values)}I', *values))

fields = ['lanes', 'data_words', 'config_words', 'width', 'height', 'transport_mode',
          'data_bits', 'control_bits', 'data_vcs', 'data_depth', 'control_depth',
          'skid_slots', 'grid_x', 'grid_y']
write([0x43484c54, 5, *[model[key] for key in fields]])
ports = 2*(model['width']+model['height'])
nm = (model['lanes']+31)//32
sent = [0]*5
got = [0]*5
cycle = 0
location = None
started = False
while True:
    opcode, nconfig, ninput, masks = read(4)
    assert masks == nm
    ready = read(nm)
    config = read(nconfig)
    rx = [0]*nm
    for _ in range(ninput):
        lane, *payload = read(model['data_words']+1)
        plane = lane//ports
        assert lane % ports == 0 and payload[0] == got[plane]
        got[plane] += 1
        rx[lane//32] |= 1 << (lane%32)
        print(f'RX plane={plane} sequence={payload[0]} cycle={cycle}', flush=True)
    if opcode == 3:
        raise SystemExit(0)
    status = 1 | (2 if started else 0)
    if opcode == 4:
        location = config
        status = 32
    elif opcode == 1:
        status |= 8
    elif opcode == 2:
        started = True
        status |= 16
    outputs = []
    if started and opcode == 0 and location[:2] == (0, 0):
        for plane in range(5):
            lane = plane*ports+model['height']
            if sent[plane] < 32 and ready[lane//32] & (1 << (lane%32)):
                outputs += [lane, sent[plane], *([0]*(model['data_words']-1))]
                print(f'TX plane={plane} sequence={sent[plane]} cycle={cycle}', flush=True)
                sent[plane] += 1
    write([0x43484c54,cycle,0,status,nm,len(outputs)//(model['data_words']+1),*rx,*outputs])
    cycle += 1
