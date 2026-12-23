use std::{any::Any, collections::HashMap, fmt::Debug};

use dam::channel::ChannelID;

use crate::compiler::{graph::function::TypelessFunction, scalar::Scalar, graph::tile::Tile};

use super::node_visitor::NodeVisitor;
use std::sync::atomic::{AtomicUsize, Ordering};

pub type EdgeID = ChannelID;
pub type NodeID = usize;

/// Logical ownership, independent of execution context and physical coordinates.
#[derive(Clone, Copy, Debug, Default)]
pub struct ChipletPlacement {
    pub domain: u32,
    pub shard: u32,
    /// Optional row-major logical grid; zero dimensions preserve legacy placement.
    pub grid_rows: u32,
    pub grid_cols: u32,
}
impl PartialEq for ChipletPlacement {
    fn eq(&self, other: &Self) -> bool { (self.domain, self.shard) == (other.domain, other.shard) }
}
impl Eq for ChipletPlacement {}
impl std::hash::Hash for ChipletPlacement {
    fn hash<H: std::hash::Hasher>(&self, state: &mut H) {
        std::hash::Hash::hash(&(self.domain, self.shard), state);
    }
}

use crate::compiler::graph::tile::SymTileDim;

/// Per-node metadata for multi-context placement.
///
/// `context`: which reconfiguration context (program) this node belongs to.
/// Nodes within the same context compete for tiles; nodes in different contexts
/// time-share the fabric and may overlap.
///
/// `placement_group`: nodes across different contexts that share the same
/// placement_group MUST be placed at the same physical tile.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct NodeMeta {
    /// Receiver-side collective operator pinned to the upper-router PSG.
    pub collective: bool,
    pub chiplet_placement: Option<ChipletPlacement>,
    pub context: Option<usize>,
    pub placement_group: Option<usize>,
    /// Output stream iteration shape (number of tiles per dimension).
    /// Populated during parsing and extended by the downtiler.
    pub out_shape: Option<Vec<SymTileDim>>,
    pub merge_isolated_region: bool,
}

impl Default for NodeMeta {
    fn default() -> Self {
        Self {
            collective: false,
            chiplet_placement: None,
            context: None,
            placement_group: None,
            out_shape: None,
            merge_isolated_region: false,
        }
    }
}

/// A fused node can carry one ownership pair. Decline fusion if tagged inputs differ,
/// including different domains: keeping the nodes separate preserves both constraints.
pub fn merged_chiplet_placement<'a>(
    metas: impl IntoIterator<Item = &'a NodeMeta>,
) -> Result<Option<ChipletPlacement>, &'static str> {
    let mut owner: Option<ChipletPlacement> = None;
    for next in metas.into_iter().filter_map(|m| m.chiplet_placement) {
        if owner.is_some_and(|current| current != next) {
            return Err("incompatible chiplet ownership in fused node");
        }
        if let Some(current) = owner {
            if current.grid_rows != 0 && next.grid_rows != 0
                && (current.grid_rows, current.grid_cols) != (next.grid_rows, next.grid_cols) {
                return Err("incompatible chiplet grid hints in fused node");
            }
            if current.grid_rows != 0 { continue; }
        }
        owner = Some(next);
    }
    Ok(owner)
}

// Convention: tile_size is [rows, cols].
// For other shapes, its [..., cols]

// Each node has its ID, ID's of cloned nodes are equal.
macro_rules! impl_default_functions {
    ($visit_method:ident) => {
        fn accept(&self, visitor: &mut dyn NodeVisitor) -> Box<dyn Any> {
            visitor.$visit_method(self)
        }

        fn as_any(&self) -> &dyn Any {
            self
        }

        fn as_any_mut(&mut self) -> &mut dyn Any {
            self
        }

        fn clone_box(&self) -> Box<dyn Node> {
            Box::new(self.clone())
        }

        fn get_id(&self) -> NodeID {
            self.id
        }

        fn set_tile_size(&mut self, tile_size: [SymTileDim; 2]) {
            self.tile_size = Some(tile_size);
        }

        fn get_meta(&self) -> &NodeMeta {
            &self.meta
        }

        fn get_meta_mut(&mut self) -> &mut NodeMeta {
            &mut self.meta
        }
    };
}

macro_rules! rewrite_vec {
    ($target:expr, $old_source:expr, $new_sources:expr) => {{
        let mut success = false;
        $target = $target
            .iter()
            .flat_map(|&input| {
                if input == $old_source {
                    success = true;
                    $new_sources.clone()
                } else {
                    vec![input]
                }
            })
            .collect::<Vec<_>>();
        success
    }};
}

macro_rules! rewrite_port {
    ($target:expr, $old_source:expr, $new_sources:expr) => {{
        let success = ($target == $old_source);
        if success {
            assert!(
                $new_sources.len() == 1,
                "Expected exactly one new port, found ports {:?} (len {})",
                $new_sources,
                $new_sources.len()
            );
            $target = $new_sources[0];
        }
        success
    }};
}

macro_rules! rewrite_optional_port {
    ($target:expr, $old_source:expr, $new_sources:expr) => {{
        let success = $target.map_or(false, |t| t == $old_source);
        if success {
            assert!($new_sources.len() == 1);
            $target = Some($new_sources[0]);
        }
        success
    }};
}

static GLOBAL_ID_GENERATOR: AtomicUsize = AtomicUsize::new(0);
pub fn next_id() -> NodeID {
    GLOBAL_ID_GENERATOR.fetch_add(1, Ordering::SeqCst)
}

pub trait Node: Any + Debug + Send + Sync {
    fn accept(&self, visitor: &mut dyn NodeVisitor) -> Box<dyn Any>;
    fn as_any(&self) -> &dyn Any;
    fn as_any_mut(&mut self) -> &mut dyn Any;
    fn clone_box(&self) -> Box<dyn Node>;
    fn get_inputs(&self) -> Vec<EdgeID>;
    fn get_outputs(&self) -> Vec<EdgeID>;
    fn rewrite_source(&mut self, _old_source: EdgeID, _new_sources: Vec<EdgeID>) -> bool {
        panic!("Node {:?} does not support source rewrite", self);
    }
    fn rewrite_target(&mut self, _old_target: EdgeID, _new_targets: Vec<EdgeID>) -> bool {
        panic!("Node {:?} does not support target rewrite", self);
    }
    fn get_id(&self) -> usize;
    fn get_tile_size(&self) -> Option<[SymTileDim; 2]>;
    fn set_tile_size(&mut self, tile_size: [SymTileDim; 2]);

    fn get_meta(&self) -> &NodeMeta { &DEFAULT_META }
    fn get_meta_mut(&mut self) -> &mut NodeMeta {
        panic!("Node {:?} does not support mutable meta", self);
    }

}


impl Clone for Box<dyn Node> {
    fn clone(&self) -> Self {
        self.clone_box()
    }
}

static DEFAULT_META: NodeMeta = NodeMeta {
    collective: false,
    chiplet_placement: None,
    context: None,
    placement_group: None,
    out_shape: None,
    merge_isolated_region: false,
};

/// File IO:
/// - We assume data is stored in `file_path_id.hex` and metadata in `file_path_id_metadata.hex`
#[derive(Clone)]
pub struct AddressReader {
    pub output: EdgeID,
    pub id: usize,
    pub meta: NodeMeta,
    // pub data: Option<ArrayD<Scalar>>,
    // pub file_path: Option<String>,
    pub file_path_id: usize,
    pub tile_size: Option<[SymTileDim; 2]>,
    pub transposed_read: bool, // whether the physical tile should be transposed
    pub tensor_shape_tiled: Vec<SymTileDim>,
    pub out_shape_tiled: Vec<SymTileDim>,
    pub stride_tiled: Vec<SymTileDim>,
    pub dtype: Scalar,
    /// Tile offset along the parallelized dimension for interleaved parallel access.
    /// Copy i starts at tile `par_offset` and strides by `par_factor` in the parallelized dim.
    pub par_offset: usize,
}

impl AddressReader {
    pub fn new(input: EdgeID, output: EdgeID, file_path_id: usize, dtype: Scalar) -> Self {
        Self {
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            // data: None,
            // file_path: None,
            file_path_id,
            tile_size: None,
            transposed_read: false,
            tensor_shape_tiled: Vec::new(),
            out_shape_tiled: Vec::new(),
            stride_tiled: Vec::new(),
            dtype,
            par_offset: 0,
        }
    }

    // pub fn new_with_data(
    //     input: EdgeID,output: EdgeID,
    //     data: ArrayD<Scalar>,
    //     dtype: Scalar,
    // ) -> Self {
    //     Self {
    //         input,
    //         output,
    //         id: next_id(),
    //         meta: NodeMeta::default(),
    //         // data: Some(data),
    //         // file_path: None,
    //         tile_size: None,
    //         transposed_read: false,
    //         tensor_shape_tiled: Vec::new(),
    //         stride_tiled: Vec::new(),
    //         out_shape_tiled: Vec::new(),
    //         dtype,
    //     }
    // }

    pub fn new_with_tile_size(
        output: EdgeID,
        file_path_id: usize,
        tile_size: [SymTileDim; 2],
        tensor_shape_tiled: Vec<SymTileDim>,
        stride_tiled: Vec<SymTileDim>,
        out_shape_tiled: Vec<SymTileDim>,
        transposed: bool,
        dtype: Scalar,
    ) -> Self {
        Self {
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            // data: None,
            file_path_id,
            tile_size: Some(tile_size),
            transposed_read: transposed,
            tensor_shape_tiled,
            stride_tiled,
            out_shape_tiled,
            dtype,
            par_offset: 0,
        }
    }

    // pub fn new_with_data_and_tile_size(
    //     input: EdgeID,
    //     outputs: Vec<EdgeID>,
    //     data: ArrayD<Scalar>,
    //     tile_size: [SymTileDim; 2],
    //     tensor_shape_tiled: Vec<SymTileDim>,
    //     stride_tiled: Vec<SymTileDim>,
    //     out_shape_tiled: Vec<SymTileDim>,
    //     dtype: Scalar,
    // ) -> Self {
    //     Self {
    //         input,
    //         outputs,
    //         id: next_id(),
    //         meta: NodeMeta::default(),
    //         data: Some(data),
    //         file_path: None,
    //         tile_size: Some(tile_size),
    //         transposed_read: false,
    //         tensor_shape_tiled,
    //         stride_tiled,
    //         out_shape_tiled,
    //         dtype,
    //     }
    // }
}

impl Node for AddressReader {
    impl_default_functions!(visit_address_reader);

    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![]
    }

    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        false
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        // rewrite_vec!(self.output, old_target, new_targets)
        rewrite_port!(self.output, old_target, new_targets)
    }

    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

impl Debug for AddressReader {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(
            f,
            "AddressReader {{ output: {:?}, id: {}, \
          tensor_shape_tiled: {:?}, out_shape_tiled: {:?}, tile_size: {:?} }}",
            self.output,
            self.id,
            self.tensor_shape_tiled,
            self.out_shape_tiled,
            self.tile_size
        )
    }
}

#[derive(Debug, Clone)]
pub struct RandomAddressReader {
    pub input: EdgeID, // raddr
    pub output: EdgeID,
    pub id: usize,
    pub meta: NodeMeta,
    pub file_path_id: usize,
    // pub data: Option<ArrayD<Scalar>>,
    pub tile_size: Option<[SymTileDim; 2]>,
    pub transposed_read: bool,
    pub tensor_shape_tiled: Vec<SymTileDim>,
    pub base_addr_byte_offset: usize,
    pub dtype: Scalar,
    pub scale_row: Option<usize>,
    pub scale_col: Option<usize>,
}

impl RandomAddressReader {
    pub fn new(
        input: EdgeID,
        output: EdgeID,
        file_path_id: usize,
        base_addr_byte_offset: usize,
        dtype: Scalar,
    ) -> Self {
        Self {
            input,
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            // data: None,
            file_path_id,
            tile_size: None,
            transposed_read: false,
            tensor_shape_tiled: Vec::new(),
            base_addr_byte_offset,
            dtype,
            scale_row: None,
            scale_col: None,
        }
    }

    // pub fn new_with_data(
    //     input: EdgeID,
    //     output: EdgeID,
    //     data: ArrayD<Scalar>,
    //     dtype: Scalar,
    //     base_addr_byte_offset: usize,
    // ) -> Self {
    //     Self {
    //         input,
    //         output,
    //         id: next_id(),
            //         meta: NodeMeta::default(),
    //         data: Some(data),
    //         tile_size: None,
    //         transposed_read: false,
    //         tensor_shape_tiled: Vec::new(),
    //         base_addr_byte_offset,
    //         dtype,
    //     }
    // }

    pub fn new_with_tile_size(
        input: EdgeID,
        output: EdgeID,
        file_path_id: usize,
        tile_size: [SymTileDim; 2],
        tensor_shape_tiled: Vec<SymTileDim>,
        base_addr_byte_offset: usize,
        dtype: Scalar,
        scale_row: Option<usize>,
        scale_col: Option<usize>,
    ) -> Self {
        Self {
            input,
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            file_path_id,
            // data: None,
            tile_size: Some(tile_size),
            transposed_read: false,
            tensor_shape_tiled,
            base_addr_byte_offset,
            dtype,
            scale_row,
            scale_col,
        }
    }

    // pub fn new_with_data_and_tile_size(
    //     input: EdgeID,
    //     output: EdgeID,
    //     data: ArrayD<Scalar>,
    //     tile_size: [SymTileDim; 2],
    //     tensor_shape_tiled: Vec<SymTileDim>,
    //     dtype: Scalar,
    //     base_addr_byte_offset: usize,
    // ) -> Self {
    //     Self {
    //         input,
    //         output,
    //         id: next_id(),
            //         meta: NodeMeta::default(),
    //         data: Some(data),
    //         tile_size: Some(tile_size),
    //         transposed_read: false,
    //         tensor_shape_tiled,
    //         base_addr_byte_offset,
    //         dtype,
    //     }
    // }
}

impl Node for RandomAddressReader {
    impl_default_functions!(visit_random_address_reader);

    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }

    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }

    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

#[derive(Debug, Clone)]
pub struct AddressWriter {
    pub input: EdgeID,
    pub id: usize,
    pub meta: NodeMeta,
    pub file_path_id: usize,
    pub tile_size: Option<[SymTileDim; 2]>,
    pub tensor_shape_tiled: Vec<SymTileDim>,
    pub dtype: Scalar,
    /// Tile offset along the parallelized dimension for interleaved parallel access.
    pub par_offset: usize,
}

impl AddressWriter {
    pub fn new(
        input: EdgeID,
        file_path_id: usize,
        tensor_shape_tiled: Vec<SymTileDim>,
        dtype: Scalar,
    ) -> Self {
        Self {
            input,
            id: next_id(),
            meta: NodeMeta::default(),
            file_path_id,
            tile_size: None,
            tensor_shape_tiled,
            dtype,
            par_offset: 0,
        }
    }

    // pub fn new_with_data(
    //     inputs: Vec<EdgeID>,
    //     output: EdgeID,
    //     data: ArrayD<Scalar>,
    //     dtype: Scalar,
    // ) -> Self {
    //     Self {
    //         inputs,
    //         output,
    //         id: next_id(),
            //         meta: NodeMeta::default(),
    //         tile_size: None,
    //         tensor_shape_tiled: vec![],
    //         dtype,
    //     }
    // }

    pub fn new_with_tile_size(
        input: EdgeID,
        file_path_id: usize,
        tile_size: [SymTileDim; 2],
        tensor_shape_tiled: Vec<SymTileDim>,
        dtype: Scalar,
    ) -> Self {
        Self {
            input,
            id: next_id(),
            meta: NodeMeta::default(),
            file_path_id,
            tile_size: Some(tile_size),
            tensor_shape_tiled,
            dtype,
            par_offset: 0,
        }
    }
}

impl Node for AddressWriter {
    impl_default_functions!(visit_address_writer);

    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }

    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        false
    }

    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

#[derive(Debug, Clone)]
pub struct RandomAddressWriter {
    // Data at 0, addresses at 1
    pub input: Vec<EdgeID>,
    pub output: EdgeID,
    pub id: usize,
    pub meta: NodeMeta,
    pub file_path_id: usize,
    pub tile_size: Option<[SymTileDim; 2]>,
    pub transposed_write: bool,
    pub tensor_shape_tiled: Vec<SymTileDim>,
    pub base_addr_byte: usize,
    pub dtype: Scalar,
    pub scale_row: Option<usize>,
    pub scale_col: Option<usize>,
}

impl RandomAddressWriter {
    pub fn new(
        input: Vec<EdgeID>,
        output: EdgeID,
        file_path_id: usize,
        tensor_shape_tiled: Vec<SymTileDim>,
        base_addr_byte: usize,
        dtype: Scalar,
    ) -> Self {
        Self {
            input,
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            file_path_id,
            tile_size: None,
            transposed_write: false,
            tensor_shape_tiled,
            base_addr_byte,
            dtype,
            scale_row: None,
            scale_col: None,
        }
    }

    pub fn new_with_tile_size(
        input: Vec<EdgeID>,
        output: EdgeID,
        file_path_id: usize,
        tile_size: [SymTileDim; 2],
        transposed_write: bool,
        tensor_shape_tiled: Vec<SymTileDim>,
        base_addr_byte: usize,
        dtype: Scalar,
        scale_row: Option<usize>,
        scale_col: Option<usize>,
    ) -> Self {
        Self {
            input,
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            file_path_id,
            tile_size: Some(tile_size),
            transposed_write,
            tensor_shape_tiled,
            base_addr_byte,
            dtype,
            scale_row,
            scale_col,
        }
    }
}

impl Node for RandomAddressWriter {
    impl_default_functions!(visit_random_address_writer);

    fn get_inputs(&self) -> Vec<EdgeID> {
        self.input.clone()
    }

    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_vec!(self.input, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }

    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

// This one is used in addition to a bufferize to accumulate logical tiles.
#[derive(Debug, Clone)]
pub struct AccumLogicalTile {
    pub input_in: EdgeID,
    pub input_partial_sum: EdgeID,
    pub output_partial_sum: EdgeID,
    pub sum: EdgeID,
    pub fold: TypelessFunction,
    pub rank: usize,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl AccumLogicalTile {
    pub fn new(
        input_in: EdgeID,
        input_partial_sum: EdgeID,
        output_partial_sum: EdgeID,
        sum: EdgeID,
        fold: TypelessFunction,
        rank: usize,
    ) -> Self {
        Self {
            input_in,
            input_partial_sum,
            output_partial_sum,
            sum,
            fold,
            rank,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
        }
    }

    pub fn new_with_tile_size(
        input_in: EdgeID,
        input_partial_sum: EdgeID,
        output_partial_sum: EdgeID,
        sum: EdgeID,
        fold: TypelessFunction,
        rank: usize,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            input_in,
            input_partial_sum,
            output_partial_sum,
            sum,
            fold,
            rank,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
        }
    }
}

impl Node for AccumLogicalTile {
    impl_default_functions!(visit_accum_logical_tile);

    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input_in, self.input_partial_sum]
    }

    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output_partial_sum, self.sum]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input_in, old_source, new_sources)
            || rewrite_port!(self.input_partial_sum, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output_partial_sum, old_target, new_targets)
            || rewrite_port!(self.sum, old_target, new_targets)
    }

    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

#[derive(Debug, Clone)]
pub struct Accum {
    pub inputs: Vec<EdgeID>,
    pub output: EdgeID,
    pub fold: TypelessFunction,
    pub rank: usize,
    pub init: Scalar,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl Accum {
    pub fn new(
        inputs: Vec<EdgeID>,
        output: EdgeID,
        fold: TypelessFunction,
        rank: usize,
        init: Scalar,
    ) -> Self {
        Self {
            inputs,
            output,
            fold,
            rank,
            init,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
        }
    }

    pub fn new_with_tile_size(
        inputs: Vec<EdgeID>,
        output: EdgeID,
        fold: TypelessFunction,
        rank: usize,
        init: Scalar,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            inputs,
            output,
            fold,
            rank,
            init,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
        }
    }
}

impl Node for Accum {
    impl_default_functions!(visit_accum);

    fn get_inputs(&self) -> Vec<EdgeID> {
        self.inputs.clone()
    }

    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_vec!(self.inputs, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }

    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

/// IR axis for protobuf [`step_perf_ir_proto::accum_func::AccumFn`] `RetileRow` / `RetileCol`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum AccumRetileAxis {
    Row,
    Col,
}

/// Single-stream retile accumulator (hardware `AccumRetile` / column gather), not a binary [`Accum`].
#[derive(Debug, Clone)]
pub struct AccumRetile {
    pub bf16_rows: bool,
    pub input: EdgeID,
    pub output: EdgeID,
    pub rank: usize,
    /// Width of the gather window (from protobuf `tile_col` for row retile, `tile_row` for col retile).
    pub retile_until: usize,
    pub axis: AccumRetileAxis,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl AccumRetile {
    pub fn new(
        input: EdgeID,
        output: EdgeID,
        rank: usize,
        retile_until: usize,
        axis: AccumRetileAxis,
    ) -> Self {
        Self {
            bf16_rows: false,
            input,
            output,
            rank,
            retile_until,
            axis,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
        }
    }

    pub fn new_with_tile_size(
        input: EdgeID,
        output: EdgeID,
        rank: usize,
        retile_until: usize,
        axis: AccumRetileAxis,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            bf16_rows: false,
            input,
            output,
            rank,
            retile_until,
            axis,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
        }
    }
}

impl Node for AccumRetile {
    impl_default_functions!(visit_accum_retile);

    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }

    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }

    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

/// PMU-backed retile accumulator (the "big" version of [`AccumRetile`]).
/// Uses a buffer to accumulate `retile_until` physical tiles into one logical tile by
/// stacking rows, analogous to how [`AccumLogicalTile`] wraps [`crate::compiler::graph::nodes::Accum`].
#[derive(Debug, Clone)]
pub struct LogicalTileAccumRetile {
    pub input_in: EdgeID,
    pub input_partial: EdgeID,
    pub output_partial: EdgeID,
    pub output: EdgeID,
    pub rank: usize,
    pub retile_until: usize,
    pub axis: AccumRetileAxis,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl LogicalTileAccumRetile {
    pub fn new(
        input_in: EdgeID,
        input_partial: EdgeID,
        output_partial: EdgeID,
        output: EdgeID,
        rank: usize,
        retile_until: usize,
        axis: AccumRetileAxis,
    ) -> Self {
        Self {
            input_in,
            input_partial,
            output_partial,
            output,
            rank,
            retile_until,
            axis,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
        }
    }

    pub fn new_with_tile_size(
        input_in: EdgeID,
        input_partial: EdgeID,
        output_partial: EdgeID,
        output: EdgeID,
        rank: usize,
        retile_until: usize,
        axis: AccumRetileAxis,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            input_in,
            input_partial,
            output_partial,
            output,
            rank,
            retile_until,
            axis,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
        }
    }
}

impl Node for LogicalTileAccumRetile {
    impl_default_functions!(visit_logical_tile_accum_retile);

    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input_in, self.input_partial]
    }

    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output_partial, self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input_in, old_source, new_sources)
            || rewrite_port!(self.input_partial, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output_partial, old_target, new_targets)
            || rewrite_port!(self.output, old_target, new_targets)
    }

    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

#[derive(Debug, Clone)]
pub struct Broadcast {
    /// Keep the source-side tile anchor when injecting into a distributed receiver tree.
    pub routing_anchor: bool,
    pub input: EdgeID,
    pub outputs: Vec<EdgeID>,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl Broadcast {
    pub fn new(input: EdgeID, outputs: Vec<EdgeID>) -> Self {
        Self {
            routing_anchor: false,
            input,
            outputs,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
        }
    }

    pub fn new_with_tile_size(
        input: EdgeID,
        outputs: Vec<EdgeID>,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            routing_anchor: false,
            input,
            outputs,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
        }
    }
}

impl Node for Broadcast {
    impl_default_functions!(visit_broadcast);

    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }

    fn get_outputs(&self) -> Vec<EdgeID> {
        self.outputs.clone()
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_vec!(self.outputs, old_target, new_targets)
    }

    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

/// Multi-head retile configuration for a [`Bufferize`] node.
///
/// When present, the buffer operates as a retile unit: incoming data is stored
/// in per-row chains and read back using `n_heads` independent head pointers,
/// each reading `burst` elements before switching to the next head.
#[derive(Debug, Clone, Copy)]
pub struct RetileConfig {
    /// Number of active read heads: u16 field; current hardware table supports 1..=256.
    pub n_heads: u16,
    /// Elements to read from each head before switching to the next.
    pub burst: u16,
    /// Source tile dimension (e.g. 1 for 1x1 untiled rows).
    pub source_tile: u16,
    /// Target tile dimension (e.g. 2 for 2x2 tiles).
    pub target_tile: u16,
    /// When `false` (default), the retile is a *gather*: 2 inner stop-token
    /// levels are added to the stream (turning `[R, C]` into
    /// `[R/n_heads, C/burst, n_heads, burst]`).
    ///
    /// When `true`, the retile is a *scatter* (inverse gather): `orig.st` is
    /// passed through with the 2 inner stop-token levels stripped, undoing a
    /// prior gather and turning `[R/n_heads, C/burst, n_heads, burst]` back
    /// into `[R, C]`.
    pub inverse: bool,
    /// Stop-token rank consumed by the retile phase: a row closes when
    /// `t.st >= rank`, and the gather emit adds levels at `rank`, `rank+1`,
    /// `rank+2`.
    ///
    /// When the enclosing [`Bufferize`] is in **fused** mode (retile + PMU
    /// chunk-and-replay in one node), this is the retile-phase rank and is
    /// distinct from [`Bufferize::rank`] which holds the PMU chunk rank.
    pub rank: u8,
}

/// Fully-resolved parallel-reorder geometry for a retile [`Bufferize`], computed
/// by the downtiler (where the systolic parallel factor `p` and operand shapes
/// are known) and consumed verbatim by packed_codegen to emit a BSV
/// `ParallelConfig`. Stored on the node so codegen does no geometry inference.
///
/// Combined with [`Bufferize::retile_tile_dims`] (`[tile_rows, tile_cols]`):
/// `n = tile_cols / cols_per_chunk`, `m = tile_rows / rows_per_mgroup`.
///
/// This is independent of [`RetileConfig`]: dfsim's spatial reorder is driven
/// solely by `RetileConfig::{n_heads, burst}`, while the BSV parallel reorder
/// (esp. the inverse/scatter `Blocked_To_Linear`, whose `p` factor lives in
/// `source_tile`, not `n_heads`) needs the resolved values captured here.
#[derive(Debug, Clone, Copy)]
pub struct ParallelReorder {
    /// BSV `ParallelConfig.rows_per_mgroup` (= rows / m).
    pub rows_per_mgroup: u16,
    /// BSV `ParallelConfig.cols_per_chunk` (= cols / n).
    pub cols_per_chunk: u16,
    /// `true` → `Linear_To_Blocked` (forward gather); `false` →
    /// `Blocked_To_Linear` (inverse scatter).
    pub linear_to_blocked: bool,
}

#[derive(Debug, Clone, Copy)]
pub enum BufferizeAccumFn {
    Sum, RetileRow, RetileCol,
}

#[derive(Debug, Clone)]
pub struct Bufferize {
    pub data_inputs: Vec<EdgeID>,
    pub token_outputs: Vec<EdgeID>,
    pub token_requests: Vec<EdgeID>,
    pub data_outputs: Vec<EdgeID>,
    pub rank: usize,
    pub size: Option<usize>,
    /// Exact physical tile entries in one buffered chunk; unknown when absent.
    /// Encoded as zero when absent; eligible PMUs use it to select a fixed pool.
    pub size_hint: Option<u16>,
    pub permute: Vec<usize>,
    pub transpose: bool,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
    /// Cache eviction priority. `None` means "use rank as default".
    pub evict_priority: Option<u8>,
    /// BSV `BufferizeConfig.accum_rank`: stop-token threshold for accum-fill (PMU).
    pub accum_rank: Option<u8>,
    /// BSV `BufferizeConfig.accum_fn`: the function to use for accumulation.
    pub accum_fn: Option<BufferizeAccumFn>,
    /// When `accum_rank` is set and this is true, the dim collapsed by the
    /// accumulator corresponds to a *logical* (t_st-level) dim — typically
    /// the `K_log` reduction inside `BinaryMapAccum` lowered via
    /// `Downtiler::visit_accum`. The PMU drain then decrements `t_st` on the
    /// drained tile so the reduced level disappears from the inferred logical
    /// shape downstream. Leave `false` for purely physical reductions (e.g.
    /// the K_hw partial-sum loop inside `visit_matmul`).
    pub accum_reduces_t_st_level: bool,
    /// When true, the chunk-and-replay drain path promotes the drained last
    /// tile's `t_st` by the triggering Ref's `token_st` (same delta the `st`
    /// receives), so an outer logical iteration on the token loop — e.g. a
    /// user-authored `RepeatRef` replaying Q over the N iteration of K —
    /// shows up as a new logical level downstream. Default `false` so the
    /// purely physical scatter/replay inserted by `Downtiler::visit_matmul`
    /// / `visit_accum` is unaffected. Set `true` from the IR builder
    /// (`AnnotateBufferTokenPromotion` pass) for any Bufferize whose token
    /// loop is closed by a Repeat\* node.
    pub token_promotes_t_st_level: bool,
    /// BSV `BufferizeConfig.self_loop_repeat`. When zero, packed BSV codegen may infer this
    /// from a [`RepeatStatic`] on the token loop in the same group.
    pub self_loop_repeat: u16,
    /// BSV `BufferizeConfig.storage_limit`. `None` keeps the previous packed-codegen default.
    pub storage_limit: Option<u32>,

    /// BSV `BufferizeConfig.passthrough` (`rg_passthrough` in
    /// `hardware/src/SMU/BSV_PMU.bsv`). A normal Bufferize chops its stream
    /// into per-rank sub-streams and gates each chunk's release on the token
    /// slot -- a token ROUND TRIP. Passthrough "appends one continuous linked
    /// list: never emit a chunk ... and never gates on the token slot", so it
    /// still stores but releases on the natural set-full boundary.
    ///
    /// Needed on a reconvergent fast path or a phase boundary, where the
    /// round trip deadlocks rather than decouples. Carried from the frontend
    /// via `Bufferize.passthrough` in ops.proto; packed codegen hardcoded
    /// `False` before this existed, making the mode unreachable.
    pub passthrough: bool,

    /// dfsim's `BufferNode` retile configuration (see [`RetileConfig`]). When set, dfsim runs a
    /// retile sub-phase alongside/instead of the PMU chunk-and-replay path. Set by the downtiler
    /// at SystolicArray gather/scatter sites; `None` elsewhere.
    pub retile: Option<RetileConfig>,

    /// Tile-grid extents (in physical tile units) of the region this node's `retile`
    /// reorders: `[tile_rows, tile_cols]` = `[tile_size_y, tile_size_x]`.
    /// Set by the downtiler at SystolicArray gather/scatter sites; `None`
    /// elsewhere. packed_codegen derives BSV `ParallelConfig` as
    /// `n = tile_cols / burst`, `m = tile_rows / n_heads`,
    /// `rows_per_mgroup = n_heads`, `cols_per_chunk = burst`.
    pub retile_tile_dims: Option<[u16; 2]>,
    /// Fully-resolved BSV parallel-reorder geometry for this retile node (gather
    /// `Linear_To_Blocked` or scatter `Blocked_To_Linear`). Set by the downtiler
    /// alongside `retile_tile_dims`; `None` elsewhere (and for trivial
    /// passthrough retiles that need no reorder).
    pub parallel_reorder: Option<ParallelReorder>,
}

impl Bufferize {
    pub fn new(input: EdgeID, output: EdgeID, rank: usize) -> Self {
        Self {
            data_inputs: vec![input],
            token_outputs: vec![output],
            token_requests: vec![],
            data_outputs: vec![],
            rank: rank,
            permute: Vec::new(),
            size: None,
            id: next_id(),
            meta: NodeMeta::default(),
            transpose: false,
            tile_size: None,
            evict_priority: None,
            accum_rank: None,
            accum_fn: None,
            accum_reduces_t_st_level: false,
            token_promotes_t_st_level: false,
            self_loop_repeat: 0,
            storage_limit: None,
            size_hint: None,
            passthrough: false,
            retile: None,
            retile_tile_dims: None,
            parallel_reorder: None,
        }
    }

    pub fn new_with_tile_size(
        input: EdgeID,
        output: EdgeID,
        rank: usize,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            data_inputs: vec![input],
            token_outputs: vec![output],
            token_requests: vec![],
            data_outputs: vec![],
            accum_fn: None,
            rank: rank,
            permute: Vec::new(),
            size: None,
            id: next_id(),
            meta: NodeMeta::default(),
            transpose: false,
            tile_size: Some(tile_size),
            evict_priority: None,
            accum_rank: None,
            accum_reduces_t_st_level: false,
            token_promotes_t_st_level: false,
            self_loop_repeat: 0,
            storage_limit: None,
            size_hint: None,
            passthrough: false,
            retile: None,
            retile_tile_dims: None,
            parallel_reorder: None,
        }
    }

    pub fn new_inlined_streamify(
        inputs: Vec<EdgeID>,
        token_outputs: Vec<EdgeID>,
        token_requests: Vec<EdgeID>,
        data_outputs: Vec<EdgeID>,
        rank: usize,
        permute: Vec<usize>,
        transpose: bool,
        size: Option<usize>,
        id: usize,
    ) -> Self {
        Self {
            data_inputs: inputs,
            token_outputs: token_outputs,
            token_requests,
            data_outputs,
            rank,
            permute,
            size,
            id: id,
            meta: NodeMeta::default(),
            transpose,
            tile_size: None,
            evict_priority: None,
            accum_rank: None,
            accum_reduces_t_st_level: false,
            token_promotes_t_st_level: false,
            self_loop_repeat: 0,
            storage_limit: None,
            size_hint: None,
            passthrough: false,
            retile: None,
            retile_tile_dims: None,
            parallel_reorder: None,
            accum_fn: None,
        }
    }

    pub fn new_inlined_streamify_with_tile_size(
        inputs: Vec<EdgeID>,
        token_outputs: Vec<EdgeID>,
        token_requests: Vec<EdgeID>,
        data_outputs: Vec<EdgeID>,
        rank: usize,
        permute: Vec<usize>,
        transpose: bool,
        size: Option<usize>,
        id: usize,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            data_inputs: inputs,
            token_outputs: token_outputs,
            token_requests,
            data_outputs,
            rank,
            permute,
            size,
            id: id,
            meta: NodeMeta::default(),
            transpose,
            tile_size: Some(tile_size),
            evict_priority: None,
            accum_rank: None,
            accum_reduces_t_st_level: false,
            token_promotes_t_st_level: false,
            self_loop_repeat: 0,
            storage_limit: None,
            size_hint: None,
            passthrough: false,
            retile: None,
            retile_tile_dims: None,
            parallel_reorder: None,
            accum_fn: None,
        }
    }
}

impl Node for Bufferize {
    impl_default_functions!(visit_bufferize);

    fn get_inputs(&self) -> Vec<EdgeID> {
        self.data_inputs
            .iter()
            .cloned()
            .chain(self.token_requests.iter().cloned())
            .collect()
    }

    fn get_outputs(&self) -> Vec<EdgeID> {
        self.token_outputs
            .iter()
            .cloned()
            .chain(self.data_outputs.iter().cloned())
            .collect()
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        [
            rewrite_vec!(self.data_inputs, old_source, new_sources),
            rewrite_vec!(self.token_requests, old_source, new_sources),
        ]
        .iter()
        .any(|f| *f)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        [
            rewrite_vec!(self.data_outputs, old_target, new_targets),
            rewrite_vec!(self.token_outputs, old_target, new_targets),
        ]
        .iter()
        .any(|f| *f)
    }

    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

#[derive(Debug, Clone)]
pub struct Concatenate {
    pub inputs: Vec<EdgeID>,
    pub output: EdgeID,
    pub rank: usize,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl Concatenate {
    pub fn new(inputs: Vec<EdgeID>, output: EdgeID, rank: usize) -> Self {
        Self {
            inputs,
            output,
            rank,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
        }
    }

    pub fn new_with_tile_size(
        inputs: Vec<EdgeID>,
        output: EdgeID,
        rank: usize,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            inputs,
            output,
            rank,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
        }
    }
}

impl Node for Concatenate {
    impl_default_functions!(visit_concatenate);

    fn get_inputs(&self) -> Vec<EdgeID> {
        self.inputs.clone()
    }

    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_vec!(self.inputs, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }

    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

/// This corresponds to the `LinearOffChipLoadRef` in the new step_perf_ir.
/// We remove the `Dyn` prefix in step_perf_ir because the shape of the tensor being read in known statically.
/// Instead, to specify the repeat factor is data-dependent, we use a `Ref` postfixed name.
/// Since the underlying tensor is known statically, we keep the `shape` field's type as `Vec<usize>`.
/// However, as we support dynamic tile sizes, the `tile_size` field's type is changed to be
/// consistent with other operators and enabling reading dynamically shaped tiles from offchip
/// in the future.
#[derive(Debug, Clone)]
pub struct AddressReaderRef {
    pub input: EdgeID, // ref stream id
    pub output: EdgeID,
    pub id: usize,
    pub meta: NodeMeta,
    // pub data: Option<ArrayD<Scalar>>,
    pub file_path_id: usize,
    pub tile_size: Option<[SymTileDim; 2]>,
    pub transposed_read: bool,
    pub tensor_shape_tiled: Vec<SymTileDim>,
    pub out_shape_tiled: Vec<SymTileDim>,
    pub stride_tiled: Vec<SymTileDim>,
    pub dtype: Scalar,
    pub trigger_rank: usize,
    /// Tile offset along the parallelized dimension for interleaved parallel access.
    pub par_offset: usize,
    /// BSV lowering only: a RandomOffChipLoad is still modeled by the Rust
    /// simulator as AddressReaderRef, but its address payload and byte base
    /// must survive parsing for the hardware Address start mode.
    pub bsv_random_base_byte: Option<u64>,
}

impl AddressReaderRef {
    pub fn new(
        input: EdgeID,
        output: EdgeID,
        file_path_id: usize,
        trigger_rank: usize,
        dtype: Scalar,
    ) -> Self {
        Self {
            input,
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            file_path_id,
            tile_size: None,
            transposed_read: false,
            tensor_shape_tiled: Vec::new(),
            stride_tiled: Vec::new(),
            out_shape_tiled: Vec::new(),
            trigger_rank,
            dtype,
            par_offset: 0,
            bsv_random_base_byte: None,
        }
    }

    pub fn new_with_tile_size(
        input: EdgeID,
        output: EdgeID,
        file_path_id: usize,
        tile_size: [SymTileDim; 2],
        transposed_read: bool,
        tensor_shape_tiled: Vec<SymTileDim>,
        stride_tiled: Vec<SymTileDim>,
        out_shape_tiled: Vec<SymTileDim>,
        trigger_rank: usize,
        dtype: Scalar,
    ) -> Self {
        Self {
            input,
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            file_path_id,
            tile_size: Some(tile_size),
            transposed_read,
            tensor_shape_tiled,
            stride_tiled,
            out_shape_tiled,
            trigger_rank,
            dtype,
            par_offset: 0,
            bsv_random_base_byte: None,
        }
    }

    // pub fn new_with_data_and_tile_size(
    //     input: EdgeID,
    //     output: EdgeID,
    //     id: usize,
    //     data: ArrayD<Scalar>,
    //     tile_size: [SymTileDim; 2],
    //     transposed_read: bool,
    //     tensor_shape_tiled: Vec<SymTileDim>,
    //     stride_tiled: Vec<SymTileDim>,
    //     out_shape_tiled: Vec<SymTileDim>,
    //     trigger_rank: usize,
    //     dtype: Scalar,
    // ) -> Self {
    //     Self {
    //         input,
    //         output,
    //         id,
    //         data: Some(data),
    //         tile_size: Some(tile_size),
    //         transposed_read,
    //         tensor_shape_tiled,
    //         stride_tiled,
    //         out_shape_tiled,
    //         trigger_rank,
    //         dtype,
    //     }
    // }

    pub fn set_tile_size(&mut self, tile_size: [SymTileDim; 2]) {
        self.tile_size = Some(tile_size);
    }
}

impl Node for AddressReaderRef {
    impl_default_functions!(visit_address_reader_ref);

    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }

    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }

    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

#[derive(Debug, Clone)]
pub struct Enumerate {
    pub inputs: Vec<EdgeID>,
    pub outputs: Vec<EdgeID>,
    pub rank: usize,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl Enumerate {
    pub fn new(inputs: Vec<EdgeID>, output: EdgeID, rank: usize) -> Self {
        Self {
            inputs,
            outputs: vec![output],
            rank,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
        }
    }

    pub fn new_with_tile_size(
        inputs: Vec<EdgeID>,
        output: EdgeID,
        rank: usize,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            inputs,
            outputs: vec![output],
            rank,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
        }
    }
}

impl Node for Enumerate {
    impl_default_functions!(visit_enumerate);

    fn get_inputs(&self) -> Vec<EdgeID> {
        self.inputs.clone()
    }

    fn get_outputs(&self) -> Vec<EdgeID> {
        self.outputs.clone()
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        let b = rewrite_vec!(self.inputs, old_source, new_sources);
        b
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        let b = rewrite_vec!(self.outputs, old_target, new_targets);
        b
    }

    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

#[derive(Debug, Clone, Hash, PartialEq, Eq)]
pub struct FlatMap {
    pub in_stream: Option<EdgeID>,
    pub fn_send: Option<EdgeID>,
    pub fn_rcv: EdgeID,
    pub out_stream: EdgeID,
    pub rank: usize,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl FlatMap {
    pub fn new(
        in_stream: EdgeID,
        fn_send: EdgeID,
        fn_rcv: EdgeID,
        out_stream: EdgeID,
        rank: usize,
    ) -> Self {
        Self {
            in_stream: Some(in_stream),
            fn_send: Some(fn_send),
            fn_rcv,
            out_stream,
            rank,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
        }
    }

    pub fn new_no_send(fn_rcv: EdgeID, out_stream: EdgeID, rank: usize) -> Self {
        Self {
            in_stream: None,
            fn_send: None,
            fn_rcv,
            out_stream,
            rank,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
        }
    }

    pub fn new_with_tile_size(
        in_stream: EdgeID,
        fn_send: EdgeID,
        fn_rcv: EdgeID,
        out_stream: EdgeID,
        rank: usize,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            in_stream: Some(in_stream),
            fn_send: Some(fn_send),
            fn_rcv,
            out_stream,
            rank,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
        }
    }

    pub fn new_no_send_with_tile_size(
        fn_rcv: EdgeID,
        out_stream: EdgeID,
        rank: usize,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            in_stream: None,
            fn_send: None,
            fn_rcv,
            out_stream,
            rank,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
        }
    }
}

impl Node for FlatMap {
    impl_default_functions!(visit_flatmap);

    fn get_inputs(&self) -> Vec<EdgeID> {
        let mut vec = Vec::new();
        if let Some(in_stream) = self.in_stream {
            vec.push(in_stream);
        }
        vec.push(self.fn_rcv);
        vec
    }

    fn get_outputs(&self) -> Vec<EdgeID> {
        let mut vec = Vec::new();
        if let Some(fn_send) = self.fn_send {
            vec.push(fn_send);
        }
        vec.push(self.out_stream);
        vec
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_optional_port!(self.in_stream, old_source, new_sources)
            || rewrite_port!(self.fn_rcv, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_optional_port!(self.fn_send, old_target, new_targets)
            || rewrite_port!(self.out_stream, old_target, new_targets)
    }

    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

#[derive(Debug, Clone)]
pub struct Flatten {
    pub input: EdgeID,
    pub output: EdgeID,
    pub ranks: Vec<usize>,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl Flatten {
    pub fn new(input: EdgeID, output: EdgeID, ranks: Vec<usize>) -> Self {
        Self {
            input,
            output,
            ranks,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
        }
    }

    pub fn new_with_tile_size(
        input: EdgeID,
        output: EdgeID,
        ranks: Vec<usize>,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            input,
            output,
            ranks,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
        }
    }
}

impl Node for Flatten {
    impl_default_functions!(visit_flatten);

    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }

    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }

    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

#[derive(Debug, Clone)]
pub struct FilterLastTile {
    pub input: EdgeID,
    pub output: EdgeID,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl FilterLastTile {
    pub fn new(input: EdgeID, output: EdgeID) -> Self {
        Self {
            input,
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
        }
    }

    pub fn new_with_tile_size(
        input: EdgeID,
        output: EdgeID,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            input,
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
        }
    }
}

impl Node for FilterLastTile {
    impl_default_functions!(visit_filter_last_tile);

    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }

    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }

    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

#[derive(Debug, Clone)]
pub struct FnBlock {
    pub input: EdgeID,
    pub output: EdgeID,
    pub func: TypelessFunction,
    pub rank: usize,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl FnBlock {
    pub fn new(input: EdgeID, output: EdgeID, func: TypelessFunction, rank: usize) -> Self {
        Self {
            input,
            output,
            func,
            rank,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
        }
    }

    pub fn new_with_tile_size(
        input: EdgeID,
        output: EdgeID,
        func: TypelessFunction,
        rank: usize,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            input,
            output,
            func,
            rank,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
        }
    }
}

impl Node for FnBlock {
    impl_default_functions!(visit_fnblock);

    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }

    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }

    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

#[derive(Debug, Clone)]
pub struct Filter {
    pub inputs: Vec<EdgeID>,
    pub output: EdgeID,
    pub func: TypelessFunction,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
    /// Drop/keep decision for the `Scan`-loop tuple-select use case: with
    /// `inputs = [data, ctr]`, this Filter keeps `data` iff
    /// `(!inclusive && ctr > 0) || (inclusive && ctr < tc - 1)`, evaluated
    /// against `ctr`'s real per-element value (the same real `ctr` stream
    /// `Scan` receives, broadcast to every Filter in the lowering) — not an
    /// internally-tracked count. Same formula/config on every Filter in a
    /// `Scan` lowering regardless of which stream (`prior`/`next`) is its
    /// `data`, so both streams come out the same length (`tc - 1`) either
    /// way. `None` for Filter uses that don't need this (falls back to
    /// `func`, currently unimplemented in `hwsim-df`).
    pub scan_predicate: Option<(bool, usize)>,
}

impl Filter {
    pub fn new(input: Vec<EdgeID>, output: EdgeID, func: TypelessFunction) -> Self {
        Self {
            inputs: input,
            output,
            func,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
            scan_predicate: None,
        }
    }

    pub fn new_with_tile_size(
        input: Vec<EdgeID>,
        output: EdgeID,
        func: TypelessFunction,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            inputs: input,
            output,
            func,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
            scan_predicate: None,
        }
    }

    /// Constructor for the `Scan`-loop tuple-select use case (see
    /// `scan_predicate`) — `func` is unused here (kept for other/future
    /// Filter uses) since the predicate is `(inclusive, tc)` directly,
    /// evaluated against `ctr`'s real per-element value (not an internal
    /// count): `keep = (!inclusive && ctr > 0) || (inclusive && ctr < tc - 1)`.
    pub fn new_with_scan_predicate(
        data: EdgeID,
        ctr: EdgeID,
        output: EdgeID,
        inclusive: bool,
        tc: usize,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            inputs: vec![data, ctr],
            output,
            func: TypelessFunction {
                operations: vec![],
                n_inputs: 2,
                n_outputs: 1,
            },
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
            scan_predicate: Some((inclusive, tc)),
        }
    }
}

impl Node for Filter {
    impl_default_functions!(visit_filter);

    fn get_inputs(&self) -> Vec<EdgeID> {
        self.inputs.clone()
    }

    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        let mut found = false;

        self.inputs = self
            .inputs
            .iter()
            .flat_map(|&input| {
                if input == old_source {
                    found = true;
                    new_sources.clone()
                } else {
                    vec![input]
                }
            })
            .collect();
        return found;
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }

    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

/// Discards every real tile except those of the last LOGICAL tile on the
/// stream, forwarding them and then `End`. The natural complement to a
/// `Scan`'s own end-token design: rather than a new reduction primitive
/// duplicating `Scan`'s two-operand fold (`fn1`/`fn2`) just to get a
/// single final value, this taps a `Scan`'s already-computed
/// `output`/`output_prior` stream and keeps only the tiles the loop itself
/// already knows are final -- e.g. reading FlashAttention's `l_i`/`O_i`
/// after the KV loop completes, without needing every intermediate value.
///
/// A downtiled logical tile arrives as several physical tiles, each an
/// independent loop carry (one `Select` control context each), so all of
/// them must survive. `rank` says which logical level the scanned axis
/// closes at and is compared against `t_st`, never `st`: `t_st` closes
/// logical levels only and is therefore constant across a logical tile's
/// physical tiles, while `st` counts physical rollovers and repeats within
/// every step. That also means `rank` needs no downtiling correction --
/// unlike `Promote`'s `rank`, which `visit_promote` shifts by
/// `num_added_dims` -- because `t_st` excludes the dims downtiling adds.
#[derive(Debug, Clone)]
pub struct TakeLast {
    pub input: EdgeID,
    pub output: EdgeID,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
    pub rank: usize,
}

impl TakeLast {
    /// `rank` 1: the scanned axis is the innermost logical axis, which holds
    /// for every Scan tap the compiler currently emits.
    pub fn new_with_tile_size(input: EdgeID, output: EdgeID, tile_size: [SymTileDim; 2]) -> Self {
        Self::new_with_rank(input, output, tile_size, 1)
    }

    pub fn new_with_rank(
        input: EdgeID,
        output: EdgeID,
        tile_size: [SymTileDim; 2],
        rank: usize,
    ) -> Self {
        Self {
            input,
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
            rank,
        }
    }
}

impl Node for TakeLast {
    impl_default_functions!(visit_take_last);

    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }

    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }

    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

#[derive(Debug, Clone)]
pub struct Map {
    pub inputs: Vec<EdgeID>,
    pub output: EdgeID,
    pub func: TypelessFunction,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
    /// `None` (default, all pre-existing callers): every input's `st`/`t_st`
    /// must agree — the current strict synchronized-combine behavior.
    /// `Some(idx)`: the output's `st`/`t_st` come only from `inputs[idx]`,
    /// with no check that other inputs agree. For a `Scan` loop's first fold
    /// (`Select`'s loop-carried state combined with a real streamed
    /// operand), the loop-carried operand's tokens are meaningless on their
    /// own — only the real operand's tokens should drive the loop.
    pub st_from_input: Option<usize>,
}

impl Map {
    pub fn new(input: Vec<EdgeID>, output: EdgeID, func: TypelessFunction) -> Self {
        Self {
            inputs: input,
            output,
            func,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
            st_from_input: None,
        }
    }

    pub fn new_with_tile_size(
        input: Vec<EdgeID>,
        output: EdgeID,
        func: TypelessFunction,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            inputs: input,
            output,
            func,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
            st_from_input: None,
        }
    }

    pub fn new_with_st_from_input(
        input: Vec<EdgeID>,
        output: EdgeID,
        func: TypelessFunction,
        tile_size: [SymTileDim; 2],
        st_from_input: usize,
    ) -> Self {
        Self {
            inputs: input,
            output,
            func,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
            st_from_input: Some(st_from_input),
        }
    }
}

impl Node for Map {
    impl_default_functions!(visit_map);

    fn get_inputs(&self) -> Vec<EdgeID> {
        self.inputs.clone()
    }

    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_vec!(self.inputs, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }

    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

#[derive(Debug, Clone)]
pub struct MatmulT {
    pub a_in: EdgeID,
    pub a_out: Option<EdgeID>,
    pub psum_in: Option<EdgeID>,
    pub psum_out: EdgeID,
    pub b_in: EdgeID,
    pub b_out: Option<EdgeID>,
    pub row_position: usize,
    pub num_rows: usize,
    pub bottom_right: bool,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl MatmulT {
    pub fn new(
        a_in: EdgeID,
        a_out: Option<EdgeID>,
        psum_in: Option<EdgeID>,
        psum_out: EdgeID,
        b_in: EdgeID,
        b_out: Option<EdgeID>,
        row_position: usize,
        num_rows: usize,
        bottom_right: bool,
    ) -> Self {
        Self {
            a_in,
            a_out,
            psum_in,
            psum_out,
            b_in,
            b_out,
            row_position,
            num_rows,
            bottom_right,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
        }
    }

    pub fn new_with_tile_size(
        a_in: EdgeID,
        a_out: Option<EdgeID>,
        psum_in: Option<EdgeID>,
        psum_out: EdgeID,
        b_in: EdgeID,
        b_out: Option<EdgeID>,
        row_position: usize,
        num_rows: usize,
        bottom_right: bool,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            a_in,
            a_out,
            psum_in,
            psum_out,
            b_in,
            b_out,
            row_position,
            num_rows,
            bottom_right,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
        }
    }
}

impl Node for MatmulT {
    impl_default_functions!(visit_matmul_t);

    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.a_in, self.b_in]
            .into_iter()
            .chain(self.psum_in.iter().copied())
            .collect()
    }

    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![]
            .into_iter()
            .chain(self.a_out.iter().copied())
            .chain(self.b_out.iter().copied())
            .chain(std::iter::once(self.psum_out))
            .collect()
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.a_in, old_source, new_sources)
            || rewrite_port!(self.b_in, old_source, new_sources)
            || rewrite_optional_port!(self.psum_in, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_optional_port!(self.a_out, old_target, new_targets)
            || rewrite_optional_port!(self.b_out, old_target, new_targets)
            || rewrite_port!(self.psum_out, old_target, new_targets)
    }

    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

/// `n × n` weight-stationary systolic matmul (transposed B), exposed as **`n` logical ports**:
/// `a_inputs[0..n]`, `w_inputs[0..n]` (weights), and `c_outputs[0..n]` (partial-sum columns).
///
/// Internal `MatmulT` mesh wiring is lowered in [`crate::compiler::passes::hop_lower`] and
/// [`crate::compiler::passes::prepack_df_sim`], not repeated as `n²` IR tiles after downtiling.
#[derive(Debug, Clone)]
pub struct Parallelize {
    pub input: EdgeID,
    pub outputs: Vec<EdgeID>,
    pub par_factor: usize,
    pub parallelized_dim: usize,
    pub id: usize,
    pub meta: NodeMeta,
    /// Physical tile (rows, cols) for downstream tiling / codegen.
    pub tile_size: Option<[SymTileDim; 2]>,
    /// Logical-over-physical tile ratio per axis: `[rows, cols]` of the tile grid used by
    /// DF [`Parallelize`](crate::compiler::df::operators::Parallelize) for stop-rank odometer
    /// (see downtiler `adapter_logical_over_physical_tile`).
    pub logical_tile_size: Option<[SymTileDim; 2]>,
}

impl Parallelize {
    pub fn new(input: EdgeID, outputs: Vec<EdgeID>, rank: usize, dim: usize) -> Self {
        let mut meta = NodeMeta::default();
        Self {
            input,
            outputs,
            par_factor: rank,
            parallelized_dim: dim,
            id: next_id(),
            meta,
            tile_size: None,
            logical_tile_size: None,
        }
    }

    pub fn new_with_tile_size(
        input: EdgeID,
        outputs: Vec<EdgeID>,
        rank: usize,
        dim: usize,
        tile_size: [SymTileDim; 2],
        logical_tile_size: Option<[SymTileDim; 2]>,
    ) -> Self {
        let mut meta = NodeMeta::default();
        Self {
            input,
            outputs,
            par_factor: rank,
            parallelized_dim: dim,
            id: next_id(),
            meta,
            tile_size: Some(tile_size),
            logical_tile_size,
        }
    }
}

impl Node for Parallelize {
    impl_default_functions!(visit_parallelize);

    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }

    fn get_outputs(&self) -> Vec<EdgeID> {
        self.outputs.clone()
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_vec!(self.outputs, old_target, new_targets)
    }

    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

/// STeP-language `Parallelize` operator (protobuf `OpType::Parallelize`): round-robins each
/// input tile across `outputs.len()` output lanes in row-major order over a `[rows, cols]`
/// logical tile grid. Distinct from [`Parallelize`], which is a downtiler-internal adapter
/// node ([`crate::compiler::passes::downtiler::Downtiler::adapt_one_input`]'s physical-lane
/// scatter) never meant to appear in the parsed input graph.
#[derive(Debug, Clone)]
pub struct StepParallelize {
    pub input: EdgeID,
    pub outputs: Vec<EdgeID>,
    pub rank: usize,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
    /// Logical-over-physical tile ratio per axis: `[rows, cols]` of the tile grid used by
    /// DF [`Parallelize`](crate::compiler::df::operators::Parallelize) for stop-rank odometer.
    /// Set by the downtiler (see `adapter_logical_over_physical_tile`).
    pub logical_tile_size: Option<[SymTileDim; 2]>,
    /// Per-output-lane hold count: how many times `st >= rank` must be observed while dwelling on
    /// an output lane before advancing to the next one, one entry per `outputs` lane. `[1; N]`
    /// (the default) switches lanes on every `st >= rank` tile, matching the old uniform
    /// round-robin behavior.
    pub switch_cycles: Vec<usize>,
}

impl StepParallelize {
    pub fn new(input: EdgeID, outputs: Vec<EdgeID>, rank: usize, switch_cycles: Vec<usize>) -> Self {
        Self {
            input,
            outputs,
            rank,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
            logical_tile_size: None,
            switch_cycles,
        }
    }

    pub fn new_with_tile_size(
        input: EdgeID,
        outputs: Vec<EdgeID>,
        rank: usize,
        switch_cycles: Vec<usize>,
        tile_size: [SymTileDim; 2],
        logical_tile_size: Option<[SymTileDim; 2]>,
    ) -> Self {
        Self {
            input,
            outputs,
            rank,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
            logical_tile_size,
            switch_cycles,
        }
    }
}

impl Node for StepParallelize {
    impl_default_functions!(visit_step_parallelize);

    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }

    fn get_outputs(&self) -> Vec<EdgeID> {
        self.outputs.clone()
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_vec!(self.outputs, old_target, new_targets)
    }

    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}


#[derive(Debug, Clone)]
pub struct StepDeparallelize {
    pub input: Vec<EdgeID>,
    pub outputs: EdgeID,
    pub rank: usize,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
    /// Logical-over-physical tile ratio per axis: `[rows, cols]` of the tile grid used by
    /// DF [`Parallelize`](crate::compiler::df::operators::Parallelize) for stop-rank odometer.
    /// Set by the downtiler (see `adapter_logical_over_physical_tile`).
    pub logical_tile_size: Option<[SymTileDim; 2]>,
    /// Per-input-lane hold count: how many `st >= rank` tiles must be forwarded from a lane before
    /// advancing to the next one, one entry per `input` lane. `[1; N]` (the default) advances lanes
    /// on every `st >= rank` tile, matching the old uniform round-robin behavior.
    pub switch_cycles: Vec<usize>,
}

impl StepDeparallelize {
    pub fn new(input: Vec<EdgeID>, outputs: EdgeID, rank: usize, switch_cycles: Vec<usize>) -> Self {
        Self {
            input,
            outputs,
            rank,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
            logical_tile_size: None,
            switch_cycles,
        }
    }

    pub fn new_with_tile_size(
        input: Vec<EdgeID>,
        outputs: EdgeID,
        rank: usize,
        switch_cycles: Vec<usize>,
        tile_size: [SymTileDim; 2],
        logical_tile_size: Option<[SymTileDim; 2]>,
    ) -> Self {
        Self {
            input,
            outputs,
            rank,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
            logical_tile_size,
            switch_cycles,
        }
    }
}

impl Node for StepDeparallelize {
    impl_default_functions!(visit_step_deparallelize);

    fn get_inputs(&self) -> Vec<EdgeID> {
        self.input.clone()
    }

    fn get_outputs(&self) -> Vec<EdgeID> {
        return vec![self.outputs]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        return rewrite_vec!(self.input, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.outputs, old_target, new_targets)
    }

    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}


/// Stable multi-hot bucket shuffle. `rank` is physical, `logical_rank` survives downtiling.
#[derive(Debug, Clone)]
pub struct Shuffle {
    pub input: EdgeID, pub index: EdgeID,
    pub output: EdgeID, pub index_output: EdgeID,
    pub rank: usize, pub logical_rank: usize, pub num_buckets: usize,
    pub id: usize, pub meta: NodeMeta, pub tile_size: Option<[SymTileDim; 2]>,
}
impl Shuffle {
    pub fn new(input: EdgeID, index: EdgeID, output: EdgeID, index_output: EdgeID, rank: usize, num_buckets: usize, tile_size: [SymTileDim; 2]) -> Self {
        assert!(rank > 0 && rank < 15, "Shuffle logical rank must fit the hardware stop-token width");
        assert!((1..=256).contains(&num_buckets), "Shuffle requires 1..=256 buckets");
        Self { input, index, output, index_output, rank, logical_rank: rank, num_buckets, id: next_id(), meta: NodeMeta::default(), tile_size: Some(tile_size) }
    }
}
impl Node for Shuffle {
    impl_default_functions!(visit_shuffle);
    fn get_inputs(&self) -> Vec<EdgeID> { vec![self.input, self.index] }
    fn get_outputs(&self) -> Vec<EdgeID> { vec![self.output, self.index_output] }
    fn rewrite_source(&mut self, old: EdgeID, new: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old, new) || rewrite_port!(self.index, old, new)
    }
    fn rewrite_target(&mut self, old: EdgeID, new: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old, new) || rewrite_port!(self.index_output, old, new)
    }
    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> { self.tile_size.clone() }
}

#[derive(Debug, Clone)]
pub struct Partition {
    pub input: EdgeID,
    pub sel: EdgeID,
    pub outputs: Vec<EdgeID>,
    pub rank: usize,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
    pub min_sel_idx: usize,
}

impl Partition {
    pub fn new(
        input: EdgeID,
        sel: EdgeID,
        outputs: Vec<EdgeID>,
        rank: usize,
        min_sel_idx: usize,
    ) -> Self {
        Self {
            input,
            sel,
            outputs,
            rank,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
            min_sel_idx,
        }
    }

    pub fn new_with_tile_size(
        input: EdgeID,
        sel: EdgeID,
        outputs: Vec<EdgeID>,
        rank: usize,
        tile_size: [SymTileDim; 2],
        min_sel_idx: usize,
    ) -> Self {
        Self {
            input,
            sel,
            outputs,
            rank,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
            min_sel_idx,
        }
    }
}

impl Node for Partition {
    impl_default_functions!(visit_partition);

    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input, self.sel]
    }

    fn get_outputs(&self) -> Vec<EdgeID> {
        self.outputs.clone()
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
            || rewrite_port!(self.sel, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_vec!(self.outputs, old_target, new_targets)
    }

    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

#[derive(Debug, Clone, Hash, Eq, PartialEq)]
pub struct Promote {
    pub input: EdgeID,
    pub output: EdgeID,
    pub rank: usize,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl Promote {
    pub fn new(input: EdgeID, output: EdgeID, rank: usize) -> Self {
        Self {
            input,
            output,
            rank,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
        }
    }
    pub fn new_with_tile_size(
        input: EdgeID,
        output: EdgeID,
        rank: usize,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            input,
            output,
            rank,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
        }
    }
}

impl Node for Promote {
    impl_default_functions!(visit_promote);
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }
    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
    }
    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }
    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

#[derive(Debug, Clone, Hash, Eq, PartialEq)]
pub struct PromoteOuter {
    pub inputs: Vec<EdgeID>,
    pub output: EdgeID,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl PromoteOuter {
    pub fn new(inputs: Vec<EdgeID>, output: EdgeID) -> Self {
        Self {
            inputs,
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
        }
    }
    pub fn new_with_tile_size(inputs: Vec<EdgeID>, output: EdgeID, tile_size: [SymTileDim; 2]) -> Self {
        Self {
            inputs,
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
        }
    }
}

impl Node for PromoteOuter {
    impl_default_functions!(visit_promote_outer);
    fn get_inputs(&self) -> Vec<EdgeID> {
        self.inputs.clone()
    }
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }
    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_vec!(self.inputs, old_source, new_sources)
    }
    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }
    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

#[derive(Debug, Clone, Hash, Eq, PartialEq)]
pub struct InlineOuterEnd {
    pub inputs: Vec<EdgeID>,
    pub output: EdgeID,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl InlineOuterEnd {
    pub fn new(inputs: Vec<EdgeID>, output: EdgeID) -> Self {
        Self {
            inputs,
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
        }
    }
    pub fn new_with_tile_size(
        inputs: Vec<EdgeID>,
        output: EdgeID,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            inputs,
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
        }
    }
}

impl Node for InlineOuterEnd {
    impl_default_functions!(visit_inline_outer_end);
    fn get_inputs(&self) -> Vec<EdgeID> {
        self.inputs.clone()
    }
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }
    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_vec!(self.inputs, old_source, new_sources)
    }
    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }
    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

#[derive(Debug, Clone)]
pub struct Reassemble {
    pub inputs: Vec<EdgeID>,
    pub sel: EdgeID,
    pub output: EdgeID,
    pub in_stream_rank: usize,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
    pub max_fanin: usize,
    pub partition_indices: Vec<usize>,
    pub idx_lo: usize,
    pub idx_hi: usize,
}

impl Reassemble {
    pub fn new(
        inputs: Vec<EdgeID>,
        sel: EdgeID,
        output: EdgeID,
        in_stream_rank: usize,
        max_fanin: usize,
        partition_indices: Vec<usize>,
        idx_lo: usize,
        idx_hi: usize,
    ) -> Self {
        Self {
            inputs,
            sel,
            output,
            in_stream_rank,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
            max_fanin,
            partition_indices,
            idx_lo,
            idx_hi,
        }
    }
    pub fn new_with_tile_size(
        inputs: Vec<EdgeID>,
        sel: EdgeID,
        output: EdgeID,
        in_stream_rank: usize,
        tile_size: [SymTileDim; 2],
        max_fanin: usize,
        partition_indices: Vec<usize>,
        idx_lo: usize,
        idx_hi: usize,
    ) -> Self {
        Self {
            inputs,
            sel,
            output,
            in_stream_rank,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
            max_fanin,
            partition_indices,
            idx_lo,
            idx_hi,
        }
    }
}

impl Node for Reassemble {
    impl_default_functions!(visit_reassemble);
    fn get_inputs(&self) -> Vec<EdgeID> {
        let mut t = self.inputs.clone();
        t.push(self.sel);
        t
    }
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }
    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_vec!(self.inputs, old_source, new_sources)
            || rewrite_port!(self.sel, old_source, new_sources)
    }
    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }
    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

/// Merge multiple input streams along `input_rank` without a separate routing/select stream
/// (protobuf `EagerMerge` in `ops.proto`).
///
/// Two outputs: stream 0 = merged **data**; stream 1 = **source index** (which input each merged
/// **block** came from), emitted once per block at the block boundary (matches RTL `send_index`).
#[derive(Debug, Clone)]
pub struct EagerMerge {
    pub inputs: Vec<EdgeID>,
    /// Merged data (protobuf output stream 0).
    pub output: EdgeID,
    /// Source-input index stream (protobuf output stream 1).
    pub index_output: EdgeID,
    pub input_rank: usize,
    pub dtype: Scalar,
    pub index_dtype: Scalar,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
    /// Tile layout for the index stream (often matches [`Self::tile_size`]).
    pub index_tile_size: Option<[SymTileDim; 2]>,
    /// Binary (2-input) hardware merges: global index bases per port (`global = base + local`),
    /// matching `EagerMerge2.input_offsets` in Bluespec. `None` for legacy n-ary merges.
    pub input_offsets: Option<[u8; 2]>,
    pub selector_inputs: Vec<Option<EdgeID>>,
}

impl EagerMerge {
    pub fn new(
        inputs: Vec<EdgeID>,
        output: EdgeID,
        index_output: EdgeID,
        input_rank: usize,
        dtype: Scalar,
        index_dtype: Scalar,
        selector_inputs: Vec<Option<EdgeID>>,
    ) -> Self {
        Self {
            inputs,
            output,
            index_output,
            input_rank,
            dtype,
            index_dtype,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
            index_tile_size: None,
            input_offsets: None,
            selector_inputs,
        }
    }

    pub fn new_with_tile_size(
        inputs: Vec<EdgeID>,
        output: EdgeID,
        index_output: EdgeID,
        input_rank: usize,
        tile_size: [SymTileDim; 2],
        index_tile_size: [SymTileDim; 2],
        dtype: Scalar,
        index_dtype: Scalar,
        selector_inputs: Vec<Option<EdgeID>>,
    ) -> Self {
        Self {
            inputs,
            output,
            index_output,
            input_rank,
            dtype,
            index_dtype,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
            index_tile_size: Some(index_tile_size),
            input_offsets: None,
            selector_inputs,
        }
    }
}

impl Node for EagerMerge {
    fn accept(&self, visitor: &mut dyn NodeVisitor) -> Box<dyn Any> {
        visitor.visit_eager_merge(self)
    }

    fn as_any(&self) -> &dyn Any {
        self
    }

    fn as_any_mut(&mut self) -> &mut dyn Any {
        self
    }

    fn clone_box(&self) -> Box<dyn Node> {
        Box::new(self.clone())
    }

    fn get_id(&self) -> NodeID {
        self.id
    }

    fn set_tile_size(&mut self, tile_size: [SymTileDim; 2]) {
        self.index_tile_size = Some(tile_size.clone());
        self.tile_size = Some(tile_size);
    }

    fn get_meta(&self) -> &NodeMeta {
        &self.meta
    }

    fn get_meta_mut(&mut self) -> &mut NodeMeta {
        &mut self.meta
    }

    fn get_inputs(&self) -> Vec<EdgeID> {
        let mut v = self.inputs.clone();
        for si in &self.selector_inputs {
            if let Some(ch) = si {
                v.push(*ch);
            }
        }
        v
    }
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output, self.index_output]
    }
    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        let mut hit = rewrite_vec!(self.inputs, old_source, new_sources);
        for si in self.selector_inputs.iter_mut() {
            hit |= rewrite_optional_port!(*si, old_source, new_sources);
        }
        hit
    }
    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
            || rewrite_port!(self.index_output, old_target, new_targets)
    }
    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

#[derive(Debug, Clone)]
pub struct Repeat {
    pub input: EdgeID,
    pub count: EdgeID,
    pub output: EdgeID,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl Repeat {
    pub fn new(input: EdgeID, count: EdgeID, output: EdgeID) -> Self {
        Self {
            input,
            count,
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
        }
    }
    pub fn new_with_tile_size(
        input: EdgeID,
        count: EdgeID,
        output: EdgeID,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            input,
            count,
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
        }
    }
}

impl Node for Repeat {
    impl_default_functions!(visit_repeat);
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input, self.count]
    }
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }
    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
            || rewrite_port!(self.count, old_source, new_sources)
    }
    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }
    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

#[derive(Debug, Clone)]
pub struct RepeatRef {
    pub input: EdgeID,
    pub count: EdgeID,
    pub output: EdgeID,
    pub rank: usize,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl RepeatRef {
    pub fn new(input: EdgeID, count: EdgeID, output: EdgeID, rank: usize) -> Self {
        Self {
            input,
            count,
            output,
            rank,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
        }
    }
    pub fn new_with_tile_size(
        input: EdgeID,
        count: EdgeID,
        output: EdgeID,
        rank: usize,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            input,
            count,
            output,
            rank,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
        }
    }
}

impl Node for RepeatRef {
    impl_default_functions!(visit_repeat_ref);
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input, self.count]
    }
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }
    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
            || rewrite_port!(self.count, old_source, new_sources)
    }
    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }
    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

#[derive(Debug, Clone)]
pub struct Reshape {
    pub input: EdgeID,
    pub output: EdgeID,
    pub pad_stream: Option<EdgeID>,
    pub split_dims: Vec<usize>,
    pub chunk_sizes: Vec<usize>,
    pub elem: Option<Scalar>,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
    pub add_outer_dim: bool,
}

impl Reshape {
    pub fn new(
        input: EdgeID,
        output: EdgeID,
        pad_stream: Option<EdgeID>,
        split_dims: Vec<usize>,
        chunk_sizes: Vec<usize>,
        elem: Option<Scalar>,
    ) -> Self {
        Self {
            input,
            output,
            split_dims,
            chunk_sizes,
            elem,
            pad_stream,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
            add_outer_dim: false,
        }
    }
    pub fn new_with_tile_size(
        input: EdgeID,
        output: EdgeID,
        pad_stream: Option<EdgeID>,
        split_dims: Vec<usize>,
        chunk_sizes: Vec<usize>,
        elem: Option<Scalar>,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            input,
            output,
            split_dims,
            chunk_sizes,
            elem,
            pad_stream,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
            add_outer_dim: false,
        }
    }
}

impl Node for Reshape {
    impl_default_functions!(visit_reshape);
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![Some(self.output), self.pad_stream]
            .into_iter()
            .flatten()
            .collect::<Vec<_>>()
    }
    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
    }
    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
            || rewrite_optional_port!(self.pad_stream, old_target, new_targets)
    }
    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

#[derive(Debug, Clone)]
pub struct TiledReshape {
    pub input: EdgeID,
    pub output: EdgeID,
    pub pad_stream: Option<EdgeID>,
    pub chunk_size: usize,
    pub elem: Option<Scalar>,
    pub rank_1_elements: SymTileDim,
    pub rank_2_elements: SymTileDim,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl TiledReshape {
    pub fn new(
        input: EdgeID,
        output: EdgeID,
        pad_stream: Option<EdgeID>,
        chunk_size: usize,
        elem: Option<Scalar>,
        rank_1_elements: SymTileDim,
        rank_2_elements: SymTileDim,
    ) -> Self {
        Self {
            input,
            output,
            pad_stream,
            chunk_size,
            elem,
            rank_1_elements,
            rank_2_elements,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
        }
    }
    pub fn new_with_tile_size(
        input: EdgeID,
        pad_stream: Option<EdgeID>,
        output: EdgeID,
        chunk_size: usize,
        elem: Option<Scalar>,
        rank_1_elements: SymTileDim,
        rank_2_elements: SymTileDim,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            input,
            output,
            pad_stream,
            chunk_size,
            elem,
            rank_1_elements,
            rank_2_elements,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
        }
    }
}

impl Node for TiledReshape {
    impl_default_functions!(visit_tiled_reshape);
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }
    fn get_outputs(&self) -> Vec<EdgeID> {
        [Some(self.output), self.pad_stream]
            .into_iter()
            .flatten()
            .collect::<Vec<_>>()
    }
    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
    }
    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }
    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

#[derive(Debug, Clone)]
pub struct RetileStreamify {
    pub input: EdgeID,
    pub output: EdgeID,
    pub split_row: bool,
    pub filter_mask: Option<ChannelID>,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl RetileStreamify {
    pub fn new(
        input: EdgeID,
        output: EdgeID,
        split_row: bool,
        filter_mask: Option<ChannelID>,
    ) -> Self {
        Self {
            input,
            output,
            split_row,
            filter_mask,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
        }
    }
    pub fn new_with_tile_size(
        input: EdgeID,
        output: EdgeID,
        split_row: bool,
        filter_mask: Option<ChannelID>,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            input,
            output,
            split_row,
            filter_mask,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
        }
    }
}

impl Node for RetileStreamify {
    impl_default_functions!(visit_retile_streamify);
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![Some(self.input), self.filter_mask]
            .into_iter()
            .flatten()
            .collect::<Vec<_>>()
    }
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }
    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
            || rewrite_optional_port!(self.filter_mask, old_source, new_sources)
    }
    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }
    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

#[derive(Debug, Clone)]
pub struct TiledRetileStreamify {
    pub input: EdgeID,
    pub output: EdgeID,
    pub split_row: bool,
    pub filter_mask: Option<ChannelID>,
    pub id: usize,
    pub meta: NodeMeta,
    pub num_entries: usize,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl TiledRetileStreamify {
    pub fn new(
        input: EdgeID,
        output: EdgeID,
        split_row: bool,
        num_entries: usize,
        filter_mask: Option<ChannelID>,
    ) -> Self {
        Self {
            input,
            output,
            split_row,
            filter_mask,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
            num_entries
        }
    }

    pub fn new_with_tile_size(
        input: EdgeID,
        output: EdgeID,
        split_row: bool,
        num_entries: usize,
        filter_mask: Option<ChannelID>,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            input,
            output,
            split_row,
            num_entries,
            filter_mask,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
        }
    }
}

impl Node for TiledRetileStreamify {
    impl_default_functions!(visit_tiled_retile_streamify);
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![Some(self.input), self.filter_mask]
            .into_iter()
            .flatten()
            .collect::<Vec<_>>()
    }
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }
    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
            || rewrite_optional_port!(self.filter_mask, old_source, new_sources)
    }
    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }
    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

#[derive(Debug, Clone)]
pub struct Rotate {
    pub input: EdgeID,
    pub outputs: Vec<EdgeID>,
    pub reset_rank: Option<usize>,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl Rotate {
    pub fn new(input: EdgeID, outputs: Vec<EdgeID>, reset_rank: Option<usize>) -> Self {
        Self {
            input,
            outputs,
            reset_rank,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
        }
    }
    pub fn new_with_tile_size(
        input: EdgeID,
        outputs: Vec<EdgeID>,
        reset_rank: Option<usize>,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            input,
            outputs,
            reset_rank,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
        }
    }
}

impl Node for Rotate {
    impl_default_functions!(visit_rotate);
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }
    fn get_outputs(&self) -> Vec<EdgeID> {
        self.outputs.clone()
    }
    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
    }
    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_vec!(self.outputs, old_target, new_targets)
    }
    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

#[derive(Debug, Clone)]
pub struct RepeatStatic {
    pub input: EdgeID,
    pub output: EdgeID,
    pub count: usize,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl RepeatStatic {
    pub fn new(input: EdgeID, count: usize, output: EdgeID) -> Self {
        Self {
            input,
            count,
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
        }
    }
    pub fn new_with_tile_size(
        input: EdgeID,
        count: usize,
        output: EdgeID,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            input,
            count,
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
        }
    }
}

impl Node for RepeatStatic {
    impl_default_functions!(visit_repeat_static);
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }
    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
    }
    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }
    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

/// expand_rank = number of the inner dimensions with size 1 that will be expanded
#[derive(Debug, Clone)]
pub struct ExpandRef {
    pub input: EdgeID,
    pub input_ref: EdgeID,
    pub output: EdgeID,
    pub expand_rank: usize,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl ExpandRef {
    pub fn new(input: EdgeID, input_ref: EdgeID, expand_rank: usize, output: EdgeID) -> Self {
        Self {
            input,
            input_ref,
            expand_rank,
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
        }
    }
    pub fn new_with_tile_size(
        input: EdgeID,
        input_ref: EdgeID,
        expand_rank: usize,
        output: EdgeID,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            input,
            input_ref,
            expand_rank,
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
        }
    }
}

impl Node for ExpandRef {
    impl_default_functions!(visit_expand_ref);
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input, self.input_ref]
    }
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }
    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
            || rewrite_port!(self.input_ref, old_source, new_sources)
    }
    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }
    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

#[derive(Debug, Clone)]
pub struct SelectGen {
    pub output: EdgeID,
    pub id: usize,
    pub meta: NodeMeta,
    pub file_path_id: usize,
    // pub data: Option<ArrayD<Scalar>>,
    pub tile_size: Option<[SymTileDim; 2]>,
    pub tensor_shape_tiled: Option<Vec<SymTileDim>>,
    pub is_meta: bool,
}

impl SelectGen {
    pub fn new(output: EdgeID, file_path_id: usize, is_meta: bool) -> Self {
        Self {
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            file_path_id,
            // data: None,
            tile_size: None,
            tensor_shape_tiled: None,
            is_meta,
        }
    }

    pub fn new_with_tile_size(
        output: EdgeID,
        file_path_id: usize,
        tile_size: [SymTileDim; 2],
        tensor_shape_tiled: Vec<SymTileDim>,
        is_meta: bool,
    ) -> Self {
        Self {
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            file_path_id,
            // data: None,
            tile_size: Some(tile_size),
            tensor_shape_tiled: Some(tensor_shape_tiled),
            is_meta,
        }
    }
}

impl Node for SelectGen {
    impl_default_functions!(visit_select_gen);
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![]
    }
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }
    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        false
    }
    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }
    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

/// Auto-active counter that emits count tokens up to `max`.
/// Corresponds to BSV `Tag_Counter` / `CounterConfig`.
#[derive(Debug, Clone)]
pub struct Counter {
    pub input: Option<EdgeID>,
    pub output: EdgeID,
    pub max: usize,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl Counter {
    pub fn new(input: Option<EdgeID>, output: EdgeID, max: usize) -> Self {
        Self { input, output, max, id: next_id(), meta: NodeMeta::default(), tile_size: None }
    }
    pub fn new_with_tile_size(
        input: Option<EdgeID>, output: EdgeID, max: usize, tile_size: [SymTileDim; 2],
    ) -> Self {
        Self { input, output, max, id: next_id(), meta: NodeMeta::default(), tile_size: Some(tile_size) }
    }
}

impl Node for Counter {
    impl_default_functions!(visit_counter);
    fn get_inputs(&self) -> Vec<EdgeID> {
        self.input.into_iter().collect()
    }
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }
    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        if let Some(ref mut inp) = self.input {
            if *inp == old_source { *inp = new_sources[0]; return true; }
        }
        false
    }
    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }
    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

/// Emits the `(i, j)` index pair of a `rows x cols` grid on two separate
/// output streams, row-major (`j` fastest). The graph-level counterpart of
/// `df::operators::Counter2D`.
///
/// `Counter` can only say *where in a stream* a tile is. Causal masking needs
/// **both** logical coordinates of a score tile at once, so a predicate
/// `j <= i` can be evaluated per element (GH #3: "This needs a node with a 2D
/// counter so we can causal-mask logical tiles").
///
/// The coordinates are **logical**-tile coordinates. A logical tile spans
/// several physical tiles and the predicate compares positions in logical
/// space, so this is one node rather than two independent `Counter`s sharing
/// a trigger -- the two indices must stay aligned position-for-position, and
/// only a single node can guarantee that.
///
/// `row_output` and `col_output` are **not** interchangeable, hence two named
/// ports rather than a `Vec` as `Broadcast` uses.
///
/// Stop tokens follow the usual "levels closing here" convention: `st == 1`
/// closes a row (`j == cols-1`), `st == 2` also closes the grid. Both streams
/// carry identical `st`, so either can be followed for structure.
#[derive(Debug, Clone)]
pub struct Counter2D {
    /// Optional trigger. `None` is a pure source (one sweep, then end);
    /// `Some` restarts a sweep per trigger tile, as `Counter` does.
    pub input: Option<EdgeID>,
    pub row_output: EdgeID,
    pub col_output: EdgeID,
    pub rows: usize,
    pub cols: usize,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl Counter2D {
    pub fn new(input: Option<EdgeID>, row_output: EdgeID, col_output: EdgeID, rows: usize, cols: usize) -> Self {
        assert!(rows > 0 && cols > 0, "Counter2D: rows and cols must be at least 1");
        Self { input, row_output, col_output, rows, cols, id: next_id(), meta: NodeMeta::default(), tile_size: None }
    }

    pub fn new_with_tile_size(
        input: Option<EdgeID>, row_output: EdgeID, col_output: EdgeID, rows: usize, cols: usize,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        assert!(rows > 0 && cols > 0, "Counter2D: rows and cols must be at least 1");
        Self { input, row_output, col_output, rows, cols, id: next_id(), meta: NodeMeta::default(), tile_size: Some(tile_size) }
    }

    /// Total positions in one sweep. The matching `Counter`'s `max` for a
    /// flattened equivalent, kept as a method so callers cannot disagree.
    pub fn total(&self) -> usize {
        self.rows * self.cols
    }
}

impl Node for Counter2D {
    impl_default_functions!(visit_counter_2d);
    fn get_inputs(&self) -> Vec<EdgeID> {
        self.input.into_iter().collect()
    }
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.row_output, self.col_output]
    }
    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        if let Some(ref mut inp) = self.input {
            if *inp == old_source { *inp = new_sources[0]; return true; }
        }
        false
    }
    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        // Checked independently: a rewrite naming one port must not disturb
        // the other, and the two can legitimately hold the same EdgeID only
        // if some pass fused them, which nothing does today.
        if self.row_output == old_target {
            return rewrite_port!(self.row_output, old_target, new_targets);
        }
        if self.col_output == old_target {
            return rewrite_port!(self.col_output, old_target, new_targets);
        }
        false
    }
    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

/// Emits a single chosen constant tile, then `End`. The natural complement
/// to `Counter`'s own trivial "emit one tile then End" source mode (see
/// `select_trigger` in `Downtiler::visit_scan`), for when the ONE emitted
/// tile needs to carry a specific chosen value rather than an index --
/// e.g. `Select`'s `ctr_max` (a real per-invocation trip count, delivered
/// as one real tile -- see `nodes::Select.ctr_max`'s doc), where the value
/// itself is real per-invocation metadata, not derivable from a counter.
#[derive(Debug, Clone)]
pub struct Literal {
    pub value: crate::compiler::graph::tile::Tile,
    pub output: EdgeID,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
    /// How many copies of `value` this source emits before its end token
    /// (default 1). One IO unit answering `count` times, rather than a
    /// `RepeatStatic` spliced onto a `count == 1` literal: repeating with a
    /// real node would add a stream level and so promote stop-token depth on
    /// this edge by one, which is exactly wrong when the reader is a
    /// `Select`'s `ctr_max` port (it reads one tile per loop *invocation* off
    /// a flat stream). It also costs no extra IO tile, which matters on a
    /// fabric with ~12-15 of them. See `Scan`'s lowering in
    /// `passes/downtiler.rs` (`visit_scan`) and the `OpType::Scan` branch of
    /// `step_perf_parser.rs`, which must keep this consistent with the
    /// matching `Select` trigger `Counter`'s own `max`.
    pub count: usize,
}

impl Literal {
    pub fn new_with_tile_size(
        value: crate::compiler::graph::tile::Tile, output: EdgeID, tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            value,
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
            count: 1,
        }
    }

    /// Same as [`Literal::new_with_tile_size`], but emits `count` copies of
    /// `value` (see the field's doc) instead of exactly one.
    pub fn new_with_count(
        value: crate::compiler::graph::tile::Tile, output: EdgeID, tile_size: [SymTileDim; 2],
        count: usize,
    ) -> Self {
        Self { count: count.max(1), ..Self::new_with_tile_size(value, output, tile_size) }
    }
}

impl Node for Literal {
    impl_default_functions!(visit_literal);
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![]
    }
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }
    fn rewrite_source(&mut self, _old_source: EdgeID, _new_sources: Vec<EdgeID>) -> bool {
        false
    }
    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }
    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

/// Debug sink that consumes and prints data. Maps to BSV `Tag_Printer` / `PrinterConfig`.
#[derive(Debug, Clone)]
pub struct Printer {
    pub input: EdgeID,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl Printer {
    pub fn new(input: EdgeID) -> Self {
        Self { input, id: next_id(), meta: NodeMeta::default(), tile_size: None }
    }
    pub fn new_with_tile_size(input: EdgeID, tile_size: [SymTileDim; 2]) -> Self {
        Self { input, id: next_id(), meta: NodeMeta::default(), tile_size: Some(tile_size) }
    }
}

impl Node for Printer {
    impl_default_functions!(visit_printer);
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![]
    }
    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
    }
    fn rewrite_target(&mut self, _old_target: EdgeID, _new_targets: Vec<EdgeID>) -> bool {
        false
    }
    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

#[derive(Debug, Clone)]
pub struct FlatmapCounter {
    pub input: EdgeID,
    pub output: EdgeID,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl FlatmapCounter {
    pub fn new(input: EdgeID, output: EdgeID) -> Self {
        Self {
            input,
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
        }
    }

    pub fn new_with_tile_size(input: EdgeID, output: EdgeID, tile_size: [SymTileDim; 2]) -> Self {
        Self {
            input,
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
        }
    }
}

impl Node for FlatmapCounter {
    impl_default_functions!(visit_flatmap_counter);

    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }

    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }

    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

#[derive(Debug, Clone)]
pub struct Scan {
    pub input: EdgeID,
    pub output: EdgeID,
    pub scan_fn: TypelessFunction,
    pub init: Option<Tile>, // Scan with init_fn is exclusive, without it is inclusive
    pub rank: usize,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
    /// Second per-step operand (proto `Scan.input_id2`), e.g. a rescale factor
    /// fed alongside `input` on every step. `None` for a plain single-operand
    /// scan (matches every pre-existing `Scan::new` caller).
    pub input2: Option<EdgeID>,
    /// Loop-index stream (proto `Scan.ctr_id`) driving the loop length; `None`
    /// for legacy single-input scans that don't carry a separate counter edge.
    pub ctr: Option<EdgeID>,
    /// Second fold function (proto `Scan.func2`), applied after `scan_fn`.
    pub scan_fn2: Option<TypelessFunction>,
    /// Emit the running value after folding in this step's input (`true`) or
    /// before (`false`, i.e. exclusive). Only meaningful when `ctr`/`input2`
    /// are set; legacy callers default this to `false`.
    pub inclusive: bool,
    /// Second output: the `next` (post-fold) tuple element, filtered the
    /// same way as `output` (the `prior`, pre-fold element) — both ports
    /// exist regardless of `inclusive`; it's the caller's choice which one
    /// (or both) to wire up downstream. `None` for legacy single-output
    /// scans.
    pub output_prior: Option<EdgeID>,
    /// `Select`'s step-0 seed for the loop-based lowering — a parameter,
    /// not an edge (see `SelectInit`). Distinct from the legacy `init`
    /// field above, which is unrelated to this lowering path.
    pub loop_init: Option<SelectInit>,
    /// Flash-decoding chunk count `C` (default 1 = today's sequential
    /// scan). The scanned axis is split into `C` independent recurrences
    /// via STRIDED DEALING — chunk `c` owns stream elements `j ≡ c (mod
    /// C)` — so the input stream's order is UNCHANGED and each chunk
    /// becomes an extra `Select` context (multiplying the state's own
    /// physical tile fold contexts). Contract: when `chunk_factor > 1`, the
    /// `ctr` edge must already carry the PER-CHUNK trip count
    /// (`ceil(total/C)`; whoever sets this field divides — see
    /// `step_perf_parser`'s `HWSIM_SCAN_CHUNK_FACTOR` handling) and
    /// the scanned stream must supply exactly `C x per-chunk-count` tiles
    /// per invocation (pad with the fold's neutral elements if ragged).
    /// Each chunk computes an independent partial; a merge epilogue
    /// (rescale-and-sum, see FLASH_DECODING_FEASIBILITY.md) combines the
    /// `C` finals that `TakeLast` now emits per invocation.
    pub chunk_factor: usize,
    /// Whether the lowered loop gets a carry PMU on its feedback path.
    /// `Select` emits one initial state per context before it consumes
    /// feedback, so the loop must hold a full round. `None` (the default)
    /// buffers every multi-context Scan; `Some(false)` is the frontend's
    /// assertion that the round drains on network buffering alone (proto
    /// `feedback_buffer`).
    pub feedback_buffer: Option<bool>,
    /// THIRD output: the per-step index along the scanned axis (GH#3
    /// ragged-padding mask). `None` -- the default -- means the lowered
    /// `Select` creates no such port, so a scan that needs no mask costs
    /// exactly what it costs today. That opt-in matters because the
    /// hardware instantiates a `Select` in EVERY meta unit.
    ///
    /// Under strided dealing the emission position IS the global index
    /// along the scanned axis, so chunk `c` at step `k` carries `k*C + c`
    /// and no new state is required to produce it.
    pub output_index: Option<EdgeID>,
}

impl Scan {
    pub fn new(
        input: EdgeID,
        output: EdgeID,
        scan_fn: TypelessFunction,
        init: Option<Tile>,
        rank: usize,
    ) -> Self {
        Self {
            input,
            output,
            scan_fn,
            init,
            rank,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
            input2: None,
            ctr: None,
            scan_fn2: None,
            inclusive: false,
            output_prior: None,
            loop_init: None,
            chunk_factor: 1,
            feedback_buffer: None,
            output_index: None,
        }
    }
    pub fn new_with_tile_size(
        input: EdgeID,
        output: EdgeID,
        scan_fn: TypelessFunction,
        init: Option<Tile>,
        rank: usize,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            input,
            output,
            scan_fn,
            init,
            rank,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
            input2: None,
            ctr: None,
            scan_fn2: None,
            inclusive: false,
            output_prior: None,
            loop_init: None,
            chunk_factor: 1,
            feedback_buffer: None,
            output_index: None,
        }
    }

    /// Full-featured constructor for the `step_perf_ir::Scan` proto lowering
    /// path (loop counter, optional second operand/fold function, two
    /// filtered output ports — `output` is `next`/post-fold, `output_prior`
    /// is `prior`/pre-fold; `inclusive` feeds both `Filter`s' shared
    /// predicate, it doesn't choose between the ports).
    #[allow(clippy::too_many_arguments)]
    pub fn new_with_loop_fields(
        input: EdgeID,
        ctr: EdgeID,
        output: EdgeID,
        output_prior: EdgeID,
        scan_fn: TypelessFunction,
        loop_init: Option<SelectInit>,
        rank: usize,
        input2: Option<EdgeID>,
        scan_fn2: Option<TypelessFunction>,
        inclusive: bool,
        tile_size: Option<[SymTileDim; 2]>,
    ) -> Self {
        Self {
            input,
            output,
            scan_fn,
            init: None,
            rank,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size,
            input2,
            ctr: Some(ctr),
            scan_fn2,
            inclusive,
            output_prior: Some(output_prior),
            loop_init,
            chunk_factor: 1,
            feedback_buffer: None,
            output_index: None,
        }
    }
}

impl Node for Scan {
    impl_default_functions!(visit_scan);
    fn get_inputs(&self) -> Vec<EdgeID> {
        let mut inputs = vec![self.input];
        if let Some(ctr) = self.ctr {
            inputs.push(ctr);
        }
        if let Some(input2) = self.input2 {
            inputs.push(input2);
        }
        inputs
    }
    fn get_outputs(&self) -> Vec<EdgeID> {
        let mut outputs = vec![self.output];
        if let Some(output_prior) = self.output_prior {
            outputs.push(output_prior);
        }
        if let Some(output_index) = self.output_index {
            outputs.push(output_index);
        }
        outputs
    }
    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        if rewrite_port!(self.input, old_source, new_sources) {
            return true;
        }
        if self.ctr == Some(old_source) {
            assert!(
                new_sources.len() == 1,
                "Expected exactly one new port, found ports {:?} (len {})",
                new_sources,
                new_sources.len()
            );
            self.ctr = Some(new_sources[0]);
            return true;
        }
        if self.input2 == Some(old_source) {
            assert!(
                new_sources.len() == 1,
                "Expected exactly one new port, found ports {:?} (len {})",
                new_sources,
                new_sources.len()
            );
            self.input2 = Some(new_sources[0]);
            return true;
        }
        false
    }
    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        if rewrite_port!(self.output, old_target, new_targets) {
            return true;
        }
        if self.output_prior == Some(old_target) {
            assert!(
                new_targets.len() == 1,
                "Expected exactly one new port, found ports {:?} (len {})",
                new_targets,
                new_targets.len()
            );
            self.output_prior = Some(new_targets[0]);
            return true;
        }
        if self.output_index == Some(old_target) {
            assert!(
                new_targets.len() == 1,
                "Expected exactly one new port, found ports {:?} (len {})",
                new_targets,
                new_targets.len()
            );
            self.output_index = Some(new_targets[0]);
            return true;
        }
        false
    }
    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

/// A value + its stop tokens, carried as a static parameter (not a stream)
/// on [`Select`] — its step-0 seed. Not a stream because it's not real,
/// per-invocation data flowing through the graph; it's fixed at construction
/// time, same spirit as [`Scan`]'s own (legacy) `init: Option<Tile>`, just
/// also carrying the tokens `Select` needs to forward verbatim at step 0.
///
/// Scalar, not `Tile`: every real Scan init is a single uniform value (a
/// fold's seed -- e.g. -1e30 for a running max) broadcast across the tile
/// on the real hardware (`scalar_to_tile` in Select.bsv), never distinct
/// per-lane values, so there's nothing a full `Tile` would represent that a
/// `Scalar` can't -- and `Tile` is 16x wider in the real Meta config
/// (`SelectConfig.init_data` was a 256-bit `Tile`, now a 16-bit `Scalar`).
/// See GH #9.
#[derive(Debug, Clone)]
pub struct SelectInit {
    pub value: Scalar,
    pub st: u8,
    pub t_st: u8,
}

#[derive(Debug, Clone)]
pub struct Select {
    /// Compiler-folded autonomous controls: invocation count and trip count.
    pub static_scan: Option<(u32, u16)>,
    /// Step-0 payload: a parameter, not an input edge — `Select` has no
    /// upstream producer to ask for this, it's fixed when the node is built.
    pub init: Option<SelectInit>,
    /// The same trigger stream that restarts `Counter` (see
    /// `nodes::Counter.input`'s triggered mode) — step 0 of every
    /// invocation reads THIS, never `feedback`, and learns whether this
    /// invocation is the final one before its own real steps are ever
    /// processed (mirrors `Counter`'s own mechanism exactly; see
    /// `hwsim-df/operators/select.rs`'s module doc). No more per-node
    /// `rank`/inferred-boundary detection: invocation boundaries are
    /// explicit trigger events, not inferred from `feedback`'s own tokens.
    pub trigger: EdgeID,
    /// Forwarded on every step after 0, until the counter reaches `ctr_max - 1`.
    pub feedback_input: EdgeID,
    pub output: EdgeID,
    /// Loop trip count (`Tc`) *per invocation*, delivered as one real tile
    /// per invocation -- structurally shaped exactly like `trigger`,
    /// consumed in lockstep with it at step 0, before that invocation's
    /// real steps run. This is real per-invocation metadata (e.g. a
    /// request's sequence length), not a per-step index stream and not
    /// derived from `feedback`'s own payload -- see
    /// `hwsim-df/operators/select.rs`'s module doc for why this doesn't
    /// require reading any real data twice or holding anything back.
    /// Select decides init-vs-feedback purely from its own counter (no
    /// separate selector stream), and emits `End` on the real last step
    /// of whichever invocation `trigger` marks as final, rather than
    /// waiting for `feedback` to signal it.
    pub ctr_max: EdgeID,
    /// Number of independent control contexts -- one per physical tile
    /// of the `Scan`'s carried state (`S = fold_r * fold_c` of the state
    /// tile after downtiling). The downtiler delivers the state's physical tiles
    /// interleaved per scanned step, and each physical tile is an independent
    /// loop carry, so `Select` deals arriving messages to contexts
    /// round-robin (`arrival_index mod S`). `1` (the default) for a state
    /// that fits one physical tile. Set by `Downtiler::visit_scan`; see
    /// `docs/scan-multi-physical-tile-state-design.md` §6.
    pub num_contexts: usize,
    /// OPTIONAL per-step index port (GH#3). `None` creates no port at all.
    /// Mirrors `hwsim-df/operators/select.rs`'s `index_output` and, on the
    /// hardware side, an optional second `output_idx` in `SelectConfig`.
    pub index_output: Option<EdgeID>,
    /// When `true`, `index_output` emits each context's final feedback tile
    /// (in `AwaitingDiscard`) instead of per-step indices, and `Select`
    /// performs no `t_st` bumping (`t_st`-free Reduce mode).
    pub emit_final: bool,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl Select {
    pub fn new(
        init: Option<SelectInit>,
        trigger: EdgeID,
        feedback_input: EdgeID,
        output: EdgeID,
        ctr_max: EdgeID,
    ) -> Self {
        Self {
            static_scan: None,
            init,
            trigger,
            feedback_input,
            output,
            ctr_max,
            num_contexts: 1,
            index_output: None,
            emit_final: false,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
        }
    }

    pub fn new_with_tile_size(
        init: Option<SelectInit>,
        trigger: EdgeID,
        feedback_input: EdgeID,
        output: EdgeID,
        ctr_max: EdgeID,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            static_scan: None,
            init,
            trigger,
            feedback_input,
            output,
            ctr_max,
            num_contexts: 1,
            index_output: None,
            emit_final: false,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
        }
    }
}

impl Node for Select {
    impl_default_functions!(visit_select);
    fn get_inputs(&self) -> Vec<EdgeID> {
        if self.static_scan.is_some() { vec![self.feedback_input] } else { vec![self.trigger, self.ctr_max, self.feedback_input] }
    }
    fn get_outputs(&self) -> Vec<EdgeID> {
        let mut outputs = vec![self.output];
        if let Some(index_output) = self.index_output {
            outputs.push(index_output);
        }
        outputs
    }
    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.trigger, old_source, new_sources)
            || rewrite_port!(self.ctr_max, old_source, new_sources)
            || rewrite_port!(self.feedback_input, old_source, new_sources)
    }
    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        if rewrite_port!(self.output, old_target, new_targets) {
            return true;
        }
        if self.index_output == Some(old_target) {
            assert!(
                new_targets.len() == 1,
                "Expected exactly one new port, found ports {:?} (len {})",
                new_targets,
                new_targets.len()
            );
            self.index_output = Some(new_targets[0]);
            return true;
        }
        false
    }
    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

#[derive(Debug, Clone)]
pub struct Streamify {
    pub input: EdgeID,
    pub output: EdgeID,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl Streamify {
    pub fn new(input: EdgeID, output: EdgeID) -> Self {
        Self {
            input,
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
        }
    }
    pub fn new_with_tile_size(input: EdgeID, output: EdgeID, tile_size: [SymTileDim; 2]) -> Self {
        Self {
            input,
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
        }
    }
}

impl Node for Streamify {
    impl_default_functions!(visit_streamify);
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }
    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
    }
    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }
    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

#[derive(Debug, Clone)]
pub struct Unzip {
    pub input: Vec<EdgeID>,
    pub output1: EdgeID,
    pub output2: EdgeID,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl Unzip {
    pub fn new(input: Vec<EdgeID>, output1: EdgeID, output2: EdgeID) -> Self {
        Self {
            input,
            output1,
            output2,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
        }
    }
    pub fn new_with_tile_size(
        input: Vec<EdgeID>,
        output1: EdgeID,
        output2: EdgeID,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            input,
            output1,
            output2,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
        }
    }
}

impl Node for Unzip {
    impl_default_functions!(visit_unzip);
    fn get_inputs(&self) -> Vec<EdgeID> {
        self.input.clone()
    }
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output1, self.output2]
    }
    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_vec!(self.input, old_source, new_sources)
    }
    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output1, old_target, new_targets)
            || rewrite_port!(self.output2, old_target, new_targets)
    }
    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

#[derive(Debug, Clone)]
pub struct Zip {
    pub input1: EdgeID,
    pub input2: EdgeID,
    pub output: Vec<EdgeID>,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl Zip {
    pub fn new(input1: EdgeID, input2: EdgeID, output: Vec<EdgeID>) -> Self {
        Self {
            input1,
            input2,
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
        }
    }
    pub fn new_with_tile_size(
        input1: EdgeID,
        input2: EdgeID,
        output: Vec<EdgeID>,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            input1,
            input2,
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
        }
    }
}

impl Node for Zip {
    impl_default_functions!(visit_zip);
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input1, self.input2]
    }
    fn get_outputs(&self) -> Vec<EdgeID> {
        self.output.clone()
    }
    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input1, old_source, new_sources)
            || rewrite_port!(self.input2, old_source, new_sources)
    }
    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_vec!(self.output, old_target, new_targets)
    }
    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

/// Counts elements below `rank` and emits a boolean threshold signal at rank
/// boundaries indicating whether the count >= `threshold`. Passes data through
/// unchanged. Corresponds to BSV `mkThreshold`.
#[derive(Debug, Clone)]
pub struct Threshold {
    pub input: EdgeID,
    pub output: EdgeID,
    pub threshold_output: EdgeID,
    pub rank: usize,
    pub threshold: usize,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl Threshold {
    pub fn new(
        input: EdgeID,
        output: EdgeID,
        threshold_output: EdgeID,
        rank: usize,
        threshold: usize,
    ) -> Self {
        Self {
            input,
            output,
            threshold_output,
            rank,
            threshold,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
        }
    }
    pub fn new_with_tile_size(
        input: EdgeID,
        output: EdgeID,
        threshold_output: EdgeID,
        rank: usize,
        threshold: usize,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            input,
            output,
            threshold_output,
            rank,
            threshold,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
        }
    }
}

impl Node for Threshold {
    impl_default_functions!(visit_threshold);
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output, self.threshold_output]
    }
    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
    }
    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
            || rewrite_port!(self.threshold_output, old_target, new_targets)
    }
    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

/// Round-robin 1→2 splitter: alternates sending items to output_a and output_b.
/// Corresponds to BSV `mkParallelHelper`.
#[derive(Debug, Clone)]
pub struct ParallelHelper {
    pub input: EdgeID,
    pub output_a: EdgeID,
    pub output_b: EdgeID,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl ParallelHelper {
    pub fn new(input: EdgeID, output_a: EdgeID, output_b: EdgeID) -> Self {
        Self {
            input,
            output_a,
            output_b,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
        }
    }
    pub fn new_with_tile_size(
        input: EdgeID,
        output_a: EdgeID,
        output_b: EdgeID,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            input,
            output_a,
            output_b,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
        }
    }
}

impl Node for ParallelHelper {
    impl_default_functions!(visit_parallel_helper);
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output_a, self.output_b]
    }
    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
    }
    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output_a, old_target, new_targets)
            || rewrite_port!(self.output_b, old_target, new_targets)
    }
    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

/// 2→2 synchronization barrier: waits for both inputs, then forwards data
/// with the stop token from input_b applied to both outputs.
/// Corresponds to BSV `mkParallelize`.
#[derive(Debug, Clone)]
pub struct ParallelSync {
    pub input_a: EdgeID,
    pub input_b: EdgeID,
    pub output_a: EdgeID,
    pub output_b: EdgeID,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl ParallelSync {
    pub fn new(
        input_a: EdgeID,
        input_b: EdgeID,
        output_a: EdgeID,
        output_b: EdgeID,
    ) -> Self {
        Self {
            input_a,
            input_b,
            output_a,
            output_b,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
        }
    }
    pub fn new_with_tile_size(
        input_a: EdgeID,
        input_b: EdgeID,
        output_a: EdgeID,
        output_b: EdgeID,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            input_a,
            input_b,
            output_a,
            output_b,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
        }
    }
}

impl Node for ParallelSync {
    impl_default_functions!(visit_parallel_sync);
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input_a, self.input_b]
    }
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output_a, self.output_b]
    }
    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input_a, old_source, new_sources)
            || rewrite_port!(self.input_b, old_source, new_sources)
    }
    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output_a, old_target, new_targets)
            || rewrite_port!(self.output_b, old_target, new_targets)
    }
    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

/// Round-robin N→1 merger: reads from each input in order, interleaving
/// into a single output stream.
/// Corresponds to BSV `mkDeparallelize`.
#[derive(Debug, Clone)]
pub struct Deparallelize {
    pub inputs: Vec<EdgeID>,
    pub output: EdgeID,
    pub id: usize,
    pub meta: NodeMeta,
    /// Physical tile (rows, cols).
    pub tile_size: Option<[SymTileDim; 2]>,
    /// Logical tile grid `[rows, cols]` (paired with [`Parallelize::logical_tile_size`]).
    pub logical_tile_size: Option<[SymTileDim; 2]>,
}

impl Deparallelize {
    pub fn new(inputs: Vec<EdgeID>, output: EdgeID) -> Self {
        let mut meta = NodeMeta::default();
        Self {
            inputs,
            output,
            id: next_id(),
            meta,
            tile_size: None,
            logical_tile_size: None,
        }
    }
    pub fn new_with_tile_size(
        inputs: Vec<EdgeID>,
        output: EdgeID,
        tile_size: [SymTileDim; 2],
        logical_tile_size: Option<[SymTileDim; 2]>,
    ) -> Self {
        let mut meta = NodeMeta::default();
        Self {
            inputs,
            output,
            id: next_id(),
            meta,
            tile_size: Some(tile_size),
            logical_tile_size,
        }
    }
}

impl Node for Deparallelize {
    impl_default_functions!(visit_deparallelize);
    fn get_inputs(&self) -> Vec<EdgeID> {
        self.inputs.clone()
    }
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }
    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        let mut changed = false;
        for inp in self.inputs.iter_mut() {
            if *inp == old_source {
                *inp = new_sources[0];
                changed = true;
            }
        }
        changed
    }
    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }
    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

/// 1-input / 1-output shim when producer [`NodeMeta::parallel_factor`] ≠ consumer’s.
///
/// [`Parallelize`] / [`Deparallelize`] change fan-out / fan-in; operators like [`Map`] with
/// multiple operands cannot absorb that without replication or a different lowering.
/// This node keeps **one** logical stream per edge while recording the parallelism step
/// and tile sizes for codegen or a later expansion pass.
#[derive(Debug, Clone)]
pub struct ParallelismRescale {
    pub input: EdgeID,
    pub output: EdgeID,
    pub from_parallel_factor: u32,
    pub to_parallel_factor: u32,
    pub logical_tile_size: Option<[SymTileDim; 2]>,
    pub physical_tile_size: Option<[SymTileDim; 2]>,
    pub id: usize,
    pub meta: NodeMeta,
}

impl ParallelismRescale {
    pub fn new(
        input: EdgeID,
        output: EdgeID,
        from_parallel_factor: u32,
        to_parallel_factor: u32,
        logical_tile_size: Option<[SymTileDim; 2]>,
        physical_tile_size: Option<[SymTileDim; 2]>,
    ) -> Self {
        let mut meta = NodeMeta::default();
        Self {
            input,
            output,
            from_parallel_factor,
            to_parallel_factor,
            logical_tile_size,
            physical_tile_size,
            id: next_id(),
            meta,
        }
    }
}

impl Node for ParallelismRescale {
    fn accept(&self, visitor: &mut dyn NodeVisitor) -> Box<dyn Any> {
        visitor.visit_parallelism_rescale(self)
    }

    fn as_any(&self) -> &dyn Any {
        self
    }

    fn as_any_mut(&mut self) -> &mut dyn Any {
        self
    }

    fn clone_box(&self) -> Box<dyn Node> {
        Box::new(self.clone())
    }

    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }

    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }

    fn get_id(&self) -> NodeID {
        self.id
    }

    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.physical_tile_size.clone()
    }

    fn set_tile_size(&mut self, tile_size: [SymTileDim; 2]) {
        self.physical_tile_size = Some(tile_size);
    }

    fn get_meta(&self) -> &NodeMeta {
        &self.meta
    }

    fn get_meta_mut(&mut self) -> &mut NodeMeta {
        &mut self.meta
    }
}

#[derive(Clone)]
pub struct Hypernode {
    pub id: usize,
    pub meta: NodeMeta,
    pub nodes: Vec<Box<dyn Node>>,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl Hypernode {
    pub fn new(nodes: Vec<Box<dyn Node>>) -> Self {
        let mut meta = NodeMeta::default();
        meta.chiplet_placement = merged_chiplet_placement(nodes.iter().map(|n| n.get_meta()))
            .expect("Hypernode: incompatible chiplet ownership in fused node");
        Self {
            id: next_id(),
            meta,
            nodes,
            tile_size: None,
        }
    }
}

impl Node for Hypernode {
    impl_default_functions!(visit_hypernode);

    fn get_inputs(&self) -> Vec<EdgeID> {
        let inputs: Vec<EdgeID> = self.nodes.iter().flat_map(|n| n.get_inputs()).collect();
        let outputs: std::collections::HashSet<EdgeID> =
            self.nodes.iter().flat_map(|n| n.get_outputs()).collect();
        inputs
            .into_iter()
            .filter(|i| !outputs.contains(i))
            .collect()
    }

    fn get_outputs(&self) -> Vec<EdgeID> {
        let outputs: std::collections::HashSet<EdgeID> =
            self.nodes.iter().flat_map(|n| n.get_outputs()).collect();
        let inputs: std::collections::HashSet<EdgeID> =
            self.nodes.iter().flat_map(|n| n.get_inputs()).collect();
        outputs.difference(&inputs).cloned().collect()
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        self.nodes
            .iter_mut()
            .any(|n| n.rewrite_source(old_source, new_sources.clone()))
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        self.nodes
            .iter_mut()
            .any(|n| n.rewrite_target(old_target, new_targets.clone()))
    }

    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        None // Hypernodes do not have a tile size, since it might be heterogeneous inside.
    }
}

impl Debug for Hypernode {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(
            f,
            "Hypernode {{ id: {}, num_nodes: {:?} inputs: {:?} outputs: {:?} }}",
            self.id,
            self.nodes.len(),
            self.get_inputs(),
            self.get_outputs()
        )
    }
}

// ---------------------------------------------------------------------------
// KV-cache address generation, and the fused KV$ read/write mega-nodes that
// `passes::contract_indexed_range` builds out of them.
// ---------------------------------------------------------------------------

/// Standalone node for `step_perf_ir_proto::CacheReadAddrGen` (previously embedded as a
/// generic [`Map`] carrying [`crate::compiler::graph::function::Operation::CacheReadAddrGen`]).
///
/// Walks the flattened KV-cache tensor's row for one request: given `idx` (which batch row)
/// and `seq_len` (how many tiles are currently valid for that request), it conceptually emits
/// one read address per cached tile: `idx * row_offset + i` for `i` in `0..seq_len`. See
/// `step_tl/src/step_py/utility_ops.py::CacheReadAddrGen` and the golden implementation in
/// `step_tl/step-perf/src/operator/flatmap.rs::CacheReadAddrGen` for the authoritative semantics
/// (a Map-mul, Flatmap-counter, Map-add decomposition producing a ragged address stream).
#[derive(Debug, Clone)]
pub struct CacheReadAddrGen {
    pub idx: EdgeID,
    pub seq_len: EdgeID,
    pub row_offset: u64,
    pub output: EdgeID,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl CacheReadAddrGen {
    pub fn new(idx: EdgeID, seq_len: EdgeID, row_offset: u64, output: EdgeID) -> Self {
        Self {
            idx,
            seq_len,
            row_offset,
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
        }
    }

    pub fn new_with_tile_size(
        idx: EdgeID,
        seq_len: EdgeID,
        row_offset: u64,
        output: EdgeID,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            idx,
            seq_len,
            row_offset,
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
        }
    }
}

impl Node for CacheReadAddrGen {
    impl_default_functions!(visit_cache_read_addr_gen);

    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.idx, self.seq_len]
    }

    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.idx, old_source, new_sources)
            || rewrite_port!(self.seq_len, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }

    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

/// Standalone node for the `CacheWriteAddrGen` `BinaryMap` function (previously embedded as a
/// generic [`Map`] carrying [`crate::compiler::graph::function::Operation::CacheWriteAddrGen`]).
///
/// Same `idx` / `seq_len` / `row_offset` operands as [`CacheReadAddrGen`], but computes a single
/// write address (the last valid tile position, `idx * row_offset + (seq_len - 1)`) rather than a
/// ragged run — see `step_tl/end_to_end/attention/flashattn.py`'s `k_cache_write_back_addr`.
#[derive(Debug, Clone)]
pub struct CacheWriteAddrGen {
    pub idx: EdgeID,
    pub seq_len: EdgeID,
    pub row_offset: u64,
    pub output: EdgeID,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl CacheWriteAddrGen {
    pub fn new(idx: EdgeID, seq_len: EdgeID, row_offset: u64, output: EdgeID) -> Self {
        Self {
            idx,
            seq_len,
            row_offset,
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
        }
    }

    pub fn new_with_tile_size(
        idx: EdgeID,
        seq_len: EdgeID,
        row_offset: u64,
        output: EdgeID,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            idx,
            seq_len,
            row_offset,
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
        }
    }
}

impl Node for CacheWriteAddrGen {
    impl_default_functions!(visit_cache_write_addr_gen);

    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.idx, self.seq_len]
    }

    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.idx, old_source, new_sources)
            || rewrite_port!(self.seq_len, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }

    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

/// Fused "KV$read" mega-node: a [`CacheReadAddrGen`] whose output feeds directly into an
/// [`AddressReaderRef`] (the node the parser currently builds for `RandomOffChipLoad`).
/// Built by `passes::rewrites::contract_indexed_range::ContractIndexedRangeReads`.
///
/// Carries `idx` / `seq_len` / `row_offset` (the address-generation inputs) plus every
/// `AddressReaderRef` field *except* its `input`, since the read address is now generated
/// internally instead of arriving on a wire.
#[derive(Clone)]
pub struct IndexedRangeReader {
    // --- CacheReadAddrGen side ---
    pub idx: EdgeID,
    pub seq_len: EdgeID,
    pub row_offset: u64,
    // --- RandomOffChipLoad (AddressReaderRef) side, minus its `input` (now internal) ---
    pub output: EdgeID,
    pub id: usize,
    pub meta: NodeMeta,
    pub file_path_id: usize,
    pub tile_size: Option<[SymTileDim; 2]>,
    pub transposed_read: bool,
    pub tensor_shape_tiled: Vec<SymTileDim>,
    pub out_shape_tiled: Vec<SymTileDim>,
    pub stride_tiled: Vec<SymTileDim>,
    pub dtype: Scalar,
    pub trigger_rank: usize,
    pub par_offset: usize,
    /// Original RandomOffChipLoad byte base, retained only for BSV lowering.
    pub bsv_base_byte: u64,
}

impl IndexedRangeReader {
    #[allow(clippy::too_many_arguments)]
    pub fn new(
        idx: EdgeID,
        seq_len: EdgeID,
        row_offset: u64,
        output: EdgeID,
        file_path_id: usize,
        tile_size: Option<[SymTileDim; 2]>,
        transposed_read: bool,
        tensor_shape_tiled: Vec<SymTileDim>,
        out_shape_tiled: Vec<SymTileDim>,
        stride_tiled: Vec<SymTileDim>,
        dtype: Scalar,
        trigger_rank: usize,
        par_offset: usize,
    ) -> Self {
        Self {
            idx,
            seq_len,
            row_offset,
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            file_path_id,
            tile_size,
            transposed_read,
            tensor_shape_tiled,
            out_shape_tiled,
            stride_tiled,
            dtype,
            trigger_rank,
            par_offset,
            bsv_base_byte: 0,
        }
    }
}

impl Node for IndexedRangeReader {
    impl_default_functions!(visit_indexed_range_reader);

    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.idx, self.seq_len]
    }

    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.idx, old_source, new_sources)
            || rewrite_port!(self.seq_len, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }

    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

impl Debug for IndexedRangeReader {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(
            f,
            "KV$read {{ idx: {:?}, seq_len: {:?}, row_offset: {}, output: {:?}, id: {}, \
             file_path_id: {}, tile_size: {:?}, transposed_read: {}, \
             tensor_shape_tiled: {:?}, out_shape_tiled: {:?}, trigger_rank: {} }}",
            self.idx,
            self.seq_len,
            self.row_offset,
            self.output,
            self.id,
            self.file_path_id,
            self.tile_size,
            self.transposed_read,
            self.tensor_shape_tiled,
            self.out_shape_tiled,
            self.trigger_rank
        )
    }
}

/// Row-wise append: appends the first row of `vector` into `tensor` at the row
/// index carried by `index`.
#[derive(Debug, Clone)]
pub struct RowWiseAppend {
    pub tensor: EdgeID,
    pub vector: EdgeID,
    pub index: EdgeID,
    pub output: EdgeID,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
    /// Stop-token rank at which one **row of the tensor's tile grid** completes: hardware
    /// counts row boundaries with `st >= row_rank` (`RowWiseAppendConfig.row_rank`, typed
    /// `StopToken` = `UInt#(4)` in `hardware/src/SCU/Configs.bsv`), so this must stay small.
    ///
    /// `0` on a freshly built (untiled) node: the untiled stream carries one whole logical
    /// tile per element, so no row boundary is observable yet. The downtiler sets the real
    /// value once it inserts the physical tile-grid axes — see
    /// `passes::downtiler::Downtiler::visit_row_wise_append`, mirroring how
    /// [`Partition::rank`] / [`Promote::rank`] / [`StepParallelize::rank`] are re-based on
    /// the number of axes downtiling adds.
    pub row_rank: usize,
}

impl RowWiseAppend {
    pub fn new(tensor: EdgeID, vector: EdgeID, index: EdgeID, output: EdgeID) -> Self {
        Self {
            tensor,
            vector,
            index,
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
            row_rank: 0,
        }
    }

    pub fn new_with_tile_size(
        tensor: EdgeID,
        vector: EdgeID,
        index: EdgeID,
        output: EdgeID,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            tensor,
            vector,
            index,
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
            row_rank: 0,
        }
    }
}

impl Node for RowWiseAppend {
    impl_default_functions!(visit_row_wise_append);

    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.tensor, self.vector, self.index]
    }

    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.tensor, old_source, new_sources)
            || rewrite_port!(self.vector, old_source, new_sources)
            || rewrite_port!(self.index, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }

    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

/// Column-wise append: appends the first row of `vector` into `tensor` at the
/// column index carried by `index`.
#[derive(Debug, Clone)]
pub struct ColWiseAppend {
    pub tensor: EdgeID,
    pub vector: EdgeID,
    pub index: EdgeID,
    pub output: EdgeID,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
    /// Logical-over-physical tile ratio per axis: `[grid_rows, grid_cols]` of the tile grid
    /// downtiling inserts as the innermost axes of the tensor stream. `grid_cols` is the
    /// "a column recurs every `num_cols` elements of the row-major tensor stream" period
    /// hardware needs (`ColWiseAppendConfig.num_cols` in `hardware/src/SCU/Configs.bsv`).
    ///
    /// Set by the downtiler (see `adapter_logical_over_physical_tile`), same convention as
    /// [`StepParallelize::logical_tile_size`] / [`Parallelize::logical_tile_size`].
    pub logical_tile_size: Option<[SymTileDim; 2]>,
}

impl ColWiseAppend {
    pub fn new(tensor: EdgeID, vector: EdgeID, index: EdgeID, output: EdgeID) -> Self {
        Self {
            tensor,
            vector,
            index,
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: None,
            logical_tile_size: None,
        }
    }

    pub fn new_with_tile_size(
        tensor: EdgeID,
        vector: EdgeID,
        index: EdgeID,
        output: EdgeID,
        tile_size: [SymTileDim; 2],
    ) -> Self {
        Self {
            tensor,
            vector,
            index,
            output,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size: Some(tile_size),
            logical_tile_size: None,
        }
    }
}

impl Node for ColWiseAppend {
    impl_default_functions!(visit_col_wise_append);

    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.tensor, self.vector, self.index]
    }

    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.tensor, old_source, new_sources)
            || rewrite_port!(self.vector, old_source, new_sources)
            || rewrite_port!(self.index, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }

    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

/// Fused "KV$write" mega-node: a [`CacheWriteAddrGen`] whose output feeds a [`RepeatStatic`]
/// (replicating the single write address across `repeat_count` head-copies of the write data),
/// whose output in turn feeds the `waddr` port of a [`RandomAddressWriter`] (the node the parser
/// builds for `RandomOffChipStore`). Built by `passes::rewrites::contract_indexed_range::ContractIndexedRangeWrites`.
///
/// Carries `idx` / `seq_len` / `row_offset` (address generation), `repeat_count` (from
/// `RepeatStatic`), and every `RandomAddressWriter` field except its `waddr` input slot (now
/// internal) — `wdata` remains an external input.
#[derive(Clone)]
pub struct IndexedRangeWriter {
    // --- CacheWriteAddrGen side ---
    pub idx: EdgeID,
    pub seq_len: EdgeID,
    pub row_offset: u64,
    // --- RepeatStatic side ---
    pub repeat_count: usize,
    // --- RandomOffChipStore (RandomAddressWriter) side, minus its waddr input (now internal) ---
    pub wdata: EdgeID,
    pub id: usize,
    pub meta: NodeMeta,
    pub file_path_id: usize,
    pub tile_size: Option<[SymTileDim; 2]>,
    pub tensor_shape_tiled: Vec<SymTileDim>,
    pub base_addr_byte: usize,
    pub dtype: Scalar,
    pub scale_row: Option<usize>,
    pub scale_col: Option<usize>,
    pub per_head_stride_byte: u32,
}

impl IndexedRangeWriter {
    #[allow(clippy::too_many_arguments)]
    pub fn new(
        idx: EdgeID,
        seq_len: EdgeID,
        row_offset: u64,
        repeat_count: usize,
        wdata: EdgeID,
        file_path_id: usize,
        tile_size: Option<[SymTileDim; 2]>,
        tensor_shape_tiled: Vec<SymTileDim>,
        base_addr_byte: usize,
        dtype: Scalar,
        scale_row: Option<usize>,
        scale_col: Option<usize>,
        per_head_stride_byte: u32,
    ) -> Self {
        Self {
            idx,
            seq_len,
            row_offset,
            repeat_count,
            wdata,
            id: next_id(),
            meta: NodeMeta::default(),
            file_path_id,
            tile_size,
            tensor_shape_tiled,
            base_addr_byte,
            dtype,
            scale_row,
            scale_col,
            per_head_stride_byte,
        }
    }
}

impl Node for IndexedRangeWriter {
    impl_default_functions!(visit_indexed_range_writer);

    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.idx, self.seq_len, self.wdata]
    }

    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.idx, old_source, new_sources)
            || rewrite_port!(self.seq_len, old_source, new_sources)
            || rewrite_port!(self.wdata, old_source, new_sources)
    }

    fn rewrite_target(&mut self, _old_target: EdgeID, _new_targets: Vec<EdgeID>) -> bool {
        false
    }

    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.tile_size.clone()
    }
}

impl Debug for IndexedRangeWriter {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(
            f,
            "KV$write {{ idx: {:?}, seq_len: {:?}, row_offset: {}, repeat_count: {}, \
             wdata: {:?}, id: {}, file_path_id: {}, tile_size: {:?}, \
             tensor_shape_tiled: {:?}, base_addr_byte: {} }}",
            self.idx,
            self.seq_len,
            self.row_offset,
            self.repeat_count,
            self.wdata,
            self.id,
            self.file_path_id,
            self.tile_size,
            self.tensor_shape_tiled,
            self.base_addr_byte
        )
    }
}

/// Unary primitive inside a [`CombineProgram`] expression DAG.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum CombineUnaryOp {
    Exp,
    Neg,
    Rsqrt,
}

/// Binary primitive inside a [`CombineProgram`] expression DAG.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum CombineBinaryOp {
    Add,
    Sub,
    Mul,
    Div,
    Max,
    Min,
}

/// Single SSA expression node inside a [`CombineProgram`].
///
/// Shapes are completely generic: field shapes are inferred from the
/// `Reduce` inputs rather than hardcoded in the combine graph.
#[derive(Debug, Clone, PartialEq)]
pub enum CombineOp {
    /// Field `i` of the left / accumulator tuple `a`.
    AccField(usize),
    /// Field `i` of the right / incoming element tuple `b`.
    ElemField(usize),
    /// Scalar constant broadcast to the consuming operand's tile shape.
    Const(Scalar),
    /// Unary op applied to expression node `idx`.
    Unary(CombineUnaryOp, usize),
    /// Binary op applied to expression nodes `(lhs, rhs)`.
    Binary(CombineBinaryOp, usize, usize),
}

/// Generic iteration/combine graph for [`Reduce`] over an `arity`-tuple state.
///
/// Mirrors the refactored associative-`Scan` `Program` design: the compiler
/// never recognizes attention or softmax formulas by name; instead, the
/// programmer supplies a pure expression DAG `(a, b) -> c` together with
/// algebraic contracts (`associative`, `commutative`) and per-field scalar
/// neutral initializers.
#[derive(Debug, Clone, PartialEq)]
pub struct CombineProgram {
    pub arity: usize,
    pub ops: Vec<CombineOp>,
    /// Expression node IDs for the `arity` output fields of `(a ⊕ b)`.
    pub outputs: Vec<usize>,
    pub associative: bool,
    pub commutative: bool,
}

impl CombineProgram {
    pub fn new(arity: usize, associative: bool, commutative: bool) -> Self {
        Self {
            arity,
            ops: Vec::new(),
            outputs: Vec::new(),
            associative,
            commutative,
        }
    }

    pub fn push(&mut self, op: CombineOp) -> usize {
        let id = self.ops.len();
        self.ops.push(op);
        id
    }

    pub fn acc(&mut self, field: usize) -> usize {
        assert!(field < self.arity, "CombineProgram: acc field {field} >= arity {}", self.arity);
        self.push(CombineOp::AccField(field))
    }

    pub fn elem(&mut self, field: usize) -> usize {
        assert!(field < self.arity, "CombineProgram: elem field {field} >= arity {}", self.arity);
        self.push(CombineOp::ElemField(field))
    }

    pub fn unary(&mut self, op: CombineUnaryOp, arg: usize) -> usize {
        assert!(arg < self.ops.len());
        self.push(CombineOp::Unary(op, arg))
    }

    pub fn binary(&mut self, op: CombineBinaryOp, lhs: usize, rhs: usize) -> usize {
        assert!(lhs < self.ops.len() && rhs < self.ops.len());
        self.push(CombineOp::Binary(op, lhs, rhs))
    }

    pub fn with_outputs(mut self, outputs: Vec<usize>) -> Self {
        assert_eq!(outputs.len(), self.arity, "CombineProgram: output count must equal arity");
        self.outputs = outputs;
        self
    }

    /// True when this is a 1-field trivial binary reduction `op(acc[0], elem[0])`.
    pub fn trivial_binary_op(&self) -> Option<CombineBinaryOp> {
        if self.arity != 1 || self.outputs.len() != 1 {
            return None;
        }
        match self.ops.get(self.outputs[0]) {
            Some(CombineOp::Binary(op, lhs, rhs)) => {
                let a = matches!(self.ops.get(*lhs), Some(CombineOp::AccField(0)));
                let b = matches!(self.ops.get(*rhs), Some(CombineOp::ElemField(0)));
                let a_swapped = matches!(self.ops.get(*lhs), Some(CombineOp::ElemField(0)));
                let b_swapped = matches!(self.ops.get(*rhs), Some(CombineOp::AccField(0)));
                if (a && b) || (self.commutative && a_swapped && b_swapped) {
                    Some(*op)
                } else {
                    None
                }
            }
            _ => None,
        }
    }
}

/// Chunking policy for temporal [`Reduce`] lowering.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ReduceChunking {
    /// Statically select optimal `C*` from `(L_loop, S_i, T_ff, SRAM, N_hint)`.
    Auto,
    /// Fixed static chunk factor `C >= 1`.
    Static(usize),
}

/// Spatial reduction topology when `Reduce::shard_inputs.len() > 1`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SpatialReduceTopology {
    Tree,
    Linear,
    Gather,
}

/// Canonical associative/commutative tuple reduction node.
///
/// Unifies temporal streaming reductions (including chunked FlashDecode with
/// strided-dealing contexts) and spatial inter-chiplet reductions under one
/// generic iteration-graph IR node. Lowered before [`Downtiler`] by
/// `passes::rewrites::reduce_lower` into `Select(emit_final=true)` + `Map` +
/// `Broadcast` + optional carry `Bufferize` (zero `TakeLast`, zero `t_st`),
/// or directly into `Accum` for trivial 1-field `Add`/`Max`.
#[derive(Debug, Clone)]
pub struct Reduce {
    /// Per-shard input tuples:
    /// - Temporal reduce: `shard_inputs.len() == 1`, `shard_inputs[0]` has `arity` edges.
    /// - Spatial reduce: `shard_inputs.len() == SP`, each an `arity`-tuple.
    pub shard_inputs: Vec<Vec<EdgeID>>,
    /// Optional per-shard logical chiplet placement (for spatial reductions).
    pub shard_placements: Vec<Option<ChipletPlacement>>,
    /// Output tuple (`arity` edges).
    pub outputs: Vec<EdgeID>,
    /// Optional per-invocation trip-count stream (un-chunked logical length).
    pub ctr: Option<EdgeID>,
    /// Generic combine graph `(a, b) -> c`.
    pub combine: CombineProgram,
    /// Scalar neutral initializer per state field (`len == arity`).
    pub neutral: Vec<Scalar>,
    /// Optional per-field logical tile sizes (inferred from producers when absent).
    pub field_tile_sizes: Vec<Option<[SymTileDim; 2]>>,
    /// Number of innermost stream axes reduced away (default 1).
    pub reduce_rank: usize,
    pub chunking: ReduceChunking,
    pub spatial_topology: Option<SpatialReduceTopology>,
    /// Optional expected logical KV-tile count hint for auto-chunking cost model.
    pub seq_tiles_hint: Option<usize>,
    /// Optional feed-forward interval hint (cycles per logical step).
    pub feedforward_cycles_hint: Option<usize>,
    /// Optional carry-PMU hint (`None` = compiler decides from `S_max * C`).
    pub feedback_buffer: Option<bool>,
    /// Emit finals directly via `Select.emit_final` (`t_st`-free, no `TakeLast`).
    pub use_emit_final: bool,
    /// Static invocation count for the generated `Select` trigger `Counter` (default 1).
    pub invocations: usize,
    pub id: usize,
    pub meta: NodeMeta,
    pub tile_size: Option<[SymTileDim; 2]>,
}

impl Reduce {
    #[allow(clippy::too_many_arguments)]
    pub fn new_temporal(
        inputs: Vec<EdgeID>,
        outputs: Vec<EdgeID>,
        ctr: Option<EdgeID>,
        combine: CombineProgram,
        neutral: Vec<Scalar>,
        field_tile_sizes: Vec<Option<[SymTileDim; 2]>>,
        reduce_rank: usize,
    ) -> Self {
        assert_eq!(inputs.len(), combine.arity);
        assert_eq!(outputs.len(), combine.arity);
        assert_eq!(neutral.len(), combine.arity);
        assert_eq!(field_tile_sizes.len(), combine.arity);
        let tile_size = field_tile_sizes.first().and_then(|t| t.clone());
        Self {
            shard_inputs: vec![inputs],
            shard_placements: vec![None],
            outputs,
            ctr,
            combine,
            neutral,
            field_tile_sizes,
            reduce_rank,
            chunking: ReduceChunking::Auto,
            spatial_topology: None,
            seq_tiles_hint: None,
            feedforward_cycles_hint: None,
            feedback_buffer: None,
            use_emit_final: true,
            invocations: 1,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size,
        }
    }

    #[allow(clippy::too_many_arguments)]
    pub fn new_spatial(
        shard_inputs: Vec<Vec<EdgeID>>,
        shard_placements: Vec<Option<ChipletPlacement>>,
        outputs: Vec<EdgeID>,
        combine: CombineProgram,
        neutral: Vec<Scalar>,
        field_tile_sizes: Vec<Option<[SymTileDim; 2]>>,
        topology: SpatialReduceTopology,
    ) -> Self {
        assert!(!shard_inputs.is_empty());
        assert_eq!(shard_inputs.len(), shard_placements.len());
        for s in &shard_inputs {
            assert_eq!(s.len(), combine.arity);
        }
        assert_eq!(outputs.len(), combine.arity);
        assert_eq!(neutral.len(), combine.arity);
        assert_eq!(field_tile_sizes.len(), combine.arity);
        let tile_size = field_tile_sizes.first().and_then(|t| t.clone());
        Self {
            shard_inputs,
            shard_placements,
            outputs,
            ctr: None,
            combine,
            neutral,
            field_tile_sizes,
            reduce_rank: 0,
            chunking: ReduceChunking::Static(1),
            spatial_topology: Some(topology),
            seq_tiles_hint: None,
            feedforward_cycles_hint: None,
            feedback_buffer: None,
            use_emit_final: true,
            invocations: 1,
            id: next_id(),
            meta: NodeMeta::default(),
            tile_size,
        }
    }
}

impl Node for Reduce {
    impl_default_functions!(visit_reduce);

    fn get_inputs(&self) -> Vec<EdgeID> {
        let mut ins: Vec<EdgeID> = self.shard_inputs.iter().flatten().copied().collect();
        if let Some(c) = self.ctr {
            ins.push(c);
        }
        ins
    }

    fn get_outputs(&self) -> Vec<EdgeID> {
        self.outputs.clone()
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        let mut changed = false;
        for shard in &mut self.shard_inputs {
            if rewrite_vec!(*shard, old_source, new_sources.clone()) {
                changed = true;
            }
        }
        if self.ctr == Some(old_source) {
            assert_eq!(new_sources.len(), 1);
            self.ctr = Some(new_sources[0]);
            changed = true;
        }
        changed
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_vec!(self.outputs, old_target, new_targets)
    }

    fn get_tile_size(&self) -> Option<[SymTileDim; 2]> {
        self.field_tile_sizes.first().and_then(|t| t.clone())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_filter_last_tile_node_creation() {
        let input_id = ChannelID::new();
        let output_id = ChannelID::new();

        // Test basic construction
        let node = FilterLastTile::new(input_id, output_id);
        assert_eq!(node.get_inputs(), vec![input_id]);
        assert_eq!(node.get_outputs(), vec![output_id]);
        assert_eq!(node.get_id(), node.id);
        assert_eq!(node.get_meta(), &node.meta);

        // Test with tile size
        let tile_size = [SymTileDim::Static(4), SymTileDim::Static(4)];
        let node_with_tile = FilterLastTile::new_with_tile_size(input_id, output_id, tile_size.clone());
        assert_eq!(node_with_tile.get_tile_size(), Some(tile_size));
        assert_eq!(node_with_tile.get_inputs(), vec![input_id]);
        assert_eq!(node_with_tile.get_outputs(), vec![output_id]);

        // Test rewrite_source
        let mut node_mut = FilterLastTile::new(input_id, output_id);
        let new_input_id = ChannelID::new();
        assert!(node_mut.rewrite_source(input_id, vec![new_input_id]));
        assert_eq!(node_mut.input, new_input_id);

        // Test rewrite_target
        let mut node_mut2 = FilterLastTile::new(input_id, output_id);
        let new_output_id = ChannelID::new();
        assert!(node_mut2.rewrite_target(output_id, vec![new_output_id]));
        assert_eq!(node_mut2.output, new_output_id);

        // Test clone_box
        let node_orig = FilterLastTile::new(input_id, output_id);
        let cloned = node_orig.clone_box();
        assert_eq!(cloned.get_inputs(), vec![input_id]);
        assert_eq!(cloned.get_outputs(), vec![output_id]);
    }
}
