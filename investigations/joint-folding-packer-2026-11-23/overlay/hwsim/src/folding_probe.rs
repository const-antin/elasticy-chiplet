//! Whole-program packing probe; deliberately does not claim placement or DAM timing.
use std::collections::HashMap;
use crate::folding_backend::CompilerBackend;
use crate::folding_search::{self,Attempt,Fold};
use crate::hwsim::graph::nodes::Bufferize;
use crate::hwsim::passes::fabric::{default_fabric,node_type_to_tile_type,TileType};
use crate::hwsim::passes::packed_packing::annealer::PackingConfig;
use crate::phased_pnr::PhaseSpec;
use crate::simple_step_perf_parser::{NodeVec,PackedGroups};
use serde_json::{json,Value};
fn attempts(rows:&[Attempt])->Vec<Value>{rows.iter().map(|a|json!({"start":a.units.start,"end":a.units.end,"policy":format!("{:?}",a.boundary_policy),"fitted":a.fitted,"diagnostic":a.diagnostic})).collect()}
fn folds(rows:&[Fold<crate::folding_backend::PackedWindow>])->Vec<Value>{rows.iter().map(|f|{
 let mut counts=std::collections::BTreeMap::<String,usize>::new();
 for g in &f.packing.groups{*counts.entry(format!("{:?}",node_type_to_tile_type(&g.2))).or_default()+=1;}
 json!({"start":f.units.start,"end":f.units.end,"policy":format!("{:?}",f.boundary_policy),"groups":f.packing.groups.len(),"resources":counts,"live_hosts_after":f.packing.live_after.len(),"proposals":f.packing.proposals})
}).collect()}
fn fixed_io_hosts(nodes:&NodeVec,groups:&PackedGroups)->PackedGroups {
 use crate::hwsim::passes::{packed_packing::node_to_nodetype,nodetype::NodeType};
 groups.iter().filter(|g|node_type_to_tile_type(&g.2)==TileType::IO
     && g.1.iter().any(|&n|node_to_nodetype(&nodes[n])==NodeType::IO)).cloned().collect()
}
pub fn run(nodes:&NodeVec,groups:&PackedGroups,units:&[PhaseSpec],out:&str){
 let started=std::time::Instant::now();
 let path=std::env::var("HWSIM_SCAN_TRAFFIC").expect("exact DF trace required");
 let trace:Value=serde_json::from_slice(&std::fs::read(&path).unwrap()).unwrap();
 let inserted:Value=serde_json::from_slice(&std::fs::read(format!("{out}/io-prefetch.json")).unwrap()).unwrap();
 let inserted_ids:std::collections::HashSet<usize>=inserted.as_array().unwrap().iter()
     .map(|row|row["buffer_id"].as_u64().unwrap() as usize).collect();
 let producers:HashMap<_,_>=nodes.iter().flat_map(|n|n.get_outputs().into_iter().map(move|ch|(ch,n))).collect();
 let mut bounds=HashMap::new();
 for n in nodes {for ch in n.get_outputs(){
  if let Some(e)=trace["channels"].get(format!("{ch:?}")){
   let expected=e["producer_id"].as_u64().expect("trace producer") as usize;
   let count=e["tiles"].as_u64().expect("integer DF tile count") as usize;
   if expected!=n.get_id() {
    assert!(inserted_ids.contains(&n.get_id()),"unrecorded producer replacement on {ch:?}");
    let b=n.as_any().downcast_ref::<Bufferize>().expect("recorded insertion must be a PMU");
    assert_eq!(b.data_inputs.len(),1);assert_eq!(b.data_outputs,vec![ch]);
    assert!(b.self_loop_repeat==0,"prefetch insertion must not replicate data");
    let upstream=producers.get(&b.data_inputs[0]).expect("prefetch input producer");
    assert_eq!(upstream.get_id(),expected,"stale trace upstream producer on {ch:?}");
    // insert_required_fifos/insert_with_fifo_modes reroute the unchanged
    // original producer to a fresh input and retain its old output channel.
    bounds.insert(b.data_inputs[0],count);
   }
   bounds.insert(ch,count);
  }
 }}
 // IO-prefetch insertion only adds a FIFO with unchanged tile payloads.
 // Infer counts solely across its data ports, never across retile/replication.
 for _ in 0..nodes.len(){let mut changed=false;
  for n in nodes {if let Some(b)=n.as_any().downcast_ref::<Bufferize>(){
   if b.data_inputs.len()==1 && b.data_outputs.len()==1 {
    if let Some(count)=bounds.get(&b.data_inputs[0]).copied(){
     if !bounds.contains_key(&b.data_outputs[0]){bounds.insert(b.data_outputs[0],count);changed=true;}
    }
   }
  }}
  if !changed{break;}
 }
 let io:PackedGroups=fixed_io_hosts(nodes,groups);
 let fabric=default_fabric();
 let mut backend=CompilerBackend{original:nodes,io_groups:&io,units,fabric:&fabric,packing_config:PackingConfig::from_env(),pmu_capacity_tiles:1024,tile_bounds:&bounds};
 let result=folding_search::search(units.len(),&mut backend);
 let (passed,fs,ats,error)=match result{
  Ok(p)=>(true,folds(&p.folds),attempts(&p.attempts),None),
  Err(p)=>(false,folds(&p.committed),attempts(&p.attempts),Some(json!({"start":p.units.start,"end":p.units.end,"reason":p.error})))
 };
 let report=json!({"scope":"complete-graph joint packing search only; no physical placement or routing acceptance", "packing_fit_found":passed,"physical_fit_verified":false,"nodes":nodes.len(),"proven_channel_counts":bounds.len(),"fixed_io_hosts":io.len(),"phases":units.iter().map(|p|json!({"name":p.name,"contexts":p.group_ids})).collect::<Vec<_>>(),"folds":fs,"attempts":ats,"error":error,"wall_seconds":started.elapsed().as_secs_f64()});
 std::fs::write(format!("{out}/joint-packing-result.json"),serde_json::to_string_pretty(&report).unwrap()+"\n").unwrap();
 println!("[joint-packing-result] {report}");
 if !passed{std::process::exit(2);}
}

#[cfg(test)]
mod tests {
 use super::*;
 use dam::channel::ChannelID;
 use crate::hwsim::{graph::nodes::{AddressReaderRef,Flatten,Bufferize},scalar::Scalar,
     passes::packed_packing::hardware_groups_for_chiplets};
 #[test]
 fn preserve_actual_io_fifo_but_release_opportunistic_io_host() {
  let a=ChannelID::new();let b=ChannelID::new();let c=ChannelID::new();let d=ChannelID::new();
  let nodes:NodeVec=vec![Box::new(AddressReaderRef::new(a,b,0,1,Scalar::FP32(0.0))),
      Box::new(Bufferize::new(b,c,1)),Box::new(Flatten::new(c,d,vec![1]))];
  let t=hardware_groups_for_chiplets(true).into_iter().find(|t|t.name=="IO_3META_PMU").unwrap();
  let groups=vec![(t.name.clone(),vec![0,1],t.types.clone()),(t.name,vec![2],t.types)];
  assert_eq!(fixed_io_hosts(&nodes,&groups),vec![groups[0].clone()]);
 }
}
