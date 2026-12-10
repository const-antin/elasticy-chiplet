"""Export the pinned upstream HBM3 model; no Python bindings required."""
import argparse
import json
import ramulator as r

p = argparse.ArgumentParser()
p.add_argument('--out', required=True)
p.add_argument('--rate', default='HBM3_6400Mbps')
p.add_argument('--refresh', choices=('per-bank', 'all-bank'), default='per-bank')
p.add_argument('--address-order', choices=('bank-column-sid', 'bank-sid-column'),
               default='bank-column-sid')
a = p.parse_args()
refresh = (r.refresh_manager.HBM34PerBankRefresh() if a.refresh == 'per-bank'
           else r.refresh_manager.AllBank())
ctrl = r.controller.HBM34(
    dram=r.dram.HBM3(org_preset='HBM3_16Gb_8hi', timing_preset=a.rate),
    scheduler=r.scheduler.FRFCFS(), refresh_manager=refresh,
    row_policy=r.row_policy.Open(), addr_mapper=r.addr_mapper.RoBaRaCoCh(),
    read_buffer_size=128)
mem = r.memory_system.GenericDRAM(
    clock_ratio=1, controllers=[ctrl for _ in range(16)],
    channel_mapper=r.channel_mapper.CacheLineInterleave())
cfg = {'frontend': r.frontend.External(clock_ratio=1).to_config(),
       'memory_system': mem.to_config()}
for c in cfg['memory_system']['controllers']:
    c['addr_mapper'] = {'impl': 'IOReadPCInterleave',
                       'column_before_sid': a.address_order == 'bank-column-sid'}
with open(a.out, 'w') as f:
    json.dump(cfg, f, indent=2)
