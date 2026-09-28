"""Count mandatory MMU slots per context in a compiler-emitted lowered DOT.
Each matched Map executes one MatmulT and the substrate has one Matmul per MMU.
This does not include carried MMU reservations or other resource constraints.
"""
import argparse
from collections import Counter
import hashlib
import json
from pathlib import Path
import re

p=argparse.ArgumentParser(description=__doc__)
p.add_argument('dot',type=Path)
p.add_argument('--output',type=Path)
a=p.parse_args()
data=a.dot.read_bytes()
rows=[]
for index,label in re.findall(r'(\d+) \[label="(.*?)"\];',data.decode(),re.S):
    label=label.replace('\n','')
    if 'MatmulT' not in label: continue
    assert label.startswith('Map {') and label.count('MatmulT') == 1, label
    context=re.search(r'context: Some\((\d+)\)',label)
    assert context, label
    node=re.search(r'\}, id: (\d+), meta:',label)
    assert node, label
    rows.append(dict(index=int(index),context=int(context[1]),node_id=int(node[1]),
                     shape=label.split(' shape=')[-1]))
assert rows, 'no MatmulT nodes found; verify DOT format before interpreting this as zero demand'
counts=Counter(row['context'] for row in rows)
result=dict(source=str(a.dot),sha256=hashlib.sha256(data).hexdigest(),assumptions=__doc__,
            context_demand=dict(sorted(counts.items())),operators=rows)
text=json.dumps(result,indent=2)+'\n'
if a.output:a.output.write_text(text)
else:print(text,end='')
