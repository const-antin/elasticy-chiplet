#!/usr/bin/env python3
"""Render an audited sweep summary as a self-contained interactive matrix."""
import argparse
from datetime import datetime, timezone
import json
from pathlib import Path

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--summary',type=Path,required=True)
    p.add_argument('--output',type=Path,required=True)
    a=p.parse_args()
    data=json.loads(a.summary.read_text())
    assert len(data['points'])==13
    assert sum(x['status']=='passed' for x in data['points'])==data['passed']
    data['snapshot_utc']=datetime.now(timezone.utc).strftime('%Y-%m-%d %H:%M UTC')
    # Omit host paths; the underlying summary retains detailed provenance.
    for point in data['points']:
        point.pop('run',None);point.pop('source',None)
    text=(Path(__file__).parent/'templates/neighbor_sweep.html').read_text()
    assert text.count('__SWEEP_JSON__')==1
    text=text.replace('__SWEEP_JSON__',json.dumps(data,separators=(',',':')).replace('<','\\u003c'))
    a.output.parent.mkdir(parents=True,exist_ok=True);a.output.write_text(text)
    print(a.output)

if __name__=='__main__':main()
