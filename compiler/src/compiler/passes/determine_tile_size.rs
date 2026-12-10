use std::collections::HashMap;

use dam::channel::ChannelID;

use crate::compiler::graph::{
    function::{BaseOp, Operation},
    node_visitor::NodeVisitor,
    nodes::Node,
};

pub struct DetermineTileSize<'a> {
    size_map: HashMap<ChannelID, [usize; 2]>,
    input_to_node: HashMap<ChannelID, &'a Box<dyn Node>>,
    output_to_node: HashMap<ChannelID, &'a Box<dyn Node>>,
}

macro_rules! simple_propagation {
    ($self:ident, $input:expr, $output:expr) => {
        if !$self.size_map.contains_key(&$input) {
            false
        } else if $self.size_map.contains_key(&$output) {
            false
        } else {
            let size = $self.size_map.get(&$input).unwrap();
            $self.size_map.insert($output, size.clone());
            true
        }
    };
}

impl<'a> DetermineTileSize<'a> {
    pub fn determine_tile_size(nodes: &'a mut [Box<dyn Node>]) {
        let mut determine_tile_size = DetermineTileSize {
            size_map: HashMap::new(),
            input_to_node: HashMap::new(),
            output_to_node: HashMap::new(),
        };

        for node in nodes.iter() {
            for input in node.get_inputs().iter() {
                determine_tile_size.input_to_node.insert(*input, node);
            }
            for output in node.get_outputs().iter() {
                determine_tile_size.output_to_node.insert(*output, node);
            }
        }

        let mut q = std::collections::VecDeque::new();
        for node in nodes.iter() {
            q.push_back(node);
        }

        // Fix-Point: Let changes propagate through the graph.
        while let Some(node) = q.pop_front() {
            let changed = node.accept(&mut determine_tile_size);
            if let Some(changed) = changed.downcast_ref::<bool>() {
                if *changed {
                    for output in node.get_outputs().iter() {
                        q.push_back(determine_tile_size.input_to_node.get(output).unwrap());
                    }
                }
            }
        }

        let size_map = determine_tile_size.size_map;
        for node in nodes.iter_mut() {
            let output = node.get_outputs()[0];
            if size_map.get(&output).is_some() && node.get_tile_size().is_none() {
                // println!("Setting tile size for node: {:?} to {:?}", node, tile_size);
                let tile_size = size_map.get(&output).unwrap();
                node.set_tile_size(tile_size.clone());
            } else {
                println!("Tile size not determined for node: {:?}", node);
            }
        }
    }

    fn accum_retile_row_shape(
        &mut self,
        input: ChannelID,
        output: ChannelID,
    ) -> Box<dyn std::any::Any> {
        if !self.size_map.contains_key(&input) {
            return Box::new(false);
        }
        let x = self.size_map.get(&input).unwrap()[1];
        let mut runner = self.output_to_node.get(&input).unwrap();
        while runner
            .as_any()
            .downcast_ref::<crate::compiler::graph::nodes::Reshape>()
            .is_none()
        {
            runner = self.output_to_node.get(&runner.get_inputs()[0]).unwrap_or_else(|| {
                panic!(
                    "tried to find reshape node that corresponds to retilerow, but didn't find any. {:?}",
                    runner
                )
            });
        }
        let reshape_node = runner
            .as_any()
            .downcast_ref::<crate::compiler::graph::nodes::Reshape>()
            .unwrap();
        let new_dim = reshape_node.chunk_sizes[0];
        let new_shape = [new_dim, x];
        self.size_map.insert(output, new_shape);
        Box::new(true)
    }

    fn accum_retile_col_shape(
        &mut self,
        input: ChannelID,
        output: ChannelID,
    ) -> Box<dyn std::any::Any> {
        if !self.size_map.contains_key(&input) {
            return Box::new(false);
        }
        let x = self.size_map.get(&input).unwrap()[0];
        let mut runner = self.output_to_node.get(&input).unwrap();
        while runner
            .as_any()
            .downcast_ref::<crate::compiler::graph::nodes::Reshape>()
            .is_none()
        {
            runner = self.output_to_node.get(&runner.get_inputs()[0]).unwrap_or_else(|| {
                panic!(
                    "tried to find reshape node that corresponds to retilecol, but didn't find any. {:?}",
                    runner
                )
            });
        }
        let reshape_node = runner
            .as_any()
            .downcast_ref::<crate::compiler::graph::nodes::Reshape>()
            .unwrap();
        let new_dim = reshape_node.chunk_sizes[0];
        let new_shape = [x, new_dim];
        self.size_map.insert(output, new_shape);
        Box::new(true)
    }
}

impl<'a> NodeVisitor for DetermineTileSize<'a> {
    fn visit_accum(&mut self, node: &crate::compiler::graph::nodes::Accum) -> Box<dyn std::any::Any> {
        assert!(
            node.inputs.len() == 1,
            "Accum must have exactly one input, but got {:?}",
            node.inputs.len()
        );
        assert!(
            node.fold.operations.len() == 1,
            "Accum must have exactly one operation, but got {:?}",
            node.fold.operations.len()
        );
        if !self.size_map.contains_key(&node.inputs[0]) {
            return Box::new(false);
        }
        match &node.fold.operations[0].0 {
            Operation::RetileRow(_base_op) => {
                println!("RetileRow: {:?}", node);
                return self.accum_retile_row_shape(node.inputs[0], node.output);
            }
            Operation::RetileCol(_base_op) => {
                return self.accum_retile_col_shape(node.inputs[0], node.output);
            }
            _ => return Box::new(simple_propagation!(self, node.inputs[0], node.output)),
        }
    }

    fn visit_accum_retile(
        &mut self,
        node: &crate::compiler::graph::nodes::AccumRetile,
    ) -> Box<dyn std::any::Any> {
        match node.axis {
            crate::compiler::graph::nodes::AccumRetileAxis::Row => {
                self.accum_retile_row_shape(node.input, node.output)
            }
            crate::compiler::graph::nodes::AccumRetileAxis::Col => {
                self.accum_retile_col_shape(node.input, node.output)
            }
        }
    }

    fn visit_accum_big_tile(
        &mut self,
        node: &crate::compiler::graph::nodes::AccumBigTile,
    ) -> Box<dyn std::any::Any> {
        Box::new(
            simple_propagation!(self, node.input_in, node.output_partial_sum)
                || simple_propagation!(self, node.input_partial_sum, node.output_partial_sum),
        )
    }

    fn visit_address_reader(
        &mut self,
        node: &crate::compiler::graph::nodes::AddressReader,
    ) -> Box<dyn std::any::Any> {
        if node
            .get_outputs()
            .iter()
            .all(|o| self.size_map.contains_key(o))
        {
            return Box::new(false);
        }
        node.get_outputs().iter().for_each(|output| {
            self.size_map
                .insert(*output, node.get_tile_size().unwrap().clone());
        });
        Box::new(true)
    }

    fn visit_address_writer(
        &mut self,
        node: &crate::compiler::graph::nodes::AddressWriter,
    ) -> Box<dyn std::any::Any> {
        if self.size_map.contains_key(&node.output) {
            return Box::new(false);
        }
        if node
            .inputs
            .iter()
            .map(|input| self.size_map.get(input))
            .all(|size| size.is_some())
        {
            let size_maps = node
                .inputs
                .iter()
                .map(|input| self.size_map.get(input).unwrap().clone())
                .collect::<Vec<_>>();
            let el = size_maps.iter().all(|size| *size == size_maps[0]);
            assert!(el, "All input tile shapes to AddressWriter must be equal, but got mismatched shapes: {:?}", size_maps);
            self.size_map.insert(node.output, size_maps[0].clone());
            return Box::new(false);
        }
        return Box::new(false);
    }

    fn visit_broadcast(
        &mut self,
        node: &crate::compiler::graph::nodes::Broadcast,
    ) -> Box<dyn std::any::Any> {
        Box::new(
            node.outputs
                .iter()
                .map(|output| simple_propagation!(self, node.input, *output))
                .collect::<Vec<_>>()
                .iter()
                .any(|result| *result),
        )
    }

    fn visit_bufferize(
        &mut self,
        node: &crate::compiler::graph::nodes::Bufferize,
    ) -> Box<dyn std::any::Any> {
        assert!(node.data_inputs.len() == 1);
        assert!(node.data_outputs.len() == 1);
        assert!(node.token_requests.len() == 1);
        assert!(node.token_outputs.len() == 1);

        Box::new(
            simple_propagation!(self, node.data_inputs[0], node.data_outputs[0])
                || simple_propagation!(self, node.token_requests[0], node.token_outputs[0]),
        )
    }

    fn visit_concatenate(
        &mut self,
        node: &crate::compiler::graph::nodes::Concatenate,
    ) -> Box<dyn std::any::Any> {
        // Assert that all input tile shapes are equal
        if node.inputs.len() > 1 {
            let first_shape = self.size_map.get(&node.inputs[0]);
            for input in &node.inputs[1..] {
                let shape = self.size_map.get(input);
                assert!(
                    shape == first_shape,
                    "All input tile shapes to Concatenate must be equal, but got {:?} and {:?}",
                    first_shape,
                    shape
                );
            }
        }
        Box::new(
            node.inputs
                .iter()
                .map(|input| simple_propagation!(self, *input, node.output))
                .collect::<Vec<_>>()
                .iter()
                .any(|result| *result),
        )
    }

    fn visit_dyn_off_chip_load(
        &mut self,
        node: &crate::compiler::graph::nodes::DynOffChipLoad,
    ) -> Box<dyn std::any::Any> {
        let shape = node.get_tile_size().unwrap_or_else(|| {
            panic!("Offchip load must have a tile size specified, we cannot infer it.")
        });
        println!("DynOffChipLoad Tile Size: {:?}, Node: {:?}", shape, node);
        node.get_outputs().iter().for_each(|output| {
            self.size_map.insert(*output, shape);
        });
        Box::new(true)
    }

    fn visit_enumerate(
        &mut self,
        node: &crate::compiler::graph::nodes::Enumerate,
    ) -> Box<dyn std::any::Any> {
        Box::new(
            simple_propagation!(self, node.inputs[0], node.outputs[0])
                || simple_propagation!(self, node.inputs[0], node.outputs[1]),
        )
    }

    fn visit_filter(
        &mut self,
        node: &crate::compiler::graph::nodes::Filter,
    ) -> Box<dyn std::any::Any> {
        Box::new(simple_propagation!(self, node.inputs[0], node.output))
    }

    fn visit_flatmap(
        &mut self,
        node: &crate::compiler::graph::nodes::FlatMap,
    ) -> Box<dyn std::any::Any> {
        Box::new(
            node.in_stream
                .iter()
                .map(|in_stream| simple_propagation!(self, in_stream, node.fn_send.unwrap()))
                .collect::<Vec<_>>()
                .iter()
                .any(|result| *result)
                || simple_propagation!(self, node.fn_rcv, node.out_stream),
        )
    }

    fn visit_flatten(
        &mut self,
        node: &crate::compiler::graph::nodes::Flatten,
    ) -> Box<dyn std::any::Any> {
        Box::new(simple_propagation!(self, node.input, node.output))
    }

    fn visit_fnblock(
        &mut self,
        node: &crate::compiler::graph::nodes::FnBlock,
    ) -> Box<dyn std::any::Any> {
        Box::new(simple_propagation!(self, node.input, node.output))
    }

    fn visit_map(&mut self, node: &crate::compiler::graph::nodes::Map) -> Box<dyn std::any::Any> {
        // In a functional way, check all input tile sizes are equal
        // If none of the inputs have a shape yet, return false
        if node
            .inputs
            .iter()
            .any(|input| self.size_map.get(input).is_none())
        {
            return Box::new(false);
        }
        if node
            .get_outputs()
            .iter()
            .all(|output| self.size_map.contains_key(output))
        {
            return Box::new(false);
        }

        assert!(node.func.operations.len() == 1);
        let shape = match &node.func.operations[0].0 {
            Operation::Matmul(a, b) => {
                let a_in = match a {
                    BaseOp::Variable(i, _) => node.inputs[*i],
                    BaseOp::Constant(_) => {
                        panic!("Matmul with constant input is not supported");
                    }
                };
                let b_in = match b {
                    BaseOp::Variable(i, _) => node.inputs[*i],
                    BaseOp::Constant(_) => {
                        panic!("Matmul with constant input is not supported");
                    }
                };
                [
                    self.size_map.get(&a_in).unwrap()[0],
                    self.size_map.get(&b_in).unwrap()[1],
                ]
            }
            Operation::MatmulT(a, b) => {
                let a_in = match a {
                    BaseOp::Variable(i, _) => node.inputs[*i],
                    BaseOp::Constant(_) => {
                        panic!("Matmul with constant input is not supported");
                    }
                };
                let b_in = match b {
                    BaseOp::Variable(i, _) => node.inputs[*i],
                    BaseOp::Constant(_) => {
                        panic!("Matmul with constant input is not supported");
                    }
                };
                println!(
                    "MatmulT: a_in: {:?}, b_in: {:?}, a_shape: {:?}, b_shape: {:?}",
                    a_in,
                    b_in,
                    self.size_map.get(&a_in).unwrap(),
                    self.size_map.get(&b_in).unwrap()
                );
                [
                    self.size_map.get(&a_in).unwrap()[0],
                    self.size_map.get(&b_in).unwrap()[0],
                ]
            }
            _ => {
                let shape = if node.get_inputs().len() >= 2
                    && self.size_map.get(&node.inputs[0]) == Some(&[1, 1])
                {
                    self.size_map.get(&node.inputs[1]).unwrap().clone()
                } else if node.get_inputs().len() >= 2
                    && self.size_map.get(&node.inputs[1]) == Some(&[1, 1])
                {
                    self.size_map.get(&node.inputs[0]).unwrap().clone()
                } else {
                    let all_equal = node
                        .inputs
                        .iter()
                        .map(|input| self.size_map.get(input))
                        .all(|shape| shape == self.size_map.get(&node.inputs[0]));
                    assert!(
                            all_equal,
                            "All input tile shapes to Map {:?} must be equal, but got mismatched shapes: {:?}",
                            node,
                            node.inputs.iter().map(|input| self.size_map.get(input)).collect::<Vec<_>>()
                        );
                    self.size_map.get(&node.inputs[0]).unwrap().clone()
                };
                shape
            }
        };

        node.get_outputs().iter().for_each(|output| {
            self.size_map.insert(*output, shape.clone());
        });
        Box::new(true)
    }

    fn visit_matmul_t(
        &mut self,
        node: &crate::compiler::graph::nodes::MatmulT,
    ) -> Box<dyn std::any::Any> {
        let psum = if let Some(psum) = node.psum_in {
            simple_propagation!(self, psum, node.psum_out)
        } else {
            simple_propagation!(self, node.a_in, node.psum_out)
        };

        Box::new(
            node.a_out
                .iter()
                .map(|a_out| simple_propagation!(self, node.a_in, a_out.clone()))
                .collect::<Vec<_>>()
                .iter()
                .any(|result| *result)
                || node
                    .b_out
                    .iter()
                    .map(|b_out| simple_propagation!(self, node.b_in, b_out.clone()))
                    .collect::<Vec<_>>()
                    .iter()
                    .any(|result| *result)
                || psum,
        )
    }

    fn visit_systolic_array(
        &mut self,
        node: &crate::compiler::graph::nodes::SystolicArray,
    ) -> Box<dyn std::any::Any> {
        let p = node.n;
        if node.a_inputs.len() != p || node.w_inputs.len() != p || node.c_outputs.len() != p {
            panic!(
                "SystolicArray: n={} incompatible with port counts a={}, w={}, c={}",
                p,
                node.a_inputs.len(),
                node.w_inputs.len(),
                node.c_outputs.len()
            );
        }
        let mut changed = false;
        if let (Some(sa), Some(sw)) = (
            self.size_map.get(&node.a_inputs[0]),
            self.size_map.get(&node.w_inputs[0]),
        ) {
            let shape = [sa[0], sw[0]];
            for o in &node.c_outputs {
                if !self.size_map.contains_key(o) {
                    self.size_map.insert(*o, shape);
                    changed = true;
                }
            }
        }
        Box::new(changed)
    }

    fn visit_parallelize(
        &mut self,
        node: &crate::compiler::graph::nodes::Parallelize,
    ) -> Box<dyn std::any::Any> {
        Box::new(
            node.outputs
                .iter()
                .map(|output| simple_propagation!(self, node.input, *output))
                .collect::<Vec<_>>()
                .iter()
                .any(|result| *result),
        )
    }

    fn visit_shuffle(&mut self, node: &crate::compiler::graph::nodes::Shuffle) -> Box<dyn std::any::Any> {
        Box::new(simple_propagation!(self, node.input, node.output))
    }

    fn visit_partition(
        &mut self,
        node: &crate::compiler::graph::nodes::Partition,
    ) -> Box<dyn std::any::Any> {
        // TODO: This assumes a FlatPartition.
        let r = Box::new(
            node.outputs
                .iter()
                .map(|output| simple_propagation!(self, node.input, *output))
                .collect::<Vec<_>>()
                .iter()
                .any(|result| *result),
        );
        println!("Partition: {:?}, result: {:?}", node, r);
        r
    }

    fn visit_promote(
        &mut self,
        node: &crate::compiler::graph::nodes::Promote,
    ) -> Box<dyn std::any::Any> {
        Box::new(simple_propagation!(self, node.input, node.output))
    }

    fn visit_reassemble(
        &mut self,
        node: &crate::compiler::graph::nodes::Reassemble,
    ) -> Box<dyn std::any::Any> {
        // A flatreassemble just inherits its input type..
        Box::new(simple_propagation!(self, node.inputs[0], node.output))
    }

    fn visit_repeat(
        &mut self,
        node: &crate::compiler::graph::nodes::Repeat,
    ) -> Box<dyn std::any::Any> {
        Box::new(simple_propagation!(self, node.input, node.output))
    }

    fn visit_repeat_ref(
        &mut self,
        node: &crate::compiler::graph::nodes::RepeatRef,
    ) -> Box<dyn std::any::Any> {
        Box::new(simple_propagation!(self, node.input, node.output))
    }

    fn visit_repeat_static(
        &mut self,
        node: &crate::compiler::graph::nodes::RepeatStatic,
    ) -> Box<dyn std::any::Any> {
        Box::new(simple_propagation!(self, node.input, node.output))
    }

    fn visit_reshape(
        &mut self,
        node: &crate::compiler::graph::nodes::Reshape,
    ) -> Box<dyn std::any::Any> {
        let mut changed = false;
        changed |= if let Some(el) = node.pad_stream {
            if let None = self.size_map.get(&el) {
                self.size_map.insert(el, [1, 1]);
                true
            } else {
                false
            }
        } else {
            false
        };
        changed |= simple_propagation!(self, node.input, node.output);
        let r = Box::new(changed);
        println!("Reshape: {:?}, result: {:?}", node, r);
        r
    }

    fn visit_retile_streamify(
        &mut self,
        node: &crate::compiler::graph::nodes::RetileStreamify,
    ) -> Box<dyn std::any::Any> {
        if !self.size_map.contains_key(&node.input) {
            return Box::new(false);
        }
        if !node.split_row {
            Box::new(simple_propagation!(self, node.input, node.output))
        } else {
            if !self.size_map.contains_key(&node.output) {
                let shape = self.size_map.get(&node.input).unwrap();
                let new_shape = [1, shape[1]]; // TODO: correct?
                self.size_map.insert(node.output, new_shape);
                Box::new(true)
            } else {
                Box::new(false)
            }
        }
    }

    fn visit_rotate(
        &mut self,
        node: &crate::compiler::graph::nodes::Rotate,
    ) -> Box<dyn std::any::Any> {
        Box::new(
            node.outputs
                .iter()
                .map(|output| simple_propagation!(self, node.input, *output))
                .collect::<Vec<_>>()
                .iter()
                .any(|result| *result),
        )
    }

    fn visit_scan(&mut self, node: &crate::compiler::graph::nodes::Scan) -> Box<dyn std::any::Any> {
        Box::new(simple_propagation!(self, node.input, node.output))
    }

    fn visit_select_gen(
        &mut self,
        node: &crate::compiler::graph::nodes::SelectGen,
    ) -> Box<dyn std::any::Any> {
        Box::new(simple_propagation!(self, node.input, node.output))
    }

    fn visit_streamify(
        &mut self,
        node: &crate::compiler::graph::nodes::Streamify,
    ) -> Box<dyn std::any::Any> {
        Box::new(simple_propagation!(self, node.input, node.output))
    }

    fn visit_unzip(&mut self, node: &crate::compiler::graph::nodes::Unzip) -> Box<dyn std::any::Any> {
        Box::new(
            simple_propagation!(self, node.input[0], node.output1)
                || simple_propagation!(self, node.input[1], node.output2),
        )
    }

    fn visit_zip(&mut self, node: &crate::compiler::graph::nodes::Zip) -> Box<dyn std::any::Any> {
        if !self.size_map.contains_key(&node.input1) || !self.size_map.contains_key(&node.input2) {
            return Box::new(false);
        }
        if self.size_map.contains_key(&node.output[0]) {
            return Box::new(false);
        }
        let shape1 = self.size_map.get(&node.input1).unwrap().clone();
        let shape2 = self.size_map.get(&node.input2).unwrap().clone();
        assert!(shape1 == shape2);
        Box::new(
            node.output
                .iter()
                .map(|output| simple_propagation!(self, node.input1, *output))
                .collect::<Vec<_>>()
                .iter()
                .any(|result| *result),
        )
    }
}
