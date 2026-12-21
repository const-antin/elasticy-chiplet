use std::any::Any;

use crate::compiler::graph::{function::Operation, node_visitor::NodeVisitor, nodes};

#[derive(Copy, Clone, Hash, PartialEq, Eq, Debug)]
pub enum NodeType {
    IO,
    Meta,
    Collective,
    Matmul,
    ElementWise,
    PMU,
}

impl NodeType {
    pub fn name(&self) -> &str {
        match self {
            NodeType::IO => "IO",
            NodeType::Meta => "Meta",
            NodeType::Collective => "Collective",
            NodeType::Matmul => "Matmul",
            NodeType::ElementWise => "ElementWise",
            NodeType::PMU => "PMU",
        }
    }
}

pub struct NodeTypeVisitor {}

impl NodeTypeVisitor {
    fn operation_to_node_type(op: Operation) -> NodeType {
        match op {
            Operation::Add(..)
            | Operation::Sub(..)
            | Operation::Mul(..)
            | Operation::Div(..)
            | Operation::Max(..)
            | Operation::Min(..)
            | Operation::Lt(..)
            | Operation::Leq(..)
            | Operation::Negate(_)
            | Operation::ScaleAdd(..)
            | Operation::Exp(_)
            | Operation::Log(_)
            | Operation::Square(_)
            | Operation::Pow(..)
            | Operation::Sin(_)
            | Operation::Cos(_)
            | Operation::Tanh(_)
            | Operation::Modulo(..)
            | Operation::MaskRow(..)
            | Operation::MaskCol(..)
            | Operation::RowWiseSum(..)
            | Operation::RowWiseMax(..)
            | Operation::Rsqrt(..)
            | Operation::Silu(_)
            | Operation::Softplus(_)
            | Operation::IsEqual(_, _)
            | Operation::RowWiseAppend(_, _)
            | Operation::ColWiseAppend(_, _)
            | Operation::SetOffset(_, _)
            | Operation::CacheWriteAddrGen(_, _)
            | Operation::CacheReadAddrGen(_, _)
            | Operation::ToConstInt(_)
            | Operation::MultihotToU64(_)
            | Operation::U64ToMultihot(_)
            | Operation::TopKMultihot { .. }
            | Operation::SignalReqAllRead(_) => NodeType::ElementWise,

            Operation::Matmul(..) | Operation::MatmulT(..) => NodeType::Matmul,

            Operation::RepeatStatic(_) | Operation::ExpandStatic(_, _) => {
                panic!("These nodes should not exist in the graph.")
            }

            Operation::Permute { .. }
            | Operation::Identity(_)
            | Operation::RetileRow(_)
            | Operation::RetileCol(_)
            | Operation::FilterLastTile(_) => NodeType::Meta,

            // _ => {
            //     panic!("Node type not set for operation {:?}", op)
            // }
        }
    }
}

impl NodeVisitor for NodeTypeVisitor {
    fn visit_address_reader(&mut self, _node: &nodes::AddressReader) -> Box<dyn Any> {
        Box::new(NodeType::IO)
    }

    fn visit_address_reader_ref(&mut self, _node: &nodes::AddressReaderRef) -> Box<dyn Any> {
        Box::new(NodeType::IO)
    }

    fn visit_address_writer(&mut self, _node: &nodes::AddressWriter) -> Box<dyn Any> {
        Box::new(NodeType::IO)
    }

    fn visit_indexed_range_reader(&mut self, _node: &nodes::IndexedRangeReader) -> Box<dyn Any> {
        Box::new(NodeType::IO)
    }

    fn visit_indexed_range_writer(&mut self, _node: &nodes::IndexedRangeWriter) -> Box<dyn Any> {
        Box::new(NodeType::IO)
    }

    fn visit_random_address_reader(&mut self, _node: &nodes::RandomAddressReader) -> Box<dyn Any> {
        Box::new(NodeType::IO)
    }

    fn visit_random_address_writer(&mut self, _node: &nodes::RandomAddressWriter) -> Box<dyn Any> {
        Box::new(NodeType::IO)
    }

    fn visit_accum(&mut self, node: &nodes::Accum) -> Box<dyn Any> {
        assert_eq!(node.fold.operations.len(), 1);
        let op = node.fold.operations[0].0.clone();
        Box::new(NodeTypeVisitor::operation_to_node_type(op))
    }

    fn visit_accum_logical_tile(&mut self, _node: &nodes::AccumLogicalTile) -> Box<dyn Any> {
        Box::new(NodeType::ElementWise)
    }

    fn visit_accum_retile(&mut self, _node: &nodes::AccumRetile) -> Box<dyn Any> {
        Box::new(NodeType::PMU)
    }

    fn visit_logical_tile_accum_retile(&mut self, _node: &nodes::LogicalTileAccumRetile) -> Box<dyn Any> {
        Box::new(NodeType::ElementWise)
    }

    fn visit_broadcast(&mut self, node: &nodes::Broadcast) -> Box<dyn Any> {
        Box::new(if node.meta.collective { NodeType::Collective } else { NodeType::Meta })
    }

    fn visit_shuffle(&mut self, _node: &nodes::Shuffle) -> Box<dyn Any> { Box::new(NodeType::PMU) }

    fn visit_bufferize(&mut self, _node: &nodes::Bufferize) -> Box<dyn Any> {
        Box::new(NodeType::PMU)
    }

    fn visit_concatenate(&mut self, _node: &nodes::Concatenate) -> Box<dyn Any> {
        Box::new(NodeType::Meta)
    }

    // fn visit_dyn_off_chip_load(&mut self, _node: &nodes::DynOffChipLoad) -> Box<dyn Any>{
    //     Box::new(NodeType::IO)
    // }

    fn visit_enumerate(&mut self, _node: &nodes::Enumerate) -> Box<dyn Any> {
        Box::new(NodeType::Meta)
    }

    fn visit_expand_ref(&mut self, _node: &nodes::ExpandRef) -> Box<dyn Any> {
        Box::new(NodeType::Meta)
    }

    fn visit_flatmap(&mut self, _node: &nodes::FlatMap) -> Box<dyn Any> {
        Box::new(NodeType::Meta)
    }

    fn visit_counter(&mut self, _node: &nodes::Counter) -> Box<dyn Any> {
        Box::new(NodeType::Meta)
    }

    /// Same as `Counter`: a metadata source, not compute or IO. Two output
    /// ports do not change that -- both carry index streams.
    fn visit_counter_2d(&mut self, _node: &nodes::Counter2D) -> Box<dyn Any> {
        Box::new(NodeType::Meta)
    }

    fn visit_literal(&mut self, _node: &nodes::Literal) -> Box<dyn Any> {
        // A source with no inputs, packed/placed the same way as
        // `AddressReader` (its real BSV lowering is `mkAR_Const`, a sibling
        // IO unit to `mkAR_Linear` -- see `codegen_config.rs`'s `IOCfg::ARConst`).
        Box::new(NodeType::IO)
    }

    fn visit_printer(&mut self, _node: &nodes::Printer) -> Box<dyn Any> {
        Box::new(NodeType::Meta)
    }

    fn visit_flatmap_counter(&mut self, _node: &nodes::FlatmapCounter) -> Box<dyn Any> {
        Box::new(NodeType::Meta)
    }

    fn visit_flatten(&mut self, _node: &nodes::Flatten) -> Box<dyn Any> {
        Box::new(NodeType::Meta)
    }

    fn visit_fnblock(&mut self, _node: &nodes::FnBlock) -> Box<dyn Any> {
        panic!("Fnblock should not be in the graph at this point.")
    }

    fn visit_map(&mut self, node: &nodes::Map) -> Box<dyn Any> {
        assert_eq!(node.func.operations.len(), 1);
        Box::new(NodeTypeVisitor::operation_to_node_type(
            node.func.operations[0].0.clone(),
        ))
    }

    fn visit_matmul_t(&mut self, _node: &nodes::MatmulT) -> Box<dyn Any> {
        Box::new(NodeType::Matmul)
    }


    fn visit_filter(&mut self, _node: &nodes::Filter) -> Box<dyn Any> {
        Box::new(NodeType::Meta)
    }

    fn visit_take_last(&mut self, _node: &nodes::TakeLast) -> Box<dyn Any> {
        Box::new(NodeType::Meta)
    }

    fn visit_select(&mut self, _node: &nodes::Select) -> Box<dyn Any> {
        Box::new(NodeType::Meta)
    }

    fn visit_partition(&mut self, _node: &nodes::Partition) -> Box<dyn Any> {
        Box::new(NodeType::Meta)
    }

    fn visit_promote(&mut self, _node: &nodes::Promote) -> Box<dyn Any> {
        Box::new(NodeType::Meta)
    }

    fn visit_reassemble(&mut self, _node: &nodes::Reassemble) -> Box<dyn Any> {
        Box::new(NodeType::Meta)
    }

    fn visit_eager_merge(&mut self, _node: &nodes::EagerMerge) -> Box<dyn Any> {
        Box::new(NodeType::Meta)
    }

    fn visit_repeat(&mut self, _node: &nodes::Repeat) -> Box<dyn Any> {
        Box::new(NodeType::Meta)
    }

    fn visit_repeat_ref(&mut self, _node: &nodes::RepeatRef) -> Box<dyn Any> {
        Box::new(NodeType::Meta)
    }

    fn visit_repeat_static(&mut self, _node: &nodes::RepeatStatic) -> Box<dyn Any> {
        Box::new(NodeType::Meta)
    }

    fn visit_retile_streamify(&mut self, node: &nodes::RetileStreamify) -> Box<dyn Any> {
        Box::new(if node.filter_mask.is_none() { NodeType::PMU } else { NodeType::ElementWise })
    }

    fn visit_tiled_retile_streamify(
        &mut self,
        node: &nodes::TiledRetileStreamify,
    ) -> Box<dyn Any> {
        Box::new(if node.filter_mask.is_none() { NodeType::PMU } else { NodeType::ElementWise })
    }

    fn visit_retile_reblock(&mut self, _node: &nodes::RetileReblock) -> Box<dyn Any> {
        Box::new(NodeType::PMU)
    }

    fn visit_retile_unblock(&mut self, _node: &nodes::RetileUnblock) -> Box<dyn Any> {
        Box::new(NodeType::PMU)
    }

    fn visit_reshape(&mut self, _node: &nodes::Reshape) -> Box<dyn Any> {
        Box::new(NodeType::Meta)
    }

    fn visit_tiled_reshape(&mut self, _node: &nodes::TiledReshape) -> Box<dyn Any> {
        Box::new(NodeType::Meta)
    }

    fn visit_rotate(&mut self, _node: &nodes::Rotate) -> Box<dyn Any> {
        Box::new(NodeType::Meta)
    }

    fn visit_scan(&mut self, node: &nodes::Scan) -> Box<dyn Any> {
        assert_eq!(node.scan_fn.operations.len(), 1);
        Box::new(NodeTypeVisitor::operation_to_node_type(
            node.scan_fn.operations[0].0.clone(),
        ))
    }

    fn visit_select_gen(&mut self, _node: &nodes::SelectGen) -> Box<dyn Any> {
        Box::new(NodeType::IO)
    }

    fn visit_streamify(&mut self, _node: &nodes::Streamify) -> Box<dyn Any> {
        Box::new(NodeType::Meta)
    }

    fn visit_unzip(&mut self, _node: &nodes::Unzip) -> Box<dyn Any> {
        panic!("This node should not be in the graph by now")
    }

    fn visit_zip(&mut self, _node: &nodes::Zip) -> Box<dyn Any> {
        panic!("This node should not be in the graph by now")
    }

    fn visit_parallelize(&mut self, _node: &nodes::Parallelize) -> Box<dyn Any> {
        Box::new(NodeType::Meta)
    }

    fn visit_step_parallelize(&mut self, _node: &nodes::StepParallelize) -> Box<dyn Any> {
        Box::new(NodeType::Meta)
    }

    fn visit_step_deparallelize(&mut self, _node: &nodes::StepDeparallelize) -> Box<dyn Any> {
        Box::new(NodeType::Meta)
    }

    fn visit_parallelism_rescale(&mut self, _node: &nodes::ParallelismRescale) -> Box<dyn Any> {
        Box::new(NodeType::Meta)
    }

    fn visit_parallel_helper(&mut self, _node: &nodes::ParallelHelper) -> Box<dyn Any> {
        Box::new(NodeType::Meta)
    }

    fn visit_parallel_sync(&mut self, _node: &nodes::ParallelSync) -> Box<dyn Any> {
        Box::new(NodeType::Meta)
    }

    fn visit_deparallelize(&mut self, _node: &nodes::Deparallelize) -> Box<dyn Any> {
        Box::new(NodeType::Meta)
    }

    fn visit_threshold(&mut self, _node: &nodes::Threshold) -> Box<dyn Any> {
        Box::new(NodeType::Meta)
    }

    fn visit_promote_outer(&mut self, _node: &nodes::PromoteOuter) -> Box<dyn Any> {
        Box::new(NodeType::Meta)
    }

    fn visit_inline_outer_end(&mut self, _node: &nodes::InlineOuterEnd) -> Box<dyn Any> {
        Box::new(NodeType::Meta)
    }

    fn visit_hypernode(&mut self, _node: &nodes::Hypernode) -> Box<dyn Any> {
        panic!("This node should not be in the graph just yet")
    }

    fn visit_row_wise_append(&mut self, _node: &nodes::RowWiseAppend) -> Box<dyn Any> {
        Box::new(NodeType::ElementWise)
    }

    fn visit_col_wise_append(&mut self, _node: &nodes::ColWiseAppend) -> Box<dyn Any> {
        Box::new(NodeType::ElementWise)
    }

    fn visit_filter_last_tile(&mut self, _node: &nodes::FilterLastTile) -> Box<dyn Any> {
        Box::new(NodeType::Meta)
    }

    fn default(&mut self, node: &dyn crate::compiler::graph::nodes::Node) -> Box<dyn std::any::Any> {
        panic!("Node type not set for node {:?}", node);
        // return Box::new(());
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::compiler::graph::nodes;
    use dam::channel::ChannelID;

    #[test]
    fn filter_last_tile_is_meta() {
        let node = nodes::FilterLastTile::new(ChannelID::new(), ChannelID::new());
        let result = NodeTypeVisitor {}.visit_filter_last_tile(&node);
        assert_eq!(*result.downcast_ref::<NodeType>().unwrap(), NodeType::Meta);
    }

    /// The comparison path a causal/padding mask rides on (GH #3), end to end
    /// through the two links that were missing: IR Operation -> opcode string
    /// -> rustsim Opcode, plus the element-wise semantics rustsim gives it.
    ///
    /// Before this was wired, Lt/Leq fell through to "UNKNOWN_OP" and then to
    /// string_to_opcode's catch-all, silently becoming AddBf16 -- a mask would
    /// have computed an addition.
    #[test]
    fn lt_and_leq_reach_rustsim_as_comparisons_not_add() {
        use crate::compiler::elasticy::configs::{compute_binary, Opcode};
        use crate::compiler::elasticy::fabric_builder::string_to_opcode;
        use crate::compiler::elasticy::types::Tile;
        use crate::compiler::graph::function::{BaseOp, Operation, ValueType};
        use crate::compiler::passes::config_gen::config::opcode_tok;

        let v = |i| BaseOp::Variable(i, ValueType::Float);
        assert_eq!(opcode_tok(&Operation::Lt(v(0), v(1))), "LT_BF16");
        assert_eq!(opcode_tok(&Operation::Leq(v(0), v(1))), "LEQ_BF16");
        assert_eq!(string_to_opcode("LT_BF16"), Opcode::LtBf16);
        assert_eq!(string_to_opcode("LEQ_BF16"), Opcode::LeqBf16);

        // Element-wise semantics: a mask is 1 where the predicate holds.
        let t = |x: i64| Tile { vals: [x; crate::compiler::elasticy::params::TILE_SIZE_SQUARE] };
        assert_eq!(compute_binary(&t(3), &t(5), Opcode::LtBf16).vals[0], 1, "3 < 5");
        assert_eq!(compute_binary(&t(5), &t(3), Opcode::LtBf16).vals[0], 0, "5 < 3 is false");
        assert_eq!(compute_binary(&t(5), &t(5), Opcode::LeqBf16).vals[0], 1, "5 <= 5");
        assert_eq!(compute_binary(&t(6), &t(5), Opcode::LeqBf16).vals[0], 0, "6 <= 5 is false");

        // The regression this guards: an unmapped tag becomes Add, so a
        // comparison that fell through would return a+b instead of 0/1.
        assert_eq!(compute_binary(&t(3), &t(5), Opcode::AddBf16).vals[0], 8);
    }

    #[test]
    fn counter_2d_is_meta() {
        let node = nodes::Counter2D::new(None, ChannelID::new(), ChannelID::new(), 3, 4);
        let result = NodeTypeVisitor {}.visit_counter_2d(&node);
        assert_eq!(*result.downcast_ref::<NodeType>().unwrap(), NodeType::Meta);
    }

    /// The invariant `Downtiler`'s `wire_copy` depends on: it walks
    /// `get_outputs()` in order and calls `rewrite_target` once per port, so
    /// rewriting one port must leave the other alone. If these were a `Vec`
    /// (as `Broadcast` uses) this would be handled by `rewrite_vec!`; with two
    /// named ports it is hand-written and therefore worth pinning.
    #[test]
    fn counter_2d_rewrites_row_and_col_ports_independently() {
        use crate::compiler::graph::nodes::Node;
        let (row, col) = (ChannelID::new(), ChannelID::new());
        let (new_row, new_col) = (ChannelID::new(), ChannelID::new());
        let mut node = nodes::Counter2D::new(None, row, col, 2, 2);
        assert_eq!(node.get_outputs(), vec![row, col], "output order is [row, col]");

        assert!(node.rewrite_target(row, vec![new_row]));
        assert_eq!(
            node.get_outputs(),
            vec![new_row, col],
            "rewriting row must not touch col"
        );

        assert!(node.rewrite_target(col, vec![new_col]));
        assert_eq!(node.get_outputs(), vec![new_row, new_col]);

        // An unrelated channel must not match either port.
        assert!(!node.rewrite_target(ChannelID::new(), vec![ChannelID::new()]));
        assert_eq!(node.get_outputs(), vec![new_row, new_col]);
    }

    #[test]
    fn row_wise_append_is_compute() {
        let node = nodes::RowWiseAppend::new(
            ChannelID::new(),
            ChannelID::new(),
            ChannelID::new(),
            ChannelID::new(),
        );
        let result = NodeTypeVisitor {}.visit_row_wise_append(&node);
        assert_eq!(*result.downcast_ref::<NodeType>().unwrap(), NodeType::ElementWise);
    }

    #[test]
    fn col_wise_append_is_compute() {
        let node = nodes::ColWiseAppend::new(
            ChannelID::new(),
            ChannelID::new(),
            ChannelID::new(),
            ChannelID::new(),
        );
        let result = NodeTypeVisitor {}.visit_col_wise_append(&node);
        assert_eq!(*result.downcast_ref::<NodeType>().unwrap(), NodeType::ElementWise);
    }
}
