// node_visitor.rs
use super::nodes::*;
use std::any::Any;

macro_rules! define_visitors {
    ( $( $fn_name:ident => $Node:ident ),* $(,)? ) => {
        $(
            fn $fn_name(&mut self, node: &$Node) -> Box<dyn Any> {
                self.default(node)
            }
        )*
    };
}

pub trait NodeVisitor {
    // you list exactly the pairs you want:
    define_visitors!(
        visit_address_reader => AddressReader,
        visit_address_reader_ref => AddressReaderRef,
        visit_random_address_reader => RandomAddressReader,
        visit_address_writer => AddressWriter,
        visit_random_address_writer => RandomAddressWriter,
        visit_accum       => Accum,
        visit_accum_logical_tile => AccumLogicalTile,
        visit_accum_retile => AccumRetile,
        visit_logical_tile_accum_retile => LogicalTileAccumRetile,
        visit_broadcast   => Broadcast,
        visit_bufferize   => Bufferize,
        visit_concatenate => Concatenate,
        visit_eager_merge => EagerMerge,
        visit_enumerate   => Enumerate,
        visit_expand_ref  => ExpandRef,
        visit_flatmap     => FlatMap,
        visit_counter     => Counter,
        visit_counter_2d  => Counter2D,
        visit_literal     => Literal,
        visit_printer     => Printer,
        visit_flatmap_counter => FlatmapCounter,
        visit_flatten     => Flatten,
        visit_filter_last_tile => FilterLastTile,
        visit_fnblock     => FnBlock,
        visit_map         => Map,
        visit_matmul_t    => MatmulT,
        visit_filter      => Filter,
        visit_take_last   => TakeLast,
        visit_partition   => Partition,
        visit_shuffle => Shuffle,
        visit_promote     => Promote,
        visit_promote_outer => PromoteOuter,
        visit_inline_outer_end => InlineOuterEnd,
        visit_reassemble  => Reassemble,
        visit_repeat      => Repeat,
        visit_repeat_ref  => RepeatRef,
        visit_repeat_static => RepeatStatic,
        visit_retile_streamify => RetileStreamify,
        visit_tiled_retile_streamify => TiledRetileStreamify,
        visit_retile_reblock => RetileReblock,
        visit_retile_unblock => RetileUnblock,
        visit_reshape     => Reshape,
        visit_tiled_reshape => TiledReshape,
        visit_rotate      => Rotate,
        visit_scan        => Scan,
        visit_select      => Select,
        visit_select_gen  => SelectGen,
        visit_streamify   => Streamify,
        visit_unzip       => Unzip,
        visit_zip         => Zip,
        visit_parallelize => Parallelize,
        visit_step_parallelize => StepParallelize,
        visit_step_deparallelize => StepDeparallelize,
        visit_parallelism_rescale => ParallelismRescale,
        visit_threshold => Threshold,
        visit_parallel_helper => ParallelHelper,
        visit_parallel_sync => ParallelSync,
        visit_deparallelize => Deparallelize,
        visit_hypernode   => Hypernode,
        visit_cache_read_addr_gen => CacheReadAddrGen,
        visit_cache_write_addr_gen => CacheWriteAddrGen,
        visit_indexed_range_reader => IndexedRangeReader,
        visit_indexed_range_writer => IndexedRangeWriter,
        visit_row_wise_append => RowWiseAppend,
        visit_col_wise_append => ColWiseAppend,
    );

    /// fallback if you don’t override a specific visit_* method
    fn default(&mut self, _node: &dyn Node) -> Box<dyn Any> {
        return Box::new(());
    }
}
