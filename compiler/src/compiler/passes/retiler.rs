use std::collections::HashMap;

use dam::channel::ChannelID;

use crate::compiler::graph::{
    function,
    node_visitor::NodeVisitor,
    nodes::{self},
};

use nodes::Node;

// channel_id_map maps from non-parallelized channel IDs to a vector of parallelized channel IDs.
struct Retiler {
    par_factor: usize,
    channel_id_map: HashMap<ChannelID, Vec<ChannelID>>,
}

impl Retiler {
    pub fn new(par_factor: usize) -> Self {
        Retiler {
            par_factor,
            channel_id_map: HashMap::new(),
        }
    }

    fn get_new_assignment(&mut self, old: &ChannelID) -> Vec<ChannelID> {
        if let Some(new_channels) = self.channel_id_map.get(old) {
            new_channels.clone()
        } else {
            let new_channels: Vec<ChannelID> =
                (0..self.par_factor).map(|_| ChannelID::new()).collect();
            self.channel_id_map
                .insert(old.clone(), new_channels.clone());
            new_channels
        }
    }

    fn clone_to_par_factor<T: Node + Clone>(
        &mut self,
        factor: usize,
        node: &T,
    ) -> Vec<Box<dyn Node>> {
        let old_inputs = node.get_inputs();
        let old_outputs = node.get_outputs();

        let new_inputs = old_inputs
            .iter()
            .map(|input| (input, self.get_new_assignment(input)))
            .collect::<Vec<_>>();
        let new_outputs = old_outputs
            .iter()
            .map(|output| (output, self.get_new_assignment(output)))
            .collect::<Vec<_>>();

        let ret = (0..factor)
            .map(|i| {
                let mut new_node = node.clone();

                let input_rewrite = new_inputs
                    .iter()
                    .map(|(old, new)| (**old, new[i]))
                    .collect::<Vec<_>>();
                let output_rewrite = new_outputs
                    .iter()
                    .map(|(old, new)| (**old, new[i]))
                    .collect::<Vec<_>>();

                input_rewrite.iter().for_each(|(old, new)| {
                    new_node.rewrite_source(*old, vec![*new]);
                });
                output_rewrite.iter().for_each(|(old, new)| {
                    new_node.rewrite_target(*old, vec![*new]);
                });
                Box::new(new_node) as Box<dyn Node>
            })
            .collect::<Vec<_>>();
        ret
    }

    fn retile_matmul(&mut self, node: &nodes::Map) -> Vec<Box<dyn Node>> {
        let mut node = node.clone();
        let _input_rewrite = node
            .inputs
            .iter()
            .map(|old_input| (*old_input, self.get_new_assignment(old_input)))
            .collect::<Vec<_>>();
        let _output_rewrite =
            node.rewrite_target(node.output, self.get_new_assignment(&node.output));

        return vec![Box::new(node) as Box<dyn Node>];
    }

    fn retile_matmul_t(&mut self, node: &nodes::Map) -> Vec<Box<dyn Node>> {
        let mut a = vec![];
        a.push(self.get_new_assignment(&node.inputs[0]));
        (1..self.par_factor).for_each(|i| {
            a.push(vec![]);
            (0..self.par_factor).for_each(|_| {
                a[i].push(ChannelID::new());
            });
        });

        let mut b = vec![];
        (0..self.par_factor - 1).for_each(|i| {
            b.push(vec![]);
            (0..self.par_factor).for_each(|_| {
                b[i].push(ChannelID::new());
            });
        });
        b.push(self.get_new_assignment(&node.inputs[1]));

        let outputs = self.get_new_assignment(&node.output);
        println!("Outputs new assignment: {:?}", outputs);
        let mut nodes = vec![];

        for row in 0..self.par_factor {
            let mut psums_inner = (0..self.par_factor - 1)
                .map(|_| ChannelID::new())
                .collect::<Vec<_>>();
            psums_inner.push(outputs[row]);

            for col in 0..self.par_factor {
                let mm_this = nodes::MatmulT::new(
                    a[row][col],
                    if row == self.par_factor - 1 {
                        None
                    } else {
                        Some(a[row + 1][col])
                    },
                    if col == 0 {
                        None
                    } else {
                        Some(psums_inner[col - 1])
                    },
                    psums_inner[col],
                    b[row][col],
                    if row == 0 {
                        None
                    } else {
                        Some(b[row - 1][col])
                    },
                    row,
                    self.par_factor,
                    if row == self.par_factor - 1 && col == self.par_factor - 1 {
                        true
                    } else {
                        false
                    },
                );
                nodes.push(Box::new(mm_this) as Box<dyn Node>);
            }
        }

        nodes
    }
}

impl NodeVisitor for Retiler {
    fn visit_address_reader(&mut self, node: &nodes::AddressReader) -> Box<dyn std::any::Any> {
        let new_outputs = self.get_new_assignment(&node.output);
        // let new_node = if node.data.is_some() {
        //     nodes::AddressReader::new_with_data(
        //         node.input,
        //         new_outputs,
        //         node.data.as_ref().unwrap().clone(),
        //         node.dtype,
        //     )
        // } else {
        //     nodes::AddressReader::new(node.input, new_outputs, node.dtype)
        // };

        Box::new(vec![Box::new(nodes::AddressReader::new(
            node.input,
            new_outputs[0],
            0, // file_path_id placeholder
            node.dtype,
        )) as Box<dyn Node>])
    }

    fn visit_address_writer(&mut self, node: &nodes::AddressWriter) -> Box<dyn std::any::Any> {
        let new_inputs = self.get_new_assignment(&node.inputs[0]);
        let new_node = nodes::AddressWriter::new(
            new_inputs,
            node.output,
            node.tensor_shape_tiled.clone(),
            node.dtype,
        );
        Box::new(vec![Box::new(new_node) as Box<dyn Node>])
    }

    fn visit_accum(&mut self, node: &nodes::Accum) -> Box<dyn std::any::Any> {
        Box::new(self.clone_to_par_factor(self.par_factor, node))
    }

    fn visit_accum_retile(&mut self, node: &nodes::AccumRetile) -> Box<dyn std::any::Any> {
        Box::new(self.clone_to_par_factor(self.par_factor, node))
    }

    fn visit_broadcast(&mut self, node: &nodes::Broadcast) -> Box<dyn std::any::Any> {
        Box::new(self.clone_to_par_factor(self.par_factor, node))
    }

    fn visit_bufferize(&mut self, node: &nodes::Bufferize) -> Box<dyn std::any::Any> {
        Box::new(self.clone_to_par_factor(self.par_factor, node))
    }

    fn visit_concatenate(&mut self, node: &nodes::Concatenate) -> Box<dyn std::any::Any> {
        Box::new(self.clone_to_par_factor(self.par_factor, node))
    }

    fn visit_enumerate(&mut self, node: &nodes::Enumerate) -> Box<dyn std::any::Any> {
        Box::new(self.clone_to_par_factor(self.par_factor, node))
    }

    fn visit_filter(&mut self, node: &nodes::Filter) -> Box<dyn std::any::Any> {
        Box::new(self.clone_to_par_factor(self.par_factor, node))
    }

    fn visit_flatmap(&mut self, node: &nodes::FlatMap) -> Box<dyn std::any::Any> {
        Box::new(self.clone_to_par_factor(self.par_factor, node))
    }

    fn visit_flatten(&mut self, node: &nodes::Flatten) -> Box<dyn std::any::Any> {
        Box::new(self.clone_to_par_factor(self.par_factor, node))
    }

    fn visit_fnblock(&mut self, _node: &nodes::FnBlock) -> Box<dyn std::any::Any> {
        todo!("Retiler does not support FnBlock nodes yet");
    }

    fn visit_map(&mut self, node: &nodes::Map) -> Box<dyn std::any::Any> {
        // Temporary restrictions:
        assert_eq!(
            node.func.operations.len(),
            1,
            "Retiler currently only supports Map nodes with a single operation."
        );

        match node.func.operations[0].0 {
            function::Operation::Matmul(_, _) => Box::new(self.retile_matmul(node)),
            function::Operation::MatmulT(_, _) => Box::new(self.retile_matmul_t(node)),
            _ => {
                // Element-Wise Standard Case
                Box::new(self.clone_to_par_factor(self.par_factor, node))
            }
        }
    }

    fn visit_parallelize(&mut self, node: &nodes::Parallelize) -> Box<dyn std::any::Any> {
        Box::new(self.clone_to_par_factor(self.par_factor, node))
    }

    fn visit_parallelism_rescale(&mut self, node: &nodes::ParallelismRescale) -> Box<dyn std::any::Any> {
        Box::new(self.clone_to_par_factor(self.par_factor, node))
    }

    fn visit_shuffle(&mut self, node: &nodes::Shuffle) -> Box<dyn std::any::Any> { Box::new(self.clone_to_par_factor(self.par_factor, node)) }

    fn visit_partition(&mut self, node: &nodes::Partition) -> Box<dyn std::any::Any> {
        Box::new(self.clone_to_par_factor(self.par_factor, node))
    }

    fn visit_promote(&mut self, node: &nodes::Promote) -> Box<dyn std::any::Any> {
        Box::new(self.clone_to_par_factor(self.par_factor, node))
    }

    fn visit_reassemble(&mut self, node: &nodes::Reassemble) -> Box<dyn std::any::Any> {
        Box::new(self.clone_to_par_factor(self.par_factor, node))
    }

    fn visit_repeat(&mut self, node: &nodes::Repeat) -> Box<dyn std::any::Any> {
        Box::new(self.clone_to_par_factor(self.par_factor, node))
    }

    fn visit_repeat_ref(&mut self, node: &nodes::RepeatRef) -> Box<dyn std::any::Any> {
        Box::new(self.clone_to_par_factor(self.par_factor, node))
    }

    fn visit_repeat_static(&mut self, node: &nodes::RepeatStatic) -> Box<dyn std::any::Any> {
        Box::new(self.clone_to_par_factor(self.par_factor, node))
    }

    fn visit_reshape(&mut self, _node: &nodes::Reshape) -> Box<dyn std::any::Any> {
        todo!("Give this reshape some thought, Retiler does not support Reshape nodes yet");
    }

    fn visit_scan(&mut self, _node: &nodes::Scan) -> Box<dyn std::any::Any> {
        // This becomes a blelloch scan.
        todo!("Retiler does not support Scan nodes yet");
    }

    fn visit_streamify(&mut self, _node: &nodes::Streamify) -> Box<dyn std::any::Any> {
        panic!("Retiler does not support Streamify nodes. They should have been eliminated in an earlier pass.");
    }

    fn visit_unzip(&mut self, _node: &nodes::Unzip) -> Box<dyn std::any::Any> {
        panic!("Retiler does not support Unzip nodes. They should have been eliminated in an earlier pass.");
    }

    fn visit_zip(&mut self, _node: &nodes::Zip) -> Box<dyn std::any::Any> {
        panic!("Retiler does not support Zip nodes. They should have been eliminated in an earlier pass.");
    }
}

pub fn retile(graph: Vec<Box<dyn Node>>, par_factor: usize) -> Vec<Box<dyn Node>> {
    if par_factor == 1 {
        return graph;
    }

    let mut retiler = Retiler::new(par_factor);

    let retiled_graph: Vec<Box<dyn Node>> = graph
        .iter()
        .flat_map(|n| {
            let result = n.accept(&mut retiler);

            result
                .downcast::<Vec<Box<dyn Node>>>()
                .unwrap_or_else(|e| {
                    panic!("Retiler did not return a Vec<Box<dyn Node>>: {e:?}");
                })
                .into_iter()
        })
        .collect::<Vec<_>>();

    retiled_graph
}

#[cfg(test)]
pub mod test {
    use std::collections::HashMap;

    use dam::simulation::ProgramBuilder;

    use crate::{
        compiler::{
            dot::graph_dot,
            graph::function::{self, ValueType},
            passes::{
                eliminate_promote_flatmap::EliminatePromoteFlatMap,
                eliminate_streamify::EliminateStreamify, eliminate_views::EliminateViews,
                eliminate_zip::EliminateZips, push_concat::PushConcat, retiler::retile,
                rewrite_flatmap::RewriteFlatmap, run_all_passes,
            },
            scalar::Scalar,
        },
        run_sim,
    };

    #[test]
    fn test_retile_el_mul_add() {
        let mut builder = crate::test::testbench_utils::utils::TestbenchConstructor::new();

        let a = builder.new_input();
        let b = builder.new_input();
        let c = builder.new_input();

        let z = builder.mul(a, b);
        let z2 = builder.add(z, c);

        let _gets = builder.new_output(z2);

        graph_dot::DotGenerator::write_dot_graph(
            &builder.nodes,
            None,
            "before_retile_graph.dot",
            false,
        );
        let retiled = retile(builder.nodes, 2);
        graph_dot::DotGenerator::write_dot_graph(&retiled, None, "after_retile_graph.dot", false);

        // Check that each mul node is connected to an add node
        let mul_nodes: Vec<_> = retiled
            .iter()
            .filter(|node| {
                if let Some(map_node) = node
                    .as_any()
                    .downcast_ref::<crate::compiler::graph::nodes::Map>()
                {
                    // Check if this is a multiplication operation
                    map_node
                        .func
                        .operations
                        .iter()
                        .any(|(op, _)| matches!(op, function::Operation::Mul(_, _)))
                } else {
                    false
                }
            })
            .collect();

        let add_nodes: Vec<_> = retiled
            .iter()
            .filter(|node| {
                if let Some(map_node) = node
                    .as_any()
                    .downcast_ref::<crate::compiler::graph::nodes::Map>()
                {
                    // Check if this is an addition operation
                    map_node
                        .func
                        .operations
                        .iter()
                        .any(|(op, _)| matches!(op, function::Operation::Add(_, _)))
                } else {
                    false
                }
            })
            .collect();

        // For each mul node, check if its output connects to an add node's input
        for mul_node in &mul_nodes {
            let mul_outputs = mul_node.get_outputs();
            let mut connected_to_add = false;

            for add_node in &add_nodes {
                let add_inputs = add_node.get_inputs();
                for mul_output in &mul_outputs {
                    if add_inputs.contains(mul_output) {
                        connected_to_add = true;
                        break;
                    }
                }
                if connected_to_add {
                    break;
                }
            }

            assert!(
                connected_to_add,
                "Mul node {:?} is not connected to any add node",
                mul_node
            );
        }

        println!("{retiled:?}");
    }

    #[test]
    fn test_retile_axtpy() {
        let mut builder = crate::test::testbench_utils::utils::TestbenchConstructor::new();

        let a = builder.new_input();
        let x = builder.new_input();
        let y = builder.new_input();

        let res = builder.kernel_axtpy(a, x, y, 3, 4, 5, Scalar::I32(0), ValueType::Float);

        let _gets = builder.new_output(res);

        let prior_passes = [
            EliminateZips::run,
            EliminateStreamify::run,
            EliminateViews::run,
            PushConcat::run,
            RewriteFlatmap::run,
            EliminatePromoteFlatMap::run,
        ];

        let nodes = prior_passes
            .iter()
            .fold(builder.nodes, |nodes, pass| pass(nodes));

        let edge_annotations = nodes
            .iter()
            .flat_map(|node| {
                let a = node
                    .get_inputs()
                    .iter()
                    .enumerate()
                    .map(|(port, channelid)| {
                        let text = format!("{:?} (Input Port {})", channelid, port);
                        (channelid.clone(), text)
                    })
                    .collect::<Vec<_>>();
                let b = node
                    .get_outputs()
                    .iter()
                    .enumerate()
                    .map(|(port, channelid)| {
                        let text = format!("{:?} (Output Port {})", channelid, port);
                        (channelid.clone(), text)
                    })
                    .collect::<Vec<_>>();
                a.into_iter().chain(b.into_iter()).collect::<Vec<_>>()
            })
            .collect::<HashMap<_, _>>();

        graph_dot::DotGenerator::write_dot_graph(
            &nodes,
            Some(&edge_annotations),
            "before_retile_graph.dot",
            false,
        );

        let retiled = retile(nodes, 4);

        use crate::compiler::dot::graph_dot;

        let edge_annotations = retiled
            .iter()
            .flat_map(|node| {
                let a = node
                    .get_inputs()
                    .iter()
                    .enumerate()
                    .map(|(port, channelid)| {
                        let text = format!("{:?} (Input Port {})", channelid, port);
                        (channelid.clone(), text)
                    })
                    .collect::<Vec<_>>();
                let b = node
                    .get_outputs()
                    .iter()
                    .enumerate()
                    .map(|(port, channelid)| {
                        let text = format!("{:?} (Output Port {})", channelid, port);
                        (channelid.clone(), text)
                    })
                    .collect::<Vec<_>>();
                a.into_iter().chain(b.into_iter()).collect::<Vec<_>>()
            })
            .collect::<HashMap<_, _>>();

        graph_dot::DotGenerator::write_dot_graph(
            &retiled,
            Some(&edge_annotations),
            "after_retile_graph.dot",
            false,
        );

        println!("{retiled:?}");
    }

    #[test]
    fn test_retile_matmul_t() {
        let mut builder = crate::test::testbench_utils::utils::TestbenchConstructor::new();

        let par_factor = 16;
        let tile_size = 1;

        let a = ndarray::Array::from_shape_fn(
            (1, par_factor, par_factor, tile_size, tile_size),
            |(_, i, j, k, l)| (i + 1) as f32 * (j + 1) as f32 * (k + 1) as f32 * (l + 1) as f32,
        )
        .into_dyn();
        let x = ndarray::Array::from_shape_fn(
            (1, par_factor, par_factor, tile_size, tile_size),
            |(_, i, j, k, l)| (1 * i) as f32 + (2 * j) as f32 + (3 * k) as f32 + (4 * l) as f32,
        )
        .into_dyn();

        let a = builder.new_input_from_tensor_fp32(a);
        let x = builder.new_input_from_tensor_fp32(x);

        let res = builder.matmul_t(a, x, ValueType::Float);

        let _gets = builder.new_output(res);

        let pgm = ProgramBuilder::default();

        let (pgm, _input_appendices, input_channels, output_channels) =
            run_all_passes(builder.nodes, pgm, tile_size, par_factor, Some("."));

        assert_eq!(input_channels.len(), 0);
        assert_eq!(output_channels.len(), 0);

        let dot_string = run_sim!(pgm);
        use std::fs::write;
        write("retile_matmul_t_hardware.dot", dot_string).unwrap();
    }
}
