//! Canonicalize closed static operand replay before packing can separate it.
//! The PMU owns the repeat count and its token edge becomes an internal self-loop.
use crate::compiler::graph::nodes::{Bufferize, EdgeID, Node, RepeatStatic};
use std::collections::{HashMap, HashSet};

pub fn fold_static_token_loops(mut nodes: Vec<Box<dyn Node>>) -> Vec<Box<dyn Node>> {
    let mut consumers: HashMap<EdgeID, Vec<usize>> = HashMap::new();
    let mut producers: HashMap<EdgeID, Vec<usize>> = HashMap::new();
    for (i, node) in nodes.iter().enumerate() {
        for edge in node.get_inputs() {
            consumers.entry(edge).or_default().push(i);
        }
        for edge in node.get_outputs() {
            producers.entry(edge).or_default().push(i);
        }
    }
    let sole = |map: &HashMap<EdgeID, Vec<usize>>, edge: EdgeID, i: usize| {
        map.get(&edge)
            .is_some_and(|indices| indices.as_slice() == [i])
    };
    // A unique placement tag imposes no relation. A shared repeat tag must
    // survive unless the buffer already carries the same constraint.
    let mut placement_uses = HashMap::new();
    for node in &nodes {
        if let Some(group) = node.get_meta().placement_group {
            *placement_uses.entry(group).or_insert(0usize) += 1;
        }
    }
    let mut folds = Vec::new();
    for (bi, node) in nodes.iter().enumerate() {
        let Some(b) = node.as_any().downcast_ref::<Bufferize>() else {
            continue;
        };
        if b.self_loop_repeat != 0
            || b.token_outputs.len() != 1
            || b.token_requests.len() != 1
            || b.data_inputs.len() != 1
            || b.data_outputs.len() != 1
            || b.accum_rank.is_some()
            || b.accum_fn.is_some()
            || b.retile.is_some()
            || b.parallel_reorder.is_some()
            || b.retile_tile_dims.is_some()
            || b.transpose
            || !b.permute.is_empty()
        {
            continue;
        }
        let token = b.token_outputs[0];
        let request = b.token_requests[0];
        let Some(indices) = consumers.get(&token) else {
            continue;
        };
        if indices.len() != 1 {
            continue;
        }
        let ri = indices[0];
        let Some(r) = nodes[ri].as_any().downcast_ref::<RepeatStatic>() else {
            continue;
        };
        if r.input != token
            || r.output != request
            || !(if b.passthrough { r.count == 1 } else { (2..=usize::from(u16::MAX)).contains(&r.count) })
            || !sole(&consumers, request, bi)
            || !sole(&producers, token, bi)
            || !sole(&producers, request, ri)
            || r.meta.context != b.meta.context
            || r.meta.chiplet_placement != b.meta.chiplet_placement
            || (!b.passthrough && r.meta.placement_group != b.meta.placement_group
                && r.meta
                    .placement_group
                    .is_some_and(|group| placement_uses[&group] > 1))
        {
            continue;
        }
        folds.push((bi, ri, u16::try_from(r.count).expect("validated repeat count")));
    }
    let mut removed = HashSet::new();
    for (bi, ri, count) in folds {
        let b = nodes[bi].as_any_mut().downcast_mut::<Bufferize>().unwrap();
        // Passthrough never emits references. Leaving its singleton replay
        // node in the packed graph strands that meta unit forever, even after
        // all tensor outputs finish. The downtiler materializes its stop-axis
        // effect on the data path; the reference node is therefore unused.
        b.self_loop_repeat = if b.passthrough { 0 } else { count };
        b.token_requests[0] = b.token_outputs[0];
        removed.insert(ri);
    }
    println!(
        "FoldStaticTokenLoops: folded {} closed operand replay loops before packing",
        removed.len()
    );
    nodes
        .into_iter()
        .enumerate()
        .filter_map(|(i, n)| if removed.contains(&i) { None } else { Some(n) })
        .collect()
}
