//! Simple DAM [`dam::context::Context`] implementations mirroring SCU Bluespec operators.
//! See `crate::hwsim::hwsim_df::data::Message` — wire format stays minimal.

mod address_readers;
mod one_hot_routing;
mod accum;
mod accum_big_tile;
mod accum_retile;
mod big_accum_retile;
mod binary_map;
mod broadcast;
mod col_wise_append;
mod deparallelize;
mod eager_merge;
mod expand_ref;
mod flatten;
mod gemm_node;
mod hw_sim_counter;
mod kv_cache;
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
pub use accum_big_tile::AccumBigTile;
pub use accum_retile::AccumRetile;
pub use big_accum_retile::BigAccumRetile;
pub use binary_map::BinaryMap;
pub use broadcast::Broadcast;
pub use col_wise_append::ColWiseAppend;
pub use deparallelize::Deparallelize;
pub use eager_merge::EagerMerge;
pub use expand_ref::ExpandRef;
pub use flatten::Flatten;
pub use gemm_node::GemmNode;
pub use hw_sim_counter::HwSimCounter;
pub use kv_cache::{KvCacheRead, KvCacheWrite};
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
pub use serialize::Serialize;
pub use step_deparallelize::StepDeparallelize;
pub use step_parallelize::StepParallelize;
pub use tiled_reshape::TiledReshape;
pub use tiled_retile_streamify::TiledRetileStreamify;
pub use threshold::Threshold;
pub use unary_map::UnaryMap;
pub use reassemble::Reassemble;

pub use types::{BinaryTileFn, UnaryTileFn};
