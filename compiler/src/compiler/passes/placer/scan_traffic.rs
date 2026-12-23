//! Per-channel demand from measured traffic or static trip counts.
use super::*;
use crate::compiler::graph::nodes as N;
#[derive(Deserialize)]
pub struct Sample { pub producer_id: usize, pub tiles: u64, pub flits: u64 }
#[derive(Deserialize)]
pub struct ScanTraffic { pub graph_sha256: String, pub channels: HashMap<String,Sample> }
pub fn load() -> Option<ScanTraffic> {
    let path=std::env::var_os("HWSIM_SCAN_TRAFFIC")?;
    Some(serde_json::from_slice(&std::fs::read(path).expect("scan traffic file")).expect("scan traffic JSON"))
}
/// Use contexts containing a lowered Scan or Reduce feedback loop. An explicit
/// selection can restrict propagation to the contexts covered by a partial trace.
pub fn resolve_contexts(
    nodes: &[Box<dyn Node>],
    raw: Option<&str>,
) -> Result<HashSet<usize>, String> {
    let Some(raw) = raw else {
        return Ok(nodes.iter()
            .filter(|n| n.as_any().is::<N::Select>())
            .filter_map(|n| n.get_meta().context)
            .collect());
    };
    raw.split(',')
        .map(|v| v.trim().parse::<usize>()
            .map_err(|_| format!("invalid HWSIM_SCAN_CONTEXTS entry {v:?}")))
        .collect()
}

pub fn contexts(nodes: &[Box<dyn Node>]) -> HashSet<usize> {
    resolve_contexts(nodes, std::env::var("HWSIM_SCAN_CONTEXTS").ok().as_deref())
        .expect("HWSIM_SCAN_CONTEXTS must be comma-separated context IDs")
}

/// Relative demand for a statically interleaved reduction. A local Select
/// consumes one update per step but emits only one final per invocation.
/// Follow only edges whose physical token counts are known to agree.
pub(crate) fn static_reduce_loads(nodes: &[Box<dyn Node>]) -> HashMap<ChannelID, u64> {
    let mut loads = HashMap::new();
    if std::env::var_os("HWSIM_SCAN_TRAFFIC").is_some()
        || std::env::var_os("HWSIM_PLACER_TRACE_VOLUMES").is_some()
        || std::env::var("HWSIM_REDUCE_TRAFFIC").as_deref() == Ok("0")
    {
        return loads;
    }
    for node in nodes {
        let Some(s) = node.as_any().downcast_ref::<N::Select>() else { continue };
        let Some((count, trips)) = s.static_scan else { continue };
        if !s.emit_final || s.num_contexts <= 1 || trips <= 1 { continue; }
        let updates = u64::from(count) * u64::from(trips);
        loads.insert(s.output, updates);
        loads.insert(s.feedback_input, updates);
        if let Some(ch) = s.index_output {
            loads.insert(ch, u64::from(count));
        }
    }
    if loads.is_empty() { return loads; }
    let mut neighbors = HashMap::<ChannelID, Vec<ChannelID>>::new();
    for node in nodes {
        let op = node.as_any();
        let channels = if let Some(b) = op.downcast_ref::<N::Bufferize>() {
            if !b.passthrough { continue; }
            b.data_inputs.iter().chain(&b.data_outputs).copied().collect::<Vec<_>>()
        } else if op.is::<N::Map>() || op.is::<N::Broadcast>() || op.is::<N::Flatten>()
            || op.is::<N::Promote>() || op.is::<N::PromoteOuter>()
            || op.downcast_ref::<N::RepeatStatic>().is_some_and(|r| r.count == 1)
        {
            node.get_inputs().into_iter().chain(node.get_outputs()).collect()
        } else {
            continue;
        };
        for pair in channels.windows(2) {
            neighbors.entry(pair[0]).or_default().push(pair[1]);
            neighbors.entry(pair[1]).or_default().push(pair[0]);
        }
    }
    let mut queue: std::collections::VecDeque<_> = loads.keys().copied().collect();
    while let Some(edge) = queue.pop_front() {
        let volume = loads[&edge];
        for &next in neighbors.get(&edge).into_iter().flatten() {
            if let std::collections::hash_map::Entry::Vacant(slot) = loads.entry(next) {
                slot.insert(volume);
                queue.push_back(next);
            }
        }
    }
    loads
}

pub fn volumes(nodes:&[Box<dyn Node>], flits:bool) -> Option<HashMap<ChannelID,u64>> {
    let trace=load()?;let mut values=HashMap::new();let selected_contexts=contexts(nodes);
    for node in nodes { for ch in node.get_outputs() {
        if let Some(s)=trace.channels.get(&format!("{ch:?}")) {
            if node.get_id()==s.producer_id { values.insert(ch,if flits{s.flits.saturating_sub(1)}else{s.tiles}); }
        }
    } }
    // Only tile-preserving operators, explicit repeats, and data-only PMUs.
    // Do not infer reductions, arbitrary replay, masks, or retile volumes.
    for _ in 0..nodes.len() {
        let mut changed=false;
        for node in nodes {
            if !node.get_meta().context.is_some_and(|c| selected_contexts.contains(&c)) {continue;}
            let any=node.as_any();let mut channels=Vec::new();
            if let Some(s)=any.downcast_ref::<N::Select>() { channels.push(s.feedback_input);channels.push(s.output); }
            else if let Some(b)=any.downcast_ref::<N::Bufferize>() {
                // Phase handoff buffers consume their own identity references once.
                // Their generated channel IDs are not stable across placements;
                // propagate measured data volume, never reference volume.
                let identity_handoff = b.rank == 15 && b.self_loop_repeat == 0
                    && b.data_inputs.len() == 1 && b.data_outputs.len() == 1
                    && b.token_outputs.len() == 1 && b.token_requests == b.token_outputs
                    && b.permute.is_empty() && !b.transpose && b.accum_rank.is_none()
                    && b.retile.is_none() && b.parallel_reorder.is_none();
                if b.passthrough || identity_handoff {channels.extend(b.data_inputs.iter().copied());channels.extend(b.data_outputs.iter().copied());}
            } else if let Some(r)=any.downcast_ref::<N::RepeatStatic>() {
                if let Some(&v)=values.get(&r.input) {if !values.contains_key(&r.output) {
                    values.insert(r.output,v*r.count as u64);changed=true;
                }}
                continue;
            } else if any.is::<N::Flatten>() || any.is::<N::Promote>() || any.is::<N::PromoteOuter>() || any.is::<N::Broadcast>() || any.is::<N::Map>() {
                channels.extend(node.get_inputs());channels.extend(node.get_outputs());
            }
            // Counts exclude the terminal End while propagating. Placement adds
            // it back per external stream; scalar/reference traffic is included.
            let known:HashSet<_>=channels.iter().filter_map(|c|values.get(c).copied()).collect();
            if known.len()==1 {let v=*known.iter().next().unwrap();for c in channels {if !values.contains_key(&c) {values.insert(c,v);changed=true;}}}
        }
        if !changed {break;}
    }
    Some(values)
}
/// Ordered directed edges: opposite directions have independent service capacity.
pub fn route(a:(usize,usize),b:(usize,usize))->Vec<((usize,usize),(usize,usize))> {
    let (mut r,mut c)=a;let mut edges=Vec::new();
    // Hardware uses X (column), then Y (row).
    while c!=b.1 {let n=if c<b.1{c+1}else{c-1};edges.push(((r,c),(r,n)));c=n;}
    while r!=b.0 {let n=if r<b.0{r+1}else{r-1};edges.push(((r,c),(n,c)));r=n;}
    edges
}
fn physical_route(p:&PlacementProblem,a:(usize,usize),b:(usize,usize))->Vec<((usize,usize),(usize,usize))> {
    let Some(t)=p.fabric.chiplets.as_ref() else {return route(a,b)};
    let origin=|v:(usize,usize)|(v.0/t.local_height*t.local_height,v.1/t.local_width*t.local_width);
    let upper=|v:(usize,usize)|p.fabric.tile_type_at(v.0,v.1)==TileType::Collective;
    if a==b {return Vec::new();}
    let mut edges=Vec::new();let mut aa=a;let mut bb=b;
    if upper(a) {aa=origin(a);edges.push((a,aa));}
    if upper(b) {bb=origin(b);}
    edges.extend(route(aa,bb));
    if upper(b) {edges.push((bb,b));}
    edges
}
fn for_each_route(a: (usize, usize), b: (usize, usize), mut f: impl FnMut(((usize, usize), (usize, usize)))) {
    let (mut r, mut c) = a;
    // Hardware uses X (column), then Y (row).
    while c != b.1 {
        let n = if c < b.1 { c + 1 } else { c - 1 };
        f(((r, c), (r, n)));
        c = n;
    }
    while r != b.0 {
        let n = if r < b.0 { r + 1 } else { r - 1 };
        f(((r, c), (n, c)));
        r = n;
    }
}

fn for_each_physical_link(
    p: &PlacementProblem,
    a: (usize, usize),
    b: (usize, usize),
    mut f: impl FnMut(((usize, usize), (usize, usize))),
) {
    let Some(t) = p.fabric.chiplets.as_ref() else {
        for_each_route(a, b, f);
        return;
    };
    if a == b {
        return;
    }
    let origin = |v: (usize, usize)| (v.0 / t.local_height * t.local_height, v.1 / t.local_width * t.local_width);
    let upper = |v: (usize, usize)| p.fabric.tile_type_at(v.0, v.1) == TileType::Collective;
    let mut aa = a;
    let mut bb = b;
    if upper(a) {
        aa = origin(a);
        f((a, aa));
    }
    if upper(b) {
        bb = origin(b);
    }
    for_each_route(aa, bb, &mut f);
    if upper(b) {
        f((bb, b));
    }
}

/// Incremental dense-array evaluator for `congestion_score`, producing bit-identical
/// `(peak, worst_scan, energy)` while avoiding per-proposal `HashMap`/`Vec` allocations.
pub(super) struct ScanTrafficCache {
    r0: usize,
    c0: usize,
    h: usize,
    w: usize,
    local_chip: Option<(usize, usize)>,
    loads: Vec<u64>,
    crit_count: Vec<u32>,
    extra_links: HashMap<((usize, usize), (usize, usize)), usize>,
    energy: u128,
    rec_edges: Vec<(usize, usize)>,
    incident_conns: HashMap<usize, Vec<usize>>,
    incident_rec_edges: HashMap<usize, Vec<usize>>,
    affected_conns: Vec<usize>,
    affected_recs: Vec<usize>,
}

impl ScanTrafficCache {
    pub(super) fn new(p: &PlacementProblem, s: &PlacementState, recurrences: &[ScanRecurrence]) -> Self {
        let (r0, c0, h, w, local_chip) = if let Some(t) = p.fabric.chiplets.as_ref() {
            if let Some(first) = p.groups.first() {
                let chip = p.fabric.chiplet_at(s.pos[&first.id]);
                (
                    chip.0 * t.local_height,
                    chip.1 * t.local_width,
                    t.local_height,
                    t.local_width,
                    Some(chip),
                )
            } else {
                (0, 0, p.fabric.rows(), p.fabric.cols(), None)
            }
        } else {
            (0, 0, p.fabric.rows(), p.fabric.cols(), None)
        };
        let dense_len = h * w * 4;
        let mut rec_edges: Vec<(usize, usize)> = recurrences
            .iter()
            .flat_map(|r| r.edges.iter().copied())
            .collect();
        rec_edges.sort_unstable();
        rec_edges.dedup();
        let mut incident_conns: HashMap<usize, Vec<usize>> = HashMap::new();
        for (i, e) in p.connections.iter().enumerate() {
            incident_conns.entry(e.src).or_default().push(i);
            if e.dst != e.src {
                incident_conns.entry(e.dst).or_default().push(i);
            }
        }
        let mut incident_rec_edges: HashMap<usize, Vec<usize>> = HashMap::new();
        for (i, &(a, b)) in rec_edges.iter().enumerate() {
            incident_rec_edges.entry(a).or_default().push(i);
            if b != a {
                incident_rec_edges.entry(b).or_default().push(i);
            }
        }
        let mut cache = Self {
            r0,
            c0,
            h,
            w,
            local_chip,
            loads: vec![0; dense_len],
            crit_count: vec![0; dense_len],
            extra_links: HashMap::new(),
            energy: 0,
            rec_edges,
            incident_conns,
            incident_rec_edges,
            affected_conns: Vec::new(),
            affected_recs: Vec::new(),
        };
        for i in 0..p.connections.len() {
            cache.update_conn(p, s, i, true);
        }
        for i in 0..cache.rec_edges.len() {
            cache.update_rec_edge(p, s, i, true);
        }
        cache
    }

    #[inline]
    fn link_index(&mut self, edge: ((usize, usize), (usize, usize))) -> usize {
        let (u, v) = edge;
        if u.0 >= self.r0 && u.0 < self.r0 + self.h && u.1 >= self.c0 && u.1 < self.c0 + self.w {
            let dir = if u.0 == v.0 && v.1 == u.1 + 1 {
                Some(0)
            } else if u.0 == v.0 && u.1 == v.1 + 1 {
                Some(1)
            } else if u.1 == v.1 && v.0 == u.0 + 1 {
                Some(2)
            } else if u.1 == v.1 && u.0 == v.0 + 1 {
                Some(3)
            } else {
                None
            };
            if let Some(d) = dir {
                return ((u.0 - self.r0) * self.w + (u.1 - self.c0)) * 4 + d;
            }
        }
        if let Some(&idx) = self.extra_links.get(&edge) {
            return idx;
        }
        let idx = self.loads.len();
        self.loads.push(0);
        self.crit_count.push(0);
        self.extra_links.insert(edge, idx);
        idx
    }

    #[inline]
    fn adjust_load(&mut self, idx: usize, vol: u64, add: bool) {
        let old = self.loads[idx];
        let new = if add { old + vol } else { old - vol };
        self.loads[idx] = new;
        let mult: u128 = if self.crit_count[idx] > 0 { 4 } else { 1 };
        let old2 = old as u128 * old as u128;
        let new2 = new as u128 * new as u128;
        if new2 >= old2 {
            self.energy += (new2 - old2) * mult;
        } else {
            self.energy -= (old2 - new2) * mult;
        }
    }

    #[inline]
    fn adjust_crit(&mut self, idx: usize, add: bool) {
        let old_c = self.crit_count[idx];
        let new_c = if add { old_c + 1 } else { old_c - 1 };
        self.crit_count[idx] = new_c;
        if (old_c == 0) != (new_c == 0) {
            let v = self.loads[idx] as u128;
            let v2 = v * v;
            if new_c > 0 {
                self.energy += 3 * v2;
            } else {
                self.energy -= 3 * v2;
            }
        }
    }

    fn update_conn(&mut self, p: &PlacementProblem, s: &PlacementState, i: usize, add: bool) {
        let e = &p.connections[i];
        let (Some(&a), Some(&b)) = (s.pos.get(&e.src), s.pos.get(&e.dst)) else {
            return;
        };
        let (a, b) = if p.fabric.chiplet_at(a) != p.fabric.chiplet_at(b) {
            let t = p.fabric.chiplets.as_ref().unwrap();
            let origin = |v: (usize, usize)| {
                (
                    v.0 / t.local_height * t.local_height,
                    v.1 / t.local_width * t.local_width + t.local_width - 1,
                )
            };
            let local = self
                .local_chip
                .unwrap_or_else(|| p.fabric.chiplet_at(s.pos[&p.groups[0].id]));
            if p.fabric.chiplet_at(a) == local {
                (a, origin(a))
            } else {
                (origin(b), b)
            }
        } else {
            (a, b)
        };
        let vol = e.traffic_volume;
        for_each_physical_link(p, a, b, |edge| {
            let idx = self.link_index(edge);
            self.adjust_load(idx, vol, add);
        });
    }

    fn update_rec_edge(&mut self, p: &PlacementProblem, s: &PlacementState, i: usize, add: bool) {
        let (a, b) = self.rec_edges[i];
        for_each_physical_link(p, s.pos[&a], s.pos[&b], |edge| {
            let idx = self.link_index(edge);
            self.adjust_crit(idx, add);
        });
    }

    pub(super) fn apply_swap(
        &mut self,
        p: &PlacementProblem,
        state: &mut PlacementState,
        a: (usize, usize),
        b: (usize, usize),
    ) {
        self.affected_conns.clear();
        self.affected_recs.clear();
        for &g in state.groups_at(a.0, a.1).iter().chain(state.groups_at(b.0, b.1)) {
            if let Some(c) = self.incident_conns.get(&g) {
                self.affected_conns.extend_from_slice(c);
            }
            if let Some(r) = self.incident_rec_edges.get(&g) {
                self.affected_recs.extend_from_slice(r);
            }
        }
        self.affected_conns.sort_unstable();
        self.affected_conns.dedup();
        self.affected_recs.sort_unstable();
        self.affected_recs.dedup();
        for k in 0..self.affected_conns.len() {
            let i = self.affected_conns[k];
            self.update_conn(p, state, i, false);
        }
        for k in 0..self.affected_recs.len() {
            let i = self.affected_recs[k];
            self.update_rec_edge(p, state, i, false);
        }
        chiplet_placer::swap_positions(state, a, b);
        for k in 0..self.affected_conns.len() {
            let i = self.affected_conns[k];
            self.update_conn(p, state, i, true);
        }
        for k in 0..self.affected_recs.len() {
            let i = self.affected_recs[k];
            self.update_rec_edge(p, state, i, true);
        }
    }

    pub(super) fn undo_last_swap(
        &mut self,
        p: &PlacementProblem,
        state: &mut PlacementState,
        a: (usize, usize),
        b: (usize, usize),
    ) {
        for k in 0..self.affected_conns.len() {
            let i = self.affected_conns[k];
            self.update_conn(p, state, i, false);
        }
        for k in 0..self.affected_recs.len() {
            let i = self.affected_recs[k];
            self.update_rec_edge(p, state, i, false);
        }
        chiplet_placer::swap_positions(state, a, b);
        for k in 0..self.affected_conns.len() {
            let i = self.affected_conns[k];
            self.update_conn(p, state, i, true);
        }
        for k in 0..self.affected_recs.len() {
            let i = self.affected_recs[k];
            self.update_rec_edge(p, state, i, true);
        }
    }

    #[inline]
    pub(super) fn score(&self) -> (u64, u64, u128) {
        let mut peak = 0u64;
        let mut worst_scan = 0u64;
        for (&v, &c) in self.loads.iter().zip(self.crit_count.iter()) {
            if v > peak {
                peak = v;
            }
            if c > 0 && v > worst_scan {
                worst_scan = v;
            }
        }
        (peak, worst_scan, self.energy)
    }
}

/// Per-directed-link flit service lower bound, with particular emphasis on
/// links used by loop-carried dependencies. No undirected edge canonicalization.
pub fn congestion_score(p:&PlacementProblem,s:&PlacementState,recurrences:&[ScanRecurrence])->(u64,u64,u128) {
    let mut loads:HashMap<_,u64>=HashMap::new();
    for e in &p.connections {
        let (Some(&a),Some(&b))=(s.pos.get(&e.src),s.pos.get(&e.dst)) else {continue};
        // Local refinement never changes chiplet ownership. Remote traffic is
        // represented up to the local gateway, not as a fictitious flat route.
        let (a,b)=if p.fabric.chiplet_at(a)!=p.fabric.chiplet_at(b) {
            let t=p.fabric.chiplets.as_ref().unwrap();
            let origin=|v:(usize,usize)|(v.0/t.local_height*t.local_height,v.1/t.local_width*t.local_width+t.local_width-1);
            let local=p.fabric.chiplet_at(s.pos[&p.groups[0].id]);
            if p.fabric.chiplet_at(a)==local {(a,origin(a))} else {(origin(b),b)}
        } else {(a,b)};
        for edge in physical_route(p,a,b) {*loads.entry(edge).or_default()+=e.traffic_volume;}
    }
    let mut critical=HashSet::new();
    for r in recurrences {for &(a,b) in &r.edges {critical.extend(physical_route(p,s.pos[&a],s.pos[&b]));}}
    let worst_scan=critical.iter().filter_map(|e|loads.get(e)).copied().max().unwrap_or(0);
    let peak=loads.values().copied().max().unwrap_or(0);
    let energy=loads.iter().map(|(e,&v)|v as u128*v as u128*if critical.contains(e){4}else{1}).sum();
    (peak,worst_scan,energy)
}
#[cfg(test)]mod traffic_tests {
 use super::*;
 #[test]fn opposite_directions_are_independent(){let a=route((0,0),(0,1));let b=route((0,1),(0,0));assert_ne!(a,b);assert_eq!(a.len(),1);}
 #[test]fn route_matches_hardware_x_then_y(){assert_eq!(route((0,0),(1,1)),vec![((0,0),(0,1)),((0,1),(1,1))]);}
 #[test]fn measured_duplicate_streams_double_service_but_opposite_directions_do_not(){
    let groups:Vec<_>=(0..2).map(|id|GroupInfo{id,tile_type:TileType::CU,chiplet_placement:None}).collect();
    let mut p=PlacementProblem{fabric:CgraFabric::new(vec![vec![TileType::CU,TileType::CU]]),groups,
        connections:vec![Connection{src:0,dst:1,weight:1,traffic_volume:4096},Connection{src:0,dst:1,weight:1,traffic_volume:4096}],
        cluster_membership:HashMap::new(),co_location_sets:vec![],group_context:HashMap::new(),blocked_contexts:HashMap::new()};
    let mut state=PlacementState::new();state.place(0,0,0);state.place(1,0,1);
    assert_eq!(congestion_score(&p,&state,&[]).0,8192);
    p.connections[1].src=1;p.connections[1].dst=0;
    assert_eq!(congestion_score(&p,&state,&[]).0,4096);
 }

}
