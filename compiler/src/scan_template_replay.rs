//! Opt-in, identity-checked transfer of measured scan packing/placement motifs.
//! Does not change operators, channels, buffers, or arithmetic.
use super::*;
use serde::Deserialize;
#[derive(Deserialize)]
struct Entry { template:String, nodes:Vec<usize>, position:[usize;2], old_group:Option<usize> }
#[derive(Deserialize)]
struct Spec { identity:Vec<String>, groups:Vec<Entry>, baseline_positions:Vec<[usize;2]> }

pub(super) fn apply(packed:PackedPhaseGraph,reservations:&[ReservedGroup])
    -> (PackedPhaseGraph,Vec<ReservedGroup>,Option<HashMap<usize,(usize,usize)>>) {
    let Some(path)=std::env::var_os("HWSIM_SCAN_TEMPLATE_REPLAY") else {
        return (packed,reservations.to_vec(),None);
    };
    let spec:Spec=serde_json::from_str(&std::fs::read_to_string(path).expect("read scan template")).expect("parse scan template");
    let identity:Vec<_>=packed.all_nodes.iter().map(|n|format!("{n:?}")).collect();
    assert_eq!(identity.len(),spec.identity.len(),"scan template node count mismatch");
    assert!(identity==spec.identity,"scan template graph identity mismatch");
    assert_eq!(spec.baseline_positions.len(),packed.safe_packed.len());
    let requested:Vec<_>=spec.groups.iter().map(|g|(g.template.clone(),g.nodes.clone())).collect();
    if let Some(path)=std::env::var_os("HWSIM_SCAN_TEMPLATE_OPTIONS") {
        let options=crate::compiler::passes::packed_packing::annealer::scan_template_layout_options(
            &packed.all_nodes,&packed.safe_packed,&requested);
        std::fs::write(path,serde_json::to_string_pretty(&options).unwrap()).unwrap();
        std::process::exit(0);
    }
    let groups=crate::compiler::passes::packed_packing::annealer::validate_scan_template_groups(
        &packed.all_nodes,&packed.safe_packed,&requested).expect("invalid scan template regrouping");
    let mut retained=HashMap::new();
    for (new,g) in spec.groups.iter().enumerate() {
        if let Some(old)=g.old_group {assert!(old<packed.safe_packed.len());assert!(retained.insert(old,new).is_none());}
    }
    let consumers:HashMap<_,_>=packed.all_nodes.iter().enumerate().flat_map(|(i,n)|n.get_inputs().into_iter().map(move|c|(c,i))).collect();
    let mut updated=Vec::new();
    for old in reservations {
        let new=*retained.get(&old.gid).expect("scan template removed a held group");
        assert_eq!(spec.groups[new].position,spec.baseline_positions[old.gid],"scan template moved pinned handoff");
        assert_eq!(placer::node_type_to_tile_type(&groups[new].2),old.tile_type,"scan template changed pinned hardware type");
        let boundary:Vec<_>=packed.safe_packed[old.gid].1.iter().copied().filter(|&i| {
            packed.all_nodes[i].as_any().is::<crate::compiler::graph::nodes::Bufferize>() &&
            packed.all_nodes[i].get_outputs().iter().any(|c| consumers.get(c).is_some_and(|&j|
                packed.all_nodes[i].get_meta().context!=packed.all_nodes[j].get_meta().context))
        }).collect();
        if boundary.is_empty() {
            assert_eq!(groups[new].1,packed.safe_packed[old.gid].1,"non-buffer reservation changed");
        } else {for i in boundary {assert!(groups[new].1.contains(&i),"pinned handoff buffer moved");}}
        updated.push(ReservedGroup{gid:new,..*old});
    }
    let contexts=compute_group_ctxs(&packed.all_nodes,&groups);
    let positions=spec.groups.iter().enumerate().map(|(g,e)|(g,(e.position[0],e.position[1]))).collect();
    eprintln!("Scan template replay: {} -> {} groups; {} fixed reservations preserved",packed.safe_packed.len(),groups.len(),updated.len());
    (PackedPhaseGraph{all_nodes:packed.all_nodes,safe_packed:groups,group_ctxs:contexts},updated,Some(positions))
}
