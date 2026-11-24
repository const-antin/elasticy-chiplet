//! Real graph construction for an isolated folding-window packing trial.
//! The base is the last committed graph, never the preceding rejected trial.
use std::collections::{HashMap, HashSet};
use std::ops::Range;
use dam::channel::ChannelID;
use crate::hwsim::graph::nodes::{Bufferize, Node, next_id};
use crate::hwsim::graph::tile::SymTileDim;
use crate::phased_pnr::PhaseSpec;
use crate::simple_step_perf_parser::{NodeVec, PackedGroups};

#[derive(Clone, Debug)]
pub struct LiveHost {
    /// Stable node-vector indices in the committed graph.
    pub group: (String, Vec<usize>, Vec<crate::hwsim::passes::nodetype::NodeType>),
    /// Inclusive last consumer unit; the host stays occupied throughout that fold.
    pub until_unit: usize,
}

#[derive(Clone, Debug)]
pub struct Boundary {
    pub node: usize,
    pub producer: usize,
    pub consumer: usize,
    pub consumer_unit: usize,
    pub tiles: usize,
}

pub struct WindowGraph {
    pub nodes: NodeVec,
    pub active: HashSet<usize>,
    pub fixed: PackedGroups,
    pub boundaries: Vec<Boundary>,
}

/// This materializes actual rank-15 end barriers with closed token loops.
/// The caller supplies proven per-stream tile bounds, not a guessed global
/// reserve. Unknown or oversized streams reject the trial before packing.
/// Existing functional buffers remain in the graph unchanged.
pub fn materialize(
    base: &NodeVec,
    units: &[PhaseSpec],
    window: Range<usize>,
    live: &[LiveHost],
    capacity_tiles: usize,
    tile_bound: impl Fn(ChannelID, usize, usize) -> Result<usize, String>,
) -> Result<WindowGraph, String> {
    if window.start>=window.end || window.end>units.len() {
        return Err("invalid folding window".into());
    }
    let mut unit_of_context=HashMap::new();
    for (unit,spec) in units.iter().enumerate() {
        for &context in &spec.group_ids {
            if unit_of_context.insert(context as usize,unit).is_some() {
                return Err(format!("context {context} appears in multiple minimal units"));
            }
        }
    }
    let node_units:Vec<_>=base.iter().map(|n| {
        let context=n.get_meta().context.unwrap_or(0);
        unit_of_context.get(&context).copied().ok_or_else(||format!("unknown context {context}"))
    }).collect::<Result<_,_>>()?;
    let mut active:HashSet<_>=node_units.iter().enumerate()
        .filter_map(|(n,u)|window.contains(u).then_some(n)).collect();
    let mut fixed=Vec::new();
    let mut occupied=HashSet::new();
    for host in live.iter().filter(|h|h.until_unit>=window.start) {
        if host.group.1.is_empty() || host.group.1.iter().any(|&n|n>=base.len() || !occupied.insert(n)) {
            return Err("overlapping or invalid committed live host".into());
        }
        active.extend(host.group.1.iter().copied());
        fixed.push(host.group.clone());
    }
    let mut producers=HashMap::new();
    for (i,n) in base.iter().enumerate() {
        for channel in n.get_outputs() {
            if producers.insert(channel,i).is_some() {return Err("channel has multiple producers".into());}
        }
    }
    let mut cuts=Vec::new();
    for (consumer,n) in base.iter().enumerate() {
        for channel in n.get_inputs() {
            let Some(&producer)=producers.get(&channel) else {continue;};
            let pu=node_units[producer];let cu=node_units[consumer];
            if window.contains(&pu) && cu>=window.end {
                let tiles=tile_bound(channel,producer,consumer)?;
                if tiles>capacity_tiles {
                    return Err(format!("boundary {} -> {} holds {tiles} tiles, PMU capacity {capacity_tiles}",base[producer].get_id(),n.get_id()));
                }
                cuts.push((producer,consumer,channel,tiles,cu));
            } else if window.contains(&cu) && pu>=window.end {
                return Err(format!("backward dependency {} -> {} crosses an indivisible-unit boundary",base[producer].get_id(),n.get_id()));
            }
        }
    }
    // Independent trial clone: a rejected/extended graph cannot mutate the
    // original edges or earlier accepted storage ownership.
    let mut nodes=base.clone();
    let mut boundaries=Vec::new();
    for (producer,consumer,input,tiles,consumer_unit) in cuts {
        let tile_size=nodes[producer].get_tile_size().or_else(||nodes[consumer].get_tile_size())
            .unwrap_or([SymTileDim::Static(16),SymTileDim::Static(16)]);
        let output=ChannelID::new();let token=ChannelID::new();
        let mut buffer=Bufferize::new_inlined_streamify_with_tile_size(
            vec![input],vec![token],vec![token],vec![output],15,vec![],false,None,next_id(),tile_size);
        buffer.meta.context=nodes[producer].get_meta().context;
        buffer.meta.chiplet_placement=nodes[producer].get_meta().chiplet_placement
            .or(nodes[consumer].get_meta().chiplet_placement);
        buffer.meta.out_shape=nodes[producer].get_meta().out_shape.clone();
        buffer.storage_limit=Some(u32::try_from(capacity_tiles).map_err(|_|"invalid PMU storage limit")?);
        if !nodes[consumer].rewrite_source(input,vec![output]) {return Err("consumer refused boundary insertion".into());}
        let node=nodes.len();nodes.push(Box::new(buffer));active.insert(node);
        boundaries.push(Boundary{node,producer,consumer,consumer_unit,tiles});
    }
    Ok(WindowGraph{nodes,active,fixed,boundaries})
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::hwsim::graph::nodes::Flatten;
    fn fixture()->(NodeVec,Vec<PhaseSpec>) {
        let c:Vec<_>=(0..4).map(|_|ChannelID::new()).collect();
        let nodes:NodeVec=(0..3).map(|i| {
            let mut n=Flatten::new(c[i],c[i+1],vec![1]);n.meta.context=Some(i);
            Box::new(n) as Box<dyn Node>
        }).collect();
        let units=(0..3).map(|i|PhaseSpec{name:format!("unit{i}"),group_ids:vec![i]}).collect();
        (nodes,units)
    }
    #[test]
    fn real_boundary_disappears_when_the_consumer_joins_the_window() {
        let (base,units)=fixture();let original=base[1].get_inputs();
        let first=materialize(&base,&units,0..1,&[],1024,|_,_,_|Ok(16)).unwrap();
        assert_eq!(first.boundaries.len(),1);assert_eq!(first.boundaries[0].consumer,1);
        assert_ne!(first.nodes[1].get_inputs(),original);
        let next=materialize(&base,&units,0..2,&[],1024,|_,_,_|Ok(16)).unwrap();
        assert_eq!(next.nodes[1].get_inputs(),original);
        assert_eq!(next.boundaries.len(),1);assert_eq!(next.boundaries[0].consumer,2);
        assert_eq!(base.len(),3);assert_eq!(base[1].get_inputs(),original);
    }
    #[test]
    fn boundary_storage_limit_is_checked_before_packing() {
        let (base,units)=fixture();
        assert!(materialize(&base,&units,0..1,&[],1024,|_,_,_|Ok(1025)).is_err());
        assert!(materialize(&base,&units,0..1,&[],1024,|_,_,_|Err("unknown tile count".into())).is_err());
        let ok=materialize(&base,&units,0..1,&[],1024,|_,_,_|Ok(1024)).unwrap();
        let b=ok.nodes[3].as_any().downcast_ref::<Bufferize>().unwrap();
        assert_eq!(b.storage_limit,Some(1024));assert_eq!(b.rank,15);
        assert_eq!(b.token_outputs,b.token_requests);
    }
    #[test]
    fn original_functional_buffer_is_not_removed_by_expansion() {
        let (mut base,units)=fixture();let input=base[1].get_inputs()[0];let output=base[1].get_outputs()[0];
        let mut b=Bufferize::new(input,output,1);b.meta.context=Some(1);base[1]=Box::new(b);
        let next=materialize(&base,&units,0..3,&[],1024,|_,_,_|Ok(16)).unwrap();
        assert!(next.boundaries.is_empty());
        assert!(next.nodes[1].as_any().is::<Bufferize>());assert_eq!(next.nodes[1].get_inputs(),base[1].get_inputs());
    }
}
