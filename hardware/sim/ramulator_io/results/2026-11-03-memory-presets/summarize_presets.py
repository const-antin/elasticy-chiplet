#!/usr/bin/env python3
"""Generate the complete attainment/bandwidth/cycle tables from saved measurements."""
import argparse, json
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('results',type=Path);p.add_argument('--out',type=Path,required=True);a=p.parse_args()
r=json.loads(a.results.read_text());rows=r['measurements'];configs=r['configurations'];readers=(1,2,4,8,16)
lines=['Memory technology attainment — real Bluesim / Ramulator',
       '256 MiB per case; 16 physical readers; 1 GHz fabric; 256 initialization cycles excluded.',
       'Percentages use nominal useful-payload memory peak. Refresh stays enabled.',
       '']
for title,key,format_ in [('ATTAINMENT (%)','attainment',lambda v:f'{100*v:.3f}'),
                          ('ACHIEVED BANDWIDTH (GB/s)','gbps',lambda v:f'{v:.3f}'),
                          ('CYCLES','cycles',str)]:
 lines += [title,'Model      Peak GB/s        1 reader     2 readers     4 readers     8 readers    16 readers']
 for name,cfg in configs.items():
  selected={x['readers']:x for x in rows if x['preset']==name}
  values=[format_(selected[n][key]) if n in selected else 'TBD' for n in readers]
  lines.append(f"{name:<10} {cfg['payload_peak_gbps']:>10.3f} "+''.join(f'{v:>14}' for v in values))
 lines.append('')
lines += ['INTERFACES',*[f"{n}: {c['channels']} x {c['channel_width_bits']} bits; {c['organization']}; {c['timing']}; refresh={c['refresh']}" for n,c in configs.items()],
          '', 'NOTES',
          'HBM4 is limited by the unchanged frontend maximum of 1024 GB/s at 1 GHz.',
          'HBM2 slightly exceeds nominal peak because upstream uses an integer 833 ps clock.',
          'LPDDR6 has 32 payload bytes per 36 wire bytes: payload peak 14.2227 GB/s, raw peak 16.0005 GB/s.',
          'No aligned benchmark burst padding or duplicate native reads: native payload bytes equal useful bytes.',
          'Per 256 MiB: 8,388,608 native 32-byte transactions, or 4,194,304 native 64-byte transactions.',
          'LPDDR6 additionally transfers 33,554,432 wire-metadata bytes per 256 MiB payload.',
          'These are sequential-read IO microbenchmarks, not full-layer performance or silicon measurements.',
          '']
a.out.write_text('\n'.join(lines));print('\n'.join(lines[:17]))
