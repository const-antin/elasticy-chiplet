//! Connect transactional folding trials to actual graph construction and the
//! existing hardware template/port allocator. Physical placement follows a
//! successful full plan and must retain every live host's position.
use std::collections::{HashMap, HashSet};
use std::ops::Range;
use dam::channel::ChannelID;
use crate::folding_graph::{self, LiveHost};
use crate::folding_search::{BoundaryPolicy, Fold, PackingBackend, Trial};
use crate::hwsim::passes::fabric::CgraFabric;
use crate::hwsim::passes::packed_packing::annealer::{self as packing_annealer, PackingConfig, WindowPacking};
use crate::phased_pnr::PhaseSpec;
use crate::simple_step_perf_parser::{NodeVec, PackedGroups};

pub struct PackedWindow {
    /// Full graph, with only this and earlier committed boundary insertions.
    pub nodes: NodeVec,
    /// Includes unchanged earlier live hosts, each counted once in this window.
    pub groups: PackedGroups,
    pub live_after: Vec<LiveHost>,
    pub proposals: usize,
}

pub struct CompilerBackend<'a> {
    pub original: &'a NodeVec,
    /// Required IO reader/FIFO PMU groups retain their shared physical host.
    pub io_groups: &'a PackedGroups,
    pub units: &'a [PhaseSpec],
    pub fabric: &'a CgraFabric,
    pub packing_config: PackingConfig,
    pub pmu_capacity_tiles: usize,
    /// Exact or proven conservative stream bounds from compiler shape/DF
    /// evidence. Unknown bounds are errors, never assumed to be zero.
    pub tile_bounds: &'a HashMap<ChannelID, usize>,
}

impl PackingBackend for CompilerBackend<'_> {
    type Packing=PackedWindow;
    fn try_pack(&mut self, committed:&[Fold<PackedWindow>], window:Range<usize>, policy:BoundaryPolicy)
        -> Result<Trial<PackedWindow>,String> {
        if committed.last().map_or(0,|f|f.units.end)!=window.start {
            return Err("candidate does not follow the committed prefix".into());
        }
        let (base,live)=committed.last().map(|f|(&f.packing.nodes,f.packing.live_after.as_slice()))
            .unwrap_or((self.original,&[]));
        let mut graph=folding_graph::materialize(base,self.units,window.clone(),live,self.pmu_capacity_tiles,
            |channel,producer,consumer| self.tile_bounds.get(&channel).copied()
                .ok_or_else(||format!("missing proven stream bound for {} -> {} ({channel:?})",base[producer].get_id(),base[consumer].get_id())))?;
        for io in self.io_groups {
            if io.1.iter().any(|n|graph.active.contains(n)) {
                if !graph.fixed.iter().any(|g|g==io) {
                    if graph.fixed.iter().any(|g|g.1.iter().any(|n|io.1.contains(n))) {
                        return Err("IO prefetch host overlaps a different live host".into());
                    }
                    graph.active.extend(io.1.iter().copied());graph.fixed.push(io.clone());
                }
            }
        }
        eprintln!("[folding-trial] window={window:?} policy={policy:?} active={} boundaries={} live_hosts={}",graph.active.len(),graph.boundaries.len(),graph.fixed.len());
        let boundary_nodes:HashSet<_>=graph.boundaries.iter().map(|b|b.node).collect();
        let result=match packing_annealer::pack_window(&graph.nodes,self.fabric,&self.packing_config,
            WindowPacking{active:&graph.active,fixed:&graph.fixed,boundary_buffers:&boundary_nodes,
                allow_boundary_mmu:policy==BoundaryPolicy::AllowMmuFallback}) {
            Ok(result)=>result,
            Err(reason) if reason.starts_with("operator ") || reason.starts_with("cannot eliminate full-rate scan") =>
                return Ok(Trial::NoFit(reason)),
            Err(reason)=>return Err(reason),
        };
        if result.score.overflow>0 {
            return Ok(Trial::NoFit(format!("window {window:?}: capacity/ownership overflow {} after {} proposals",
                result.score.overflow,result.proposals)));
        }
        let owners:HashMap<_,_>=result.groups.iter().enumerate()
            .flat_map(|(g,group)|group.1.iter().map(move|&n|(n,g))).collect();
        let mut holds:HashMap<usize,usize>=HashMap::new();
        for old in live.iter().filter(|h|h.until_unit>=window.end) {
            let gid=result.groups.iter().position(|g|g==&old.group)
                .ok_or("packing changed a committed live host")?;
            holds.entry(gid).and_modify(|v|*v=(*v).max(old.until_unit)).or_insert(old.until_unit);
        }
        for boundary in &graph.boundaries {
            let gid=*owners.get(&boundary.node).ok_or("packing omitted a boundary buffer")?;
            holds.entry(gid).and_modify(|v|*v=(*v).max(boundary.consumer_unit)).or_insert(boundary.consumer_unit);
        }
        let mut holds:Vec<_>=holds.into_iter().collect();holds.sort_unstable();
        let live_after=holds.into_iter().map(|(g,until_unit)|LiveHost{group:result.groups[g].clone(),until_unit}).collect();
        Ok(Trial::Fits(PackedWindow{nodes:graph.nodes,groups:result.groups,live_after,proposals:result.proposals}))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::folding_search;
    use crate::hwsim::graph::nodes::{Flatten,Node};
    use crate::hwsim::passes::placer::TileType;

    #[test]
    fn real_graph_and_real_packer_run_through_transactional_search() {
        let a=ChannelID::new();let b=ChannelID::new();let c=ChannelID::new();
        let mut nodes:NodeVec=vec![Box::new(Flatten::new(a,b,vec![1])),Box::new(Flatten::new(b,c,vec![1]))];
        for (i,n) in nodes.iter_mut().enumerate(){n.get_meta_mut().context=Some(i);}
        let units=vec![PhaseSpec{name:"a".into(),group_ids:vec![0]},PhaseSpec{name:"b".into(),group_ids:vec![1]}];
        let fabric=CgraFabric::new(vec![vec![TileType::PMU,TileType::PMU,TileType::CU,TileType::CU]]);
        let bounds=HashMap::from([(b,8)]);
        let mut backend=CompilerBackend{original:&nodes,io_groups:&vec![],units:&units,fabric:&fabric,
            packing_config:PackingConfig{seed:42,iterations:100},pmu_capacity_tiles:1024,tile_bounds:&bounds};
        let plan=folding_search::search(2,&mut backend).unwrap_or_else(|e|panic!("{}",e.error));
        assert_eq!(plan.folds.len(),1);assert_eq!(plan.folds[0].units,0..2);
        assert_eq!(plan.folds[0].packing.nodes.len(),2,"temporary boundary must disappear in the enlarged graph");
        assert!(plan.folds[0].packing.live_after.is_empty());
        assert_eq!(nodes[1].get_inputs(),vec![b],"original graph must remain immutable");
        assert!(plan.attempts.iter().all(|a|a.boundary_policy==BoundaryPolicy::OrdinaryPmu));
    }
}
