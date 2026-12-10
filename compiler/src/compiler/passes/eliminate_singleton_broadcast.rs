//! Eliminates `Broadcast` nodes that end up with at most one *live*
//! (consumed) output edge.
//!
//! A `Broadcast` with exactly one live output is definitionally an identity
//! passthrough — nothing about it changes the data that flows through. On
//! the real elasticy hardware fabric it is also pure overhead: `mkBroadcast`
//! (`hardware/src/SCU/Operators/Broadcast.bsv`) will not accept a new input
//! until *every* active output port has been dequeued, so with only one
//! active port that's a completely transparent wait for a hop that does
//! nothing. A `Broadcast` with *zero* live outputs is simply dead code. In
//! both cases the node costs a real tile for zero benefit, so this pass
//! deletes it and rewires its sole surviving consumer (if any) directly to
//! the `Broadcast`'s own producer edge. Distributed-tree injection anchors are
//! retained so their original tile co-location constraints are not erased.
//!
//! # When to run
//!
//! After [`crate::compiler::passes::broadcast_to_tree::BroadcastToTreePass`] —
//! the last pass that restructures `Broadcast` fan-out (splitting one
//! n-ary `Broadcast` into a tree of narrower ones) — so this pass sees the
//! *final* shape of every `Broadcast` and doesn't get bypassed by a later
//! pass that assumes a `Broadcast` still has >= 2 consumers. Run before
//! packing so an eliminated `Broadcast` never reserves a tile.
//!
//! # Algorithm
//!
//! Iterates to a fixed point (removing one singleton `Broadcast` can both
//! (a) chain into another `Broadcast` immediately upstream/downstream in
//! the same pass, and (b) drop an output of some *other* `Broadcast` from
//! "live" to "dead", making that one newly eligible too):
//!
//! 1. Compute the set of edges consumed by *some* node's `get_inputs()`.
//! 2. For each `Broadcast`, count how many of its own `outputs` are in that
//!    consumed set. If <= 1, mark it dead and (if it had exactly one live
//!    output) record `live_output -> broadcast.input` as a rewrite.
//! 3. Resolve rewrites transitively (a straight-line chain of singleton
//!    `Broadcast`s can all be marked dead in the same batch), then apply
//!    each surviving node's `rewrite_source` once per matching input.
//! 4. Drop the dead nodes and repeat until nothing changes.

use std::collections::{HashMap, HashSet};

use crate::compiler::graph::nodes::{Broadcast, EdgeID, Node, NodeID};

pub struct EliminateSingletonBroadcastPass;

impl EliminateSingletonBroadcastPass {
    pub fn run(mut nodes: Vec<Box<dyn Node>>) -> Vec<Box<dyn Node>> {
        let before = nodes.len();
        loop {
            let consumed: HashSet<EdgeID> = nodes.iter().flat_map(|n| n.get_inputs()).collect();

            // `old (still-live) output edge` -> `edge its sole consumer
            // should read instead` (the Broadcast's own input/producer edge).
            let mut rewrite_edges: HashMap<EdgeID, EdgeID> = HashMap::new();
            let mut dead_ids: HashSet<NodeID> = HashSet::new();

            for n in nodes.iter() {
                if let Some(bc) = n.as_any().downcast_ref::<Broadcast>() {
                    let live: Vec<EdgeID> = bc
                        .outputs
                        .iter()
                        .copied()
                        .filter(|o| consumed.contains(o))
                        .collect();
                    // A live root may now only inject into a distributed receiver tree.
                    // Retain its explicit cross-context tile pin even though it has one output.
                    if live.len() == 1 && bc.routing_anchor { continue; }
                    if live.len() <= 1 {
                        dead_ids.insert(bc.id);
                        if let Some(only_live) = live.first() {
                            rewrite_edges.insert(*only_live, bc.input);
                        }
                    }
                }
            }

            if dead_ids.is_empty() {
                break;
            }

            for n in nodes.iter_mut() {
                for old_input in n.get_inputs() {
                    if let Some(direct) = rewrite_edges.get(&old_input) {
                        let resolved = resolve_rewrite(*direct, &rewrite_edges);
                        let ok = n.rewrite_source(old_input, vec![resolved]);
                        assert!(
                            ok,
                            "EliminateSingletonBroadcastPass: node {:?} claims to consume \
                             edge {:?} (via get_inputs) but rejected the rewrite to {:?}",
                            n, old_input, resolved
                        );
                    }
                }
            }

            nodes.retain(|n| {
                n.as_any()
                    .downcast_ref::<Broadcast>()
                    .map(|b| !dead_ids.contains(&b.id))
                    .unwrap_or(true)
            });
        }
        let removed = before - nodes.len();
        if removed > 0 {
            println!("EliminateSingletonBroadcastPass: removed {removed} Broadcast node(s) with <= 1 live consumer");
        }
        nodes
    }
}

/// Chases a chain of `old_output -> producer_edge` rewrites (as can arise
/// from a straight-line run of singleton `Broadcast`s collapsed in the same
/// batch) to its final source edge. Guards against a malformed/cyclic map
/// by tracking visited edges rather than looping forever.
fn resolve_rewrite(mut edge: EdgeID, rewrite_edges: &HashMap<EdgeID, EdgeID>) -> EdgeID {
    let mut seen: HashSet<EdgeID> = HashSet::new();
    while let Some(next) = rewrite_edges.get(&edge) {
        if !seen.insert(edge) {
            break;
        }
        edge = *next;
    }
    edge
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::compiler::graph::nodes::{Concatenate, Printer};

    /// `Broadcast` feeding exactly one real consumer: the pass must delete
    /// the `Broadcast` and rewire the consumer straight to the producer edge.
    #[test]
    fn single_consumer_broadcast_is_eliminated_and_rewired() {
        let producer_out = EdgeID::new();
        let bc_out = EdgeID::new();

        let mut bc = Broadcast::new(producer_out, vec![bc_out]);
        // Ordinary protobuf color/co-location metadata is not a routing anchor.
        bc.meta.placement_group = Some(42);
        let consumer = Printer::new(bc_out);

        let nodes: Vec<Box<dyn Node>> = vec![Box::new(bc), Box::new(consumer)];
        let out = EliminateSingletonBroadcastPass::run(nodes);

        assert_eq!(out.len(), 1, "Broadcast should have been removed");
        assert!(
            out.iter().all(|n| n.as_any().downcast_ref::<Broadcast>().is_none()),
            "no Broadcast should remain"
        );
        let printer = out[0]
            .as_any()
            .downcast_ref::<Printer>()
            .expect("surviving node should be the Printer");
        assert_eq!(
            printer.input, producer_out,
            "Printer should now read directly from the producer edge"
        );
    }

    /// `Broadcast` with zero live consumers (nothing in the graph reads
    /// either output edge): just delete it, nothing to rewire.
    #[test]
    fn zero_consumer_broadcast_is_deleted() {
        let producer_out = EdgeID::new();
        let dead_out_1 = EdgeID::new();
        let dead_out_2 = EdgeID::new();

        let bc = Broadcast::new(producer_out, vec![dead_out_1, dead_out_2]);
        let nodes: Vec<Box<dyn Node>> = vec![Box::new(bc)];
        let out = EliminateSingletonBroadcastPass::run(nodes);

        assert!(out.is_empty(), "dead Broadcast with no consumers should be removed");
    }

    /// A straight-line chain of two singleton `Broadcast`s collapsed in the
    /// same batch must resolve transitively: the final consumer should read
    /// directly from the ORIGINAL producer edge, not from the
    /// intermediate (also-deleted) Broadcast's edge.
    #[test]
    fn chained_singleton_broadcasts_resolve_transitively() {
        let producer_out = EdgeID::new();
        let a_out = EdgeID::new();
        let b_out = EdgeID::new();

        let bc_a = Broadcast::new(producer_out, vec![a_out]);
        let bc_b = Broadcast::new(a_out, vec![b_out]);
        let consumer = Printer::new(b_out);

        let nodes: Vec<Box<dyn Node>> = vec![Box::new(bc_a), Box::new(bc_b), Box::new(consumer)];
        let out = EliminateSingletonBroadcastPass::run(nodes);

        assert_eq!(out.len(), 1, "both Broadcasts should have been removed");
        let printer = out[0]
            .as_any()
            .downcast_ref::<Printer>()
            .expect("surviving node should be the Printer");
        assert_eq!(
            printer.input, producer_out,
            "Printer should resolve all the way back to the original producer edge"
        );
    }

    /// `Broadcast` with two REAL consumers must be left completely alone.
    #[test]
    fn two_consumer_broadcast_is_untouched() {
        let producer_out = EdgeID::new();
        let out_a = EdgeID::new();
        let out_b = EdgeID::new();

        let bc = Broadcast::new(producer_out, vec![out_a, out_b]);
        let consumer_a = Printer::new(out_a);
        let consumer_b = Printer::new(out_b);

        let nodes: Vec<Box<dyn Node>> =
            vec![Box::new(bc), Box::new(consumer_a), Box::new(consumer_b)];
        let out = EliminateSingletonBroadcastPass::run(nodes);

        assert_eq!(out.len(), 3, "nothing should be removed");
        let bc_after = out
            .iter()
            .find_map(|n| n.as_any().downcast_ref::<Broadcast>())
            .expect("Broadcast with two live consumers must survive");
        assert_eq!(bc_after.outputs, vec![out_a, out_b]);
    }

    /// A `Broadcast` with two outputs where only ONE is actually consumed
    /// downstream (the other is a dangling/dead edge nobody reads) still
    /// counts as "one live output" and should be eliminated.
    #[test]
    fn broadcast_with_one_dead_and_one_live_output_is_eliminated() {
        let producer_out = EdgeID::new();
        let live_out = EdgeID::new();
        let dead_out = EdgeID::new();

        let bc = Broadcast::new(producer_out, vec![live_out, dead_out]);
        let consumer = Printer::new(live_out);

        let nodes: Vec<Box<dyn Node>> = vec![Box::new(bc), Box::new(consumer)];
        let out = EliminateSingletonBroadcastPass::run(nodes);

        assert_eq!(out.len(), 1);
        let printer = out[0].as_any().downcast_ref::<Printer>().unwrap();
        assert_eq!(printer.input, producer_out);
    }

    /// Sanity check that multi-input consumers (e.g. `Concatenate`, whose
    /// input list preserves order) get the correct *positional* slot
    /// rewired, not just "some" input.
    #[test]
    fn multi_input_consumer_keeps_port_order_after_rewrite() {
        let producer_out = EdgeID::new();
        let bc_out = EdgeID::new();
        let other_in = EdgeID::new();
        let concat_out = EdgeID::new();

        let bc = Broadcast::new(producer_out, vec![bc_out]);
        // Concatenate's second input comes from the Broadcast; the first is
        // some unrelated producer.
        let concat = Concatenate::new(vec![other_in, bc_out], concat_out, 1);

        let nodes: Vec<Box<dyn Node>> = vec![Box::new(bc), Box::new(concat)];
        let out = EliminateSingletonBroadcastPass::run(nodes);

        assert_eq!(out.len(), 1);
        let concat_after = out[0].as_any().downcast_ref::<Concatenate>().unwrap();
        assert_eq!(
            concat_after.inputs,
            vec![other_in, producer_out],
            "the second input slot must now be the producer edge, in the same position"
        );
    }

    /// Also make sure the pass leaves ordinary non-Broadcast graphs alone
    /// (no panics, no spurious removals).
    #[test]
    fn graph_without_broadcast_is_unchanged() {
        let a = EdgeID::new();
        let p = Printer::new(a);
        let nodes: Vec<Box<dyn Node>> = vec![Box::new(p)];
        let out = EliminateSingletonBroadcastPass::run(nodes);
        assert_eq!(out.len(), 1);
    }
}
