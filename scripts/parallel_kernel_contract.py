"""Load the phase-kernel IO contract across compile/PnR process boundaries."""
import hashlib
import json
import os
from pathlib import Path


def compiler_environment(pb_path, overrides=None):
    pb_path = Path(pb_path)
    path = pb_path.parent / 'parallel-kernel-contract.json'
    if not path.exists():
        if pb_path.stem in ('gpt_oss_parallel', 'llama_parallel'):
            raise ValueError('Missing mandatory parallel-kernel IO contract')
        return {}
    contract = json.loads(path.read_text())
    ids = pb_path.parent / 'required-fifo-readers.json'
    for file, key in ((pb_path, 'source_pb_sha256'), (ids, 'required_readers_sha256')):
        if hashlib.sha256(file.read_bytes()).hexdigest() != contract.get(key):
            raise ValueError(f'Stale parallel-kernel contract: {file.name}')
    capacity = contract['parallelism']['io_capacity_tiles']
    if capacity != 1024 or contract['io']['capacity_tiles'] != capacity:
        raise ValueError('IO storage limit must match the current 1024-frame PMU')
    rows, cols = contract['parallelism']['grid']
    expected = {
        'HWSIM_IO_PREFETCH_TILES': str(capacity),  # use the same physical PMU limit for optional readers
        'HWSIM_IO_PREFETCH_REQUIRED_TILES': str(capacity),
        'HWSIM_IO_PREFETCH_REQUIRED_READERS': str(ids.resolve()),
        'HWSIM_CHIPLET_MODE': '1',
        'HWSIM_CHIPLET_GRID_Y': str(rows),
        'HWSIM_CHIPLET_GRID_X': str(cols),
    }
    actual = {**os.environ, **(overrides or {})}
    for key, value in expected.items():
        if key in actual and actual[key] != value:
            raise ValueError(f'{key} conflicts with the compiled phase-kernel contract')
    return expected


def verify_fifo_report(pb_path, report_path):
    """Check actual compiler output, including older binaries ignoring flags."""
    env = compiler_environment(pb_path)
    if not env:
        return
    required = set(json.loads(Path(env['HWSIM_IO_PREFETCH_REQUIRED_READERS']).read_text()))
    report = json.loads(Path(report_path).read_text())
    found = set()
    for entry in report:
        fid = entry['file_path_id']
        if fid not in required:
            continue
        if fid in found:
            raise ValueError(f'Duplicate required FIFO report for reader {fid}')
        found.add(fid)
        if not (entry.get('required') is True and entry.get('bounded_fifo') is True
                and entry.get('internal_identity_replay') is False
                and entry.get('prefetch_tiles') == int(env['HWSIM_IO_PREFETCH_REQUIRED_TILES'])
                and entry.get('encoded_storage_limit') == 0x80000400
                and entry.get('backend') == 'regular PMU'):
            raise ValueError(f'Reader {fid} lacks the required full-capacity FIFO PMU')
    if found != required:
        raise ValueError(f'Missing required Weight/KV/mask FIFO PMUs: {sorted(required-found)}')
