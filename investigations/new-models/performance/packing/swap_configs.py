"""Swap two same-type, single-phase packed groups without changing operator configs.
Swap complete physical identities (location, SID, local configuration order) and
rewrite all target identities globally, preserving every destination port.
"""
import argparse,collections,hashlib,json,pathlib,re
p=argparse.ArgumentParser(description=__doc__);p.add_argument('placement',type=pathlib.Path);p.add_argument('first',type=int);p.add_argument('second',type=int);p.add_argument('--output',required=True,type=pathlib.Path);p.add_argument('--config',type=pathlib.Path,help='previous isolated configuration when applying a swap sequence');a=p.parse_args()
s=(a.config or a.placement/'graph/PackedConfigs.bsv').read_text()
pat=re.compile(r'(Reconfigurable\w+_Config config_(\d+) = Reconfigurable\w+_Config \{.*?\n \};)',re.S)
blocks={int(m[1]):m[0] for m in pat.findall(s)}
# top-level id has leading newline; nested TargetLoc IDs must not match it.
idpat=re.compile(r'(\n    id: StreamID\{ id:)(\d+)(, compute_type: )(\w+)( \})')
locpat=re.compile(r'(placement: tagged Valid Location\{ x: fromInteger\()(\d+)(\), y: fromInteger\()(\d+)(\) \})')
orderpat=re.compile(r'(order_index: )(\d+)')
def identity(b):
 i=idpat.search(b);l=locpat.search(b);o=orderpat.search(b)
 return (i[4],int(i[2]),int(l[2]),int(l[4])),int(o[2])
ident={g:identity(b) for g,b in blocks.items()}
assert len(set(x[0] for x in ident.values()))==len(ident),'ambiguous physical identity'
x,y=a.first,a.second;ix,ox=ident[x];iy,oy=ident[y];assert ix[0]==iy[0]
assert blocks[x].split('_Config')[0]==blocks[y].split('_Config')[0]
phases=json.loads((a.placement/'placement_phases.json').read_text());life=collections.defaultdict(list)
for n in phases:
 q=json.loads((a.placement/n).read_text())
 for g in q['final']['groups']:life[g.get('global_id',g['id'])].append(n)
assert len(life[x])==len(life[y])==1 and life[x]==life[y], 'carry or different phases'
replacements={ix:iy,iy:ix};targetpat=re.compile(r'(TargetLoc\{ gpid: GlobalPortID\{ sid: StreamID\{ id:)(\d+)(, compute_type:)(\w+)( \}, pid: \d+ \}, location: Location\{ x: fromInteger\()(\d+)(\), y: fromInteger\()(\d+)(\) \} \})')
rewrites=[]
def target(m):
 old=(m[4],int(m[2]),int(m[6]),int(m[8]))
 if old not in replacements:return m[0]
 ct,sid,x,y=replacements[old];rewrites.append({'old':old,'new':[ct,sid,x,y]})
 return f'{m[1]}{sid}{m[3]}{ct}{m[5]}{x}{m[7]}{y}{m[9]}'
updated={}
for gid,b in blocks.items():
 b=targetpat.sub(target,b)
 if gid in [x,y]:
  (ct,sid,xx,yy),order=ident[y if gid==x else x]
  b=idpat.sub(lambda m:f'{m[1]}{sid}{m[3]}{ct}{m[5]}',b)
  b=locpat.sub(lambda m:f'{m[1]}{xx}{m[3]}{yy}{m[5]}',b)
  b=orderpat.sub(lambda m:f'{m[1]}{order}',b)
 updated[gid]=b
out=pat.sub(lambda m:updated[int(m[2])],s)
# No unknown target identities; topology and port IDs remain a bijective relabel.
addresses={identity(b)[0] for b in updated.values()}
for m in targetpat.finditer(out):assert (m[4],int(m[2]),int(m[6]),int(m[8])) in addresses
assert len(addresses)==len(blocks)
a.output.parent.mkdir(parents=True,exist_ok=True);a.output.write_text(out)
manifest={'groups':[x,y],'phase':life[x][0],'original_identities':[ident[x],ident[y]],'target_rewrites':len(rewrites),'source_sha256':hashlib.sha256(s.encode()).hexdigest(),'output_sha256':hashlib.sha256(out.encode()).hexdigest(),'output':str(a.output.resolve())}
a.output.with_suffix('.swap.json').write_text(json.dumps(manifest,indent=2)+'\n');print(json.dumps(manifest,indent=2))
