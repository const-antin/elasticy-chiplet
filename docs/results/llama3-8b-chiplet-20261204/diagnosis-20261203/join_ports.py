from pathlib import Path
import json,re,gzip,collections,sys
D=Path(__file__).resolve().parent;B=Path('/tmp/llama-r7-scaling-20261129/whole-tile-placed-20261202')
n=int(sys.argv[1]);r=B/str(n);ports=json.load(gzip.open(D/f'ports-{n}.json.gz','rt'))['ports'];s=(r/'phased-program/PackedConfigs.bsv').read_text();details={d['group']:d for d in json.loads((r/'placement/packing-final-details.json').read_text())};phases=json.loads((r/'placement/step/manifest.json').read_text())['phases']
blocks=re.findall(r'Reconfigurable\w+_Config config_(\d+) = (.*?\n };)',s,re.S);groups={};keys={}
for gid,b in blocks:
 gid=int(gid);m=re.search(r'\n    id: StreamID\{ id:(\d+), compute_type: (\w+) \}',b);pos=re.search(r'placement: tagged Valid Location\{ x: fromInteger\((\d+)\), y: fromInteger\((\d+)\)',b)
 if not m or not pos:continue
 sid,typ=m.groups();x,y=pos.groups();d=details.get(gid,{});context=d.get('context');gs={'id':gid,'key':f'{x},{y},{sid},{typ}','context':context,'phase':phases.get(str(context),str(context)),'template':d.get('template'),'nodes':d.get('nodes',[]),'ports':{},'targets':[]}
 for port in range(4):
  k=gs['key']+','+str(port)
  if k in ports:
   data,ends=ports[k];gs['ports'][str(port)]={'count':len(data),'first':min(data) if data else None,'last':max(data) if data else None,'ends':ends,'ii':(max(data)-min(data))/(len(data)-1) if len(data)>1 else None,'max_gap':max((b-a for a,b in zip(data,data[1:])),default=0)}
 for sid2,typ2,p,x2,y2 in re.findall(r'gpid: GlobalPortID\{ sid: StreamID\{ id:(\d+), compute_type:(\w+) \}, pid: (\d+) \}, location: Location\{ x: fromInteger\((\d+)\), y: fromInteger\((\d+)\)',b):gs['targets'].append(f'{x2},{y2},{sid2},{typ2},{p}')
 groups[str(gid)]=gs;keys[gs['key']]=gid
(D/f'groups-{n}.json').write_text(json.dumps(groups))
for phase in phases.values():
 items=[g for g in groups.values() if g['phase']==phase and g['ports']];allp=[p for g in items for p in g['ports'].values() if p['count']]
 if not allp:continue
 print(phase,'first',min(p['first'] for p in allp),'last',max(p['last'] for p in allp),'latest',[(g['id'],g['template'],max([p['last'] or 0 for p in g['ports'].values()])) for g in sorted(items,key=lambda g:max([p['last'] or 0 for p in g['ports'].values()]),reverse=True)[:4]])
