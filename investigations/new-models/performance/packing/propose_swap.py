"""Read-only same-tile-class, single-phase swap search using exact trace volumes.
No placement/config files are modified. Reserved multi-phase groups are fixed.
"""
import argparse,collections,contextlib,io,json,pathlib,runpy,sys
p=argparse.ArgumentParser();p.add_argument('placement',type=pathlib.Path);p.add_argument('trace',type=pathlib.Path);p.add_argument('--phase',required=True);a=p.parse_args()
sys.argv=['audit_routes.py',str(a.placement),str(a.trace)]
with contextlib.redirect_stdout(io.StringIO()):
 g=runpy.run_path(str(pathlib.Path(__file__).with_name('audit_routes.py')))
phases=g['phases'];pos=g['pos'];first=g['first'];vol=g['vol'];barriers=g['barriers']
i=next(i for i,n in enumerate(phases) if a.phase in n)
placements=[json.loads((a.placement/n).read_text()) for n in phases]
occ=collections.Counter(x.get('global_id',x['id']) for q in placements for x in q['final']['groups'])
q=placements[i];types={(t['col'],t['row']):t['type'] for t in q['tiles']}
movable=[x.get('global_id',x['id']) for x in q['final']['groups'] if occ[x.get('global_id',x['id'])]==1]
edges=[]
for e in json.loads((a.placement/'graph/bluesim_channel_map.json').read_text())['edges']:
 s,d=e['src_gid'],e['dst_gid']
 if max(first[s],first[d])!=i:continue
 n=vol.get(e['channel_id'],barriers.get(s,barriers.get(d)));assert n is not None
 edges.append((s,d,n))
def cost(ps):
 links=collections.Counter();count=collections.Counter()
 for s,d,n in edges:
  x,y=ps[s];gx,gy=ps[d]
  while (x,y)!=(gx,gy):
   xx=x+(1 if gx>x else -1) if x!=gx else x;yy=y if x!=gx else y+(1 if gy>y else -1)
   links[x,y,xx,yy]+=n;count[x,y,xx,yy]+=1;x,y=xx,yy
 return (max(links.values()),sum(links.values()),max(count.values()))
before=cost(pos);best=[]
for ix,s in enumerate(movable):
 for d in movable[ix+1:]:
  if types[pos[s]]!=types[pos[d]]:continue
  ps=dict(pos);ps[s],ps[d]=ps[d],ps[s];after=cost(ps)
  if after[:2]<before[:2]:best.append({'groups':[s,d],'coordinates':[pos[s],pos[d]],'tile_type':types[pos[s]],'cost_after':after})
best.sort(key=lambda x:x['cost_after'])
print(json.dumps({'phase':phases[i],'cost_before':before,'cost_fields':['max_link_tiles','tile_hops','max_logical_channels'],'best_swaps':best[:10]},indent=2))
