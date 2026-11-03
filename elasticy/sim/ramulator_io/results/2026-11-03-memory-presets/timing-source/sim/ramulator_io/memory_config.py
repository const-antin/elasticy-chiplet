#!/usr/bin/env python3
"""Pinned Ramulator technology presets; export complete configs and peak metadata."""
import argparse
import json
from pathlib import Path
import ramulator as r

# model, organization, timing, independent controllers, controller implementation
PRESETS = {
    'hbm1': ('HBM1', 'HBM1_2Gb', 'HBM1_1Gbps', 8, 'HBM12'),
    'hbm2': ('HBM2', 'HBM2_8Gb', 'HBM2_2400Mbps', 8, 'HBM12'),
    'hbm3': ('HBM3', 'HBM3_16Gb_8hi', 'HBM3_6400Mbps', 16, 'HBM34'),
    'hbm4': ('HBM4', 'HBM4_32Gb_8Hi', 'HBM4_8000Mbps', 32, 'HBM34'),
    'ddr3': ('DDR3', 'DDR3_4Gb_x8', 'DDR3_1600K', 1, 'GenericDDR'),
    'ddr4': ('DDR4', 'DDR4_8Gb_x8', 'DDR4_3200AA', 1, 'GenericDDR'),
    'ddr5': ('DDR5', 'DDR5_16Gb_x8', 'DDR5_6400AN', 2, 'GenericDDR'),
    'gddr6': ('GDDR6', 'GDDR6_8Gb_x16', 'GDDR6_14000_1350mV_double', 2, 'GenericDDR'),
    'gddr7': ('GDDR7', 'GDDR7_16Gb_x8', 'GDDR7_28000_PAM3', 4, 'GDDR7'),
    'lpddr5': ('LPDDR5', 'LPDDR5_16Gb_x16', 'LPDDR5_6400', 1, 'LPDDR5'),
    'lpddr6': ('LPDDR6', 'LPDDR6_16Gb_x12', 'LPDDR6_10667_BL24', 1, 'LPDDR6'),
}

def configure(preset, org=None, rate=None, channels=None, refresh='auto', address_order='bank-column-sid'):
    model, org0, rate0, channels0, controller = PRESETS[preset]
    cls = getattr(r.dram, model)
    org, rate, channels = org or org0, rate or rate0, (channels0 if channels is None else channels)
    if channels < 1 or channels > 64 or channels & (channels-1):
        raise ValueError('channels must be a power of two in 1..64')
    dram = cls(org_preset=org, timing_preset=rate)
    organization, timing = dram.resolve()
    if refresh == 'auto':
        refresh = 'per-bank' if 'REFpb' in cls.commands else 'all-bank'
    if refresh == 'all-bank':
        refresh_impl = 'AllBank'
    elif model in ('HBM3', 'HBM4'):
        refresh_impl = 'HBM34PerBankRefresh'
    elif model in ('HBM1', 'HBM2'):
        refresh_impl = 'HBMPerBankRefresh'
    elif 'REFpb' in cls.commands:
        refresh_impl = 'PerBank'
    else:
        raise ValueError(f'{model} does not support REFpb')
    ctrl = getattr(r.controller, controller)(
        dram=dram, scheduler=r.scheduler.FRFCFS(),
        refresh_manager=getattr(r.refresh_manager, refresh_impl)(),
        row_policy=r.row_policy.Open(), addr_mapper=r.addr_mapper.RoBaRaCoCh(),
        read_buffer_size=128)
    mem = r.memory_system.GenericDRAM(clock_ratio=1, controllers=[ctrl for _ in range(channels)],
                                    channel_mapper=r.channel_mapper.CacheLineInterleave())
    cfg = {'frontend': r.frontend.External(clock_ratio=1).to_config(), 'memory_system': mem.to_config()}
    for c in cfg['memory_system']['controllers']:
        c['addr_mapper'] = ({'impl': 'IOReadPCInterleave', 'column_before_sid': address_order == 'bank-column-sid'}
                           if model in ('HBM2', 'HBM3', 'HBM4') else {'impl': 'IOReadBankInterleave'})
    tx = cls.data_payload_bytes or cls.internal_prefetch_size * organization['channel_width'] // 8
    raw = channels * organization['channel_width'] * timing['rate'] / 8000
    # LPDDR6 BL24 transfers 36 wire bytes, of which 32 are useful payload.
    payload_fraction = 32/36 if model == 'LPDDR6' else 1
    meta = dict(preset=preset, model=model, organization=org, timing=rate, channels=channels,
                channel_width_bits=organization['channel_width'], transaction_bytes=tx,
                raw_peak_gbps=raw, payload_peak_gbps=raw*payload_fraction,
                payload_fraction=payload_fraction, refresh=refresh_impl,
                address_order=address_order, controller=controller, controller_queue=128,
                fabric_issue_peak_bytes_per_cycle=1024)
    spec = cfg['memory_system']['controllers'][0]['dram']
    names = list(cls.levels)
    fields = names[1:names.index('Bank')+1] if refresh != 'all-bank' else (
        names[1:names.index('PseudoChannel')+1] if 'PseudoChannel' in names else
        names[1:names.index('Rank')+1] if 'Rank' in names else [])
    counts = dict(zip(names, spec['org']['count']))
    import math
    targets = math.prod(counts[k] for k in fields)
    pairs = [x for x in spec.get('bank_targets', []) if cls.commands[x[0]] == 'REFpb' and x[1] == 'pair']
    if refresh != 'all-bank' and pairs: targets //= 2
    meta['refresh_audit'] = dict(fields=fields, targets_per_controller=targets,
        interval_ticks=spec['timing'][cls.timing_params.index('nREFI')],
        command='REFab' if refresh == 'all-bank' else 'REFpb',
        pair_rules=[dict(field=names[x[2]], xor=x[3]) for x in pairs])
    return cfg, meta

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--preset', choices=PRESETS, default='hbm3')
    p.add_argument('--out', type=Path)
    p.add_argument('--list', action='store_true')
    p.add_argument('--org'); p.add_argument('--rate'); p.add_argument('--channels', type=int)
    p.add_argument('--refresh', choices=('auto','per-bank','all-bank'), default='auto')
    p.add_argument('--address-order', choices=('bank-column-sid','bank-sid-column'), default='bank-column-sid')
    a = p.parse_args()
    if a.list:
        print(json.dumps({k: configure(k)[1] for k in PRESETS}, indent=2)); return
    if not a.out: p.error('--out is required unless --list is used')
    cfg, meta = configure(a.preset, a.org, a.rate, a.channels, a.refresh, a.address_order)
    a.out.parent.mkdir(parents=True, exist_ok=True)
    a.out.write_text(json.dumps(cfg, indent=2)+'\n')
    a.out.with_suffix('.meta.json').write_text(json.dumps(meta, indent=2)+'\n')
    print(json.dumps(meta))

if __name__ == '__main__': main()
