"""Spread head-private RoPE chains over the same chiplets as their attention consumers."""
from collections import Counter, defaultdict
from hashlib import sha256
from pathlib import Path
import argparse
import json
import shutil
import tempfile

from .schema import graph_pb2
from .decentralize_mesh import inputs
ProgramGraph = graph_pb2.ProgramGraph


def place(source, dest):
    pb = "llama_parallel.pb"
    raw = (source/pb).read_bytes()
    manifest = json.loads((source/"manifest.json").read_bytes())
    contract = json.loads((source/"parallel-kernel-contract.json").read_bytes())
    original = sha256(raw).hexdigest()
    assert original == manifest["source_pb_sha256"] == contract["source_pb_sha256"]
    graph = ProgramGraph.FromString(raw)
    ops = {op.id: op for op in graph.operators}
    phase, = (p.group_id for p in graph.phases if p.name == "rope")
    rope = {i for i, op in ops.items() if op.group_id == phase}
    parents = {i: list(inputs(op)) for i, op in ops.items()}
    users = defaultdict(set)
    for i, deps in parents.items():
        for src in deps:
            users[src].add(i)
    ranks = {i: op.chiplet_placement.shard for i,op in ops.items()}
    center = contract["parallelism"]["center"]
    # Rebalance both previously central and already distributed graphs.
    cols = ops[min(rope)].chiplet_placement.grid_cols
    def distance(a,b):
        return abs(a//cols-b//cols)+abs(a%cols-b%cols)

    zones = {}
    for a in manifest["attention"]:
        zone = frozenset(a["physical_ranks"])
        assert zones.setdefault(a["kv_head"],zone) == zone
    head_at = {r:h for h,zone in zones.items() for r in zone}
    assert len(head_at) == sum(map(len,zones.values()))
    stores = {s["node_id"]:int(s["name"][1:]) for s in manifest["streams"] if s["category"]=="kv_write"}
    assert Counter(stores.values()) == {h:2 for h in zones}
    owners = defaultdict(set)
    contacts = defaultdict(Counter)
    for i in sorted(rope):
        boundary = users[i]-rope
        heads = {head_at[ranks[j]] for j in boundary}
        if i in stores:
            heads.add(stores[i])
        if not heads:
            continue
        h, = heads
        contacts[h].update(ranks[j] for j in boundary)
        todo = [i]
        while todo:
            n = todo.pop()
            if n in rope and h not in owners[n]:
                owners[n].add(h)
                todo.extend(parents[n])
    # Compiler-inserted terminal consumers inherit ownership from their input.
    # Their hardware placement remains pinned below.
    terminal = rope - owners.keys()
    for i in terminal:
        assert ops[i].WhichOneof("op_type") == "consumer_context" and not users[i]
        assert len(parents[i]) == 1 and owners[parents[i][0]]
        owners[i].update(owners[parents[i][0]])
    assert owners.keys() == rope

    private = {i for i in rope if len(owners[i])==1}
    shared = rope-private
    assert all(ops[i].WhichOneof("op_type") in ("linear_off_chip_load","broadcast") for i in shared)
    assert not private.intersection(r["node_id"] for r in contract["reductions"])
    pinned_reads = {s["node_id"] for s in manifest["streams"] if s["category"]!="kv_write"}
    # Preserve every existing reader and diagnostic stream endpoint.
    private -= pinned_reads | terminal

    # Preserve private unary chains and place each pair of K/V writers on one chiplet.
    parent = {i:i for i in private}
    def root(i):
        while parent[i] != i:
            i = parent[i]
        return i
    for i in sorted(private):
        deps = parents[i]
        if len(deps)==1 and deps[0] in private and users[deps[0]]=={i}:
            j=deps[0]
            assert owners[i]==owners[j]
            parent[root(i)] = root(j)
    chains=defaultdict(list)
    for i in sorted(private):
        chains[root(i)].append(i)
    fixed = dict(ranks)
    assigned = set(ops)-private
    for h,zone in zones.items():
        contact = min(zone, key=lambda site: (sum(w*distance(site,r) for r,w in contacts[h].items()), site))
        groups = [g for g in chains.values() if owners[g[0]]=={h}]
        limit = (sum(map(len,groups))+len(zone)-1)//len(zone)
        loads = Counter()
        for group in sorted(groups,key=lambda g:(not any(i in stores for i in g),-len(g),g[0])):
            near = [fixed[j] for i in group for j in [*parents[i],*users[i]] if j in assigned]
            def cost(site):
                return (max(0,loads[site]+len(group)-limit),sum(distance(site,v) for v in near),
                        loads[site],distance(site,contact),site)
            rank = contact if any(i in stores for i in group) else min(zone,key=cost)
            for i in group:
                assigned.add(i)
                fixed[i]=rank
            loads[rank]+=len(group)
    assert set(fixed) == assigned == set(ops)
    # Improve wire length with capacity-preserving moves and pairwise swaps.
    # Every proposal is scored using all incident edges, including boundary edges.
    chain_of = {i:k for k,g in chains.items() for i in g}
    neighbors = defaultdict(Counter)
    for i,deps in parents.items():
        for j in deps:
            if i in private and chain_of[i] != chain_of.get(j):
                neighbors[chain_of[i]][j] += 1
            if j in private and chain_of[j] != chain_of.get(i):
                neighbors[chain_of[j]][i] += 1
    movable = sorted(k for k,g in chains.items() if not any(i in stores for i in g))
    initial = dict(fixed)
    for h,zone in sorted(zones.items()):
        loads = Counter(fixed[i] for i in private if h in owners[i])
        limit = max(loads.values())
        keys = [k for k in movable if owners[k]=={h}]
        distances = {s:{t:distance(s,t) for t in set(ranks.values())|zone} for s in zone}
        sites = {k:fixed[k] for k in keys}
        def update(k,site):
            old = sites[k]
            sites[k] = site
            loads[old] -= len(chains[k])
            loads[site] += len(chains[k])
            for i in chains[k]:
                fixed[i] = site
        def costs(k):
            by_rank = Counter()
            for j,w in neighbors[k].items():
                by_rank[fixed[j]] += w
            return {s:sum(distances[s][t]*w for t,w in by_rank.items()) for s in zone}
        # All phases, operations and edge counts stay fixed. Accept only strictly
        # shorter routes; monotone integer cost guarantees termination.
        while True:
            changed_route=False
            for k in keys:
                old=sites[k]
                cost=costs(k)
                best=min((s for s in zone if s==old or loads[s]+len(chains[k])<=limit),
                         key=lambda s:(cost[s],s))
                if cost[best]<cost[old]:
                    update(k,best)
                    changed_route=True
            cache={k:costs(k) for k in keys}
            best_swap=None
            for pos,k in enumerate(keys):
                old=sites[k]
                for j in keys[pos+1:]:
                    new=sites[j]
                    diff=len(chains[k])-len(chains[j])
                    if old==new or loads[old]-diff>limit or loads[new]+diff>limit:
                        continue
                    w=sum(neighbors[k][i] for i in chains[j])
                    delta=cache[k][new]-cache[k][old]+cache[j][old]-cache[j][new]+2*w*distances[old][new]
                    if delta<0 and (best_swap is None or delta<best_swap[0]):
                        best_swap=(delta,k,j)
            if best_swap:
                _,k,j=best_swap
                a,b=sites[k],sites[j]
                update(k,b)
                update(j,a)
            elif not changed_route:
                break
    def route_pressure(mapping):
        # Conservative logical XY demand; physical packing can merge edges.
        # Do not turn an already feasible mapping into an overfull cut merely
        # to improve operator-count balance.
        usage = Counter()
        for i in rope:
            for j in parents[i]:
                a, b = mapping[j], mapping[i]
                x, y, bx, by = a % cols, a // cols, b % cols, b // cols
                while x != bx:
                    nx = x + (1 if bx > x else -1)
                    usage[(y * cols + x, y * cols + nx)] += 1
                    x = nx
                while y != by:
                    ny = y + (1 if by > y else -1)
                    usage[(y * cols + x, ny * cols + x)] += 1
                    y = ny
        return max(usage.values(), default=0)
    original_pressure, proposed_pressure = route_pressure(ranks), route_pressure(fixed)
    retained_original = original_pressure <= 20 < proposed_pressure
    if retained_original:
        fixed = dict(ranks)
    changed = {i for i in rope if ranks[i]!=fixed[i]}
    for i in changed:
        ops[i].chiplet_placement.shard = fixed[i]
        attrs=contract["nodes"].get(str(i))
        if attrs:
            assert attrs["rank"]==ranks[i]
            attrs["rank"]=fixed[i]
    for s in manifest["streams"]:
        if s["node_id"] in changed and "rank" in s:
            assert s["category"]=="kv_write"
            s["rank"]=fixed[s["node_id"]]
    edges=[(src,i) for i,ds in parents.items() for src in ds if i in rope or src in rope]
    def stats(placement):
        return {"groups_by_rank":dict(sorted(Counter(placement[i] for i in rope).items())),
                "edge_hops":sum(distance(placement[a],placement[b]) for a,b in edges)}
    encoded=graph.SerializeToString(deterministic=True)
    for i in changed:
        ops[i].chiplet_placement.shard=ranks[i]
    assert graph==ProgramGraph.FromString(raw)
    new=sha256(encoded).hexdigest()
    proof=dict(original=original,revised=new,center=center,phase=phase,private=len(private),
               shared=sorted(shared),moved=len(changed),unary_chains=len(chains),
               before=stats(ranks),initial=stats(initial),after=stats(fixed),kv_writer_ranks={i:fixed[i] for i in stores},
               logical_xy_peak_before=original_pressure, logical_xy_peak_proposed=proposed_pressure,
               retained_original_for_link_budget=retained_original)
    assert proof["after"]["edge_hops"] <= proof["initial"]["edge_hops"]
    contract["source_pb_sha256"]=manifest["source_pb_sha256"]=new
    proof=json.loads(json.dumps(proof))
    if not dest.exists():
        with tempfile.TemporaryDirectory(dir=dest.parent) as tmp:
            step=Path(tmp)/"step"
            shutil.copytree(source,step)
            (step/pb).write_bytes(encoded)
            for name,value in [("manifest.json",manifest),("parallel-kernel-contract.json",contract),
                               ("head-rope-placement.json",proof)]:
                (step/name).write_text(json.dumps(value,indent=2)+"\n")
            step.rename(dest)
    assert (dest/pb).read_bytes()==encoded
    assert json.loads((dest/"head-rope-placement.json").read_bytes())==proof
    assert json.loads((dest/"parallel-kernel-contract.json").read_bytes())==contract
    assert json.loads((dest/"manifest.json").read_bytes())==manifest
    return proof


