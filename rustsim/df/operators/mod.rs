//! Simple DAM [`dam::context::Context`] implementations mirroring SCU Bluespec operators.
//! See `crate::compiler::df::data::Message` — wire format stays minimal.


mod address_readers;
mod one_hot_routing;
mod accum;
mod accum_logical_tile;
mod accum_retile;
mod logical_tile_accum_retile;
mod binary_map;
mod broadcast;
mod col_wise_append;
mod counter;
mod counter_2d;
mod deparallelize;
mod eager_merge;
mod expand_ref;
mod filter;
mod filter_last_tile;
mod flatten;
mod gemm_node;
mod hw_sim_counter;
mod indexed_range;
pub(crate) mod helpers;
mod parallel_helper;
mod parallel_sync;
mod partition;
mod passthrough;
mod printer;
mod promote;
mod promote_outer;
mod inline_outer_end;
mod repeat_ref;
mod repeat_static;
mod reassemble;
mod reshape;
mod rotate;
mod row_wise_append;
mod scan;
mod select;
mod take_last;
mod tiled_reshape;
mod tiled_retile_streamify;
mod threshold;
pub mod trace;
mod unary_map;
mod parallelize;
mod serialize;
mod step_deparallelize;
mod step_parallelize;
mod types;

pub use address_readers::{
    linear_address_reader_tile_count, normalize_reader_out_shape, DynamicAddressReader,
    LinearAddressReader, RandomAddressReaderSim,
};
pub use accum::Accum;
pub use accum_logical_tile::AccumLogicalTile;
pub use accum_retile::AccumRetile;
pub use logical_tile_accum_retile::LogicalTileAccumRetile;
pub use binary_map::BinaryMap;
pub use broadcast::Broadcast;
pub use col_wise_append::ColWiseAppend;
pub use counter::Counter;
pub use counter_2d::Counter2D;
pub use deparallelize::Deparallelize;
pub use eager_merge::EagerMerge;
pub use expand_ref::ExpandRef;
pub use filter::{scan_tuple_predicate, Filter};
pub use filter_last_tile::FilterLastTile;
pub use flatten::Flatten;
pub use gemm_node::GemmNode;
pub use hw_sim_counter::HwSimCounter;
pub use indexed_range::{IndexedRangeReader, IndexedRangeWriter};
pub use parallel_helper::ParallelHelper;
pub use parallel_sync::ParallelSync;
pub use parallelize::Parallelize;
pub use partition::Partition;
pub use passthrough::Passthrough;
pub use printer::Printer;
pub use promote::Promote;
pub use promote_outer::PromoteOuter;
pub use inline_outer_end::InlineOuterEnd;
pub use repeat_ref::RepeatRef;
pub use repeat_static::RepeatStatic;
pub use reshape::Reshape;
pub use rotate::Rotate;
pub use row_wise_append::RowWiseAppend;
pub use scan::Scan;
pub use select::Select;
pub use take_last::TakeLast;
pub use serialize::Serialize;
pub use step_deparallelize::StepDeparallelize;
pub use step_parallelize::StepParallelize;
pub use tiled_reshape::TiledReshape;
pub use tiled_retile_streamify::TiledRetileStreamify;
pub use threshold::Threshold;
pub use unary_map::{UnaryMap, ScalarUnaryOp};
pub use reassemble::Reassemble;

pub use types::{BinaryTileFn, UnaryTileFn};

mod shuffle;
pub use shuffle::Shuffle;

mod flatmap_counter;
pub use flatmap_counter::FlatmapCounter;

pub mod topk_multihot;
pub use topk_multihot::TopKMultihot;
