//! Annotate every [`Bufferize`] whose token-request loop is closed by a
//! `Repeat` / `RepeatRef` / `RepeatStatic` with
//! [`Bufferize::token_promotes_t_st_level`] = `true`.
//!
//! # Why
//!
//! The runtime [`crate::compiler::df::buffer::BufferNode`] chunk-and-replay
//! drain path rewrites the *last tile* of each replay so that
//! `st_out = buffer_rank + token_st`. The added `token_st` reflects an outer
//! iteration boundary added by an external `RepeatRef`/`RepeatStatic` (each
//! cycle bumps the Ref's `st` by 1 on its last copy). Historically the same
//! drain emitted the data tile's `t_st` *verbatim* from storage — silently
//! dropping the new outer logical level for every user-authored
//! `Bufferize → RepeatRef → ...` chain. That manifests downstream as
//! mis-inferred logical shapes in the visualizer (`SHAPE!` warnings) and, in
//! `par_factor>1` parallelization, as bogus `t_st`-derived
//! `output_st = t_st + 2` mis-sentinels out of `Parallelize` which then
//! desynchronize `BinaryMap` inputs (`binary_map_tile_meta_mismatch`).
//!
//! When `Bufferize::token_promotes_t_st_level` is set, the runtime drain
//! applies the same `+ token_st` bump to `t_st` on the dealloc'ing last
//! tile, so the new outer logical level is visible downstream. We want this
//! on for any user-authored Bufferize that is closed by a Repeat, and off
//! for the per-lane scatter/replay Bufferizes inserted by
//! [`crate::compiler::passes::downtiler::Downtiler::visit_matmul`] /
//! `visit_accum` — those are purely physical iterations and the downtiler
//! already leaves the flag at its default `false`.
//!
//! # When to run
//!
//! Run **after** [`crate::compiler::passes::eliminate_streamify::EliminateStreamify`]
//! so that each Bufferize's `token_requests[i]` is the direct output edge of
//! the Repeat\* node (with Streamify nodes folded out of the loop), and
//! **before** [`crate::compiler::passes::prepack_df_sim`] which consumes the
//! flag into the runtime [`crate::compiler::df::buffer::BufferNode`].

use std::collections::{HashMap, HashSet};

use crate::compiler::graph::nodes::{
    Bufferize, EdgeID, Node, Repeat, RepeatRef, RepeatStatic,
};

pub struct AnnotateBufferTokenPromotion;

impl AnnotateBufferTokenPromotion {
    pub fn run(mut nodes: Vec<Box<dyn Node>>) -> Vec<Box<dyn Node>> {
        // 1) Collect the set of edges produced by any Repeat-flavored node.
        //    Each of `Repeat`, `RepeatRef`, `RepeatStatic` has a single
        //    output edge (`output`), so we only scan that slot.
        let mut repeat_output_edges: HashSet<EdgeID> = HashSet::new();
        for n in nodes.iter() {
            let any = n.as_any();
            if let Some(r) = any.downcast_ref::<Repeat>() {
                repeat_output_edges.insert(r.output);
            } else if let Some(r) = any.downcast_ref::<RepeatRef>() {
                repeat_output_edges.insert(r.output);
            } else if let Some(r) = any.downcast_ref::<RepeatStatic>() {
                repeat_output_edges.insert(r.output);
            }
        }

        // 2) For each Bufferize, set the flag if any of its `token_requests`
        //    edges is produced by a Repeat-flavored node. Idempotent: we
        //    OR with the existing value so an upstream manual override
        //    (or a future second pass) is not overwritten.
        let mut annotated: HashMap<usize, bool> = HashMap::new();
        for n in nodes.iter() {
            if let Some(buf) = n.as_any().downcast_ref::<Bufferize>() {
                let promotes = buf
                    .token_requests
                    .iter()
                    .any(|e| repeat_output_edges.contains(e));
                if promotes {
                    annotated.insert(buf.id, true);
                }
            }
        }

        // 3) Mutate in place. We can't easily get `&mut Bufferize` from
        //    `Box<dyn Node>` generically, so we rebuild the vector,
        //    cloning each Bufferize with the flag set when applicable.
        nodes
            .drain(..)
            .map(|n| {
                if let Some(buf) = n.as_any().downcast_ref::<Bufferize>() {
                    if let Some(&true) = annotated.get(&buf.id) {
                        let mut new_buf = buf.clone();
                        new_buf.token_promotes_t_st_level = true;
                        return Box::new(new_buf) as Box<dyn Node>;
                    }
                }
                n
            })
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::compiler::graph::nodes::{Bufferize, EdgeID, RepeatRef, RepeatStatic, Streamify};

    fn count_promoted(nodes: &[Box<dyn Node>]) -> usize {
        nodes
            .iter()
            .filter_map(|n| n.as_any().downcast_ref::<Bufferize>())
            .filter(|b| b.token_promotes_t_st_level)
            .count()
    }

    #[test]
    fn bufferize_with_no_repeat_token_loop_is_not_annotated() {
        // Bufferize → Streamify → (consumer). No Repeat in the loop.
        let data_in = EdgeID::new();
        let tok_out = EdgeID::new();
        let stream_out = EdgeID::new();
        let buf = Bufferize::new(data_in, tok_out, 2);
        let stream = Streamify::new(tok_out, stream_out);

        let nodes: Vec<Box<dyn Node>> = vec![Box::new(buf), Box::new(stream)];
        let out = AnnotateBufferTokenPromotion::run(nodes);
        assert_eq!(count_promoted(&out), 0);
    }

    #[test]
    fn bufferize_with_repeat_ref_on_token_request_is_annotated() {
        // Bufferize.token_requests gets the OUTPUT edge of a RepeatRef.
        let data_in = EdgeID::new();
        let tok_out = EdgeID::new();
        let repeat_count = EdgeID::new();
        let repeat_out = EdgeID::new();
        let data_out = EdgeID::new();

        let mut buf = Bufferize::new_inlined_streamify(
            vec![data_in],
            vec![tok_out],
            vec![repeat_out],
            vec![data_out],
            2,
            Vec::new(),
            false,
            None,
            0,
        );
        buf.token_promotes_t_st_level = false;
        // tok_out → (some upstream) → repeat_in → RepeatRef → repeat_out
        let repeat_in = EdgeID::new();
        let repeat = RepeatRef::new(repeat_in, repeat_count, repeat_out, 1);

        let nodes: Vec<Box<dyn Node>> = vec![Box::new(buf), Box::new(repeat)];
        let out = AnnotateBufferTokenPromotion::run(nodes);
        assert_eq!(count_promoted(&out), 1);
    }

    #[test]
    fn bufferize_with_repeat_static_on_token_request_is_annotated() {
        let data_in = EdgeID::new();
        let tok_out = EdgeID::new();
        let repeat_in = EdgeID::new();
        let repeat_out = EdgeID::new();
        let data_out = EdgeID::new();

        let mut buf = Bufferize::new_inlined_streamify(
            vec![data_in],
            vec![tok_out],
            vec![repeat_out],
            vec![data_out],
            2,
            Vec::new(),
            false,
            None,
            0,
        );
        buf.token_promotes_t_st_level = false;
        let repeat = RepeatStatic::new(repeat_in, 4, repeat_out);

        let nodes: Vec<Box<dyn Node>> = vec![Box::new(buf), Box::new(repeat)];
        let out = AnnotateBufferTokenPromotion::run(nodes);
        assert_eq!(count_promoted(&out), 1);
    }

    #[test]
    fn manual_override_is_preserved() {
        // Even with no Repeat in the loop, a manually-set flag is preserved.
        let data_in = EdgeID::new();
        let tok_out = EdgeID::new();
        let mut buf = Bufferize::new(data_in, tok_out, 2);
        buf.token_promotes_t_st_level = true;

        let nodes: Vec<Box<dyn Node>> = vec![Box::new(buf)];
        let out = AnnotateBufferTokenPromotion::run(nodes);
        assert_eq!(count_promoted(&out), 1);
    }
}
