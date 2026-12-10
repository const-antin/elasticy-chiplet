//! Measured per-channel service demand; never normalize by a congested runtime.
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
/// The historical full-layer fixture used context 2. New phase kernels must
/// select their actual Scan phase explicitly; the graph hash still binds traffic.
pub fn parse_contexts(raw: Option<&str>) -> Result<HashSet<usize>, String> {
    let raw = raw.unwrap_or("2");
    let values: Result<HashSet<_>, _> = raw.split(',').map(|v| {
        v.trim().parse::<usize>().map_err(|_| format!("invalid HWSIM_SCAN_CONTEXTS entry {v:?}"))
    }).collect();
    values
}
pub fn contexts() -> HashSet<usize> {
    parse_contexts(std::env::var("HWSIM_SCAN_CONTEXTS").ok().as_deref())
        .expect("HWSIM_SCAN_CONTEXTS must be comma-separated context IDs")
}
pub fn volumes(nodes:&[Box<dyn Node>], flits:bool) -> Option<HashMap<ChannelID,u64>> {
    let trace=load()?;let mut values=HashMap::new();let selected_contexts=contexts();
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
 #[test]fn scan_context_selection_preserves_legacy_and_accepts_new_phase() {
    assert_eq!(parse_contexts(None).unwrap(), HashSet::from([2]));
    assert_eq!(parse_contexts(Some("4, 5,4")).unwrap(), HashSet::from([4,5]));
    for invalid in ["", "4,", "-1", "attention"] { assert!(parse_contexts(Some(invalid)).is_err()); }
 }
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
