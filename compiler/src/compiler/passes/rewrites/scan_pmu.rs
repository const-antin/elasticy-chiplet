//! Autonomous Scan controls and whole-recurrence PMU candidates.
//! Only private constant controls may disappear. Dynamic/shared controls remain.
use crate::compiler::graph::nodes::{self, Node};
use crate::compiler::scalar::Scalar;
use crate::step_perf_parser::NodeVec;
use std::collections::{HashMap, HashSet};

/// Fixed four-lane pipeline: Memory, two Meta, then interleaved arithmetic,
/// with two trailing Meta slots for state fanout and TakeLast.
pub fn pipeline_types() -> Vec<crate::compiler::graph::nodetype::NodeType> {
    use crate::compiler::graph::nodetype::NodeType::{PMU,Meta as M,ElementWise as C};
    vec![PMU,M,M,C,M,C,M,C,M,C,M,C,C,M,M]
}
/// Scan-PMU is the only standalone PMU group. Legacy environment flags cannot disable it.
pub fn enabled() -> bool { true }

pub fn fold_controls(mut graph: NodeVec) -> NodeVec {
    let mut producers=HashMap::new(); let mut consumers:HashMap<_,usize>=HashMap::new();
    for (i,n) in graph.iter().enumerate() {
        for c in n.get_outputs() {producers.insert(c,i);}
        for c in n.get_inputs() {*consumers.entry(c).or_default()+=1;}
    }
    let mut removed=HashSet::new(); let mut replacements=Vec::new();
    for (i,n) in graph.iter().enumerate() {
        let Some(s)=n.as_any().downcast_ref::<nodes::Select>() else {continue};
        if s.static_scan.is_some() || s.stop_rank > 0 {continue;}
        let (Some(&a),Some(&b))=(producers.get(&s.trigger),producers.get(&s.ctr_max)) else {continue};
        let (Some(c),Some(l))=(graph[a].as_any().downcast_ref::<nodes::Counter>(),graph[b].as_any().downcast_ref::<nodes::Literal>()) else {continue};
        if c.input.is_some() || consumers[&s.trigger]!=1 || consumers[&s.ctr_max]!=1 ||
            c.max!=l.count || c.max==0 || c.max>u32::MAX as usize || s.num_contexts==0 ||
            s.num_contexts>256 || c.max%s.num_contexts!=0 ||
            graph[a].get_meta().context!=n.get_meta().context || graph[b].get_meta().context!=n.get_meta().context ||
            graph[a].get_meta().chiplet_placement!=n.get_meta().chiplet_placement || graph[b].get_meta().chiplet_placement!=n.get_meta().chiplet_placement {continue;}
        let Some(value)=l.value.data.first().and_then(|r|r.first()) else {continue};
        if !l.value.data.iter().flatten().all(|x|x==value) {continue;}
        let trip=match *value {Scalar::U32(v)=>v as u64,Scalar::U64(v)=>v,Scalar::I32(v) if v>0=>v as u64,_=>continue};
        if trip==0 || trip>u16::MAX as u64 {continue;}
        let mut replacement=s.clone(); replacement.static_scan=Some((c.max as u32,trip as u16));
        replacements.push((i,Box::new(replacement) as Box<dyn Node>)); removed.extend([a,b]);
    }
    eprintln!("Scan PMU: folded {} private Counter/Literal pairs into Select",replacements.len());
    for (i,n) in replacements {graph[i]=n;}
    graph.into_iter().enumerate().filter_map(|(i,n)|(!removed.contains(&i)).then_some(n)).collect()
}

/// Actual strongly connected components, not a pattern tied to Attention IDs.
pub fn recurrences(graph: &NodeVec) -> Vec<Vec<usize>> {
    let mut g=petgraph::graph::DiGraph::<(),()>::new();
    let ids:Vec<_>=(0..graph.len()).map(|_|g.add_node(())).collect();
    let producers:HashMap<_,_>=graph.iter().enumerate().flat_map(|(i,n)|n.get_outputs().into_iter().map(move |c|(c,i))).collect();
    let mut consumers:HashMap<_,Vec<usize>>=HashMap::new();
    for (i,n) in graph.iter().enumerate() {
        for c in n.get_inputs() {
            consumers.entry(c).or_default().push(i);
            if let Some(&p)=producers.get(&c) {g.add_edge(ids[p],ids[i],());}
        }
    }
    let mut result:Vec<_>=petgraph::algo::kosaraju_scc(&g).into_iter().filter_map(|scc| {
        let mut ns:Vec<_>=scc.into_iter().map(|n|n.index()).collect(); ns.sort_unstable();
        if !(ns.len()>1 && ns.iter().filter(|&&i|graph[i].as_any().is::<nodes::Select>()).count()==1 &&
            ns.iter().filter(|&&i|graph[i].as_any().is::<nodes::Bufferize>()).count()==1) {
            return None;
        }
        // Pull in any Broadcast whose consumers all live inside this SCC
        // (e.g. a local stop-token tap feeding Select.ref and the fold Map)
        // so it packs into PMU_SCAN's M0 stage instead of sending duplicate
        // full-rate copies across the NoC!
        let set: HashSet<usize> = ns.iter().copied().collect();
        let sel_idx = *ns.iter().find(|&&i| graph[i].as_any().is::<nodes::Select>()).unwrap();
        let sel_meta = graph[sel_idx].get_meta();
        let mut extras = Vec::new();
        for &node_idx in &ns {
            for edge in graph[node_idx].get_inputs() {
                if let Some(&p) = producers.get(&edge) {
                    if !set.contains(&p)
                        && !extras.contains(&p)
                        && graph[p].as_any().is::<nodes::Broadcast>()
                        && graph[p].get_meta().context == sel_meta.context
                        && graph[p].get_meta().chiplet_placement == sel_meta.chiplet_placement
                        && graph[p].get_outputs().iter().all(|o| {
                            consumers.get(o).is_some_and(|cs| !cs.is_empty() && cs.iter().all(|c| set.contains(c)))
                        })
                    {
                        extras.push(p);
                    }
                }
            }
        }
        ns.extend(extras);
        ns.sort_unstable();
        Some(ns)
    }).collect(); result.sort();result
}

#[cfg(test)]
mod tests {
    use super::*;
    use dam::channel::ChannelID;
    use crate::compiler::{graph::tile::Tile,graph::tile::SymTileDim};
    fn control_graph(k:usize,n:u32,c:usize)->NodeVec {
        let trigger=ChannelID::new();let count=ChannelID::new();
        let mut select=nodes::Select::new(None,trigger,ChannelID::new(),ChannelID::new(),count);
        select.num_contexts=c;
        vec![Box::new(nodes::Counter::new(None,trigger,k)),
            Box::new(nodes::Literal::new_with_count(Tile::from_scalar(Scalar::U32(n)),count,
                [SymTileDim::Static(16),SymTileDim::Static(16)],k)),Box::new(select)]
    }
    #[test]fn private_controls_fold_without_changing_feedback_or_contexts(){
        let graph=control_graph(256,64,32);
        let old=graph[2].as_any().downcast_ref::<nodes::Select>().unwrap().clone();
        let graph=fold_controls(graph);assert_eq!(graph.len(),1);
        let s=graph[0].as_any().downcast_ref::<nodes::Select>().unwrap();
        assert_eq!(s.static_scan,Some((256,64)));assert_eq!(s.get_inputs(),vec![old.feedback_input]);
        assert_eq!(s.num_contexts,32);assert_eq!(s.output,old.output);
    }
    #[test]fn dynamic_shared_zero_or_partial_round_controls_remain(){
        for (k,n,c) in [(8,0,2),(7,3,2),(8,65536,2),(8,3,257)] {assert_eq!(fold_controls(control_graph(k,n,c)).len(),3);}
        let mut graph=control_graph(8,3,2);
        let trigger=graph[0].get_outputs()[0];
        graph.push(Box::new(nodes::Broadcast::new(trigger,vec![ChannelID::new()])));
        assert_eq!(fold_controls(graph).len(),4);
        let mut graph=control_graph(8,3,2);let trigger=graph[0].get_outputs()[0];
        graph[0]=Box::new(nodes::Counter::new(Some(ChannelID::new()),trigger,8));
        assert_eq!(fold_controls(graph).len(),3);
    }
    #[test]fn crossing_phase_controls_remain(){
        let mut graph=control_graph(8,3,2);graph[0].get_meta_mut().context=Some(5);
        assert_eq!(fold_controls(graph).len(),3);
    }
}

#[cfg(test)]
pub(crate) fn scan_fixture(kind:usize)->NodeVec {
    use dam::channel::ChannelID;
    use crate::compiler::graph::{tile::SymTileDim,function::{BaseOp,Operation,TypelessFunction,ValueType}};
    let ch:Vec<_>=(0..20).map(|_|ChannelID::new()).collect();
    let tile=[SymTileDim::Static(16),SymTileDim::Static(16)];
    let mut select=nodes::Select::new(None,ch[18],ch[0],ch[1],ch[19]);
    select.num_contexts=if kind==2 {8} else {2};select.static_scan=Some((8,3));
    let mut buffer=nodes::Bufferize::new(ch[5],ch[17],1);
    buffer.token_requests=vec![ch[17]];buffer.data_outputs=vec![ch[0]];
    buffer.passthrough=true;buffer.size_hint=Some(8);buffer.storage_limit=Some(64);
    let map=|ins:Vec<ChannelID>,out,op| {
        let mut n=nodes::Map::new_with_tile_size(ins,out,TypelessFunction {operations:vec![(op,vec![0])],n_inputs:2,n_outputs:1},tile.clone());
        n.st_from_input=Some(0);Box::new(n) as Box<dyn Node>
    };
    let a=BaseOp::Variable(0,ValueType::Float);let b=BaseOp::Variable(1,ValueType::Float);
    let mut graph:NodeVec=vec![Box::new(buffer),Box::new(select)];
    if kind==0 {
        graph.push(Box::new(nodes::Broadcast::new(ch[1],vec![ch[2],ch[10]])));
        graph.push(map(vec![ch[2],ch[11]],ch[4],Operation::Max(a,b)));
        graph.push(Box::new(nodes::Broadcast::new(ch[4],vec![ch[5],ch[6],ch[12]])));
    } else {
        graph.push(map(vec![ch[1],if kind==2 {ch[15]} else {ch[11]}],ch[3],Operation::Mul(a.clone(),b.clone())));
        graph.push(map(vec![ch[3],ch[12]],ch[4],Operation::Add(a,b)));
        graph.push(Box::new(nodes::Broadcast::new(ch[4],vec![ch[5],ch[6]])));
        if kind==2 {
            graph.push(Box::new(nodes::RepeatStatic::new(ch[11],4,ch[14])));
            graph.push(Box::new(nodes::Flatten::new(ch[14],ch[15],vec![0])));
        }
    }
    graph.push(Box::new(nodes::TakeLast::new_with_tile_size(ch[6],ch[7],tile)));
    for n in &mut graph {n.get_meta_mut().context=Some(0);}
    graph
}

#[cfg(test)]
pub(crate) fn expanded_scan_fixture(kind: usize) -> NodeVec {
    use dam::channel::ChannelID;
    use crate::compiler::graph::{tile::SymTileDim,function::{BaseOp,Operation,TypelessFunction,ValueType}};
    let mut graph=scan_fixture(kind);
    if kind==2 {return graph;}
    let tile=[SymTileDim::Static(16),SymTileDim::Static(16)];
    let v=|i|BaseOp::Variable(i,ValueType::Float);
    let f=|op,n|TypelessFunction{operations:vec![(op,vec![0])],n_inputs:n,n_outputs:1};
    let ch:Vec<_>=(0..10).map(|_|ChannelID::new()).collect();
    let target=3;
    let old_input=graph[target].get_inputs()[1];
    if kind==1 {
        graph.push(Box::new(nodes::Map::new_with_tile_size(vec![ch[0],ch[1]],ch[2],f(Operation::Sub(v(0),v(1)),2),tile.clone())));
        graph.push(Box::new(nodes::Map::new_with_tile_size(vec![ch[2]],ch[3],f(Operation::Exp(v(0)),1),tile.clone())));
        graph.push(Box::new(nodes::Broadcast::new(ch[3],vec![ch[4],ch[5]])));
    }
    graph.push(Box::new(nodes::Accum::new_with_tile_size(vec![if kind==0 {ch[0]}else{ch[4]}],ch[6],
        f(if kind==0 {Operation::Max(v(0),v(1))}else{Operation::Add(v(0),v(1))},2),1,Scalar::FP32(0.0),tile.clone())));
    graph.push(Box::new(nodes::RepeatStatic::new(ch[6],1,ch[7])));
    graph.push(Box::new(nodes::Map::new_with_tile_size(vec![ch[7]],old_input,
        f(if kind==0 {Operation::RowWiseMax(v(0))}else{Operation::RowWiseSum(v(0))},1),tile)));
    for n in &mut graph {n.get_meta_mut().context=Some(0);}
    graph
}

#[cfg(test)]
mod pipeline_tests {
    use super::*;
    use crate::compiler::passes::{port_assignment,config_gen::bsv::ConvertPackedToDynamicBluespecPass};
    #[test]
    fn scan_pmu_expanded_m_l_o_fit_real_four_lane_stages() {
        for kind in 0..3 {
            let graph=expanded_scan_fixture(kind);let ids:Vec<_>=(0..graph.len()).collect();
            let l=port_assignment::scan_layout(&graph,&ids,&[]).unwrap_or_else(||panic!("expanded shape {kind} does not fit"));
            assert_eq!(l.slots.iter().flatten().count(),graph.len());
            assert_eq!(l.input_lanes.keys().filter(|c|l.output_lanes.contains_key(c)).count(),1);
            let dir=format!("{}/expanded-{kind}",std::env::var("HWSIM_SCAN_TEST_OUT").unwrap_or("/tmp/scan-lanes-tests".into()));std::fs::create_dir_all(&dir).unwrap();
            let input0=if kind==0 {graph[6].get_inputs()[0]}else if kind==1 {graph[2].get_inputs()[1]}else{graph[5].get_inputs()[0]};
            let input1=if kind==0 {None}else if kind==1 {Some(graph[6].get_inputs()[0])}else{Some(graph[3].get_inputs()[1])};
            let input2=if kind==1 {Some(graph[6].get_inputs()[1])}else{None};
            let feedback=graph[0].get_inputs()[0];
            let final_ch=graph.iter().find(|n|n.as_any().is::<nodes::TakeLast>()).unwrap().get_outputs()[0];
            let meta=serde_json::json!({"slots":l.slots,"input0":l.input_lanes[&input0],"input1":input1.map(|c|l.input_lanes[&c]),"input2":input2.map(|c|l.input_lanes[&c]),"feedback_in":l.input_lanes[&feedback],"feedback_out":l.output_lanes[&feedback],"final_out":l.output_lanes[&final_ch],"outputs":l.output_lanes.values().collect::<Vec<_>>()});
            std::fs::write(format!("{dir}/layout.json"),serde_json::to_string_pretty(&meta).unwrap()).unwrap();
            let group=("PMU_SCAN".to_string(),ids,pipeline_types());
            ConvertPackedToDynamicBluespecPass::new(16,dir.clone()).convert_to_bluespec(&graph,&vec![group],&HashMap::from([(0,(0,0))]));
            std::fs::write(format!("{dir}/slots.json"),serde_json::to_string(&l.slots).unwrap()).unwrap();
        }
    }
    #[test]
    fn scan_pmu_rejects_five_external_live_lanes() {
        use dam::channel::ChannelID;
        let mut graph=scan_fixture(0);
        let b=graph[4].as_any_mut().downcast_mut::<nodes::Broadcast>().unwrap();
        b.outputs.push(ChannelID::new());
        assert!(port_assignment::scan_layout(&graph,&(0..graph.len()).collect::<Vec<_>>(),&[]).is_none());
    }
}

#[cfg(test)]
mod default_group_tests {
    use super::*;
    use crate::compiler::{graph::{tile::SymTileDim, function::{BaseOp, Operation, TypelessFunction, ValueType}}, passes::{packing::hardware_groups_for_chiplets, port_assignment}};
    use dam::channel::ChannelID;

    #[test]
    fn scan_pmu_is_the_only_standalone_memory_template() {
        for chiplets in [false, true] {
            let groups = hardware_groups_for_chiplets(chiplets);
            assert_eq!(groups.iter().filter(|g| g.name == "PMU_SCAN").count(), 1);
            assert!(!groups.iter().any(|g| g.name == "PMU_3META_COMPUTE"));
            assert_eq!(groups.iter().find(|g| g.name == "PMU_SCAN").unwrap().types, pipeline_types());
        }
        assert!(enabled());
    }

    #[test]
    fn scan_pmu_packs_full_ordinary_pipeline_without_select() {
        use crate::compiler::graph::nodetype::NodeType;
        let types = pipeline_types();
        let ch: Vec<_> = (0..=types.len()).map(|_| ChannelID::new()).collect();
        let mut graph: NodeVec = Vec::new();
        for (i, t) in types.iter().enumerate() {
            let node: Box<dyn Node> = match t {
                NodeType::PMU => {
                    let token = ChannelID::new();
                    let mut b = nodes::Bufferize::new(ch[i], token, 1);
                    b.data_outputs = vec![ch[i+1]]; b.token_requests = vec![token];
                    b.passthrough = true; b.size_hint = Some(1);
                    Box::new(b)
                },
                NodeType::Meta => Box::new(nodes::Broadcast::new(ch[i], vec![ch[i+1]])),
                NodeType::ElementWise => Box::new(nodes::Map::new_with_tile_size(
                    vec![ch[i]], ch[i+1], TypelessFunction {
                        operations: vec![(Operation::Add(BaseOp::Variable(0, ValueType::Float), BaseOp::Variable(0, ValueType::Float)), vec![0])],
                        n_inputs: 1, n_outputs: 1,
                    }, [SymTileDim::Static(16), SymTileDim::Static(16)])),
                _ => unreachable!(),
            };
            graph.push(node);
        }
        let ids: Vec<_> = (0..graph.len()).collect();
        let layout = port_assignment::scan_layout(&graph, &ids, &[]).unwrap();
        assert_eq!(layout.slots, ids.iter().map(|&id| Some(id)).collect::<Vec<_>>());
        assert_eq!(layout.input_lanes.len(), 1);
        assert_eq!(layout.output_lanes.len(), 1);
        // An otherwise unused SRAM is bypassed for a metadata-only group.
        let metadata = vec![1, 2];
        assert!(port_assignment::scan_layout(&graph, &metadata, &[]).is_some());
    }
}
