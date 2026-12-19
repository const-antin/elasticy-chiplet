use std::collections::HashMap;

use dam::channel::ChannelID;
use crate::compiler::graph::nodes::Node;
use crate::compiler::graph::nodetype::NodeType;
use crate::compiler::passes::packing::node_to_nodetype;
use crate::compiler::passes::config_gen::config::internal_pmu_token_channels;

/// COMM slots have independent four-port operators behind twelve external lanes.
/// Metadata and collective nodes share the SAME ten physical slots.
pub fn is_comm(types: &[NodeType]) -> bool {
    types.len() == 12 && types[..10].iter().all(|t| *t == NodeType::Collective)
        && types[10..].iter().all(|t| *t == NodeType::ElementWise)
}

pub fn is_scan(types: &[NodeType]) -> bool {
    types == super::rewrites::scan_pmu::pipeline_types().as_slice()
}
pub fn is_routed(types: &[NodeType]) -> bool {is_comm(types)||is_scan(types)}
pub fn routed_layout(nodes: &[Box<dyn Node>], ids: &[usize], types: &[NodeType], cuts: &[ChannelID]) -> Option<CommLayout> {
    if is_scan(types) {scan_layout(nodes,ids,cuts)} else {comm_layout(nodes,ids,cuts)}
}
pub struct CommLayout {
    pub input_lanes: HashMap<ChannelID, u32>,
    pub output_lanes: HashMap<ChannelID, u32>,
    pub local_inputs: HashMap<ChannelID, u32>,
    pub local_outputs: HashMap<ChannelID, u32>,
    pub routes: Vec<Option<u32>>,
    pub slots: Vec<Option<usize>>,
}

pub fn comm_layout(nodes: &[Box<dyn Node>], ids: &[usize], cuts: &[ChannelID]) -> Option<CommLayout> {
    let mut meta = Vec::new();
    let mut arith = Vec::new();
    for &n in ids {
        match node_to_nodetype(&nodes[n]) {
            NodeType::Meta | NodeType::Collective => meta.push(n),
            NodeType::ElementWise => arith.push(n),
            _ => return None,
        }
    }
    if meta.len()>10 || arith.len()>2 { return None; }
    let mut sources = HashMap::new();
    let mut sinks = HashMap::new();
    let mut input_order=Vec::new();
    let mut output_order=Vec::new();
    let mut result=CommLayout { input_lanes:HashMap::new(), output_lanes:HashMap::new(),
        local_inputs:HashMap::new(), local_outputs:HashMap::new(), slots:vec![], routes:vec![None;60] };
    for (slot,n) in meta.iter().enumerate().chain(arith.iter().enumerate().map(|(s,n)|(s+10,n))) {
        let ins=nodes[*n].get_inputs(); let outs=nodes[*n].get_outputs();
        if ins.len()>4 || outs.len()>4 { return None; }
        for (lane,ch) in ins.into_iter().enumerate() {
            if sinks.insert(ch,12+4*slot as u32+lane as u32).is_some() { return None; }
            result.local_inputs.insert(ch,lane as u32); input_order.push(ch);
        }
        for (lane,ch) in outs.into_iter().enumerate() {
            if sources.insert(ch,12+4*slot as u32+lane as u32).is_some() { return None; }
            result.local_outputs.insert(ch,lane as u32); output_order.push(ch);
        }
    }
    for ch in input_order {
        let source=if !cuts.contains(&ch) && sources.contains_key(&ch) { sources[&ch] }
            else { let lane=result.input_lanes.len() as u32; result.input_lanes.insert(ch,lane); lane };
        result.routes[sinks[&ch] as usize]=Some(source);
    }
    for ch in output_order {
        if cuts.contains(&ch) || !sinks.contains_key(&ch) {
            let lane=result.output_lanes.len() as u32;
            if lane>=12 { return None; }
            result.output_lanes.insert(ch,lane); result.routes[lane as usize]=Some(sources[&ch]);
        }
    }
    if result.input_lanes.len()>12 { return None; }
    Some(result)
}

/// Map to real sequential stages, including four-lane live intervals. Only
/// edges entering the single Memory may wrap through the external feedback.
/// No arbitrary backwards edge or free local crossbar is assumed.
pub fn scan_layout(nodes: &[Box<dyn Node>], ids: &[usize], cuts: &[ChannelID]) -> Option<CommLayout> {
    let types=super::rewrites::scan_pmu::pipeline_types();
    if ids.len()>types.len() {return None;}
    let mut sorted=ids.to_vec();sorted.sort_unstable();
    let sorted_types: Vec<NodeType> = sorted.iter().map(|&n| node_to_nodetype(&nodes[n])).collect();
    if sorted_types.iter().filter(|&&t| t == NodeType::PMU).count() > 1 {return None;}
    let tokens=internal_pmu_token_channels(nodes,&sorted);
    let mut sources=HashMap::new();let mut sinks=HashMap::new();
    let mut node_inputs: Vec<Vec<ChannelID>> = Vec::with_capacity(sorted.len());
    for &n in &sorted {
        let ins = nodes[n].get_inputs();
        for &ch in &ins {if !tokens.contains(&ch) && sinks.insert(ch,n).is_some(){return None;}}
        for ch in nodes[n].get_outputs().into_iter().filter(|c|!tokens.contains(c)) {if sources.insert(ch,n).is_some(){return None;}}
        node_inputs.push(ins);
    }
    let mut pred_mask: Vec<u32> = vec![0; sorted.len()];
    for (idx, ins) in node_inputs.iter().enumerate() {
        for c in ins {
            if !cuts.contains(c) {
                if let Some(&p) = sources.get(c) {
                    if let Some(p_idx) = sorted.iter().position(|&x| x == p) {
                        pred_mask[idx] |= 1u32 << p_idx;
                    }
                }
            }
        }
    }
    let allow_pmu_feedback = sorted
        .iter()
        .any(|&n| nodes[n].as_any().is::<crate::compiler::graph::nodes::Select>());
    if !allow_pmu_feedback {
        // Without a Select scan recurrence, routing a downstream stage out over
        // the network and back into pmu1 (slot 0) deadlocks the tile's own
        // passthrough FIFOs. Only Select recurrences may wrap back into PMU.
        for (idx, &ty) in sorted_types.iter().enumerate() {
            if ty == NodeType::PMU && pred_mask[idx] != 0 {
                return None;
            }
        }
    }
    fn finish(_nodes:&[Box<dyn Node>],slots:&[Option<usize>],sources:&HashMap<ChannelID,usize>,sinks:&HashMap<ChannelID,usize>,cuts:&[ChannelID],allow_pmu_feedback:bool)->Option<CommLayout>{
        let pos:HashMap<_,_>=slots.iter().enumerate().filter_map(|(p,n)|n.map(|n|(n,p+1))).collect();
        let mut channels:Vec<_>=sources.keys().chain(sinks.keys()).copied().collect();
        channels.sort();channels.dedup();
        let mut req=Vec::new();
        for ch in channels {
            match (sources.get(&ch),sinks.get(&ch)) {
                (Some(a),Some(b)) if pos[a]<pos[b] && !cuts.contains(&ch)=>req.push(LaneReq{ch,role:LaneRole::Internal,start:pos[a],end:pos[b]}),
                (a,b)=>{
                    if let Some(a)=a {req.push(LaneReq{ch,role:LaneRole::Out,start:pos[a],end:slots.len()+1});}
                    if let Some(b)=b {req.push(LaneReq{ch,role:LaneRole::In,start:0,end:pos[b]});}
                }
            }
        }
        let lanes=color_lane_requests(&req);
        if lanes.iter().any(|&p|p>=4){return None;}
        let mut l=CommLayout{input_lanes:HashMap::new(),output_lanes:HashMap::new(),local_inputs:HashMap::new(),local_outputs:HashMap::new(),routes:vec![],slots:slots.to_vec()};
        for (r,p) in req.iter().zip(lanes){match r.role {
            LaneRole::In=>{l.input_lanes.insert(r.ch,p);l.local_inputs.insert(r.ch,p);},
            LaneRole::Out=>{l.output_lanes.insert(r.ch,p);l.local_outputs.insert(r.ch,p);},
            LaneRole::Internal=>{l.local_inputs.insert(r.ch,p);l.local_outputs.insert(r.ch,p);},
        }}
        // At most one tile-wide recurrence stream uses the feedback link, and
        // only when the group contains a Select recurrence.
        let max_loopbacks = usize::from(allow_pmu_feedback);
        if l.input_lanes.keys().filter(|c|l.output_lanes.contains_key(c)).count()>max_loopbacks{return None;}
        Some(l)
    }
    #[allow(clippy::too_many_arguments)]
    fn place(nodes:&[Box<dyn Node>],ids:&[usize],sorted_types:&[NodeType],pred_mask:&[u32],types:&[NodeType],sources:&HashMap<ChannelID,usize>,sinks:&HashMap<ChannelID,usize>,cuts:&[ChannelID],allow_pmu_feedback:bool,slots:&mut Vec<Option<usize>>,placed_mask:u32,budget:&mut usize)->Option<CommLayout>{
        if *budget==0{return None;}*budget-=1;
        let placed_count = placed_mask.count_ones() as usize;
        if slots.len()==types.len(){return if placed_count==ids.len(){finish(nodes,slots,sources,sinks,cuts,allow_pmu_feedback)}else{None};}
        if ids.len()-placed_count>types.len()-slots.len(){return None;}
        let ty=types[slots.len()];
        for (idx, &n) in ids.iter().enumerate() {
            let bit = 1u32 << idx;
            if (placed_mask & bit) != 0 || sorted_types[idx] != ty {continue;}
            if (!allow_pmu_feedback || ty != NodeType::PMU) && (pred_mask[idx] & !placed_mask) != 0 {continue;}
            slots.push(Some(n));
            if let Some(l)=place(nodes,ids,sorted_types,pred_mask,types,sources,sinks,cuts,allow_pmu_feedback,slots,placed_mask | bit,budget){return Some(l);}
            slots.pop();
        }
        {slots.push(None);if let Some(l)=place(nodes,ids,sorted_types,pred_mask,types,sources,sinks,cuts,allow_pmu_feedback,slots,placed_mask,budget){return Some(l);}slots.pop();}
        None
    }
    place(nodes,&sorted,&sorted_types,&pred_mask,&types,&sources,&sinks,cuts,allow_pmu_feedback,&mut Vec::with_capacity(types.len()),0,&mut 20000)
}

/// Reorders a group's `node_ids` to match its ACTUAL fixed physical
/// pipeline stage sequence, per `nts` (the group's canonical role-type
/// sequence, e.g. `[PMU, Meta, Meta, Meta, ElementWise]` for a
/// PMU_3META_COMPUTE tile). See `Reconfigurable_PMU_3META_COMPUTE.bsv`:
/// pmu1/mu1/mu2/mu3/cu1 are wired as a FIXED 5-stage pipeline
/// (`internal_fifos[0]->pmu1->[1]->mu1->[2]->mu2->[3]->mu3->[4]->cu1->[5]`),
/// regardless of the order nodes were inserted into the group during
/// packing.
///
/// Callers can supply nodes in graph order rather than hardware stage order.
/// This buckets `node_ids` by `NodeType` (preserving each bucket's
/// relative order) and re-emits them in the order `nts` visits each type,
/// exactly mirroring how `packed_codegen.rs` pulls from per-type queues
/// (q_pmu/q_meta/q_cu/...) to fill the pmu1/mu1/mu2/mu3/cu1 template
/// fields. Every position-sensitive computation in `assign_ports` (which
/// port is "occupied" when, what a forward edge may safely reuse) must
/// agree with this same order, or it reasons about the wrong stage.
pub fn canonical_stage_order(
    nodes: &[Box<dyn Node>],
    node_ids: &[usize],
    nts: &[NodeType],
) -> Vec<usize> {
    if is_scan(nts) {return scan_layout(nodes,node_ids,&[]).expect("invalid scan pipeline").slots.into_iter().flatten().collect();}
    if is_comm(nts) {
        return node_ids.iter().copied().filter(|&n| matches!(node_to_nodetype(&nodes[n]),NodeType::Meta|NodeType::Collective))
            .chain(node_ids.iter().copied().filter(|&n| node_to_nodetype(&nodes[n])==NodeType::ElementWise)).collect();
    }
    let mut by_type: HashMap<NodeType, Vec<usize>> = HashMap::new();
    for &nid in node_ids {
        by_type.entry(node_to_nodetype(&nodes[nid])).or_default().push(nid);
    }
    let mut cursors: HashMap<NodeType, usize> = HashMap::new();
    let mut order = Vec::with_capacity(node_ids.len());
    for &t in nts {
        let cursor = cursors.entry(t).or_insert(0);
        if let Some(&nid) = by_type.get(&t).and_then(|b| b.get(*cursor)) {
            order.push(nid);
            *cursor += 1;
        }
    }
    assert_eq!(
        order.len(), node_ids.len(),
        "canonical_stage_order: {} of {} nodes in this group have a NodeType \
         not present in its template's role sequence {:?}",
        node_ids.len() - order.len(), node_ids.len(), nts,
    );
    order
}

pub struct PortAssignment {
    /// Channel -> the producer's chosen output-port lane.
    /// - Cross-group / backedge out edge: the producer group's output port
    ///   (used to index `targets[out_port]` in codegen).
    /// - Internal forward edge: the producer node's output lane (equal to the
    ///   consumer's input lane, since the value never leaves the tile).
    pub ch_to_port: HashMap<ChannelID, u32>,

    /// Channel -> (consumer_group_id, the consumer's chosen input-port lane).
    /// - Cross-group / backedge in edge: the consumer group's input port
    ///   (the lane the consumer reads from, i.e. its `input_idx`).
    /// - Internal forward edge: `(same_gid, internal lane)`, equal to
    ///   `ch_to_port`.
    ///
    /// For a cross-group edge the output-port lane (`ch_to_port`) and the
    /// input-port lane (`ch_to_dst`.1) are chosen INDEPENDENTLY. The
    /// interconnect routes `targets[out_port] = GlobalPortID{ dst_sid, pid }`
    /// with an arbitrary destination `pid`, so a value need not leave the
    /// source on the same port number it arrives on at the destination.
    /// Port assignment is therefore a purely *local*, per-group problem --
    /// there is no global coupling between the two endpoints of an edge.
    pub ch_to_dst: HashMap<ChannelID, (usize, u32)>,
}

/// Test one candidate group with the same stage ordering and lane allocator as
/// codegen. Everything outside the candidate is a boundary, regardless of how
/// those other nodes are packed. Unlike assign_ports, infeasibility is normal
/// here: packing can try another host rather than catching a panic.
pub fn group_fits_ports(
    nodes: &[Box<dyn Node>], node_ids: &[usize], types: &[NodeType], usable_ports: u32,
) -> bool {
    group_fits_ports_with_cuts(nodes, node_ids, types, usable_ports, &[])
}

/// Check a proposed boundary-buffer insertion without mutating the graph.
/// Cutting an internal edge makes two external lane lifetimes instead of one
/// internal lifetime. Multiple cuts are checked together, not independently.
pub fn group_fits_ports_with_cuts(
    nodes: &[Box<dyn Node>], node_ids: &[usize], types: &[NodeType], usable_ports: u32,
    cuts: &[ChannelID],
) -> bool {
    CandidatePortChecker::new(nodes).fits_with_cuts(node_ids, types, usable_ports, cuts)
}

enum TokenLoopInfo {
    InvalidPassthrough,
    Passthrough(ChannelID),
    Loop {
        t_out: ChannelID,
        t_in: ChannelID,
        direct_internal: bool,
        repeat_partners: Vec<(usize, usize)>,
    },
}

/// Candidate groups share an immutable graph. Build its channel incidence once;
/// only candidate membership and stage positions vary during packing search.
/// This retains the same lane requests and interval coloring as code generation.
pub(crate) struct CandidatePortChecker<'a> {
    nodes: &'a [Box<dyn Node>],
    node_types: Vec<NodeType>,
    raw_outputs: Vec<Vec<ChannelID>>,
    raw_inputs: Vec<Vec<ChannelID>>,
    out_edges: Vec<Vec<(ChannelID, usize)>>,
    in_edges: Vec<Vec<(ChannelID, usize)>>,
    token_loops: Vec<Option<TokenLoopInfo>>,
    token_buf: Vec<ChannelID>,
}

impl<'a> CandidatePortChecker<'a> {
    pub(crate) fn new(nodes: &'a [Box<dyn Node>]) -> Self {
        let mut producers: HashMap<ChannelID, usize> = HashMap::new();
        let mut consumers: HashMap<ChannelID, usize> = HashMap::new();
        let mut readers: HashMap<ChannelID, Vec<usize>> = HashMap::new();
        let mut raw_outputs: Vec<Vec<ChannelID>> = Vec::with_capacity(nodes.len());
        let mut raw_inputs: Vec<Vec<ChannelID>> = Vec::with_capacity(nodes.len());
        let mut node_types: Vec<NodeType> = Vec::with_capacity(nodes.len());
        let mut repeat_by_pair: HashMap<(ChannelID, ChannelID), Vec<(usize, usize)>> = HashMap::new();

        for (i, node) in nodes.iter().enumerate() {
            node_types.push(node_to_nodetype(node));
            let outs = node.get_outputs();
            let ins = node.get_inputs();
            for &ch in &outs {
                producers.insert(ch, i);
            }
            for &ch in &ins {
                consumers.insert(ch, i);
                readers.entry(ch).or_default().push(i);
            }
            if let Some(rs) = node.as_any().downcast_ref::<crate::compiler::graph::nodes::RepeatStatic>() {
                repeat_by_pair
                    .entry((rs.input, rs.output))
                    .or_default()
                    .push((i, rs.count));
            }
            raw_outputs.push(outs);
            raw_inputs.push(ins);
        }

        let mut out_edges = Vec::with_capacity(nodes.len());
        let mut in_edges = Vec::with_capacity(nodes.len());
        let mut token_loops = Vec::with_capacity(nodes.len());
        for (i, node) in nodes.iter().enumerate() {
            let oe = raw_outputs[i]
                .iter()
                .filter_map(|&ch| consumers.get(&ch).map(|&cidx| (ch, cidx)))
                .collect();
            let ie = raw_inputs[i]
                .iter()
                .filter_map(|&ch| producers.get(&ch).map(|&pidx| (ch, pidx)))
                .collect();
            out_edges.push(oe);
            in_edges.push(ie);

            let tinfo = if let Some(b) = node.as_any().downcast_ref::<crate::compiler::graph::nodes::Bufferize>() {
                if b.passthrough {
                    let closed = b.token_outputs.len() == 1 && b.token_requests == b.token_outputs;
                    let unobserved = closed
                        && readers
                            .get(&b.token_outputs[0])
                            .is_none_or(|rs| rs.iter().all(|&r| r == i));
                    if unobserved {
                        Some(TokenLoopInfo::Passthrough(b.token_outputs[0]))
                    } else {
                        Some(TokenLoopInfo::InvalidPassthrough)
                    }
                } else if b.token_outputs.len() == 1 && b.token_requests.len() == 1 {
                    let t_out = b.token_outputs[0];
                    let t_in = b.token_requests[0];
                    let direct_internal = t_out == t_in
                        && readers
                            .get(&t_out)
                            .is_none_or(|rs| rs.iter().all(|&r| nodes[r].get_id() == b.get_id()));
                    let repeat_partners = repeat_by_pair
                        .get(&(t_out, t_in))
                        .cloned()
                        .unwrap_or_default();
                    if direct_internal || !repeat_partners.is_empty() {
                        Some(TokenLoopInfo::Loop {
                            t_out,
                            t_in,
                            direct_internal,
                            repeat_partners,
                        })
                    } else {
                        None
                    }
                } else {
                    None
                }
            } else {
                None
            };
            token_loops.push(tinfo);
        }

        Self {
            nodes,
            node_types,
            raw_outputs,
            raw_inputs,
            out_edges,
            in_edges,
            token_loops,
            token_buf: Vec::new(),
        }
    }

    pub(crate) fn comm_layout_fast(&self, ids: &[usize], cuts: &[ChannelID]) -> Option<CommLayout> {
        let mut meta = Vec::new();
        let mut arith = Vec::new();
        for &n in ids {
            match self.node_types[n] {
                NodeType::Meta | NodeType::Collective => meta.push(n),
                NodeType::ElementWise => arith.push(n),
                _ => return None,
            }
        }
        if meta.len() > 10 || arith.len() > 2 { return None; }
        let mut sources = HashMap::new();
        let mut sinks = HashMap::new();
        let mut input_order = Vec::new();
        let mut output_order = Vec::new();
        let mut result = CommLayout {
            input_lanes: HashMap::new(),
            output_lanes: HashMap::new(),
            local_inputs: HashMap::new(),
            local_outputs: HashMap::new(),
            slots: vec![],
            routes: vec![None; 60],
        };
        for (slot, &n) in meta.iter().enumerate().chain(arith.iter().enumerate().map(|(s, n)| (s + 10, n))) {
            let ins = &self.raw_inputs[n];
            let outs = &self.raw_outputs[n];
            if ins.len() > 4 || outs.len() > 4 { return None; }
            for (lane, &ch) in ins.iter().enumerate() {
                if sinks.insert(ch, 12 + 4 * slot as u32 + lane as u32).is_some() { return None; }
                result.local_inputs.insert(ch, lane as u32);
                input_order.push(ch);
            }
            for (lane, &ch) in outs.iter().enumerate() {
                if sources.insert(ch, 12 + 4 * slot as u32 + lane as u32).is_some() { return None; }
                result.local_outputs.insert(ch, lane as u32);
                output_order.push(ch);
            }
        }
        for ch in input_order {
            let source = if !cuts.contains(&ch) && sources.contains_key(&ch) {
                sources[&ch]
            } else {
                let lane = result.input_lanes.len() as u32;
                result.input_lanes.insert(ch, lane);
                lane
            };
            result.routes[sinks[&ch] as usize] = Some(source);
        }
        for ch in output_order {
            if cuts.contains(&ch) || !sinks.contains_key(&ch) {
                let lane = result.output_lanes.len() as u32;
                if lane >= 12 { return None; }
                result.output_lanes.insert(ch, lane);
                result.routes[lane as usize] = Some(sources[&ch]);
            }
        }
        if result.input_lanes.len() > 12 { return None; }
        Some(result)
    }

    pub(crate) fn scan_layout_fast(&self, ids: &[usize], cuts: &[ChannelID]) -> Option<CommLayout> {
        let types = super::rewrites::scan_pmu::pipeline_types();
        if ids.len() > types.len() { return None; }
        let mut sorted = ids.to_vec();
        sorted.sort_unstable();
        let mut pmu_count = 0usize;
        let mut meta_count = 0usize;
        let mut ew_count = 0usize;
        let mut sorted_types = Vec::with_capacity(sorted.len());
        for &n in &sorted {
            let ty = self.node_types[n];
            match ty {
                NodeType::PMU => {
                    pmu_count += 1;
                    if pmu_count > 1 { return None; }
                }
                NodeType::Meta => {
                    meta_count += 1;
                    if meta_count > 8 { return None; }
                }
                NodeType::ElementWise => {
                    ew_count += 1;
                    if ew_count > 6 { return None; }
                }
                _ => return None,
            }
            sorted_types.push(ty);
        }
        let mut tokens = Vec::new();
        self.internal_tokens_into(&sorted, &mut tokens);
        let mut sources = HashMap::new();
        let mut sinks = HashMap::new();
        for &n in &sorted {
            for &ch in &self.raw_inputs[n] {
                if !tokens.contains(&ch) && sinks.insert(ch, n).is_some() { return None; }
            }
            for &ch in &self.raw_outputs[n] {
                if !tokens.contains(&ch) && sources.insert(ch, n).is_some() { return None; }
            }
        }
        let ext_in = sinks.keys().filter(|ch| !sources.contains_key(*ch) || cuts.contains(*ch)).count();
        if ext_in > 4 { return None; }
        let ext_out = sources.keys().filter(|ch| !sinks.contains_key(*ch) || cuts.contains(*ch)).count();
        if ext_out > 4 { return None; }
        let mut pred_mask: Vec<u32> = vec![0; sorted.len()];
        for (idx, &n) in sorted.iter().enumerate() {
            for c in &self.raw_inputs[n] {
                if !cuts.contains(c) {
                    if let Some(&p) = sources.get(c) {
                        if let Some(p_idx) = sorted.iter().position(|&x| x == p) {
                            pred_mask[idx] |= 1u32 << p_idx;
                        }
                    }
                }
            }
        }
        let allow_pmu_feedback = sorted
            .iter()
            .any(|&n| self.nodes[n].as_any().is::<crate::compiler::graph::nodes::Select>());
        if !allow_pmu_feedback {
            for (idx, &ty) in sorted_types.iter().enumerate() {
                if ty == NodeType::PMU && pred_mask[idx] != 0 {
                    return None;
                }
            }
        }
        fn finish(
            slots: &[Option<usize>],
            sources: &HashMap<ChannelID, usize>,
            sinks: &HashMap<ChannelID, usize>,
            cuts: &[ChannelID],
            allow_pmu_feedback: bool,
        ) -> Option<CommLayout> {
            let pos: HashMap<_, _> = slots.iter().enumerate().filter_map(|(p, n)| n.map(|n| (n, p + 1))).collect();
            let mut channels: Vec<_> = sources.keys().chain(sinks.keys()).copied().collect();
            channels.sort();
            channels.dedup();
            let mut req = Vec::with_capacity(channels.len());
            for ch in channels {
                match (sources.get(&ch), sinks.get(&ch)) {
                    (Some(a), Some(b)) if pos[a] < pos[b] && !cuts.contains(&ch) => {
                        req.push(LaneReq { ch, role: LaneRole::Internal, start: pos[a], end: pos[b] })
                    }
                    (a, b) => {
                        if let Some(a) = a {
                            req.push(LaneReq { ch, role: LaneRole::Out, start: pos[a], end: slots.len() + 1 });
                        }
                        if let Some(b) = b {
                            req.push(LaneReq { ch, role: LaneRole::In, start: 0, end: pos[b] });
                        }
                    }
                }
            }
            let lanes = color_lane_requests(&req);
            if lanes.iter().any(|&p| p >= 4) { return None; }
            let mut l = CommLayout {
                input_lanes: HashMap::new(),
                output_lanes: HashMap::new(),
                local_inputs: HashMap::new(),
                local_outputs: HashMap::new(),
                routes: vec![],
                slots: slots.to_vec(),
            };
            for (r, p) in req.iter().zip(lanes) {
                match r.role {
                    LaneRole::In => { l.input_lanes.insert(r.ch, p); l.local_inputs.insert(r.ch, p); }
                    LaneRole::Out => { l.output_lanes.insert(r.ch, p); l.local_outputs.insert(r.ch, p); }
                    LaneRole::Internal => { l.local_inputs.insert(r.ch, p); l.local_outputs.insert(r.ch, p); }
                }
            }
            let max_loopbacks = usize::from(allow_pmu_feedback);
            if l.input_lanes.keys().filter(|c| l.output_lanes.contains_key(c)).count() > max_loopbacks { return None; }
            Some(l)
        }
        #[allow(clippy::too_many_arguments)]
        fn place(
            ids: &[usize],
            sorted_types: &[NodeType],
            pred_mask: &[u32],
            types: &[NodeType],
            sources: &HashMap<ChannelID, usize>,
            sinks: &HashMap<ChannelID, usize>,
            cuts: &[ChannelID],
            allow_pmu_feedback: bool,
            slots: &mut Vec<Option<usize>>,
            placed_mask: u32,
            budget: &mut usize,
        ) -> Option<CommLayout> {
            if *budget == 0 { return None; }
            *budget -= 1;
            let placed_count = placed_mask.count_ones() as usize;
            if slots.len() == types.len() {
                return if placed_count == ids.len() { finish(slots, sources, sinks, cuts, allow_pmu_feedback) } else { None };
            }
            if ids.len() - placed_count > types.len() - slots.len() { return None; }
            let ty = types[slots.len()];
            for (idx, &n) in ids.iter().enumerate() {
                let bit = 1u32 << idx;
                if (placed_mask & bit) != 0 || sorted_types[idx] != ty { continue; }
                if (!allow_pmu_feedback || ty != NodeType::PMU) && (pred_mask[idx] & !placed_mask) != 0 { continue; }
                slots.push(Some(n));
                if let Some(l) = place(ids, sorted_types, pred_mask, types, sources, sinks, cuts, allow_pmu_feedback, slots, placed_mask | bit, budget) {
                    return Some(l);
                }
                slots.pop();
            }
            slots.push(None);
            if let Some(l) = place(ids, sorted_types, pred_mask, types, sources, sinks, cuts, allow_pmu_feedback, slots, placed_mask, budget) {
                return Some(l);
            }
            slots.pop();
            None
        }
        place(&sorted, &sorted_types, &pred_mask, &types, &sources, &sinks, cuts, allow_pmu_feedback, &mut Vec::with_capacity(types.len()), 0, &mut 20000)
    }

    /// Populate `out` with the exact same channel set as `internal_pmu_token_channels(nodes, node_ids)`.
    pub(crate) fn internal_tokens_into(&self, node_ids: &[usize], out: &mut Vec<ChannelID>) {
        out.clear();
        for &idx in node_ids {
            match &self.token_loops[idx] {
                None => {}
                Some(TokenLoopInfo::InvalidPassthrough) => {
                    panic!(
                        "passthrough PMU cannot expose a reference stream; expected an unobserved direct token self-loop"
                    );
                }
                Some(TokenLoopInfo::Passthrough(ch)) => {
                    if !out.contains(ch) {
                        out.push(*ch);
                    }
                }
                Some(TokenLoopInfo::Loop {
                    t_out,
                    t_in,
                    direct_internal,
                    repeat_partners,
                }) => {
                    let mut folded_repeat = 0u16;
                    if !repeat_partners.is_empty() {
                        for &cand in node_ids {
                            if let Some(&(_, count)) = repeat_partners.iter().find(|&&(r, _)| r == cand) {
                                folded_repeat = u16::try_from(count)
                                    .expect("PMU repeat count exceeds u16");
                                break;
                            }
                        }
                    }
                    if *direct_internal || folded_repeat > 0 {
                        if !out.contains(t_out) {
                            out.push(*t_out);
                        }
                        if !out.contains(t_in) {
                            out.push(*t_in);
                        }
                    }
                }
            }
        }
    }

    pub(crate) fn fits(&mut self, node_ids: &[usize], types: &[NodeType], usable_ports: u32) -> bool {
        self.fits_with_cuts(node_ids, types, usable_ports, &[])
    }

    /// Fast path when `order` is already in canonical stage order for a non-routed template.
    pub(crate) fn fits_ordered(&mut self, order: &[usize], usable_ports: u32) -> bool {
        self.fits_ordered_with_cuts(order, usable_ports, &[])
    }

    /// Read-only (`&self`) variant using a caller-supplied scratch buffer so
    /// multiple rayon worker threads can check port legality concurrently.
    pub(crate) fn fits_ordered_with_buf(
        &self,
        order: &[usize],
        usable_ports: u32,
        token_buf: &mut Vec<ChannelID>,
    ) -> bool {
        self.fits_ordered_with_cuts_buf(order, usable_ports, &[], token_buf)
    }

    fn fits_ordered_with_cuts(
        &mut self,
        order: &[usize],
        usable_ports: u32,
        cuts: &[ChannelID],
    ) -> bool {
        let mut tokens = std::mem::take(&mut self.token_buf);
        let ok = self.fits_ordered_with_cuts_buf(order, usable_ports, cuts, &mut tokens);
        self.token_buf = tokens;
        ok
    }

    fn fits_ordered_with_cuts_buf(
        &self,
        order: &[usize],
        usable_ports: u32,
        cuts: &[ChannelID],
        tokens: &mut Vec<ChannelID>,
    ) -> bool {
        let n = order.len();
        if n == 0 {
            return true;
        }
        // Reject fusing IO + non-passthrough Bufferize(repeat > 1) into IO_3META_PMU:
        // in placed DAM, ReconfigurableIO_3META_PMU fifo_context replay mis-stamps
        // stop tokens on repeated Bufferize chunks (e.g. st=4 instead of st=2 on
        // repeat 0). Keeping the Bufferize on a standalone PMU tile avoids the bug
        // without rebuilding node.so.
        if order.iter().any(|&nid| self.node_types[nid] == NodeType::IO) {
            for &nid in order {
                if self.node_types[nid] != NodeType::PMU {
                    continue;
                }
                if let Some(b) = self.nodes[nid]
                    .as_any()
                    .downcast_ref::<crate::compiler::graph::nodes::Bufferize>()
                {
                    if !b.passthrough {
                        let has_repeat_gt1 = b.self_loop_repeat > 1
                            || matches!(
                                &self.token_loops[nid],
                                Some(TokenLoopInfo::Loop { repeat_partners, .. })
                                if repeat_partners.iter().any(|&(rs_nid, cnt)| cnt > 1 && order.contains(&rs_nid))
                            );
                        if has_repeat_gt1 {
                            return false;
                        }
                    }
                }
            }
        }
        self.internal_tokens_into(order, tokens);
        let entry = 0usize;
        let exit = n + 1;
        let mut stack_diff = [0i32; 32];
        let mut heap_diff;
        let diff: &mut [i32] = if exit < stack_diff.len() {
            &mut stack_diff[..=exit]
        } else {
            heap_diff = vec![0i32; exit + 1];
            &mut heap_diff
        };

        for (pos, &nid) in order.iter().enumerate() {
            let ppos = pos + 1;
            for &(ch, cidx) in &self.out_edges[nid] {
                if tokens.contains(&ch) {
                    continue;
                }
                if let Some(cpos0) = order.iter().position(|&x| x == cidx) {
                    let cpos = cpos0 + 1;
                    if ppos < cpos && !cuts.contains(&ch) {
                        diff[ppos] += 1;
                        diff[cpos] -= 1;
                    } else {
                        diff[ppos] += 1;
                        diff[exit] -= 1;
                        diff[entry] += 1;
                        diff[cpos] -= 1;
                    }
                } else {
                    diff[ppos] += 1;
                    diff[exit] -= 1;
                }
            }
            for &(ch, pidx) in &self.in_edges[nid] {
                if tokens.contains(&ch) {
                    continue;
                }
                if order.contains(&pidx) {
                    continue;
                }
                diff[entry] += 1;
                diff[ppos] -= 1;
            }
        }

        let limit = usable_ports as i32;
        let mut active = 0i32;
        for &d in &diff[..=n] {
            active += d;
            if active > limit {
                return false;
            }
        }
        true
    }

    pub(crate) fn fits_with_cuts(&mut self, node_ids: &[usize], types: &[NodeType], usable_ports: u32,
                      cuts: &[ChannelID]) -> bool {
        if is_scan(types) { return self.scan_layout_fast(node_ids, cuts).is_some(); }
        if is_comm(types) { return self.comm_layout_fast(node_ids, cuts).is_some(); }
        let mut by_type: [Vec<usize>; 6] = Default::default();
        let nt_idx = |t: NodeType| -> usize {
            match t {
                NodeType::IO => 0,
                NodeType::PMU => 1,
                NodeType::Matmul => 2,
                NodeType::ElementWise => 3,
                NodeType::Meta => 4,
                NodeType::Collective => 5,
            }
        };
        for &nid in node_ids {
            by_type[nt_idx(self.node_types[nid])].push(nid);
        }
        let mut cursors = [0usize; 6];
        let mut order = Vec::with_capacity(node_ids.len());
        for &t in types {
            let ti = nt_idx(t);
            let c = cursors[ti];
            if let Some(&nid) = by_type[ti].get(c) {
                order.push(nid);
                cursors[ti] = c + 1;
            }
        }
        assert_eq!(
            order.len(), node_ids.len(),
            "canonical_stage_order: {} of {} nodes in this group have a NodeType \
             not present in its template's role sequence {:?}",
            node_ids.len() - order.len(), node_ids.len(), types,
        );
        self.fits_ordered_with_cuts(&order, usable_ports, cuts)
    }
}

#[cfg(test)]
fn full_graph_port_reference(
    nodes: &[Box<dyn Node>], node_ids: &[usize], types: &[NodeType], usable_ports: u32,
    cuts: &[ChannelID],
) -> bool {
    let order = canonical_stage_order(nodes, node_ids, types);
    let mut node_to_group: HashMap<usize, usize> = (0..nodes.len()).map(|i| (i, 1)).collect();
    let mut node_to_pos = HashMap::new();
    for (pos, &nid) in order.iter().enumerate() {
        node_to_group.insert(nid, 0);
        node_to_pos.insert(nid, pos);
    }
    let mut producers = HashMap::new();
    let mut consumers = HashMap::new();
    for (i, node) in nodes.iter().enumerate() {
        for ch in node.get_outputs() { producers.insert(ch, i); }
        for ch in node.get_inputs() { consumers.insert(ch, i); }
    }
    let mut reqs = lane_requests_for_group(nodes, 0, &order, &node_to_group,
        &node_to_pos, &producers, &consumers);
    for ch in cuts {
        if let Some(i) = reqs.iter().position(|r| r.ch == *ch && r.role == LaneRole::Internal) {
            let old = reqs.remove(i);
            reqs.push(LaneReq { ch: *ch, role: LaneRole::Out, start: old.start, end: order.len() + 1 });
            reqs.push(LaneReq { ch: *ch, role: LaneRole::In, start: 0, end: old.end });
        }
    }
    color_lane_requests(&reqs).iter().all(|&lane| lane < usable_ports)
}

/// What a lane is being used for within a single group.
#[derive(Clone, Copy, PartialEq)]
enum LaneRole {
    /// Value produced in this group that leaves it (cross-group out edge, or
    /// the outgoing half of a same-group backedge). Sets `ch_to_port`.
    Out,
    /// Value consumed in this group that entered it (cross-group in edge, or
    /// the incoming half of a same-group backedge). Sets `ch_to_dst`.
    In,
    /// Value produced and consumed inside this group on a single lane.
    /// Sets both `ch_to_port` and `ch_to_dst`.
    Internal,
}

/// A single lane-occupancy request within one group. The value occupies one
/// of the group's `k` FIFO lanes for the closed interval `[start, end]`
/// (measured in the group's canonical stage order). Two requests conflict iff
/// their intervals overlap (`s0 < e1 && s1 < e0`); touching endpoints do NOT
/// conflict, because a lane is freed exactly when its value is consumed and
/// may be reused from that stage on.
struct LaneReq {
    ch: ChannelID,
    role: LaneRole,
    start: usize,
    end: usize,
}

/// Build the lane-occupancy requests for a single group `gid`.
///
/// Positions are shifted into a coordinate system that separates the group's
/// static boundary *ports* from its internal pipeline stages: a real stage
/// position `p` in `0..n` maps to `p + 1`, leaving `entry = 0` strictly before
/// the first stage and `exit = n + 1` strictly after the last. Every cross-group
/// IN edge runs from `entry` to its consumer, and every OUT edge from its
/// producer to `exit`. Because all IN edges then share the `entry` point and all
/// OUT edges share the `exit` point, any two IN (resp. OUT) edges of a group
/// always overlap and are therefore forced onto DISTINCT input (resp. output)
/// ports. That is required: a group port routes to a single static destination
/// (`targets[out_port]`), so it can never be time-multiplexed between two edges
/// -- unlike an internal FIFO lane, which is freed the moment its value is
/// consumed and may be reused. Without this separation a producer sitting at the
/// group's last stage (in particular any singleton group, where `last == 0`)
/// would emit zero-length `[last, last]` OUT intervals that the strict overlap
/// test deems non-conflicting, silently collapsing a fan-out onto one port.
///
/// Each request is attributed to exactly the group where that lane physically
/// lives, so the requests of different groups are fully independent:
///   - internal forward edge (both endpoints in `gid`, producer before
///     consumer): one `Internal` request `[ppos, cpos]`, from the producer;
///   - same-group backedge (producer at/after consumer): an `Out` request
///     `[ppos, exit]` plus an `In` request `[entry, cpos]`, from the producer;
///   - cross-group out edge: one `Out` request `[ppos, exit]`, from the
///     producer;
///   - cross-group in edge: one `In` request `[entry, cpos]`, from the consumer.
/// (all positions in the shifted coordinate system described above.)
fn lane_requests_for_group(
    nodes: &[Box<dyn Node>],
    gid: usize,
    order: &[usize],
    node_to_group: &HashMap<usize, usize>,
    node_to_pos: &HashMap<usize, usize>,
    ch_producer: &HashMap<ChannelID, usize>,
    ch_consumer: &HashMap<ChannelID, usize>,
) -> Vec<LaneReq> {
    let mut reqs = Vec::new();
    let internal_tokens = internal_pmu_token_channels(nodes, order);
    if order.is_empty() {
        return reqs;
    }
    // Boundary points sit strictly outside the real stage range 1..=n.
    let n = order.len();
    let entry = 0usize;
    let exit = n + 1;

    for &nid in order {
        // Real stage position, shifted so entry (0) precedes every stage.
        let ppos = node_to_pos[&nid] + 1;

        // Outgoing edges: internal forward, backedge, or cross-group out.
        for ch in nodes[nid].get_outputs() {
            if internal_tokens.contains(&ch) { continue; }
            let Some(&cidx) = ch_consumer.get(&ch) else { continue; }; // sink output
            let Some(&cgid) = node_to_group.get(&cidx) else { continue; };
            if cgid == gid {
                let cpos = node_to_pos[&cidx] + 1;
                if ppos < cpos {
                    reqs.push(LaneReq { ch: ch.clone(), role: LaneRole::Internal, start: ppos, end: cpos });
                } else {
                    // Backedge: wraps from this activation's tail to the next
                    // activation's head. Out half survives to the output port,
                    // in half is live from the input port until consumed.
                    reqs.push(LaneReq { ch: ch.clone(), role: LaneRole::Out, start: ppos, end: exit });
                    reqs.push(LaneReq { ch: ch.clone(), role: LaneRole::In, start: entry, end: cpos });
                }
            } else {
                reqs.push(LaneReq { ch: ch.clone(), role: LaneRole::Out, start: ppos, end: exit });
            }
        }

        // Incoming edges: only CROSS-group ins are attributed here. Same-group
        // edges (internal/backedge) are already emitted from their producer's
        // output side above, so skip them to avoid double counting.
        for ch in nodes[nid].get_inputs() {
            if internal_tokens.contains(&ch) { continue; }
            let Some(&pidx) = ch_producer.get(&ch) else { continue; }; // external source
            if node_to_group.get(&pidx).copied() == Some(gid) {
                continue;
            }
            let cpos = node_to_pos[&nid] + 1;
            reqs.push(LaneReq { ch: ch.clone(), role: LaneRole::In, start: entry, end: cpos });
        }
    }

    reqs
}

/// Left-edge interval-graph coloring: assign each request a lane in `0..`,
/// reusing a lane as soon as its previous occupant's interval has ended.
/// Interval graphs are perfect, so greedy left-edge uses exactly the maximum
/// simultaneous overlap -- the true minimum number of lanes. Returns the lane
/// chosen per request (parallel to `reqs`).
fn color_lane_requests(reqs: &[LaneReq]) -> Vec<u32> {
    // Process in order of interval start (stable sort, so equal-start requests
    // keep their build order -- assignment is deterministic).
    let mut idx: Vec<usize> = (0..reqs.len()).collect();
    idx.sort_by(|&a, &b| {
        reqs[a].start.cmp(&reqs[b].start).then(reqs[a].end.cmp(&reqs[b].end))
    });

    let mut lane_end: Vec<usize> = Vec::new(); // per-lane end of last interval
    let mut out = vec![0u32; reqs.len()];

    for &i in &idx {
        let start = reqs[i].start;
        let end = reqs[i].end;
        // Lowest-numbered lane whose previous occupant is gone by `start`.
        let lane = (0..lane_end.len()).find(|&l| lane_end[l] <= start).unwrap_or_else(|| {
            lane_end.push(0);
            lane_end.len() - 1
        });
        lane_end[lane] = end;
        out[i] = lane as u32;
    }

    out
}

/// Verify the emitted assignment: within each group, no two distinct channels
/// sharing a lane may have overlapping liveness intervals -- i.e. no two
/// unrelated values are ever driven onto the same physical lane at overlapping
/// times. Runs unconditionally as part of the pass so a future regression is
/// caught immediately rather than silently miscompiled. This checks the lanes
/// actually emitted into `ch_to_port` (out/internal side) and `ch_to_dst`
/// (in side), so it covers group inputs as well as outputs and internals.
#[allow(dead_code)]
fn validate_port_intervals(
    nodes: &[Box<dyn Node>],
    groups: &[(String, Vec<usize>, Vec<NodeType>)],
    stage_order: &[Vec<usize>],
    ch_to_port: &HashMap<ChannelID, u32>,
    ch_to_dst: &HashMap<ChannelID, (usize, u32)>,
    ch_consumer: &HashMap<ChannelID, usize>,
    ch_producer: &HashMap<ChannelID, usize>,
    node_to_group: &HashMap<usize, usize>,
    node_to_pos: &HashMap<usize, usize>,
) {
    for (gid, order) in stage_order.iter().enumerate() {
        if is_routed(&groups[gid].2) {
            let c=routed_layout(nodes,&groups[gid].1,&groups[gid].2,&[]).expect("COMM route validation");
            for (ch,p) in c.output_lanes { assert_eq!(ch_to_port.get(&ch),Some(&p)); }
            for (ch,p) in c.input_lanes { assert_eq!(ch_to_dst.get(&ch),Some(&(gid,p))); }
            continue;
        }
        let gname = &groups[gid].0;
        let reqs = lane_requests_for_group(
            nodes, gid, order, node_to_group, node_to_pos, ch_producer, ch_consumer,
        );

        // (lane, start, end, ch), using the lane actually emitted for each role.
        let mut placed: Vec<(u32, usize, usize, ChannelID)> = Vec::with_capacity(reqs.len());
        for req in &reqs {
            let lane = match req.role {
                LaneRole::Out | LaneRole::Internal => *ch_to_port.get(&req.ch)
                    .expect("out/internal edge missing ch_to_port after assignment"),
                LaneRole::In => ch_to_dst.get(&req.ch)
                    .expect("in edge missing ch_to_dst after assignment").1,
            };
            placed.push((lane, req.start, req.end, req.ch.clone()));
        }

        for i in 0..placed.len() {
            for j in (i + 1)..placed.len() {
                let (l0, s0, e0, ref ch0) = placed[i];
                let (l1, s1, e1, ref ch1) = placed[j];
                if l0 != l1 { continue; }
                // The two halves of a backedge are the same channel and never
                // overlap; skip so they may legitimately share a lane.
                if ch0 == ch1 { continue; }
                if s0 < e1 && s1 < e0 {
                    panic!(
                        "port_assignment: group {} ({}) lane {} has overlapping channels \
                         {:?} [{}..{}] and {:?} [{}..{}] -- two unrelated values would be \
                         driven onto the same physical lane at overlapping times",
                        gid, gname, l0, ch0, s0, e0, ch1, s1, e1,
                    );
                }
            }
        }
    }
}

/// Assign a FIFO-lane / port number to every channel that occupies a lane in
/// some group.
///
/// The assignment is done INDEPENDENTLY per group by interval-graph coloring
/// of each group's lane-occupancy intervals. A cross-group edge's output-port
/// lane (at the producer) and input-port lane (at the consumer) are chosen by
/// the two groups separately and need not match -- the interconnect routes an
/// arbitrary `targets[out_port] -> GlobalPortID{ dst_sid, pid }`, so there is
/// no global coupling between the endpoints of an edge. This is strictly more
/// permissive than a shared-port scheme: any packing that admitted a shared
/// assignment still succeeds, and some that did not now do.
///
/// A group is infeasible only when its true maximum lane pressure exceeds
/// `usable_ports` (max simultaneously-live values > k). Such a group triggers
/// a panic identifying the group. Packing checks candidates before reaching
/// this whole-graph validation.
pub fn assign_ports(
    nodes: &[Box<dyn Node>],
    groups: &[(String, Vec<usize>, Vec<NodeType>)],
    usable_ports: u32, // e.g. 4
) -> PortAssignment {
    assert!(usable_ports > 0, "usable_ports must be > 0");
    let k = usable_ports;
    let n_nodes = nodes.len();
    let checker = CandidatePortChecker::new(nodes);

    // node -> group id (dense)
    let mut node_to_group = vec![usize::MAX; n_nodes];
    for (gid, (_, node_ids, _)) in groups.iter().enumerate() {
        for &nid in node_ids {
            node_to_group[nid] = gid;
        }
    }

    // Channel -> consumer (single-consumer enforced) & producer (single-producer enforced)
    let mut ch_consumer: HashMap<ChannelID, usize> = HashMap::with_capacity(n_nodes * 2);
    for (i, ins) in checker.raw_inputs.iter().enumerate() {
        for &ch in ins {
            if ch_consumer.insert(ch, i).is_some() {
                panic!(
                    "Channel {:?} has multiple consumers; expected single-consumer graph.",
                    ch
                );
            }
        }
    }
    let mut ch_producer: HashMap<ChannelID, usize> = HashMap::with_capacity(n_nodes * 2);
    for (i, outs) in checker.raw_outputs.iter().enumerate() {
        for &ch in outs {
            if ch_producer.insert(ch, i).is_some() {
                panic!(
                    "Channel {:?} has multiple producers; expected single-producer graph.",
                    ch
                );
            }
        }
    }

    // Each group's node_ids reordered to match its actual fixed hardware
    // pipeline stage sequence, caching scan_layout_fast so we never run it 3x.
    let nt_idx = |t: NodeType| -> usize {
        match t {
            NodeType::IO => 0,
            NodeType::PMU => 1,
            NodeType::Matmul => 2,
            NodeType::ElementWise => 3,
            NodeType::Meta => 4,
            NodeType::Collective => 5,
        }
    };
    let mut stage_order: Vec<Vec<usize>> = Vec::with_capacity(groups.len());
    let mut routed_layouts: Vec<Option<CommLayout>> = Vec::with_capacity(groups.len());
    let mut is_group_comm: Vec<bool> = Vec::with_capacity(groups.len());
    let mut is_group_scan: Vec<bool> = Vec::with_capacity(groups.len());
    for (_, node_ids, nts) in groups {
        let scan = is_scan(nts);
        let comm = !scan && is_comm(nts);
        is_group_scan.push(scan);
        is_group_comm.push(comm);
        if scan {
            let layout = checker
                .scan_layout_fast(node_ids, &[])
                .expect("invalid scan pipeline");
            stage_order.push(layout.slots.iter().flatten().copied().collect());
            routed_layouts.push(Some(layout));
        } else if comm {
            let order: Vec<usize> = node_ids
                .iter()
                .copied()
                .filter(|&n| matches!(checker.node_types[n], NodeType::Meta | NodeType::Collective))
                .chain(
                    node_ids
                        .iter()
                        .copied()
                        .filter(|&n| checker.node_types[n] == NodeType::ElementWise),
                )
                .collect();
            stage_order.push(order);
            routed_layouts.push(None);
        } else {
            let mut by_type: [Vec<usize>; 6] = Default::default();
            for &nid in node_ids {
                by_type[nt_idx(checker.node_types[nid])].push(nid);
            }
            let mut cursors = [0usize; 6];
            let mut order = Vec::with_capacity(node_ids.len());
            for &t in nts {
                let ti = nt_idx(t);
                let c = cursors[ti];
                if let Some(&nid) = by_type[ti].get(c) {
                    order.push(nid);
                    cursors[ti] = c + 1;
                }
            }
            assert_eq!(
                order.len(),
                node_ids.len(),
                "canonical_stage_order: {} of {} nodes in this group have a NodeType \
                 not present in its template's role sequence {:?}",
                node_ids.len() - order.len(),
                node_ids.len(),
                nts,
            );
            stage_order.push(order);
            routed_layouts.push(None);
        }
    }

    // node -> position in its group's stage order (dense)
    let mut node_to_pos = vec![0usize; n_nodes];
    for order in &stage_order {
        for (pos, &nid) in order.iter().enumerate() {
            node_to_pos[nid] = pos;
        }
    }

    // Degree cap check for group ports (both in/out) against k.
    let mut token_buf = Vec::new();
    {
        let mut deg_out = vec![0usize; groups.len()];
        let mut deg_in = vec![0usize; groups.len()];
        let mut internal_tokens: std::collections::HashSet<ChannelID> = std::collections::HashSet::new();
        for (_, ids, _) in groups {
            checker.internal_tokens_into(ids, &mut token_buf);
            internal_tokens.extend(token_buf.iter().copied());
        }
        for pidx in 0..n_nodes {
            let pgid = node_to_group[pidx];
            if pgid == usize::MAX { continue; }
            for &(ch, cidx) in &checker.out_edges[pidx] {
                if internal_tokens.contains(&ch) { continue; }
                let cgid = node_to_group[cidx];
                if cgid == usize::MAX { continue; }
                if pgid != cgid {
                    deg_out[pgid] += 1;
                    deg_in[cgid] += 1;
                } else {
                    let ppos = node_to_pos[pidx];
                    let cpos = node_to_pos[cidx];
                    if ppos >= cpos && !is_group_comm[pgid] {
                        deg_out[pgid] += 1;
                        deg_in[cgid] += 1;
                    }
                }
            }
        }
        if std::env::var("HWSIM_PORT_DIAG").is_ok() {
            for g in 0..groups.len() {
                if deg_out[g] > k as usize || deg_in[g] > k as usize {
                    eprintln!("[port-diag] group {g} in={} out={} nodes:", deg_in[g], deg_out[g]);
                    for (pidx, n) in nodes.iter().enumerate() {
                        if node_to_group[pidx] == g {
                            eprintln!("[port-diag]    node {pidx} {:?}", n);
                        }
                    }
                }
            }
        }
        for g in 0..groups.len() {
            let k = if is_group_comm[g] { 12 } else { k };
            assert!(
                deg_out[g] <= k as usize,
                "group {} out-degree {} exceeds usable_ports={}",
                g, deg_out[g], k
            );
            assert!(
                deg_in[g] <= k as usize,
                "group {} in-degree {} exceeds usable_ports={}",
                g, deg_in[g], k
            );
        }
    }

    // Independent, per-group lane assignment.
    let mut ch_to_port: HashMap<ChannelID, u32> = HashMap::with_capacity(ch_producer.len());
    let mut ch_to_dst: HashMap<ChannelID, (usize, u32)> = HashMap::with_capacity(ch_consumer.len());
    let mut all_reqs: Vec<Vec<LaneReq>> = Vec::with_capacity(groups.len());

    for gid in 0..groups.len() {
        if is_group_scan[gid] || is_group_comm[gid] {
            if is_group_comm[gid] {
                let layout = checker
                    .comm_layout_fast(&groups[gid].1, &[])
                    .expect("invalid COMM route layout");
                routed_layouts[gid] = Some(layout);
            }
            let layout = routed_layouts[gid].as_ref().unwrap();
            for (&ch, &lane) in &layout.output_lanes {
                ch_to_port.insert(ch, lane);
            }
            for (&ch, &lane) in &layout.input_lanes {
                ch_to_dst.insert(ch, (gid, lane));
            }
            all_reqs.push(Vec::new());
            continue;
        }
        let order = &stage_order[gid];
        let mut reqs = Vec::new();
        if !order.is_empty() {
            checker.internal_tokens_into(order, &mut token_buf);
            let n = order.len();
            let entry = 0usize;
            let exit = n + 1;
            for &nid in order {
                let ppos = node_to_pos[nid] + 1;
                for &(ch, cidx) in &checker.out_edges[nid] {
                    if token_buf.contains(&ch) { continue; }
                    let cgid = node_to_group[cidx];
                    if cgid == usize::MAX { continue; }
                    if cgid == gid {
                        let cpos = node_to_pos[cidx] + 1;
                        if ppos < cpos {
                            reqs.push(LaneReq { ch, role: LaneRole::Internal, start: ppos, end: cpos });
                        } else {
                            reqs.push(LaneReq { ch, role: LaneRole::Out, start: ppos, end: exit });
                            reqs.push(LaneReq { ch, role: LaneRole::In, start: entry, end: cpos });
                        }
                    } else {
                        reqs.push(LaneReq { ch, role: LaneRole::Out, start: ppos, end: exit });
                    }
                }
                for &(ch, pidx) in &checker.in_edges[nid] {
                    if token_buf.contains(&ch) { continue; }
                    if node_to_group[pidx] == gid { continue; }
                    let cpos = node_to_pos[nid] + 1;
                    reqs.push(LaneReq { ch, role: LaneRole::In, start: entry, end: cpos });
                }
            }
        }
        let lanes = color_lane_requests(&reqs);

        for (req, &lane) in reqs.iter().zip(lanes.iter()) {
            assert!(
                lane < k,
                "group {} exceeded usable_ports={} during lane assignment \
                 (needs at least {} simultaneously-live lanes)",
                gid, k, lane + 1,
            );
            match req.role {
                LaneRole::Out => {
                    ch_to_port.insert(req.ch, lane);
                }
                LaneRole::In => {
                    ch_to_dst.insert(req.ch, (gid, lane));
                }
                LaneRole::Internal => {
                    ch_to_port.insert(req.ch, lane);
                    ch_to_dst.insert(req.ch, (gid, lane));
                }
            }
        }
        all_reqs.push(reqs);
    }

    // Validate emitted intervals without recomputing layouts or lane requests.
    for gid in 0..groups.len() {
        if let Some(c) = &routed_layouts[gid] {
            for (&ch, &p) in &c.output_lanes { assert_eq!(ch_to_port.get(&ch), Some(&p)); }
            for (&ch, &p) in &c.input_lanes { assert_eq!(ch_to_dst.get(&ch), Some(&(gid, p))); }
            continue;
        }
        let gname = &groups[gid].0;
        let reqs = &all_reqs[gid];
        let mut placed: Vec<(u32, usize, usize, ChannelID)> = Vec::with_capacity(reqs.len());
        for req in reqs {
            let lane = match req.role {
                LaneRole::Out | LaneRole::Internal => *ch_to_port.get(&req.ch)
                    .expect("out/internal edge missing ch_to_port after assignment"),
                LaneRole::In => ch_to_dst.get(&req.ch)
                    .expect("in edge missing ch_to_dst after assignment").1,
            };
            placed.push((lane, req.start, req.end, req.ch));
        }
        for i in 0..placed.len() {
            for j in (i + 1)..placed.len() {
                let (l0, s0, e0, ch0) = placed[i];
                let (l1, s1, e1, ch1) = placed[j];
                if l0 != l1 { continue; }
                if ch0 == ch1 { continue; }
                if s0 < e1 && s1 < e0 {
                    panic!(
                        "port_assignment: group {} ({}) lane {} has overlapping channels \
                         {:?} [{}..{}] and {:?} [{}..{}] -- two unrelated values would be \
                         driven onto the same physical lane at overlapping times",
                        gid, gname, l0, ch0, s0, e0, ch1, s1, e1,
                    );
                }
            }
        }
    }

    PortAssignment { ch_to_port, ch_to_dst }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::compiler::graph::{nodes, tile::SymTileDim};

    #[test]
    fn comm_routes_twelve_lanes_and_rejects_slot_or_endpoint_overflow() {
        let mut graph:Vec<Box<dyn Node>>=Vec::new();
        // Ten metadata slots, two of which expose two outputs: twelve lanes.
        for i in 0..10 {
            let outputs=(0..if i<2 {2} else {1}).map(|_|ChannelID::new()).collect();
            graph.push(Box::new(nodes::Broadcast::new(ChannelID::new(),outputs)));
        }
        let ids:Vec<_>=(0..10).collect();
        let c=comm_layout(&graph,&ids,&[]).unwrap();
        assert_eq!(c.output_lanes.len(),12); assert_eq!(c.input_lanes.len(),10);
        let types=[vec![NodeType::Collective;10],vec![NodeType::ElementWise;2]].concat();
        let groups=vec![("COMM".into(),ids.clone(),types.clone())];
        let p=assign_ports(&graph,&groups,4);
        assert_eq!(p.ch_to_port.values().copied().max(),Some(11));
        graph.push(Box::new(nodes::Broadcast::new(ChannelID::new(),vec![ChannelID::new()])));
        assert!(comm_layout(&graph,&(0..11).collect::<Vec<_>>(),&[]).is_none());
        graph[2]=Box::new(nodes::Broadcast::new(ChannelID::new(),vec![ChannelID::new(),ChannelID::new()]));
        assert!(comm_layout(&graph,&ids,&[]).is_none());
    }

    #[test]
    fn comm_internal_routes_are_not_pipeline_lanes() {
        let a=ChannelID::new(); let b=ChannelID::new(); let c=ChannelID::new();
        // Consumer deliberately precedes producer in slot order.
        let graph:Vec<Box<dyn Node>>=vec![
            Box::new(nodes::Broadcast::new(b,vec![c])),
            Box::new(nodes::Broadcast::new(a,vec![b]))];
        let layout=comm_layout(&graph,&[0,1],&[]).unwrap();
        assert_eq!(layout.routes[12],Some(16));
        assert_eq!(layout.input_lanes.len(),1); assert_eq!(layout.output_lanes.len(),1);
        let cut=comm_layout(&graph,&[0,1],&[b]).unwrap();
        assert_eq!(cut.input_lanes.len(),2); assert_eq!(cut.output_lanes.len(),2);
    }

    /// A singleton group whose only node fans out to two consumers in two
    /// different groups must give those two out edges DISTINCT output ports.
    /// The producer is the sole node (last stage == pos 0), so both out edges
    /// have the zero-length liveness interval [0,0]; the interval coloring must
    /// still separate them, because `targets[out_port]` is a single static
    /// destination and cannot route one output port to two groups.
    #[test]
    fn fanout_from_singleton_group_gets_distinct_output_ports() {
        let src = dam::channel::ChannelID::new();
        let ch_a = dam::channel::ChannelID::new();
        let ch_b = dam::channel::ChannelID::new();
        let out_a = dam::channel::ChannelID::new();
        let out_b = dam::channel::ChannelID::new();

        let tile = [SymTileDim::Static(16), SymTileDim::Static(16)];

        // Node 0: producer with two outputs (fan-out) -> Meta
        let producer = nodes::Rotate::new_with_tile_size(src, vec![ch_a, ch_b], None, tile.clone());
        // Node 1 / 2: the two consumers, each in its own group -> PMU
        let cons_a = nodes::Bufferize::new_with_tile_size(ch_a, out_a, 0, tile.clone());
        let cons_b = nodes::Bufferize::new_with_tile_size(ch_b, out_b, 0, tile.clone());

        let nodes_vec: Vec<Box<dyn Node>> = vec![
            Box::new(producer),
            Box::new(cons_a),
            Box::new(cons_b),
        ];

        let groups = vec![
            ("PROD".to_string(), vec![0], vec![NodeType::Meta]),
            ("CONS_A".to_string(), vec![1], vec![NodeType::PMU]),
            ("CONS_B".to_string(), vec![2], vec![NodeType::PMU]),
        ];

        let pa = assign_ports(&nodes_vec, &groups, 4);

        let pa_port = pa.ch_to_port.get(&ch_a).copied();
        let pb_port = pa.ch_to_port.get(&ch_b).copied();
        assert!(
            pa_port.is_some() && pb_port.is_some(),
            "both fan-out edges must be assigned an output port",
        );
        assert_ne!(
            pa_port, pb_port,
            "fan-out edges from a singleton group must get DISTINCT output ports \
             (got {:?} and {:?}); targets[out_port] holds a single static destination",
            pa_port, pb_port,
        );
    }
    #[test]
    fn cached_candidate_ports_match_full_graph_checks_and_reset_membership() {
        use rand::{Rng, SeedableRng, seq::SliceRandom};
        let mut rng = rand::rngs::StdRng::seed_from_u64(17);
        let tile = [SymTileDim::Static(16), SymTileDim::Static(16)];
        for _ in 0..8 {
            let inputs: Vec<_> = (0..12).map(|_| ChannelID::new()).collect();
            let mut outputs = vec![Vec::new(); 12];
            for &input in &inputs {
                let producer = rng.gen_range(0..14);
                if producer < 12 { outputs[producer].push(input); }
            }
            // Include unused sink outputs as well as external inputs, cycles,
            // fanouts, and forward/internal edges in arbitrary stage orders.
            for output in &mut outputs { output.push(ChannelID::new()); }
            let graph: Vec<Box<dyn Node>> = inputs.iter().enumerate().map(|(i, &input)|
                Box::new(nodes::Rotate::new_with_tile_size(input, outputs[i].clone(), None, tile.clone()))
                    as Box<dyn Node>).collect();
            let mut checker = CandidatePortChecker::new(&graph);
            for _ in 0..128 {
                let mut ids: Vec<_> = (0..12).collect();
                ids.shuffle(&mut rng);
                ids.truncate(rng.gen_range(0..=6));
                let types = vec![NodeType::Meta; ids.len()];
                let cuts = vec![inputs[rng.gen_range(0..12)], inputs[rng.gen_range(0..12)]];
                for ports in 0..=5 {
                    for cut in [&[][..], &cuts[..]] {
                        assert_eq!(checker.fits_with_cuts(&ids, &types, ports, cut),
                            full_graph_port_reference(&graph, &ids, &types, ports, cut),
                            "candidate={ids:?}, ports={ports}, cuts={cut:?}");
                    }
                }
                assert!(checker.node_to_group.values().all(|&group| group == 1));
            }
        }
    }

    #[test]
    #[ignore = "packing port-check microbenchmark"]
    fn benchmark_cached_candidate_port_checks() {
        let channels: Vec<_> = (0..=5000).map(|_| ChannelID::new()).collect();
        let tile = [SymTileDim::Static(16), SymTileDim::Static(16)];
        let graph: Vec<Box<dyn Node>> = (0..5000).map(|i|
            Box::new(nodes::Rotate::new_with_tile_size(channels[i], vec![channels[i+1]], None, tile.clone()))
                as Box<dyn Node>).collect();
        let candidates: Vec<_> = (0..256).map(|i| {
            let start = (i * 19) % 4996;
            (start..start+4).collect::<Vec<_>>()
        }).collect();
        let types = vec![NodeType::Meta; 4];
        let start = std::time::Instant::now();
        let expected: Vec<_> = candidates.iter().map(|ids|
            full_graph_port_reference(&graph, ids, &types, 4, &[])).collect();
        let full_seconds = start.elapsed().as_secs_f64();
        let start = std::time::Instant::now();
        let mut checker = CandidatePortChecker::new(&graph);
        let actual: Vec<_> = candidates.iter().map(|ids| checker.fits(ids, &types, 4)).collect();
        let cached_seconds = start.elapsed().as_secs_f64();
        assert_eq!(actual, expected);
        println!("PORT_CHECK_BENCH nodes=5000 candidates=256 full_seconds={full_seconds:.6} cached_seconds={cached_seconds:.6}");
    }

}
