from pathlib import Path
import re,json
text=Path('/tmp/dflash-no-phantom/PackedConfigs.bsv').read_text();configs={}
for m in re.finditer(r'(\w+)_Config config_(\d+) = .*?\n };',text,re.S):
 t=m[0];loc=tuple(map(int,re.search(r'placement: tagged Valid Location\{ x: fromInteger\((\d+)\), y: fromInteger\((\d+)\)',t).groups()));sid=int(re.search(r'    id: StreamID\{ id:(\d+)',t)[1]);line=next(l for l in t.splitlines() if l.strip().startswith('targets:'));targets=[]
 for x in re.finditer(r'Cons\(tagged (Invalid|Valid TargetLoc\{.*?location: Location\{ x: fromInteger\((\d+)\), y: fromInteger\((\d+)\) \} \})',line):
  if x[1]=='Invalid':targets.append(None)
  else:targets.append({'loc':list(map(int,x.groups()[1:])),'sid':int(re.search(r'id:(\d+)',x[1])[1]),'port':int(re.search(r'pid: (\d+)',x[1])[1])})
 configs[(*loc,sid)]={'config':int(m[2]),'type':m[1],'targets':targets}
groups={};sched={}
for p in Path('/tmp/dflash-no-phantom/run').glob('chip_*.log'):
 for l in p.read_text().splitlines():
  if not l.startswith(('GROUP_STATE','SCHED_STATE')):continue
  loc=tuple(map(int,re.search(r'loc=\((\d+),(\d+)\)',l).groups()))
  if l.startswith('GROUP_STATE'):groups[loc]=l
  else:sched[loc]=l
edges={};details={}
for loc,g in groups.items():
 if loc not in sched:continue
 sid=int(re.search(r'mappedSID=(\d+)',sched[loc])[1]);c=configs.get((*loc,sid))
 if not c:continue
 stage=4 if 'IO_' in c['type'] else 5;mask=int(re.search(r'pipelineMaskPort0=0x([\da-f]+)',g)[1],16);full=(mask>>(4*stage))&15;edges[loc]=[]
 for port,t in enumerate(c['targets']):
  if not(t and (full>>port)&1):continue
  dst=tuple(t['loc']);active=int(re.search(r'mappedSID=(\d+)',sched[dst])[1]) if dst in sched else None;edges[loc].append(dst);details[(loc,dst)]={'source':loc,'sid':sid,'config':c['config'],'output':port,'target':t,'target_active_sid':active}
start=(7,5);seen=set()
def walk(loc,depth=0):
 if depth>20:return
 for dst in edges.get(loc,[]):
  print('  '*depth,json.dumps(details[(loc,dst)]))
  if dst not in seen:seen.add(dst);walk(dst,depth+1)
walk(start)
