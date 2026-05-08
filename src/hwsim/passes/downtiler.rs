use core::panic;
use std::collections::{HashMap, HashSet};

use dam::channel::ChannelID;

use crate::hwsim::{
    graph::{
        function::{BaseOp, Operation, TypelessFunction, ValueType},
        node_visitor::NodeVisitor,
        nodes::{self, Bufferize, EagerMerge, Node, NodeMeta, next_id},
        tile::SymTileDim,
    },
    scalar::Scalar,
};

pub struct Downtiler<'a> {
    hardware_tile_size: usize,
    par_factor: usize,
    /// Which parallel copy is currently being generated (0..par_factor)
    current_par_idx: usize,
    nodes: &'a Vec<Box<dyn Node>>,
    /// Maps original channel ID -> vec of par_factor replicated channel IDs.
    /// Populated as nodes are processed in topological order.
    channel_map: HashMap<ChannelID, Vec<ChannelID>>,
    /// Pre-computed map: output ChannelID → original tile size of the producing node.
    /// Captured before any downtiling so visitors can look up pre-retile shapes.
    original_tile_sizes: HashMap<ChannelID, [SymTileDim; 2]>,
    /// Channels that carry tokens (Bufferize token_outputs / token_requests).
    /// RepeatStatic nodes on token paths should not be downtiled.
    token_channels: HashSet<ChannelID>,
    /// Channels that carry select/index streams (from EagerMerge index_output,
    /// SelectGen, etc.).  Nodes on select paths should not be downtiled.
    select_channels: HashSet<ChannelID>,
}

/// Detect all channels carrying a "reference" stream (originating from
/// Bufferize token_outputs) using type-aware forward propagation.
///
/// Propagation rules:
/// - Bufferize: token_output seeds reference.  token_request *consumes*
///   reference (stops propagation).  data_input → data_output propagates
///   reference type.
/// - EagerMerge: `index_output` (selector / per-block index stream) is seeded
///   as token-type like Bufferize tokens.  Selector inputs propagate reference
///   only to `index_output`; data inputs do **not** propagate reference to
///   either output (merged data is not a token stream).
/// - RepeatRef: only the data input (`input`) propagates its type to
///   `output`.  The ref/count input type does NOT propagate.
/// - All other nodes: any reference input propagates to all outputs.
pub fn compute_token_channels(nodes: &[Box<dyn Node>]) -> HashSet<ChannelID> {
    let mut ch_to_consumer: HashMap<ChannelID, usize> = HashMap::new();
    for (i, n) in nodes.iter().enumerate() {
        for ch in n.get_inputs() {
            ch_to_consumer.insert(ch, i);
        }
    }

    let mut ref_chs: HashSet<ChannelID> = HashSet::new();
    let mut queue: Vec<ChannelID> = Vec::new();

    // Seed: every Bufferize token_output is a reference channel.
    for n in nodes.iter() {
        if let Some(b) = n.as_any().downcast_ref::<Bufferize>() {
            for ch in &b.token_outputs {
                if ref_chs.insert(*ch) {
                    queue.push(*ch);
                }
            }
        }
    }

    // Seed: EagerMerge index_output (protobuf stream 1) carries token-type
    // pulses for downstream dynamic readers — same ref rank space as tokens.
    for n in nodes.iter() {
        if let Some(em) = n.as_any().downcast_ref::<EagerMerge>() {
            if ref_chs.insert(em.index_output) {
                queue.push(em.index_output);
            }
        }
    }

    while let Some(ch) = queue.pop() {
        let Some(&cidx) = ch_to_consumer.get(&ch) else {
            continue;
        };
        let consumer = &nodes[cidx];

        if let Some(buf) = consumer.as_any().downcast_ref::<Bufferize>() {
            if buf.token_requests.contains(&ch) {
                // Token input consumed — stop propagation.
                continue;
            }
            if buf.data_inputs.contains(&ch) {
                // Reference type propagates through data path.
                for out_ch in &buf.data_outputs {
                    if ref_chs.insert(*out_ch) {
                        queue.push(*out_ch);
                    }
                }
            }
        } else if let Some(rr) = consumer.as_any().downcast_ref::<nodes::RepeatRef>() {
            // Only the data input propagates its type to the output.
            if ch == rr.input {
                if ref_chs.insert(rr.output) {
                    queue.push(rr.output);
                }
            }
            // count (ref) input type does NOT propagate.
        } else if let Some(em) = consumer.as_any().downcast_ref::<EagerMerge>() {
            let is_data = em.inputs.iter().any(|e| *e == ch);
            let is_selector = em
                .selector_inputs
                .iter()
                .any(|si| si.as_ref() == Some(&ch));
            if is_selector {
                if ref_chs.insert(em.index_output) {
                    queue.push(em.index_output);
                }
            } else if !is_data {
                // Unrecognized port: fall back to generic propagation.
                for out_ch in consumer.get_outputs() {
                    if ref_chs.insert(out_ch) {
                        queue.push(out_ch);
                    }
                }
            }
            // Data inputs: merged tensor output is not token-carrying; do not propagate.
        } else {
            // All other nodes: propagate to every output.
            for out_ch in consumer.get_outputs() {
                if ref_chs.insert(out_ch) {
                    queue.push(out_ch);
                }
            }
        }
    }

    eprintln!(
        "Reference channel detection: {} reference channels",
        ref_chs.len()
    );
    ref_chs
}

/// Detect all channels carrying a "select/index" stream using forward
/// propagation from known select-stream sources.
///
/// Seeds: EagerMerge `index_output`, SelectGen `output`.
///
/// Propagation rules:
/// - Bufferize: data_input → data_output (propagate). token_request stops.
/// - Broadcast: input → all outputs.
/// - RepeatStatic: input → output.
/// - Flatten: input → output.
/// - Partition: STOP (sel is consumed here).
/// - Reassemble: STOP (sel is consumed here).
/// - EagerMerge: STOP at selector_inputs (consumed).
/// - AddressReader / AddressReaderRef: STOP — ref/trigger input may be select-adjacent but
///   the read **data** output is not select-carrying; do not mark downstream Flatten etc. as select-skip.
/// - Default: propagate to all outputs.
pub fn compute_select_channels(nodes: &[Box<dyn Node>]) -> HashSet<ChannelID> {
    let mut ch_to_consumer: HashMap<ChannelID, usize> = HashMap::new();
    for (i, n) in nodes.iter().enumerate() {
        for ch in n.get_inputs() {
            ch_to_consumer.insert(ch, i);
        }
    }

    let mut sel_chs: HashSet<ChannelID> = HashSet::new();
    let mut queue: Vec<ChannelID> = Vec::new();

    for n in nodes.iter() {
        if let Some(em) = n.as_any().downcast_ref::<EagerMerge>() {
            if sel_chs.insert(em.index_output) {
                queue.push(em.index_output);
            }
        }
        if let Some(sg) = n.as_any().downcast_ref::<nodes::SelectGen>() {
            if sel_chs.insert(sg.output) {
                queue.push(sg.output);
            }
        }
    }

    while let Some(ch) = queue.pop() {
        let Some(&cidx) = ch_to_consumer.get(&ch) else {
            continue;
        };
        let consumer = &nodes[cidx];

        if let Some(buf) = consumer.as_any().downcast_ref::<Bufferize>() {
            if buf.token_requests.contains(&ch) {
                continue;
            }
            if buf.data_inputs.contains(&ch) {
                for out_ch in &buf.data_outputs {
                    if sel_chs.insert(*out_ch) {
                        queue.push(*out_ch);
                    }
                }
            }
        } else if consumer.as_any().downcast_ref::<nodes::Partition>().is_some() {
            // Partition consumes select at `sel` — stop propagation.
            continue;
        } else if consumer.as_any().downcast_ref::<nodes::Reassemble>().is_some() {
            // Reassemble consumes select at `sel` — stop propagation.
            continue;
        } else if consumer.as_any().downcast_ref::<nodes::AddressReader>().is_some()
            || consumer.as_any().downcast_ref::<nodes::AddressReaderRef>().is_some()
        {
            // Dyn/ref reader input can sit on the same channel graph as select tokens; the tensor
            // stream out of the reader is not “select carrying” for downtiler skip logic.
            continue;
        } else if let Some(em) = consumer.as_any().downcast_ref::<EagerMerge>() {
            // selector_inputs are consumed — stop propagation.
            let is_selector = em.selector_inputs.iter().any(|si| si.as_ref() == Some(&ch));
            if is_selector {
                continue;
            }
            for out_ch in consumer.get_outputs() {
                if sel_chs.insert(out_ch) {
                    queue.push(out_ch);
                }
            }
        } else {
            for out_ch in consumer.get_outputs() {
                if sel_chs.insert(out_ch) {
                    queue.push(out_ch);
                }
            }
        }
    }

    eprintln!(
        "Select channel detection: {} select channels",
        sel_chs.len()
    );
    sel_chs
}

impl<'a> Downtiler<'a> {
    pub fn new(
        hardware_tile_size: usize,
        par_factor: usize,
        nodes: &'a Vec<Box<dyn Node>>,
    ) -> Self {
        let token_channels = compute_token_channels(nodes);
        let select_channels = compute_select_channels(nodes);

        Self {
            hardware_tile_size,
            par_factor,
            current_par_idx: 0,
            nodes,
            channel_map: HashMap::new(),
            original_tile_sizes: HashMap::new(),
            token_channels,
            select_channels,
        }
    }

    pub fn downtile(
        graph: Vec<Box<dyn Node>>,
        hardware_tile_size: usize,
        par_factor: usize,
    ) -> Vec<Box<dyn Node>> {
        Self::downtile_with_mapping(graph, hardware_tile_size, par_factor).0
    }

    /// Like `downtile`, but also returns a mapping from each original node
    /// index to the indices (in the returned graph) of the nodes it expanded
    /// into.  `mapping[orig_idx]` = `Vec<usize>` of downtiled-graph indices.
    pub fn downtile_with_mapping(
        graph: Vec<Box<dyn Node>>,
        hardware_tile_size: usize,
        par_factor: usize,
    ) -> (Vec<Box<dyn Node>>, Vec<Vec<usize>>) {
        let mut downtiler = Downtiler::new(hardware_tile_size, par_factor, &graph);

        for node in graph.iter() {
            if let Some(tile_size) = node.get_tile_size() {
                for output in node.get_outputs() {
                    println!("Inserting original tile size for output: {:?}", output);
                    println!("Tile size: {:?}", tile_size);
                    downtiler.original_tile_sizes.insert(output, tile_size.clone());
                }
            }
        }

        let mut retiled_graph: Vec<Box<dyn Node>> = Vec::new();
        let mut mapping: Vec<Vec<usize>> = Vec::with_capacity(graph.len());

        for n in graph.iter() {
            let original_inputs = n.get_inputs();
            let original_outputs = n.get_outputs();

            let mut all_copies: Vec<Box<dyn Node>> = vec![];

            let must_downtile =
                n.as_any().downcast_ref::<nodes::PromoteOuter>().is_some()
                || n.as_any().downcast_ref::<nodes::InlineOuterEnd>().is_some()
                || n.as_any().downcast_ref::<nodes::Partition>().is_some()
                || n.as_any().downcast_ref::<nodes::Reassemble>().is_some()
                || n.as_any().downcast_ref::<nodes::AddressReader>().is_some()
                || n.as_any().downcast_ref::<nodes::AddressReaderRef>().is_some()
                || n.as_any().downcast_ref::<nodes::RandomAddressReader>().is_some();
            let select_inputs = if let Some(buf) = n.as_any().downcast_ref::<Bufferize>() {
                buf.data_inputs.clone()
            } else {
                original_inputs.clone()
            };
            let is_select_node = !must_downtile
                && !select_inputs.is_empty()
                && select_inputs.iter().all(|ch| downtiler.select_channels.contains(ch));

            if is_select_node {
                let desc = format!("{:?}", n).split('{').next().unwrap_or("?").trim().to_string();
                eprintln!("SKIP-DOWNTILE (select): {}", desc);
            }

            for par_idx in 0..par_factor {
                downtiler.current_par_idx = par_idx;
                let result = if is_select_node {
                    Box::new(vec![n.clone_box()]) as Box<dyn std::any::Any>
                } else {
                    n.accept(&mut downtiler)
                };

                let mut nodes_vec = *result
                    .downcast::<Vec<Box<dyn Node>>>()
                    .unwrap_or_else(|e| {
                        panic!("Retiler did not return a Vec<Box<dyn Node>>: {e:?}");
                    });

                // Remap input channels to the correct parallel copy
                for node in &mut nodes_vec {
                    for input in &original_inputs {
                        let default = (0..par_factor).into_iter().map(|_| ChannelID::new()).collect::<Vec<_>>();
                        if downtiler.channel_map.get(input).is_none() {
                            downtiler.channel_map.insert(input.clone(), default);
                        }
                        if let Some(copies) = downtiler.channel_map.get(input) {
                            println!("Rewriting source for {:?}", node);
                            println!("Len of copies: {:?}", copies.len());
                            node.rewrite_source(*input, vec![copies[par_idx]]);
                        }
                    }
                }

                // Remap output channels: create a fresh channel for this copy
                for output in &original_outputs {
                    let entry = downtiler
                        .channel_map
                        .entry(*output)
                        .or_insert_with(Vec::new);
                    if entry.len() <= par_idx {
                        entry.push(ChannelID::new());
                    }
                    let new_ch = downtiler.channel_map[output][par_idx];
                    for node in &mut nodes_vec {
                        node.rewrite_target(*output, vec![new_ch]);
                    }
                }

                // Propagate context/placement_group metadata.
                let orig_meta = n.get_meta();

                // Extend pre-downtile out_shape with physical fold dims.
                let downtiled_out_shape: Option<Vec<SymTileDim>> = orig_meta.out_shape.as_ref().map(|pre_shape| {
                    let is_accum = n.as_any().downcast_ref::<nodes::Accum>().is_some();
                    if is_accum {
                        pre_shape.clone()
                    } else if let Some(ts) = n.get_tile_size() {
                        let new_dim = downtiler.scale_shape(&ts);
                        let fold_dims = &new_dim[..new_dim.len() - 2];
                        let mut extended = pre_shape.clone();
                        extended.extend_from_slice(fold_dims);
                        extended
                    } else {
                        pre_shape.clone()
                    }
                });

                for (sub_idx, node) in nodes_vec.iter_mut().enumerate() {
                    let meta = node.get_meta_mut();
                    meta.context = orig_meta.context;
                    if let Some(pg) = orig_meta.placement_group {
                        let lane_pg = pg * par_factor + par_idx;
                        meta.placement_group = Some(lane_pg * 100 + sub_idx);
                    }
                }
                if let Some(ref shape) = downtiled_out_shape {
                    if let Some(last) = nodes_vec.last_mut() {
                        last.get_meta_mut().out_shape = Some(shape.clone());
                    }
                }

                all_copies.extend(nodes_vec);
            }

            let start = retiled_graph.len();
            retiled_graph.extend(all_copies);
            mapping.push((start..retiled_graph.len()).collect());
        }

        (retiled_graph, mapping)
    }

    /// Tiled input stream shape: \[Dn, ..., D0, LR, LC\] => \[Dn, ..., D0, LR // PR, LC // PC, PR, PC\]
    /// - LR means logical row, PR means physical row
    /// - The inner two dimensions are the physical tiling dimensions (=self.hardware_tile_size)
    ///
    /// Scalar input stream shape: [Dn, ..., D0, 1, 1] => [Dn, ..., D0, 1, 1, 1, 1]
    /// - The inner two dimensions are not the hardware tile size as this can be processed through the scalar pipeline
    fn scale_shape(&self, shape: &[SymTileDim]) -> Vec<SymTileDim> {
        let row_size = &shape[shape.len() - 1];
        let col_size = &shape[shape.len() - 2];

        // Helper function to calculate fold for a dimension and the new inner dimension
        let calculate_fold = |dim: &SymTileDim| -> (SymTileDim, usize) {
            match dim {
                SymTileDim::Static(val) => {
                    // Check constraints only for static dimensions
                    // assert!(
                    //     *val >= self.hardware_tile_size && *val % self.hardware_tile_size == 0
                    //         || *val == 1,
                    //     "val: {} hardware_tile_size: {}",
                    //     val,
                    //     self.hardware_tile_size
                    // );

                    let fold_dim = (*val + self.hardware_tile_size - 1) / self.hardware_tile_size;
                    (SymTileDim::Static(fold_dim), self.hardware_tile_size)
                }
                SymTileDim::Dynamic(atom) => {
                    // If the tile is a dynamic size, we require the dynamic size will
                    // satisfy the conditions we checked for static dimensions
                    let numerator = atom.clone() + self.hardware_tile_size - 1;
                    (
                        SymTileDim::Dynamic(numerator / self.hardware_tile_size),
                        self.hardware_tile_size,
                    )
                }
            }
        };

        let (row_outer, row_inner) = calculate_fold(row_size);
        let (col_outer, col_inner) = calculate_fold(col_size);

        let mut new_dim = shape[..shape.len() - 2].to_vec();
        new_dim.extend([
            col_outer,
            row_outer,
            SymTileDim::Static(col_inner),
            SymTileDim::Static(row_inner),
        ]);

        new_dim
    }

    fn get_original_shape_of_input(&self, channel_id: ChannelID) -> Option<[SymTileDim; 2]> {
        self.original_tile_sizes.get(&channel_id).cloned()
    }

    fn get_scaled_shape_of_input(&self, channel_id: ChannelID) -> Option<Vec<SymTileDim>> {
        self.original_tile_sizes
            .get(&channel_id)
            .map(|s| self.scale_shape(s))
    }

    /// Crop the shape to the last two dimensions
    pub fn crop_shape(shape: &[SymTileDim]) -> [SymTileDim; 2] {
        [
            shape[shape.len() - 2].clone(),
            shape[shape.len() - 1].clone(),
        ]
    }

    fn handle_implicit_broadcast_map_elementwise(
        &self,
        node: &nodes::Map,
    ) -> Box<dyn std::any::Any> {
        assert_eq!(
            node.inputs.len(),
            2,
            "We only support implicit broadcast for binary elementwise operations for now. {:?}",
            node
        );
        let lhs = node.get_inputs()[0];
        let rhs = node.get_inputs()[1];

        let lhs_shape = self.get_original_shape_of_input(lhs).unwrap();
        let rhs_shape = self.get_original_shape_of_input(rhs).unwrap();

        let mut nodes = vec![];

        // [LR // PR, 1] => [LR // PR, 1, LC // PC] => [LR // PR, LC // PC]
        if lhs_shape[1] == SymTileDim::Static(1)
            && rhs_shape[1] != SymTileDim::Static(1)
            && lhs_shape[0] == rhs_shape[0]
        {
            // LHS is broadcasted along columns
            // We need to insert a RepeatStatic or ExpandRef before the Map node for LHS
            match rhs_shape[1] {
                SymTileDim::Static(_n) => {
                    let rhs_downtiled = self.scale_shape(&rhs_shape);

                    let n = match &rhs_downtiled[1] {
                        SymTileDim::Static(val) => *val,
                        SymTileDim::Dynamic(_) => panic!("Something went wrong while tiling the Map node with implicit broadcast: {:?}", node),
                    };
                    // Insert RepeatStatic
                    let repeated_lhs = ChannelID::new();
                    let flatten_lhs = ChannelID::new();
                    let rpt = nodes::RepeatStatic::new_with_tile_size(
                        lhs,
                        n,
                        repeated_lhs,
                        Downtiler::crop_shape(&self.scale_shape(&lhs_shape)),
                    );
                    let flatten = nodes::Flatten::new_with_tile_size(
                        repeated_lhs,
                        flatten_lhs,
                        vec![1],
                        Downtiler::crop_shape(&self.scale_shape(&lhs_shape)),
                    );
                    let mut my_map = node.clone();
                    my_map.inputs = vec![flatten_lhs, rhs];
                    my_map.tile_size = Some(Downtiler::crop_shape(&self.scale_shape(&rhs_shape)));
                    nodes.push(Box::new(rpt) as Box<dyn Node>);
                    nodes.push(Box::new(flatten) as Box<dyn Node>);
                    nodes.push(Box::new(my_map) as Box<dyn Node>);
                }
                SymTileDim::Dynamic(_) => {
                    // Insert ExpandRef
                    todo!()
                }
            }
        } else if rhs_shape[1] == SymTileDim::Static(1)
            && lhs_shape[1] != SymTileDim::Static(1)
            && lhs_shape[0] == rhs_shape[0]
        {
            // RHS is broadcasted along columns
            // We need to insert a RepeatStatic or ExpandRef before the Map node for RHS
            match lhs_shape[1] {
                SymTileDim::Static(_n) => {
                    let lhs_downtiled = self.scale_shape(&lhs_shape);

                    let n = match &lhs_downtiled[1] {
                        SymTileDim::Static(val) => *val,
                        SymTileDim::Dynamic(_) => panic!("Something went wrong while tiling the Map node with implicit broadcast: {:?}", node),
                    };
                    // Insert RepeatStatic
                    let repeated_rhs = ChannelID::new();
                    let flatten_rhs = ChannelID::new();
                    let rpt = nodes::RepeatStatic::new_with_tile_size(
                        rhs,
                        n,
                        repeated_rhs,
                        Downtiler::crop_shape(&self.scale_shape(&rhs_shape)),
                    );
                    let flatten = nodes::Flatten::new_with_tile_size(
                        repeated_rhs,
                        flatten_rhs,
                        vec![1],
                        Downtiler::crop_shape(&self.scale_shape(&lhs_shape)),
                    );
                    let mut my_map = node.clone();
                    my_map.inputs = vec![lhs, flatten_rhs];
                    my_map.tile_size = Some(Downtiler::crop_shape(&self.scale_shape(&lhs_shape)));
                    nodes.push(Box::new(rpt) as Box<dyn Node>);
                    nodes.push(Box::new(flatten) as Box<dyn Node>);
                    nodes.push(Box::new(my_map) as Box<dyn Node>);
                }
                SymTileDim::Dynamic(_) => {
                    // Insert ExpandRef
                    todo!()
                }
            }
        } else {
            panic!(
                "Unsupported implicit broadcast case for Map node: {:?}",
                node
            );
        }
        return Box::new(nodes);
    }
}

impl<'a> NodeVisitor for Downtiler<'a> {
    fn visit_address_reader(&mut self, node: &nodes::AddressReader) -> Box<dyn std::any::Any> {
        let mut my_reader = node.clone();

        let new_dim = self.scale_shape(&node.get_tile_size().unwrap());
        let logical_physical_scale = new_dim[0].clone() * new_dim[1].clone();

        my_reader.tile_size = Some(Downtiler::crop_shape(&new_dim));
        let tile_dims = &new_dim[0..new_dim.len() - 2];
        my_reader.tensor_shape_tiled.extend(tile_dims.to_vec());
        my_reader.out_shape_tiled.extend(tile_dims.to_vec());
        my_reader.ragged.extend(vec![false; tile_dims.len()]);
        my_reader.stride_tiled = my_reader
            .stride_tiled
            .iter()
            .map(|dim| dim.clone() * logical_physical_scale.clone())
            .collect();
        my_reader.stride_tiled.extend(vec![
            new_dim[new_dim.len() - 1].clone(),
            SymTileDim::Static(1),
        ]);

        if my_reader.transposed_read {
            let len = my_reader.stride_tiled.len();
            if len >= 2 {
                my_reader.stride_tiled.swap(len - 2, len - 1);
            }
            let len = my_reader.out_shape_tiled.len();
            if len >= 2 {
                my_reader.out_shape_tiled.swap(len - 2, len - 1);
            }
            let len = my_reader.tensor_shape_tiled.len();
            if len >= 2 {
                my_reader.tensor_shape_tiled.swap(len - 2, len - 1);
            }
        }

        // Parallelization: interleave tiles across par_factor copies.
        // Copy i reads tiles i, i+par, i+2*par, ... along the outermost physical dimension.
        if self.par_factor > 1 {
            let par_dim = my_reader.out_shape_tiled.len() - 1;
            my_reader.out_shape_tiled[par_dim] =
                my_reader.out_shape_tiled[par_dim].clone() / self.par_factor;
            my_reader.stride_tiled[par_dim] =
                my_reader.stride_tiled[par_dim].clone() * self.par_factor;
            my_reader.par_offset = self.current_par_idx;
            if self.current_par_idx > 0 {
                my_reader.input = ChannelID::new();
            }
        }

        Box::new(vec![Box::new(my_reader) as Box<dyn Node>])
    }

    fn visit_broadcast(&mut self, node: &nodes::Broadcast) -> Box<dyn std::any::Any> {
        let mut ret: Vec<Box<dyn Node>> = vec![];
        let mut my_broadcast = node.clone();
        ret.push(Box::new(my_broadcast));
        Box::new(ret)
    }

    fn visit_bufferize(&mut self,node: &nodes::Bufferize) -> Box<dyn std::any::Any> {
        let new_dim = self.scale_shape(&node.get_tile_size().unwrap());
        let mut ret: Vec<Box<dyn Node>> = vec![];
        let mut my_bufferize = node.clone();
        my_bufferize.tile_size = Some(Downtiler::crop_shape(&new_dim));
        my_bufferize.rank += 2;
        ret.push(Box::new(my_bufferize));
        Box::new(ret)
    }


    fn visit_map(&mut self, node: &nodes::Map) -> Box<dyn std::any::Any> {
        println!("Downtiling Map node: {:?}", node);
        assert!(node.func.operations.len() == 1);
        match &node.func.operations[0].0 {
            Operation::Add(_, _)
            | Operation::Sub(_, _)
            | Operation::Mul(_, _)
            | Operation::Div(_, _)
            | Operation::Max(_, _)
            | Operation::Min(_, _)
            | Operation::Lt(_, _)
            | Operation::Leq(_, _)
            | Operation::Negate(_)
            | Operation::ScaleAdd(_, _, _)
            | Operation::Exp(_)
            | Operation::Square(_)
            | Operation::Pow(_, _)
            | Operation::Sin(_)
            | Operation::Cos(_)
            | Operation::Tanh(_)
            | Operation::Silu(_)
            | Operation::Rsqrt(_)
            | Operation::IsEqual(_, _)
            | Operation::Identity(_)
            | Operation::MaskRow(_)
            | Operation::Modulo(_, _) => {
                /*
                Tiling logic for Elementwise operations:
                - If all the inputs are tiles:
                    - Input tile size: [LR, LC] (LR means logical row, LC means logical column)
                    - Output tile size: [LR // PR, LC // PC, PR, PC] (PR means physical row, PC means physical column)

                - If at least one of the inputs is a scalar:
                    - Input stream shape & tile size:
                        - Scalar: [Dn, ..., D0, 1, 1] (tile size: [1,1])
                        - Tile: [Dn, ..., D0] (tile size: [LR, LC])
                    - After tiling the tiled inputs:
                        - Scalar: [Dn, ..., D0, 1, 1] (tile size: [1,1])
                        - Tile: [Dn, ..., D0, LR // PR, LC // PC] (tile size: [PR, PC])
                    - To match the stream shape, we will either use RepeatStatic + Flatten or ExpandRef
                        - Scalar: [Dn, ..., D0, LR // PR, LC // PC] (tile size: [1,1])
                        - Tile: [Dn, ..., D0, LR // PR, LC // PC] (tile size: [PR, PC])
                 */

                // If both tile sizes are the same, we can just scale it for scalar operations.
                // If one input is a scalar, we have to repeat by x_scaling_factor * y_scaling_factor

                println!("Tiling Map node: {:?}", node);
                // Separate scalar and tiled inputs
                let (scalar_inputs, tiled_inputs): (Vec<_>, Vec<_>) =
                    node.get_inputs().into_iter().partition(|input| {
                        self.get_original_shape_of_input(*input)
                            == Some([SymTileDim::Static(1), SymTileDim::Static(1)])
                    });

                // For tiled inputs, we need to check if all the tiled inputs have the same shape
                let first_tiled = tiled_inputs.first();
                // if let Some(first) = first_tiled {
                //     let first_shape = self.get_original_shape_of_input(*first);
                //     assert!(tiled_inputs.iter().all(|x| self.get_original_shape_of_input(*x) == first_shape), "Shape of all tiled inputs has to be equal for Map with Operator {:?}, but got shapes {:?}", node.func.operations[0], node.inputs.iter().map(|i| self.get_original_shape_of_input(*i)).collect::<Vec<_>>());
                // }
                if let Some(first) = first_tiled {
                    let first_shape = self.get_original_shape_of_input(*first);
                    if !(tiled_inputs
                        .iter()
                        .all(|x| self.get_original_shape_of_input(*x) == first_shape))
                    {
                        return self.handle_implicit_broadcast_map_elementwise(node);
                    }
                }

                // Apply tiling to the map node
                let old_dim = node.get_tile_size().unwrap(); // [LR, LC]
                let new_dim = self.scale_shape(&old_dim); //  [LR // PR, LC // PC, PR, PC]
                                                          // adds two new inner dimensions for the physical tiling
                let mut my_map = node.clone();
                my_map.tile_size = Some(Downtiler::crop_shape(&new_dim));

                // Determine whether new nodes need to be created due to tiling
                let mut new_nodes: Vec<Box<dyn Node>> = vec![];
                for i in 0..node.inputs.len() {
                    // Case 1: input is a mix of scalar and tile streams
                    if scalar_inputs.contains(&node.inputs[i]) && tiled_inputs.len() > 0 {
                        // Case 1.1: At least one input is a dynamic dimension - use ExpandRef
                        if new_dim
                            .iter()
                            .any(|dim| matches!(dim, SymTileDim::Dynamic(_)))
                        {
                            let ref_stream = first_tiled.unwrap();

                            let internal_a = ChannelID::new();

                            new_nodes.push(Box::new(nodes::ExpandRef::new_with_tile_size(
                                node.inputs[i],
                                *ref_stream,
                                2,
                                internal_a,
                                [SymTileDim::Static(1), SymTileDim::Static(1)],
                            )));

                            // Reroute the input to the map node with the output from the
                            // newly added node for formatting
                            my_map.inputs[i] = internal_a;
                        }
                        // Case 1.2: No dynamic dimension - use RepeatStatic + Flatten
                        else {
                            let (repeat_row, repeat_col) = match (&new_dim[0], &new_dim[1]) {
                                (SymTileDim::Static(row_fold), SymTileDim::Static(col_fold)) => {
                                    (*row_fold, *col_fold)
                                }
                                _ => panic!(
                                    "Something went wrong while tiling the Map (fn: {:?}) (id: {})",
                                    &node.func.operations[0].0, my_map.id
                                ),
                            };

                            let internal_a = ChannelID::new();
                            new_nodes.push(Box::new(nodes::Flatten::new_with_tile_size(
                                node.inputs[i],
                                internal_a,
                                vec![1, 2],
                                [SymTileDim::Static(1), SymTileDim::Static(1)],
                            )));

                            // Broadcast Row
                            // [Dn, ..., D0] => [Dn, ..., D0, LR // PR]
                            let internal_b = ChannelID::new();
                            new_nodes.push(Box::new(nodes::RepeatStatic::new_with_tile_size(
                                internal_a,
                                repeat_row,
                                internal_b,
                                [SymTileDim::Static(1), SymTileDim::Static(1)],
                            )));

                            // Broadcast Row
                            // [Dn, ..., D0, LR // PR] => [Dn, ..., D0, LR // PR, LC // PC]
                            let internal_c = ChannelID::new();
                            new_nodes.push(Box::new(nodes::RepeatStatic::new_with_tile_size(
                                internal_b,
                                repeat_col,
                                internal_c,
                                [SymTileDim::Static(1), SymTileDim::Static(1)],
                            )));

                            // Reroute the input to the map node with the output from the
                            // newly added node for formatting
                            my_map.inputs[i] = internal_c;
                        }
                    }
                    // Case 2: all the inputs are tiles or all the inputs are scalars
                }

                new_nodes.push(Box::new(my_map));
                return Box::new(new_nodes);
            }
            Operation::Matmul(_base_op, _base_op1) => {
                panic!("Cannot tile a matmul without transposing things")
            }
            Operation::RowWiseSum(_) => {
                /*
                In logical tiles:
                - Input stream shape: [Dn, ... , D0] (tile: [LR, LC])
                - Output stream shape: [Dn, ... , D0] (tile: [LR, 1])

                In physical tiles:
                - Input stream shape: [Dn, ... , D0, LR // PR, LC // PC] (tile: [PR, PC])
                - Output stream shape: [Dn, ... , D0, LR // PR, 1] (tile: [PR, PC])
                  (We assume the reduced result is broadcasted within the physical tile)
                 */
                let new_dim = self.scale_shape(&node.get_tile_size().unwrap());

                // Insert a Accum(1D) node to reduce physical tiles in the same row
                // input stream: [Dn, ... , D0, LR // PR, LC // PC]
                // output stream: [Dn, ... , D0, LR // PR]
                // tile: [PR, PC]
                let reduce_tiles = ChannelID::new();
                let accum_tiles = nodes::Accum::new_with_tile_size(
                    vec![node.inputs[0]],
                    reduce_tiles,
                    TypelessFunction {
                        operations: vec![(
                            Operation::Add(
                                BaseOp::Variable(0, ValueType::Float),
                                BaseOp::Variable(1, ValueType::Float),
                            ),
                            vec![0],
                        )],
                        n_inputs: 2,
                        n_outputs: 1,
                    },
                    1,
                    Scalar::FP32(0.0),
                    Downtiler::crop_shape(&new_dim),
                );

                // RepeatStatic to broadcast the reduced value across the row
                // input stream: [Dn, ... , D0, LR // PR]
                // output stream: [Dn, ... , D0, LR // PR, row_outer]
                // tile: [PR, PC]
                let row_outer = &new_dim[new_dim.len() - 3];
                let row_repeat = match row_outer {
                    SymTileDim::Static(v) => *v,
                    SymTileDim::Dynamic(_) => panic!(
                        "RowWiseSum downtiling requires static row_outer, got {:?}",
                        row_outer
                    ),
                };
                let repeat_tiles_out = ChannelID::new();
                let repeat_1_tiles = nodes::RepeatStatic::new_with_tile_size(
                    reduce_tiles,
                    row_repeat,
                    repeat_tiles_out,
                    Downtiler::crop_shape(&new_dim),
                );

                // Insert a UnaryMap node to reduce within the physical tile
                // input stream: [Dn, ... , D0, LR // PR, 1]
                // output stream: [Dn, ... , D0, LR // PR, 1]
                // tile: [PR, PC]
                let accum_within_tile = nodes::Map::new_with_tile_size(
                    vec![repeat_tiles_out],
                    node.output,
                    TypelessFunction {
                        operations: vec![(
                            Operation::RowWiseSum(BaseOp::Variable(0, ValueType::Float)),
                            vec![0],
                        )],
                        n_inputs: 1,
                        n_outputs: 1,
                    },
                    Downtiler::crop_shape(&new_dim),
                );

                Box::new(vec![
                    Box::new(accum_tiles) as Box<dyn Node>,
                    Box::new(repeat_1_tiles) as Box<dyn Node>,
                    Box::new(accum_within_tile) as Box<dyn Node>,
                ])
            }
            Operation::MaskRow(_) => {
                /*
                Logical Tile
                - Input: [Dn, ... , D0] (tile: [1,1])
                - Output: [Dn, ... , D0] (tile: [LR, 1])

                Physical Tile
                - Input: [Dn, ... , D0, 1, 1] (tile: [PR,PC])
                - Output: [Dn, ... , D0, LR // PR, 1] (tile: [PR, PC])
                */

                // For simplicity, we will just try to match the stream shape while invoking the MaskRow operation
                // as the resulting stream is not used in any computation directly.
                let new_dim = self.scale_shape(&node.get_tile_size().unwrap());

                let to_flatten = ChannelID::new();
                let mut my_maskrow = node.clone();
                my_maskrow.tile_size = Some(Downtiler::crop_shape(&new_dim));
                my_maskrow.output = to_flatten;

                // flatten
                // - Input: [Dn, ... , D0, 1, 1] (tile: [PR,PC])
                // - Output: [Dn, ... , D0] (tile: [PR,PC])
                let to_next_flatten = ChannelID::new();
                let to_repeat = ChannelID::new();
                let flatten0 = nodes::Flatten::new_with_tile_size(
                    to_flatten,
                    to_next_flatten,
                    vec![1],
                    Downtiler::crop_shape(&new_dim),
                );
                let flatten1 = nodes::Flatten::new_with_tile_size(
                    to_next_flatten,
                    to_repeat,
                    vec![1],
                    Downtiler::crop_shape(&new_dim),
                );
                // RepeatStatic x 2
                // assert that new_dim[0] is static
                // - Input: [Dn, ... , D0] (tile: [PR,PC])
                // - Output: [Dn, ... , D0, LR//PR] (tile: [PR,PC])
                // - Output: [Dn, ... , D0, LR//PR, 1] (tile: [PR,PC])
                let repeat_factor = match &new_dim[0] {
                    SymTileDim::Static(m) => *m,
                    SymTileDim::Dynamic(_) => panic!(
                        "Don't support dynamic tiling for MaskRow for now: {:?}",
                        node
                    ),
                };
                let to_next_repeat = ChannelID::new();
                let repeat0 = nodes::RepeatStatic::new_with_tile_size(
                    to_repeat,
                    repeat_factor,
                    to_next_repeat,
                    Downtiler::crop_shape(&new_dim),
                );
                let repeat1 = nodes::RepeatStatic::new_with_tile_size(
                    to_next_repeat,
                    1,
                    node.output,
                    Downtiler::crop_shape(&new_dim),
                );
                Box::new(vec![
                    Box::new(my_maskrow) as Box<dyn Node>,
                    Box::new(flatten0) as Box<dyn Node>,
                    Box::new(flatten1) as Box<dyn Node>,
                    Box::new(repeat0) as Box<dyn Node>,
                    Box::new(repeat1) as Box<dyn Node>,
                ])
            }
            Operation::MatmulT(_base_op, _base_op1) => {
                /*
                Tiling logic for matmul operations:
                - Input stream tile size (L means logical and I use M,K,N to identify the dimensions):
                    - Input: [LM, LK]
                    - Weight: [LN, LK]

                - Stream shape and tile size after tiling (P means physical)
                  (Note that this is a shape of the substream that corresponds to one tile not the entire stream)
                    - Input:  [LM // PM, LK // PK] (tile size: [PM, PK])
                    - Weight: [LN // PN, LK // PK] (tile size: [PN, PK])

                - Final stream shape and tile size we need:
                    - Input:  [LM // PM, LN // PN, LK // PK] (tile size: [PM, PK])
                    - Weight: [LM // PM, LN // PN, LK // PK] (tile size: [PN, PK])

                - To match the input stream shape:
                    - Input:          [LM // PM, LK // PK] (tile size: [PM, PK])
                    - Bufferize (1D): [LM // PM]           (buffer shape: [LK // PK], tile size: [PM, PK])
                    - RepeatStatic or (Reshape + ExpandRef):
                                      [LM // PM, LN // PN] (buffer shape: [LK // PK], tile size: [PM, PK])
                    - Streamify:      [LM // PM, LN // PN, LK // PK] (tile size: [PM, PK])

                - To match the weight stream shape:
                    - Weight:         [LN // PN, LK // PK] (tile size: [PN, PK])
                    - Bufferize (2D): []                   (buffer shape: [LM // PM, LN // PN], tile size: [PN, PK])
                    - RepeatStatic or (Reshape + ExpandRef):
                                      [1] (if we do reshape)
                                      [LM // PM]           (buffer shape: [LM // PM, LN // PN], tile size: [PN, PK])
                                                           (for the Ref stream for ExpandRef, we will use the output of Bufferize for the input (a))
                    - Streamify:      [LM // PM, LN // PN, LK // PK] (tile size: [PN, PK])
                 */

                // With par_factor > 1, MatmulT becomes a par*par systolic array.
                // All par_factor copies of inputs and outputs are handled in a single invocation (par_idx=0).
                if self.par_factor > 1 {
                    if self.current_par_idx > 0 {
                        return Box::new(Vec::<Box<dyn Node>>::new());
                    }

                    // Collect all parallel input channels from channel_map
                    let a_all: Vec<ChannelID> = self
                        .channel_map
                        .get(&node.inputs[0])
                        .cloned()
                        .unwrap_or_else(|| vec![node.inputs[0]]);
                    let b_all: Vec<ChannelID> = self
                        .channel_map
                        .get(&node.inputs[1])
                        .cloned()
                        .unwrap_or_else(|| vec![node.inputs[1]]);

                    // Pre-register par_factor output channels so downstream nodes can find them
                    let out_all: Vec<ChannelID> = (0..self.par_factor)
                        .map(|_| ChannelID::new())
                        .collect();
                    self.channel_map.insert(node.output, out_all.clone());

                    let new_dim = self.scale_shape(&node.get_tile_size().unwrap());
                    let a_shape = self.get_scaled_shape_of_input(node.inputs[0]).unwrap();
                    let b_shape = self.get_scaled_shape_of_input(node.inputs[1]).unwrap();

                    let a_tile = self.get_original_shape_of_input(node.inputs[0]).unwrap();
                    let b_tile = self.get_original_shape_of_input(node.inputs[1]).unwrap();
                    let b_transposed = b_tile[1] != a_tile[1];

                    let repeat_n = if b_transposed {
                        &b_shape[b_shape.len() - 3]
                    } else {
                        &b_shape[b_shape.len() - 4]
                    };
                    println!("We're building repeat_m from a_shape, which is {:?}", a_shape);
                    let repeat_m = &a_shape[a_shape.len() - 4];

                    let mut all_nodes: Vec<Box<dyn Node>> = vec![];

                    // Per-lane formatting nodes for A streams (feeds columns at bottom row)
                    let mut a_formatted: Vec<ChannelID> = vec![];
                    for lane in 0..self.par_factor {
                        let a_buf_tok_out = ChannelID::new();
                        let a_buf_tok_rcv = ChannelID::new();
                        let a_rpt_out = ChannelID::new();
                        let mut a_buf = nodes::Bufferize::new_inlined_streamify_with_tile_size(
                            vec![a_all[lane]],
                            vec![a_buf_tok_out],
                            vec![a_buf_tok_rcv],
                            vec![a_rpt_out],
                            1,
                            vec![],
                            false,
                            None,
                            next_id(),
                            Downtiler::crop_shape(&a_shape),
                        );
                        a_buf.evict_priority = Some(a_buf.rank as u8 + 2);
                        all_nodes.push(Box::new(a_buf) as Box<dyn Node>);

                        match repeat_n {
                            SymTileDim::Static(n) => {
                                println!("Building a_rpt with rpt count: {:?}", n);
                                let a_rpt = nodes::RepeatStatic::new_with_tile_size(
                                    a_buf_tok_out,
                                    *n,
                                    a_buf_tok_rcv,
                                    Downtiler::crop_shape(&a_shape),
                                );
                                all_nodes.push(Box::new(a_rpt) as Box<dyn Node>);
                            }
                            SymTileDim::Dynamic(_) => {
                                panic!("Dynamic weight dims not supported in parallel MatmulT");
                            }
                        }
                        a_formatted.push(a_rpt_out);
                    }

                    // Per-lane formatting nodes for B streams (feeds columns at top row)
                    let mut b_formatted: Vec<ChannelID> = vec![];
                    for lane in 0..self.par_factor {
                        let b_tkn_out = ChannelID::new();
                        let b_tkn_in = ChannelID::new();
                        let b_rpt_out = ChannelID::new();
                        let mut b_buf = nodes::Bufferize::new_inlined_streamify_with_tile_size(
                            vec![b_all[lane]],
                            vec![b_tkn_out],
                            vec![b_tkn_in],
                            vec![b_rpt_out],
                            2,
                            vec![],
                            false,
                            None,
                            next_id(),
                            Downtiler::crop_shape(&b_shape),
                        );
                        b_buf.evict_priority = Some(b_buf.rank as u8 + 2);
                        all_nodes.push(Box::new(b_buf) as Box<dyn Node>);

                        match repeat_m {
                            SymTileDim::Static(m) => {
                                println!("Building b_rpt with rpt count: {:?}", m);
                                let b_buf_rpt = nodes::RepeatStatic::new_with_tile_size(
                                    b_tkn_out,
                                    *m,
                                    b_tkn_in,
                                    Downtiler::crop_shape(&b_shape),
                                );
                                all_nodes.push(Box::new(b_buf_rpt) as Box<dyn Node>);
                            }
                            SymTileDim::Dynamic(_) => {
                                panic!("Dynamic M dim not supported in parallel MatmulT");
                            }
                        }
                        b_formatted.push(b_rpt_out);
                    }

                    // Spatial systolic grid: par_factor x par_factor MatmulT PEs
                    // BSV-style: A flows bottom-to-top, B/W flows top-to-bottom,
                    // partial sums flow left-to-right; rightmost column outputs to AccumBigTile
                    let p = self.par_factor;
                    let systolic_outs: Vec<ChannelID> =
                        (0..p).map(|_| ChannelID::new()).collect();

                    let mut a_out_ch: Vec<Vec<Option<ChannelID>>> = vec![vec![None; p]; p];
                    let mut b_out_ch: Vec<Vec<Option<ChannelID>>> = vec![vec![None; p]; p];
                    let mut psum_out_ch: Vec<Vec<ChannelID>> = vec![vec![ChannelID::new(); p]; p];

                    for m in 0..p {
                        for n in 0..p {
                            if m > 0 {
                                a_out_ch[m][n] = Some(ChannelID::new());
                            }
                            if m < p - 1 {
                                b_out_ch[m][n] = Some(ChannelID::new());
                            }
                            if n < p - 1 {
                                psum_out_ch[m][n] = ChannelID::new();
                            } else {
                                psum_out_ch[m][n] = systolic_outs[m];
                            }
                        }
                    }

                    for m in 0..p {
                        for n in 0..p {
                            let a_in = if m == p - 1 { a_formatted[n] } else { a_out_ch[m + 1][n].unwrap() };
                            let a_out = a_out_ch[m][n];
                            let w_in = if m == 0 { b_formatted[n] } else { b_out_ch[m - 1][n].unwrap() };
                            let w_out = b_out_ch[m][n];
                            let psum_in = if n == 0 { None } else { Some(psum_out_ch[m][n - 1]) };
                            let psum_out = psum_out_ch[m][n];

                            let pe = nodes::MatmulT::new_with_tile_size(
                                a_in,
                                a_out,
                                psum_in,
                                psum_out,
                                w_in,
                                w_out,
                                m,
                                p,
                                m == p - 1 && n == p - 1,
                                Downtiler::crop_shape(&new_dim),
                            );
                            all_nodes.push(Box::new(pe) as Box<dyn Node>);
                        }
                    }

                    // Per-row AccumBigTile on the rightmost column's output
                    let add_fold = TypelessFunction {
                        operations: vec![(
                            Operation::Add(
                                BaseOp::Variable(0, ValueType::Float),
                                BaseOp::Variable(1, ValueType::Float),
                            ),
                            vec![0],
                        )],
                        n_inputs: 2,
                        n_outputs: 1,
                    };
                    for m in 0..p {
                        let feedback_loop = ChannelID::new();
                        let intermediate = ChannelID::new();

                        let accumulator = nodes::AccumBigTile::new_with_tile_size(
                            systolic_outs[m],
                            feedback_loop,
                            intermediate,
                            out_all[m],
                            add_fold.clone(),
                            1 + 2,
                            Downtiler::crop_shape(&new_dim),
                        );

                        let bufferize_loop = ChannelID::new();
                        let mut partial_sum = nodes::Bufferize::new_inlined_streamify_with_tile_size(
                            vec![intermediate],
                            vec![bufferize_loop],
                            vec![bufferize_loop],
                            vec![feedback_loop],
                            2,
                            vec![],
                            false,
                            None,
                            next_id(),
                            [
                                new_dim[new_dim.len() - 2].clone()
                                    * new_dim[new_dim.len() - 1].clone(),
                                SymTileDim::Static(self.hardware_tile_size),
                            ],
                        );
                        partial_sum.evict_priority = Some(partial_sum.rank as u8 + 2);

                        all_nodes.push(Box::new(accumulator) as Box<dyn Node>);
                        all_nodes.push(Box::new(partial_sum) as Box<dyn Node>);
                    }

                    return Box::new(all_nodes);
                }

                // ---- Tile the input & output streams ----
                let new_dim = self.scale_shape(&node.get_tile_size().unwrap());

                println!("node.inputs[0]: {:?}", node.inputs[0]);
                println!("node.inputs[1]: {:?}", node.inputs[1]);
                let a_shape = self.get_scaled_shape_of_input(node.inputs[0]).unwrap();
                let b_shape = self.get_scaled_shape_of_input(node.inputs[1]).unwrap();
                println!("A shape: {a_shape:?}, B shape: {b_shape:?}");

                // Detect if B's tile is transposed: A tile = [M, K], so K = a_tile[1].
                // Non-transposed B tile = [N, K] → b_tile[1] == K.
                // Transposed B tile = [K, N] → b_tile[1] != K, fold dims are swapped.
                let a_tile = self.get_original_shape_of_input(node.inputs[0]).unwrap();
                let b_tile = self.get_original_shape_of_input(node.inputs[1]).unwrap();
                let b_transposed = b_tile[1] != a_tile[1];

                // ---- Format the input stream ----
                let mut a_formatting_nodes: Vec<Box<dyn Node>> = vec![];

                let a_in = node.inputs[0];
                let a_buf_tok_out = ChannelID::new();
                let a_buf_tok_rcv = ChannelID::new();
                let a_rpt_out = ChannelID::new();
                let mut a_buf = nodes::Bufferize::new_inlined_streamify_with_tile_size(
                    vec![a_in],
                    vec![a_buf_tok_out],
                    vec![a_buf_tok_rcv],
                    vec![a_rpt_out],
                    1,
                    vec![],
                    false,
                    None, // Some(a_shape[a_shape.len() - 3]),
                    next_id(),
                    Downtiler::crop_shape(&a_shape),
                );
                a_buf.evict_priority = Some(a_buf.rank as u8 + 2);
                a_formatting_nodes.push(Box::new(a_buf) as Box<dyn Node>);

                // repeat_n = N/hw: how many times A is replayed (once per N column).
                // For non-transposed B, N/hw is b_shape[-4] (col_outer).
                // For transposed B (tile=[K,N]), N/hw is b_shape[-3] (row_outer).
                let repeat_n = if b_transposed {
                    &b_shape[b_shape.len() - 3]
                } else {
                    &b_shape[b_shape.len() - 4]
                };
                let repeat_m = &a_shape[a_shape.len() - 4];

                let (a_buf_tok_out1, a_buf_tok_out2) = match repeat_m {
                    SymTileDim::Static(_m) => (a_buf_tok_out, None),
                    SymTileDim::Dynamic(_) => {
                        // add broadcasting node
                        let broadcast_a_buf_tok_out1 = ChannelID::new();
                        let broadcast_a_buf_tok_out2 = ChannelID::new();
                        let a_broadcast = nodes::Broadcast::new_with_tile_size(
                            a_buf_tok_out,
                            vec![broadcast_a_buf_tok_out1, broadcast_a_buf_tok_out2],
                            Downtiler::crop_shape(&a_shape),
                        );
                        a_formatting_nodes.push(Box::new(a_broadcast) as Box<dyn Node>);
                        (broadcast_a_buf_tok_out1, Some(broadcast_a_buf_tok_out2))
                    }
                };

                // Pre-create B channels so A's RepeatRef can reference them
                // when repeat_n is dynamic.
                let b_in = node.inputs[1];
                let b_tkn_out = ChannelID::new();
                let b_tkn_in = ChannelID::new();
                let b_rpt: ChannelID = ChannelID::new();

                let b_tkn_for_repeat = match repeat_n {
                    SymTileDim::Static(n) => {
                        println!("Building a_rpt with rpt count (2): {:?}", n);
                        let a_rpt = nodes::RepeatStatic::new_with_tile_size(
                            a_buf_tok_out1,
                            *n,
                            a_buf_tok_rcv,
                            Downtiler::crop_shape(&a_shape),
                        );
                        a_formatting_nodes.push(Box::new(a_rpt) as Box<dyn Node>);
                        b_tkn_out
                    }
                    SymTileDim::Dynamic(_) => {
                        let b_bc_for_rpt = ChannelID::new();
                        let b_bc_for_a_ref = ChannelID::new();
                        let b_broadcast = nodes::Broadcast::new_with_tile_size(
                            b_tkn_out,
                            vec![b_bc_for_rpt, b_bc_for_a_ref],
                            Downtiler::crop_shape(&b_shape),
                        );
                        a_formatting_nodes.push(Box::new(b_broadcast) as Box<dyn Node>);

                        let a_repeat_ref = nodes::RepeatRef::new_with_tile_size(
                            a_buf_tok_out1,
                            b_bc_for_a_ref,
                            a_buf_tok_rcv,
                            0,
                            Downtiler::crop_shape(&a_shape),
                        );
                        a_formatting_nodes.push(Box::new(a_repeat_ref) as Box<dyn Node>);

                        b_bc_for_rpt
                    }
                };

                // ---- Format the weight stream ----
                let mut b_formatting_nodes: Vec<Box<dyn Node>> = vec![];

                let mut b_buf = nodes::Bufferize::new_inlined_streamify_with_tile_size(
                    vec![b_in],
                    vec![b_tkn_out],
                    vec![b_tkn_in],
                    vec![b_rpt],
                    2,
                    vec![],
                    false,
                    None, //Some(b_shape[b_shape.len() - 4] * b_shape[b_shape.len() - 3]),
                    next_id(),
                    Downtiler::crop_shape(&b_shape),
                );
                b_buf.evict_priority = Some(b_buf.rank as u8 + 2);
                b_formatting_nodes.push(Box::new(b_buf) as Box<dyn Node>);

                match repeat_m {
                    SymTileDim::Static(m) => {
                        println!("Building b_rpt with rpt count (2): {:?}", m);
                        let b_buf_rpt = nodes::RepeatStatic::new_with_tile_size(
                            b_tkn_for_repeat,
                            *m,
                            b_tkn_in,
                            Downtiler::crop_shape(&b_shape),
                        );
                        b_formatting_nodes.push(Box::new(b_buf_rpt) as Box<dyn Node>);
                    }
                    SymTileDim::Dynamic(_) => {
                        let b_repeat_ref = nodes::RepeatRef::new_with_tile_size(
                            b_tkn_for_repeat,
                            a_buf_tok_out2.unwrap(),
                            b_tkn_in,
                            1,
                            Downtiler::crop_shape(&b_shape),
                        );
                        b_formatting_nodes.push(Box::new(b_repeat_ref) as Box<dyn Node>);
                    }
                }

                // ---- Tile the nodes that do the computation ----
                let matmul_to_acc = ChannelID::new();
                let mut matmul = node.clone();
                matmul.tile_size = Some(Downtiler::crop_shape(&new_dim));
                matmul.inputs = vec![a_rpt_out, b_rpt];
                let out = matmul.output;
                matmul.output = matmul_to_acc;

                let acc = nodes::Accum::new_with_tile_size(
                    vec![matmul_to_acc],
                    out,
                    TypelessFunction {
                        operations: vec![(
                            Operation::Add(
                                BaseOp::Variable(0, ValueType::Float),
                                BaseOp::Variable(1, ValueType::Float),
                            ),
                            vec![0],
                        )],
                        n_inputs: 2,
                        n_outputs: 1,
                    },
                    1,
                    Scalar::FP32(0.0),
                    Downtiler::crop_shape(&new_dim),
                );

                Box::new(
                    vec![
                        a_formatting_nodes,
                        b_formatting_nodes,
                        vec![
                            Box::new(matmul) as Box<dyn Node>,
                            Box::new(acc) as Box<dyn Node>,
                        ],
                    ]
                    .into_iter()
                    .flatten()
                    .collect::<Vec<Box<dyn Node>>>(),
                )
            }
            Operation::RepeatStatic(..) => todo!(),
            Operation::ExpandStatic(..) => todo!(),
            Operation::Permute { .. } => todo!(),
            Operation::RetileRow(_base_op) => panic!("RetileRow is not supported"),
            Operation::RetileCol(_base_op) => panic!("RetileCol is not supported"),
            // e => panic!("{:?} is not supported", e),
        }
    }

    fn visit_expand_ref(&mut self, _node: &nodes::ExpandRef) -> Box<dyn std::any::Any> {
        todo!()
    }

    fn visit_accum_retile(&mut self, node: &nodes::AccumRetile) -> Box<dyn std::any::Any> {
        let tile_size = node.get_tile_size().unwrap();
        let new_dim = self.scale_shape(&tile_size);

        assert_eq!(new_dim.len(), tile_size.len() + 2);

        let feedback_loop = ChannelID::new();
        let intermediate = ChannelID::new();

        let accumulator = nodes::BigAccumRetile::new_with_tile_size(
            node.input,
            feedback_loop,
            intermediate,
            node.output,
            node.rank + 2,
            self.hardware_tile_size,
            node.axis,
            Downtiler::crop_shape(&new_dim),
        );

        let bufferize_loop = ChannelID::new();
        let mut partial_sum = nodes::Bufferize::new_inlined_streamify_with_tile_size(
            vec![intermediate],
            vec![bufferize_loop],
            vec![bufferize_loop],
            vec![feedback_loop],
            2,
            vec![],
            false,
            None,
            next_id(),
            [
                new_dim[new_dim.len() - 2].clone() * new_dim[new_dim.len() - 1].clone(),
                SymTileDim::Static(self.hardware_tile_size),
            ],
        );
        partial_sum.evict_priority = Some(partial_sum.rank as u8 + 2);

        Box::new(vec![
            Box::new(accumulator) as Box<dyn Node>,
            Box::new(partial_sum) as Box<dyn Node>,
        ])
    }

    fn visit_accum(&mut self, node: &nodes::Accum) -> Box<dyn std::any::Any> {
        // This node actually requires state now, since we're accumulating over a matrix
        // and not just a hardware tile.

        // This becomes a memory unit -> repeat_static scheme.
        let new_dim = self.scale_shape(&node.get_tile_size().unwrap());
        // println!("Accum: New dim: {:?}", new_dim);

        assert_eq!(new_dim.len(), node.get_tile_size().unwrap().len() + 2);

        let feedback_loop = ChannelID::new();
        let intermediate = ChannelID::new();

        let reshape_first_then_flatten = false; /*match &node.fold.operations[0].0 {
            Operation::RetileRow(_base_op) | Operation::RetileCol(_base_op) => true,
            _ => false,
        };*/

        let reshape_input_shape_orig = self.get_original_shape_of_input(node.inputs[0]).unwrap();
        let reshape_scaled = self.scale_shape(&reshape_input_shape_orig);

        let reshape_inter = ChannelID::new();
        let rank_1_dim = reshape_scaled[1].clone();
        let rank_2_dim = reshape_scaled[0].clone();
        let reshape = nodes::TiledReshape::new_with_tile_size(
            node.inputs[0],
            None,
            reshape_inter,
            self.hardware_tile_size,
            Some(Scalar::I32(0)),
            rank_1_dim,
            rank_2_dim,
            Downtiler::crop_shape(&reshape_scaled),
        );
        let flatten_inter = ChannelID::new();
        let flatten = nodes::Flatten::new_with_tile_size(
            flatten_inter,
            node.output,
            vec![2],
            Downtiler::crop_shape(&new_dim),
        );

        let accumulator = nodes::AccumBigTile::new_with_tile_size(
            if !reshape_first_then_flatten {
                node.inputs[0]
            } else {
                reshape_inter
            },
            feedback_loop,
            intermediate,
            if !reshape_first_then_flatten {
                node.output
            } else {
                flatten_inter
            },
            node.fold.clone(),
            node.rank + 2,
            Downtiler::crop_shape(&new_dim),
        );

        let bufferize_loop = ChannelID::new();
        let mut partial_sum = nodes::Bufferize::new_inlined_streamify_with_tile_size(
            vec![intermediate],
            vec![bufferize_loop],
            vec![bufferize_loop],
            vec![feedback_loop],
            2,
            vec![],
            false,
            None, //Some(new_dim[new_dim.len() - 3] * new_dim[new_dim.len() - 4]),
            next_id(),
            [
                new_dim[new_dim.len() - 2].clone() * new_dim[new_dim.len() - 1].clone(),
                SymTileDim::Static(self.hardware_tile_size),
            ],
        );
        partial_sum.evict_priority = Some(partial_sum.rank as u8 + 2);

        if reshape_first_then_flatten {
            Box::new(vec![
                Box::new(partial_sum) as Box<dyn Node>,
                Box::new(accumulator) as Box<dyn Node>,
                Box::new(reshape) as Box<dyn Node>,
                Box::new(flatten) as Box<dyn Node>,
            ])
        } else {
            Box::new(vec![
                Box::new(accumulator) as Box<dyn Node>,
                Box::new(partial_sum) as Box<dyn Node>,
            ])
        }
    }

    fn visit_promote(&mut self, node: &nodes::Promote) -> Box<dyn std::any::Any> {
        let num_old_dims = node.get_tile_size().unwrap().len();
        let new_dim = self.scale_shape(&node.get_tile_size().unwrap());
        let num_new_dims = new_dim.len();
        let num_added_dims = num_new_dims - num_old_dims;
        let mut my_promote = node.clone();
        my_promote.rank = node.rank + num_added_dims;
        my_promote.tile_size = Some(Downtiler::crop_shape(&new_dim));

        Box::new(vec![Box::new(my_promote) as Box<dyn Node>])
    }

    // TODO: We also transform the promote into the bluespec form here. This should ideally be its own pass for clarity.
    // Promote in bluespec takes two inputs, and outputs one.
    // One input is delayed by one cycle, so we can check the "future".
    fn visit_promote_outer(&mut self, node: &nodes::PromoteOuter) -> Box<dyn std::any::Any> {
        assert!(node.inputs.len() == 1, "PromoteOuter should have exactly one input at this point");

        let new_dim = self.scale_shape(&node.get_tile_size().unwrap());
        let mut my_promote = node.clone();
        my_promote.tile_size = Some(Downtiler::crop_shape(&new_dim));

        let i1 = ChannelID::new();
        let i2 = ChannelID::new();

        let rotate = nodes::Rotate::new_with_tile_size(
            node.inputs[0],
            vec![i1, i2],
            None,
            Downtiler::crop_shape(&new_dim),
        );

        let promote = nodes::PromoteOuter::new_with_tile_size(
            vec![i1, i2],
            node.output,
            Downtiler::crop_shape(&new_dim),
        );
        Box::new(vec![Box::new(rotate) as Box<dyn Node>, Box::new(promote) as Box<dyn Node>])
    }

    fn visit_inline_outer_end(&mut self, node: &nodes::InlineOuterEnd) -> Box<dyn std::any::Any> {
        assert!(
            node.inputs.len() == 1,
            "InlineOuterEnd should have exactly one input at this point"
        );

        let new_dim = self.scale_shape(&node.get_tile_size().unwrap());

        let i1 = ChannelID::new();
        let i2 = ChannelID::new();

        let rotate = nodes::Rotate::new_with_tile_size(
            node.inputs[0],
            vec![i1, i2],
            None,
            Downtiler::crop_shape(&new_dim),
        );

        let inline = nodes::InlineOuterEnd::new_with_tile_size(
            vec![i1, i2],
            node.output,
            Downtiler::crop_shape(&new_dim),
        );
        Box::new(vec![Box::new(rotate) as Box<dyn Node>, Box::new(inline) as Box<dyn Node>])
    }

    fn visit_address_writer(&mut self, node: &nodes::AddressWriter) -> Box<dyn std::any::Any> {
        let new_dim = self.scale_shape(&node.get_tile_size().unwrap());
        let mut my_writer = node.clone();

        // ===== option 1 =====
        // do noting

        // ===== option 2 =====
        my_writer.tile_size = Some(Downtiler::crop_shape(&new_dim));
        my_writer
            .tensor_shape_tiled
            .extend(new_dim[0..new_dim.len() - 2].to_vec());

        // Parallelization: interleave writes across par_factor copies.
        if self.par_factor > 1 {
            let par_dim = my_writer.tensor_shape_tiled.len() - 1;
            my_writer.tensor_shape_tiled[par_dim] =
                my_writer.tensor_shape_tiled[par_dim].clone() / self.par_factor;
            my_writer.par_offset = self.current_par_idx;
        }

        Box::new(vec![Box::new(my_writer) as Box<dyn Node>])
    }

    fn visit_random_address_writer(
        &mut self,
        node: &nodes::RandomAddressWriter,
    ) -> Box<dyn std::any::Any> {
        let new_dim = self.scale_shape(&node.get_tile_size().unwrap());
        let scale_row = match &new_dim[0] {
            SymTileDim::Static(val) => val.clone(),
            SymTileDim::Dynamic(_) => {
                panic!("Dynamic scaling not supported for RandomAddressReader")
            }
        };
        let scale_col = match &new_dim[1] {
            SymTileDim::Static(val) => val.clone(),
            SymTileDim::Dynamic(_) => {
                panic!("Dynamic scaling not supported for RandomAddressReader")
            }
        };

        let mut my_writer = node.clone();
        my_writer.tile_size = Some(Downtiler::crop_shape(&new_dim));
        my_writer
            .tensor_shape_tiled
            .extend(new_dim[0..new_dim.len() - 2].to_vec());
        my_writer.scale_col = Some(scale_col);
        my_writer.scale_row = Some(scale_row);

        Box::new(vec![Box::new(my_writer) as Box<dyn Node>])
    }

    fn visit_flatten(&mut self, node: &nodes::Flatten) -> Box<dyn std::any::Any> {
        let tile_size = node.get_tile_size().unwrap();
        let new_dim = self.scale_shape(&tile_size);
        let mut my_flatten = node.clone();
        let added_dims = new_dim.len() - tile_size.len();
        my_flatten.tile_size = Some(Downtiler::crop_shape(&new_dim));
        my_flatten.ranks = my_flatten.ranks.iter().map(|d| d + added_dims).collect();

        Box::new(vec![Box::new(my_flatten) as Box<dyn Node>])
    }

    fn visit_flatmap_counter(&mut self, node: &nodes::FlatmapCounter) -> Box<dyn std::any::Any> {
        // Before downtile: 3 => 0 1 2 S1
        // After downtile: 3 => 0 1 2 S3

        // tile: [1,1] => [PR,PC]
        // stream: [Dn,...D0] => [Dn,...D0, 1, 1] (should output S3 instead of S1 and increment any other stop tokens by 2)
        let new_dim = self.scale_shape(&node.get_tile_size().unwrap());
        let mut my_flatmap_counter = node.clone();
        my_flatmap_counter.tile_size = Some(Downtiler::crop_shape(&new_dim));

        Box::new(vec![Box::new(my_flatmap_counter) as Box<dyn Node>])
    }

    fn visit_reshape(&mut self, node: &nodes::Reshape) -> Box<dyn std::any::Any> {
        assert!(node.split_dims.len() == 1);
        assert!(node.chunk_sizes.len() == 1);
        assert!(
            node.split_dims[0] == 0,
            "We don't support higher-rank reshapes yet."
        );

        let new_dim = self.scale_shape(&node.get_tile_size().unwrap());
        // println!("Reshape: new dim: {:?}", new_dim);

        let rank_2_elements = new_dim[0].clone();
        let rank_1_elements = new_dim[1].clone();

        let tiled_reshape = nodes::TiledReshape::new_with_tile_size(
            node.input,
            node.pad_stream,
            node.output,
            node.chunk_sizes[0],
            node.elem,
            rank_1_elements,
            rank_2_elements,
            Downtiler::crop_shape(&new_dim),
        );
        Box::new(vec![Box::new(tiled_reshape) as Box<dyn Node>])
    }

    fn visit_partition(&mut self, node: &nodes::Partition) -> Box<dyn std::any::Any> {
        // 1. Find the number of new tiles per old tile.
        // 2. RepeatStatic the select stream for (new_tiles_per_old_tile) times.
        // 3. Partition stays similar apart from that

        // Input (data) stream shape & tile size: [Dn, ..., D0] (tile size: [LR, LC])
        // Input (sel) stream shape & tile size: [Dn, ..., D0] (tile size: [1, E])

        // After tiling data stream: [Dn, ..., D0, LR // PR, LC // PC] (tile size: [PR, PC])

        let old_tile_size = node.get_tile_size().unwrap(); // [LR, LC]
        let scaled = self.scale_shape(&old_tile_size); // [LR // PR, LC // PC, PR, PC]
        let new_tile_size = Downtiler::crop_shape(&scaled); // [PR, PC]
        let scale_y = &scaled[0]; // LR // PR
        let scale_x = &scaled[1]; // LC // PC
        let num_added_dims = scaled.len() - old_tile_size.len();

        // Input (sel) stream shape & tile size: [Dn, ..., D0] (tile size: [1, E])
        // After applying the first repeat: [Dn, ..., D0, LR // PR] (tile size: [1, E])
        // After applying the second repeat: [Dn, ..., D0, LR // PR, LC // PC] (tile size: [1, E])

        let mut my_partition = node.clone();
        my_partition.tile_size = Some(new_tile_size.clone());
        my_partition.sel = node.sel;
        my_partition.rank = my_partition.rank + num_added_dims;

        let mut extra: Vec<Box<dyn Node>> = Vec::new();
        for i in 0..node.outputs.len() {
            let i1 = ChannelID::new();
            let i2 = ChannelID::new();
            let partition_to_rotate = ChannelID::new();
            let rotate = nodes::Rotate::new_with_tile_size(
                partition_to_rotate,
                vec![i1, i2],
                None,
                new_tile_size.clone(),
            );

            let inline_end = nodes::InlineOuterEnd::new_with_tile_size(
                vec![i1, i2],
                node.outputs[i],
                new_tile_size.clone(),
            );
            extra.push(Box::new(rotate) as Box<dyn Node>);
            extra.push(Box::new(inline_end) as Box<dyn Node>);
            my_partition.outputs[i] = partition_to_rotate;
        }

        let mut out_nodes = vec![Box::new(my_partition) as Box<dyn Node>];
        out_nodes.extend(extra);
        Box::new(out_nodes)
    }

    fn visit_select_gen(&mut self, node: &nodes::SelectGen) -> Box<dyn std::any::Any> {
        let mut my_select_gen = node.clone();

        // tile_size: [1,N] => [16,16]
        // we don't further downtile as we know it can be packed into one hardware tile
        my_select_gen.tile_size = Some([
            SymTileDim::Static(self.hardware_tile_size),
            SymTileDim::Static(self.hardware_tile_size),
        ]);

        // tensor_shape_tiled: [B] => [B, 1, 1]
        // we assume the multihot vector can be packed into one hardware tile
        let mut org_tensor_shape = node.tensor_shape_tiled.clone().unwrap();
        org_tensor_shape.extend([SymTileDim::Static(1), SymTileDim::Static(1)].to_vec());

        my_select_gen.tensor_shape_tiled = Some(org_tensor_shape);

        return Box::new(vec![Box::new(my_select_gen) as Box<dyn Node>]);
    }

    fn visit_meta_data_gen(&mut self, node: &nodes::MetaDataGen) -> Box<dyn std::any::Any> {
        let mut my_meta_data_gen = node.clone();

        let downtiled_shape = self.scale_shape(&node.get_tile_size().unwrap());

        // tile_size: [1,1] => [PR,PC]
        // If we want to preserve the information it's reading in scalars, we can leave this as 1x1
        my_meta_data_gen.tile_size = Some(Downtiler::crop_shape(&downtiled_shape));

        // tensor_shape_tiled: [B] => [B, 1, 1]
        let mut org_tensor_shape = node.tensor_shape_tiled.clone().unwrap();
        org_tensor_shape.extend(downtiled_shape[0..2].to_vec());
        my_meta_data_gen.tensor_shape_tiled = Some(org_tensor_shape);

        return Box::new(vec![Box::new(my_meta_data_gen) as Box<dyn Node>]);
    }

    fn visit_repeat_ref(&mut self, node: &nodes::RepeatRef) -> Box<dyn std::any::Any> {
        let new_dim = self.scale_shape(&node.get_tile_size().unwrap());
        let cropped = Downtiler::crop_shape(&new_dim);

        let data_is_ref = self.token_channels.contains(&node.input);
        let count_is_ref = self.token_channels.contains(&node.count);

        match (count_is_ref, data_is_ref) {
            // count=data, input=reference: just bump rank by 2, no wrapper.
            (false, true) => {
                let rpt = nodes::RepeatRef::new_with_tile_size(
                    node.input, node.count, node.output,
                    node.rank + 2, cropped,
                );
                Box::new(vec![Box::new(rpt) as Box<dyn Node>])
            }

            // Both reference: keep unchanged.
            (true, true) => {
                let rpt = nodes::RepeatRef::new_with_tile_size(
                    node.input, node.count, node.output,
                    node.rank, cropped,
                );
                Box::new(vec![Box::new(rpt) as Box<dyn Node>])
            }

            // count=reference, input=data: Buf(rank=2) wrapper, rank unchanged
            // because the ref trigger is already in the reference rank-space.
            (true, false) => {
                let buf_to_rpt = ChannelID::new();
                let rpt_to_buf = ChannelID::new();
                let cropped2 = cropped.clone();
                let mut buf = nodes::Bufferize::new_inlined_streamify_with_tile_size(
                    vec![node.input], vec![buf_to_rpt], vec![rpt_to_buf],
                    vec![node.output], 2, vec![], false, None,
                    next_id(), cropped,
                );
                buf.evict_priority = Some(buf.rank as u8 + 2);
                let rpt = nodes::RepeatRef::new_with_tile_size(
                    buf_to_rpt, node.count, rpt_to_buf,
                    node.rank, cropped2,
                );
                Box::new(vec![
                    Box::new(buf) as Box<dyn Node>,
                    Box::new(rpt) as Box<dyn Node>,
                ])
            }

            // Both data: Buf(rank=2) wrapper + bump rank by 2.
            (false, false) => {
                let buf_to_rpt = ChannelID::new();
                let rpt_to_buf = ChannelID::new();
                let cropped2 = cropped.clone();
                let mut buf = nodes::Bufferize::new_inlined_streamify_with_tile_size(
                    vec![node.input], vec![buf_to_rpt], vec![rpt_to_buf],
                    vec![node.output], 2, vec![], false, None,
                    next_id(), cropped,
                );
                buf.evict_priority = Some(buf.rank as u8 + 2);
                let rpt = nodes::RepeatRef::new_with_tile_size(
                    buf_to_rpt, node.count, rpt_to_buf,
                    node.rank + 2, cropped2,
                );
                Box::new(vec![
                    Box::new(buf) as Box<dyn Node>,
                    Box::new(rpt) as Box<dyn Node>,
                ])
            }
        }
    }

    fn visit_repeat_static(&mut self, node: &nodes::RepeatStatic) -> Box<dyn std::any::Any> {
        // Token-path RepeatStatic: the input comes from a Bufferize token_output
        // and the output feeds back to a Bufferize token_input.  Tokens don't
        // carry tile data, so no Buf(rank=2) wrapper is needed — pass through.
        if self.token_channels.contains(&node.input) {
            let new_dim = self.scale_shape(&node.get_tile_size().unwrap());
            let rpt = nodes::RepeatStatic::new_with_tile_size(
                node.input,
                node.count,
                node.output,
                Downtiler::crop_shape(&new_dim),
            );
            return Box::new(vec![Box::new(rpt) as Box<dyn Node>]);
        }

        // Data-path RepeatStatic: wrap in Buf(rank=2) to absorb physical fold dims.
        let new_dim = self.scale_shape(&node.get_tile_size().unwrap());

        let buf_to_rpt = ChannelID::new();
        let rpt_to_buf = ChannelID::new();

        let mut buf = nodes::Bufferize::new_inlined_streamify_with_tile_size(
            vec![node.input],
            vec![buf_to_rpt],
            vec![rpt_to_buf],
            vec![node.output],
            2,
            vec![],
            false,
            None,
            next_id(),
            Downtiler::crop_shape(&new_dim),
        );
        buf.evict_priority = Some(buf.rank as u8 + 2);
        let rpt = nodes::RepeatStatic::new_with_tile_size(
            buf_to_rpt,
            node.count,
            rpt_to_buf,
            Downtiler::crop_shape(&new_dim),
        );

        Box::new(vec![
            Box::new(buf) as Box<dyn Node>,
            Box::new(rpt) as Box<dyn Node>,
        ])
    }

    fn visit_address_reader_ref(
        &mut self,
        node: &nodes::AddressReaderRef,
    ) -> Box<dyn std::any::Any> {
        // println!("Shape before downtiling: {:?}", node.shape);

        let mut my_address_reader_ref = node.clone();
        // ----- Option 1 ------
        // Box::new(vec![Box::new(my_reader) as Box<dyn Node>])

        // ----- Option 2 ------
        let new_dim = self.scale_shape(&my_address_reader_ref.tile_size.unwrap());
        let logical_physical_scale = new_dim[0].clone() * new_dim[1].clone();

        my_address_reader_ref.tile_size = Some(Downtiler::crop_shape(&new_dim));

        my_address_reader_ref
            .tensor_shape_tiled
            .extend(new_dim[0..new_dim.len() - 2].to_vec());
        my_address_reader_ref
            .out_shape_tiled
            .extend(new_dim[0..new_dim.len() - 2].to_vec());
        my_address_reader_ref.stride_tiled = my_address_reader_ref
            .stride_tiled
            .iter()
            .map(|dim| dim.clone() * logical_physical_scale.clone())
            .collect();
        my_address_reader_ref
            .stride_tiled
            .extend([new_dim[1].clone(), SymTileDim::Static(1)].to_vec());

        // Handle the permutation between physical tiles within each logical tiles
        // per-physical tile permutation will be done in the hardware
        if my_address_reader_ref.transposed_read {
            let len = my_address_reader_ref.stride_tiled.len();
            if len >= 2 {
                my_address_reader_ref.stride_tiled.swap(len - 2, len - 1);
            }
            let len = my_address_reader_ref.out_shape_tiled.len();
            if len >= 2 {
                my_address_reader_ref.out_shape_tiled.swap(len - 2, len - 1);
            }
            let len = my_address_reader_ref.tensor_shape_tiled.len();
            if len >= 2 {
                my_address_reader_ref.tensor_shape_tiled.swap(len - 2, len - 1);
            }
        }

        // my_address_reader_ref.data = my_address_reader_ref.data.map(|d| {
        //     reshape_tensor(d.view(), self.hardware_tile_size)
        //         .into_dyn()
        //         .to_owned()
        // });
        if !self.token_channels.contains(&my_address_reader_ref.input) {
            my_address_reader_ref.trigger_rank += 2;
        }

        // Parallelization: interleave tiles across par_factor copies.
        if self.par_factor > 1 {
            let par_dim = my_address_reader_ref.out_shape_tiled.len() - 1;
            my_address_reader_ref.out_shape_tiled[par_dim] =
                my_address_reader_ref.out_shape_tiled[par_dim].clone() / self.par_factor;
            my_address_reader_ref.stride_tiled[par_dim] =
                my_address_reader_ref.stride_tiled[par_dim].clone() * self.par_factor;
            my_address_reader_ref.par_offset = self.current_par_idx;
            if self.current_par_idx > 0 {
                // my_address_reader_ref.input = ChannelID::new();
            }
        }

        Box::new(vec![Box::new(my_address_reader_ref) as Box<dyn Node>])
    }

    fn visit_random_address_reader(
        &mut self,
        node: &nodes::RandomAddressReader,
    ) -> Box<dyn std::any::Any> {
        // println!("Shape before downtiling: {:?}", node.shape);
        let new_dim = self.scale_shape(&node.tile_size.clone().unwrap());

        let scale_row = match &new_dim[0] {
            SymTileDim::Static(val) => val.clone(),
            SymTileDim::Dynamic(_) => {
                panic!("Dynamic scaling not supported for RandomAddressReader")
            }
        };
        let scale_col = match &new_dim[1] {
            SymTileDim::Static(val) => val.clone(),
            SymTileDim::Dynamic(_) => {
                panic!("Dynamic scaling not supported for RandomAddressReader")
            }
        };

        // let scaled_base_addr = ChannelID::new();
        // let mul_offset = nodes::Map::new_with_tile_size(
        //     vec![node.input],
        //     scaled_base_addr,
        //     TypelessFunction {
        //         operations: vec![(
        //             crate::hwsim::graph::function::Operation::Mul(
        //                 BaseOp::Variable(0, ValueType::UInt),
        //                 BaseOp::Constant(Value::UInt((scale_row * scale_col) as u32)),
        //             ),
        //             vec![],
        //         )],
        //         n_inputs: 2,
        //         n_outputs: 1,
        //     },
        //     // [1,1] => [1,1,PR,PC]
        //     [
        //         SymTileDim::Static(self.hardware_tile_size),
        //         SymTileDim::Static(self.hardware_tile_size),
        //     ],
        // );

        // ----- Option 1 ------
        // Box::new(vec![Box::new(my_reader) as Box<dyn Node>])

        // ----- Option 2 ------
        let mut my_random_address_reader = node.clone();
        // my_random_address_reader.input = scaled_base_addr;
        my_random_address_reader.tile_size = Some(Downtiler::crop_shape(&new_dim));

        my_random_address_reader
            .tensor_shape_tiled
            .extend(new_dim[0..new_dim.len() - 2].to_vec());

        if my_random_address_reader.transposed_read {
            let len = my_random_address_reader.tensor_shape_tiled.len();
            if len >= 2 {
                my_random_address_reader
                    .tensor_shape_tiled
                    .swap(len - 2, len - 1);
            }
        }

        my_random_address_reader.scale_row = Some(scale_row);
        my_random_address_reader.scale_col = Some(scale_col);

        if self.par_factor > 1 && self.current_par_idx > 0 {
            my_random_address_reader.input = ChannelID::new();
        }

        // Expand each raddr into a sequence of physical tile addresses

        // my_random_address_reader.data = my_random_address_reader.data.map(|d| {
        //     reshape_tensor(d.view(), self.hardware_tile_size)
        //         .into_dyn()
        //         .to_owned()
        // });
        // println!("Shape after downtiling: {:?}", my_random_address_reader.shape);
        Box::new(vec![
            // Box::new(mul_offset) as Box<dyn Node>,
            Box::new(my_random_address_reader) as Box<dyn Node>,
        ])
    }

    fn visit_retile_streamify(&mut self, node: &nodes::RetileStreamify) -> Box<dyn std::any::Any> {
        let new_dim = self.scale_shape(&node.get_tile_size().unwrap());

        let buf_to_flatten = ChannelID::new();
        let flatten_to_retile = ChannelID::new();
        let buf_to_repeat = ChannelID::new();
        let repeat_to_buf = ChannelID::new();

        assert!(node.split_row);
        println!("Old dim: {:?}", node.get_tile_size().unwrap());
        println!("New dim: {:?}", Downtiler::crop_shape(&new_dim));

        let mut bufferize = nodes::Bufferize::new_inlined_streamify_with_tile_size(
            vec![node.input],
            vec![buf_to_repeat],
            vec![repeat_to_buf],
            vec![buf_to_flatten],
            1,
            vec![],
            false,
            None, //Some(new_dim[new_dim.len() - 3].clone()),
            next_id(),
            Downtiler::crop_shape(&new_dim),
        );
        bufferize.evict_priority = Some(bufferize.rank as u8 + 2);

        let repeat =
            nodes::RepeatStatic::new(buf_to_repeat, self.hardware_tile_size, repeat_to_buf);

        let flatten = nodes::Flatten::new(buf_to_flatten, flatten_to_retile, vec![2]);

        let tiled_retile_streamify = nodes::TiledRetileStreamify::new_with_tile_size(
            flatten_to_retile,
            node.output,
            node.split_row,
            node.filter_mask,
            Downtiler::crop_shape(&new_dim),
        );

        Box::new(vec![
            Box::new(tiled_retile_streamify) as Box<dyn Node>,
            Box::new(repeat) as Box<dyn Node>,
            Box::new(flatten) as Box<dyn Node>,
            Box::new(bufferize) as Box<dyn Node>,
        ])
    }

    fn visit_reassemble(&mut self, node: &nodes::Reassemble) -> Box<dyn std::any::Any> {
        // Same as for partition. Repeat the select stream for (new_tiles_per_old_tile) times.
        // Then reassemble the stream.

        let old_tile_size = node.get_tile_size().unwrap();
        let scaled = self.scale_shape(&old_tile_size);
        let new_tile_size = Downtiler::crop_shape(&scaled); // [PR, PC]
        let num_added_dims = scaled.len() - old_tile_size.len();

        let sel_tile_size = self.get_scaled_shape_of_input(node.sel).unwrap();
        assert!(sel_tile_size[0] == SymTileDim::Static(1));
        assert!(sel_tile_size[1] == SymTileDim::Static(1));
        // TODO: This wouldn't work if the hardware tile size is not same as the number of experts


        let mut my_reassemble = node.clone();
        my_reassemble.tile_size = Some(new_tile_size);
        my_reassemble.sel = node.sel;
        my_reassemble.in_stream_rank = my_reassemble.in_stream_rank + num_added_dims;

        Box::new(
            vec![
                vec![Box::new(my_reassemble) as Box<dyn Node>],
            ]
            .into_iter()
            .flatten()
            .collect::<Vec<Box<dyn Node>>>(),
        )
    }

    fn visit_eager_merge(&mut self, node: &EagerMerge) -> Box<dyn std::any::Any> {
        // EagerMerge only moves data (no separate sel stream to retile). Downtiling adds two
        // logical stream ranks vs the pre-tile IR; bump `input_rank` by 2 instead of using
        // `num_added_dims` from tile scaling (cf. Reassemble + sel repeats).
        let old_tile_size = node.get_tile_size().unwrap();
        let scaled = self.scale_shape(&old_tile_size);
        let new_tile_size = Downtiler::crop_shape(&scaled);

        let mut my = node.clone();
        my.tile_size = Some(new_tile_size.clone());
        my.index_tile_size = Some(new_tile_size);
        my.input_rank += 2;
        Box::new(vec![Box::new(my) as Box<dyn Node>])
    }

    fn visit_printer(&mut self, node: &nodes::Printer) -> Box<dyn std::any::Any> {
        let mut my = node.clone();
        if let Some(old) = &node.tile_size {
            let scaled = self.scale_shape(old);
            my.tile_size = Some(Downtiler::crop_shape(&scaled));
        }
        Box::new(vec![Box::new(my) as Box<dyn Node>])
    }

    fn default(&mut self, _node: &dyn Node) -> Box<dyn std::any::Any> {
        panic!("Downtiler does not support node: {:?}", _node);
    }
}

/*
#[cfg(test)]
mod tests {
    use dam::{channel::ChannelID, simulation::ProgramBuilder};
    use ndarray::ArrayD;

    use crate::{
        hwsim::{
            dot::graph_dot::DotGenerator,
            graph::{
                function::{BaseOp, Operation, TypelessFunction, ValueType},
                nodes::{Accum, AddressReader, AddressWriter, Map, Node},
                tile::SymTileDim,
            },
            passes::{downtiler::Downtiler, to_hardware_and_simulate},
            scalar::Scalar,
        },
        run_sim,
    };

    #[test]
    fn test_matmul_t() {
        let tile_size = 1;

        let arr_a = ArrayD::from_shape_fn(vec![1, 512, 1, 2 * tile_size, tile_size], |indices| {
            let i = indices[0];
            let j = indices[1];
            Scalar::FP32(1.0)
        });
        let arr_a_shape = arr_a.shape().to_vec();
        let arr_b = ArrayD::from_shape_fn(vec![1, 512, 1, 4 * tile_size, tile_size], |indices| {
            let i = indices[0];
            let j = indices[1];
            Scalar::FP32(1.0)
        });
        let arr_b_shape = arr_b.shape().to_vec();

        let in_a = ChannelID::new();
        let out_a = ChannelID::new();
        let a = AddressReader::new_with_data_and_tile_size(
            in_a,
            vec![out_a],
            arr_a,
            [
                SymTileDim::Static(arr_a_shape[arr_a_shape.len() - 2]),
                SymTileDim::Static(arr_a_shape[arr_a_shape.len() - 1]),
            ],
            arr_a_shape[0..arr_a_shape.len() - 2]
                .iter()
                .map(|&x| SymTileDim::Static(x))
                .collect(),
            Scalar::FP32(0.0), // Dummy dtype
        );

        let in_b = ChannelID::new();
        let out_b = ChannelID::new();
        let b = AddressReader::new_with_data_and_tile_size(
            in_b,
            vec![out_b],
            arr_b,
            [
                SymTileDim::Static(arr_b_shape[arr_b_shape.len() - 2]),
                SymTileDim::Static(arr_b_shape[arr_b_shape.len() - 1]),
            ],
            arr_b_shape[0..arr_b_shape.len() - 2]
                .iter()
                .map(|&x| SymTileDim::Static(x))
                .collect(),
            Scalar::FP32(0.0), // Dummy dtype
        );

        let out_c = ChannelID::new();
        let mut out_c_shape = arr_a_shape.clone();
        let out_c_shape_len = out_c_shape.len();
        out_c_shape[out_c_shape_len - 1] = arr_b_shape[arr_b_shape.len() - 1];
        let matmul = Map::new_with_tile_size(
            vec![out_a, out_b],
            out_c,
            TypelessFunction {
                operations: vec![(
                    Operation::MatmulT(
                        BaseOp::Variable(0, ValueType::Float),
                        BaseOp::Variable(1, ValueType::Float),
                    ),
                    vec![0],
                )],
                n_inputs: 2,
                n_outputs: 1,
            },
            [
                SymTileDim::Static(arr_a_shape[arr_a_shape.len() - 2]),
                SymTileDim::Static(arr_a_shape[arr_a_shape.len() - 1]),
            ],
        );

        let out = ChannelID::new();
        let output = AddressWriter::new_with_tile_size(
            vec![out_c],
            out,
            [SymTileDim::Static(tile_size), SymTileDim::Static(tile_size)],
        );

        let nodes = vec![
            Box::new(a) as Box<dyn Node>,
            Box::new(b) as Box<dyn Node>,
            Box::new(matmul) as Box<dyn Node>,
            Box::new(output) as Box<dyn Node>,
        ];

        let graph = Downtiler::downtile(nodes, tile_size, 1);

        let mut dot_gen_after = DotGenerator::new(false);
        dot_gen_after.generate_dot_graph(&graph, None);
        std::fs::write("matmul_t_downtiled.dot", dot_gen_after.to_string()).unwrap();

        let program_builder = ProgramBuilder::default();
        let (program_builder, instructions, senders, receivers) =
            to_hardware_and_simulate(program_builder, graph, tile_size);

        println!("instructions: {:?}", instructions);
        println!("senders: {:?}", senders.len());
        println!("receivers: {:?}", receivers.len());

        run_sim!(program_builder);
    }

    #[test]
    fn test_tile_accum() {
        let tile_size = 2;

        let shape = vec![1, 1, 10, 4, 1, 2, 1 * tile_size, 2 * tile_size];
        let arr_a = ArrayD::from_shape_fn(shape.clone(), |indices| {
            let _i = indices[0];
            let _j = indices[1];
            Scalar::FP32(1.0)
        });

        let in_a = ChannelID::new();
        let out_a = ChannelID::new();
        let gen_a = AddressReader::new_with_data_and_tile_size(
            in_a,
            vec![out_a],
            arr_a,
            [
                SymTileDim::Static(shape[shape.len() - 2]),
                SymTileDim::Static(shape[shape.len() - 1]),
            ],
            shape[0..shape.len() - 2]
                .iter()
                .map(|&x| SymTileDim::Static(x))
                .collect(),
            Scalar::FP32(0.0), // Dummy dtype
        );

        let accum_out = ChannelID::new();
        let accum = Accum::new_with_tile_size(
            vec![out_a],
            accum_out,
            TypelessFunction {
                operations: vec![(
                    Operation::Add(
                        BaseOp::Variable(0, ValueType::Float),
                        BaseOp::Variable(1, ValueType::Float),
                    ),
                    vec![0],
                )],
                n_inputs: 2,
                n_outputs: 1,
            },
            1,
            Scalar::FP32(0.0),
            [
                SymTileDim::Static(shape[shape.len() - 2]),
                SymTileDim::Static(shape[shape.len() - 1]),
            ],
        );

        let output = AddressWriter::new_with_tile_size(
            vec![accum_out],
            ChannelID::new(),
            [
                SymTileDim::Static(shape[shape.len() - 2]),
                SymTileDim::Static(shape[shape.len() - 1]),
            ],
        );

        let nodes = vec![
            Box::new(gen_a) as Box<dyn Node>,
            Box::new(accum) as Box<dyn Node>,
            Box::new(output) as Box<dyn Node>,
        ];

        let graph = Downtiler::downtile(nodes, tile_size, 1);

        let mut dot_gen_after = DotGenerator::new(false);
        dot_gen_after.generate_dot_graph(&graph, None);
        std::fs::write("tile_accum_downtiled.dot", dot_gen_after.to_string()).unwrap();

        let program_builder = ProgramBuilder::default();
        let (program_builder, instructions, senders, receivers) =
            to_hardware_and_simulate(program_builder, graph, tile_size);

        run_sim!(program_builder);
    }

    #[test]
    fn regular_accum() {
        let tile_size = 4;

        let shape = vec![1, 1, 1, 4, 1, 2, tile_size, tile_size];
        let arr_a = ArrayD::from_shape_fn(shape.clone(), |indices| {
            let _i = indices[0];
            let _j = indices[1];
            Scalar::FP32(1.0)
        });

        let in_a = ChannelID::new();
        let out_a = ChannelID::new();
        let gen_a = AddressReader::new_with_data_and_tile_size(
            in_a,
            vec![out_a],
            arr_a,
            [
                SymTileDim::Static(shape[shape.len() - 2]),
                SymTileDim::Static(shape[shape.len() - 1]),
            ],
            shape[0..shape.len() - 2]
                .iter()
                .map(|&x| SymTileDim::Static(x))
                .collect(),
            Scalar::FP32(0.0), // dtype
        );

        let accum_out = ChannelID::new();
        let accum = Accum::new_with_tile_size(
            vec![out_a],
            accum_out,
            TypelessFunction {
                operations: vec![(
                    Operation::Add(
                        BaseOp::Variable(0, ValueType::Float),
                        BaseOp::Variable(1, ValueType::Float),
                    ),
                    vec![0],
                )],
                n_inputs: 2,
                n_outputs: 1,
            },
            1,
            Scalar::FP32(0.0),
            [
                SymTileDim::Static(shape[shape.len() - 2]),
                SymTileDim::Static(shape[shape.len() - 1]),
            ],
        );

        let output = AddressWriter::new_with_tile_size(
            vec![accum_out],
            ChannelID::new(),
            [
                SymTileDim::Static(shape[shape.len() - 2]),
                SymTileDim::Static(shape[shape.len() - 1]),
            ],
        );

        let graph = vec![
            Box::new(gen_a) as Box<dyn Node>,
            Box::new(accum) as Box<dyn Node>,
            Box::new(output) as Box<dyn Node>,
        ];

        let program_builder = ProgramBuilder::default();
        let (program_builder, instructions, senders, receivers) =
            to_hardware_and_simulate(program_builder, graph, tile_size);

        run_sim!(program_builder);
    }
}
*/

#[cfg(test)]
mod par_tests {
    use dam::channel::ChannelID;

    use crate::hwsim::{
        dot::graph_dot::DotGenerator,
        graph::{
            function::{BaseOp, Operation, TypelessFunction, ValueType},
            nodes::{AddressReader, AddressWriter, Map, Node},
            tile::SymTileDim,
        },
        passes::downtiler::Downtiler,
        scalar::Scalar,
    };

    #[test]
    fn test_matmul_t_par2() {
        let tile_size = 16;
        let par_factor = 2;

        // A: [2, 32, 16] logical tile = [32, 16] (M=32, K=16)
        let in_a = ChannelID::new();
        let out_a = ChannelID::new();
        let a = AddressReader::new_with_tile_size(
            in_a,
            out_a,
            0,
            [SymTileDim::Static(32), SymTileDim::Static(16)],
            vec![SymTileDim::Static(2)],
            vec![SymTileDim::Static(1)],
            vec![SymTileDim::Static(2)],
            false,
            Scalar::FP32(0.0),
        );

        // B: [2, 64, 16] logical tile = [64, 16] (N=64, K=16)
        let in_b = ChannelID::new();
        let out_b = ChannelID::new();
        let b = AddressReader::new_with_tile_size(
            in_b,
            out_b,
            1,
            [SymTileDim::Static(64), SymTileDim::Static(16)],
            vec![SymTileDim::Static(2)],
            vec![SymTileDim::Static(1)],
            vec![SymTileDim::Static(2)],
            false,
            Scalar::FP32(0.0),
        );

        // MatmulT: A x B^T => C with logical tile [32, 64]
        let out_c = ChannelID::new();
        let matmul = Map::new_with_tile_size(
            vec![out_a, out_b],
            out_c,
            TypelessFunction {
                operations: vec![(
                    Operation::MatmulT(
                        BaseOp::Variable(0, ValueType::Float),
                        BaseOp::Variable(1, ValueType::Float),
                    ),
                    vec![0],
                )],
                n_inputs: 2,
                n_outputs: 1,
            },
            [SymTileDim::Static(32), SymTileDim::Static(64)],
        );

        // Writer for C
        let out_final = ChannelID::new();
        let writer = AddressWriter::new_with_tile_size(
            out_c,
            out_final,
            2,
            [SymTileDim::Static(32), SymTileDim::Static(64)],
            vec![SymTileDim::Static(2)],
            Scalar::FP32(0.0),
        );

        let nodes: Vec<Box<dyn Node>> = vec![
            Box::new(a),
            Box::new(b),
            Box::new(matmul),
            Box::new(writer),
        ];

        // Generate DOT for the original graph
        let mut dot_before = DotGenerator::new(false);
        dot_before.generate_dot_graph(&nodes, None);
        std::fs::write("matmul_before_par_downtile.dot", dot_before.to_string()).unwrap();

        // Downtile with par_factor=2
        let graph = Downtiler::downtile(nodes, tile_size, par_factor);

        // Generate DOT for the downtiled graph
        let mut dot_after = DotGenerator::new(false);
        dot_after.generate_dot_graph(&graph, None);
        std::fs::write("matmul_after_par2_downtile.dot", dot_after.to_string()).unwrap();

        println!("Downtiled graph has {} nodes (par_factor={})", graph.len(), par_factor);
        for (i, node) in graph.iter().enumerate() {
            println!("  [{}] {:?}", i, node);
        }
    }

    #[test]
    fn test_matmul_t_par3() {
        let tile_size = 16;
        let par_factor = 3;

        let in_a = ChannelID::new();
        let out_a = ChannelID::new();
        let a = AddressReader::new_with_tile_size(
            in_a,
            out_a,
            0,
            [SymTileDim::Static(48), SymTileDim::Static(16)],
            vec![SymTileDim::Static(3)],
            vec![SymTileDim::Static(1)],
            vec![SymTileDim::Static(3)],
            false,
            Scalar::FP32(0.0),
        );

        let in_b = ChannelID::new();
        let out_b = ChannelID::new();
        let b = AddressReader::new_with_tile_size(
            in_b,
            out_b,
            1,
            [SymTileDim::Static(48), SymTileDim::Static(16)],
            vec![SymTileDim::Static(3)],
            vec![SymTileDim::Static(1)],
            vec![SymTileDim::Static(3)],
            false,
            Scalar::FP32(0.0),
        );

        let out_c = ChannelID::new();
        let matmul = Map::new_with_tile_size(
            vec![out_a, out_b],
            out_c,
            TypelessFunction {
                operations: vec![(
                    Operation::MatmulT(
                        BaseOp::Variable(0, ValueType::Float),
                        BaseOp::Variable(1, ValueType::Float),
                    ),
                    vec![0],
                )],
                n_inputs: 2,
                n_outputs: 1,
            },
            [SymTileDim::Static(48), SymTileDim::Static(48)],
        );

        let out_final = ChannelID::new();
        let writer = AddressWriter::new_with_tile_size(
            out_c,
            out_final,
            2,
            [SymTileDim::Static(48), SymTileDim::Static(48)],
            vec![SymTileDim::Static(3)],
            Scalar::FP32(0.0),
        );

        let nodes: Vec<Box<dyn Node>> = vec![
            Box::new(a),
            Box::new(b),
            Box::new(matmul),
            Box::new(writer),
        ];

        let graph = Downtiler::downtile(nodes, tile_size, par_factor);

        let mut dot_after = DotGenerator::new(false);
        dot_after.generate_dot_graph(&graph, None);
        std::fs::write("matmul_after_par3_downtile.dot", dot_after.to_string()).unwrap();

        println!("Downtiled graph has {} nodes (par_factor={})", graph.len(), par_factor);
        for (i, node) in graph.iter().enumerate() {
            println!("  [{}] {:?}", i, node);
        }
    }
}
