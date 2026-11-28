"""Render a verified prefix; explicitly never an end-to-end result."""
import argparse,collections,gzip,hashlib,json
from pathlib import Path
from plot_phase_gaps import plot
p=argparse.ArgumentParser();p.add_argument('prefix',type=Path);p.add_argument('--contract',type=Path,required=True);a=p.parse_args()
s=json.loads((a.prefix/'summary.json').read_text());assert s['partial_window_only'] and s['not_a_completion_result']
c=json.loads(a.contract.read_text());ph=json.loads((a.prefix/'phase-counts.json').read_text());assert hashlib.sha256(a.contract.read_bytes()).hexdigest()==ph['contract_sha256']
with gzip.open(a.prefix/'gaps.json.gz','rt') as f:g=json.load(f)
ids={x['name']:str(x['id']) for x in c['phases']};bins=collections.defaultdict(dict)
for r in ph['bins']:bins[r['chiplet'],r['bin']*128][ids[r['phase']]]=r['reads']
rows=[dict(chiplet=r['chiplet'],first_execution_cycle=r['first_execution_cycle'],cycles=r['cycles'],reads_by_phase=bins[r['chiplet'],r['first_execution_cycle']]) for r in g['chiplet_windows']]
assert sum(sum(r['reads_by_phase'].values()) for r in rows)==s['read_tiles']
# Adapter for the shared renderer only; these endpoints are window boundaries.
view=dict(start_cycle=s['start_cycle'],final_output_end_cycle=s['start_cycle']+s['cycles'],start_to_final_output_end_cycles=s['cycles'],aggregate_read_mbu_percent=s['window_read_mbu_percent'],phase_bins=rows)
plot(c,view,g,a.prefix/'phase-and-gaps-prefix',title=f"Llama16 · neuer Bluespec-PMU-Pfad · Originalphasen und bewiesene Read-Lücken\nNur die ersten {s['cycles']:,} Zyklen ab Start · MBU {s['window_read_mbu_percent']:.3f}% · kein End-to-End-Ergebnis")
files=['summary.json','phase-counts.json','gaps.json.gz','phase-and-gaps-prefix.png','phase-and-gaps-prefix.pdf']
(a.prefix/'plot-provenance.json').write_text(json.dumps(dict(partial_window_only=True,full_layer_proven=False,sha256={n:hashlib.sha256((a.prefix/n).read_bytes()).hexdigest() for n in files},script_sha256=hashlib.sha256(Path(__file__).read_bytes()).hexdigest()),indent=2)+'\n')
print(a.prefix/'phase-and-gaps-prefix.png')
