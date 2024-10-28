// This pass eliminates Zipped Channels from IR. 
// Zipped channels can result from Zip and Enumerate operations.
// Unzip is a todo.

use std::collections::HashMap;

use dam::channel::ChannelID;
use hop::hop::graph::{node_visitor::NodeVisitor, nodes::Node};

struct EliminateZips {
    id_map: HashMap<ChannelID, Vec<ChannelID>>
}

impl EliminateZips {
    fn run(nodes: Vec<Box<dyn Node>>) -> Vec<Box<dyn Node>> {
        let mut visitor = EliminateZips {
            id_map: HashMap::new()
        };

        // Build map from old channel IDs to now IDs.
        nodes.iter().for_each(|node| {
            node.accept(&mut visitor);
        });

        // Filter out nodes that are zip, unzip.
        let mut nodes: Vec<_> = nodes.into_iter().filter(|node| {
            // Element instanceof Zip
            if let Some(zip) = node.as_any().downcast_ref::<hop::hop::graph::nodes::Zip>() {
                return false;
            } 
            if let Some(_) = node.as_any().downcast_ref::<hop::hop::graph::nodes::Unzip>() {
                return false;
            }
            return true;
        }).collect();
        
        // Rewrite targets and sources to account for removed zip, unzip nodes.
        nodes.iter_mut().for_each(|node| {
            // Rewrite targets
            let old_output = node.get_outputs()[0];
            if visitor.id_map.contains_key(&old_output) {
                let new_outputs = visitor.id_map.get(&old_output).unwrap();
                node.rewrite_target(old_output, new_outputs.clone());
            }
            
            // Rewrite sources
            let old_inputs = node.get_inputs()[0];
            if visitor.id_map.contains_key(&old_inputs) {
                let new_inputs = visitor.id_map.get(&old_inputs).unwrap();
                node.rewrite_source(old_inputs, new_inputs.clone());
            }
        });

        nodes
    }
}

impl NodeVisitor for EliminateZips {
    fn visit_accum(&mut self, node: &hop::hop::graph::nodes::Accum) {
        return;
    }

    fn visit_bufferize(&mut self, node: &hop::hop::graph::nodes::Bufferize) {
        return;
    }

    fn visit_enumerate(&mut self, node: &hop::hop::graph::nodes::Enumerate) {
        // We currently only support enumerating a singular Value.
        // No hierarchical constructs like Zip(Enumerate(xy)) are supported.

        let old_output = node.output[0];
        let new_ids = vec![ChannelID::new(), ChannelID::new()];
        self.id_map.insert(old_output, new_ids);
    }

    fn visit_flatmap(&mut self, node: &hop::hop::graph::nodes::FlatMap) {
        return;
    }

    fn visit_flatten(&mut self, node: &hop::hop::graph::nodes::Flatten) {
        return;
    }

    fn visit_fnblock(&mut self, node: &hop::hop::graph::nodes::FnBlock) {
        return;
    }

    fn visit_map(&mut self, node: &hop::hop::graph::nodes::Map) {
        return;
    }

    fn visit_partition(&mut self, node: &hop::hop::graph::nodes::Partition) {
        return;
    }

    fn visit_promote(&mut self, node: &hop::hop::graph::nodes::Promote) {
        return;
    }

    fn visit_reassemble(&mut self, node: &hop::hop::graph::nodes::Reassemble) {
        return;
    }

    fn visit_repeat(&mut self, node: &hop::hop::graph::nodes::Repeat) {
        return;
    }

    fn visit_reshape(&mut self, node: &hop::hop::graph::nodes::Reshape) {
        return;
    }

    fn visit_scan(&mut self, node: &hop::hop::graph::nodes::Scan) {
        return;
    }

    fn visit_unzip(&mut self, node: &hop::hop::graph::nodes::Unzip) {
        todo!("No eliminate for unzip implemented yet.");
    }

    fn visit_zip(&mut self, node: &hop::hop::graph::nodes::Zip) {
        // We currently only support zipping two channels.
        // No hierarchical zipping.
        let old_output = node.output[0];
        let new_ids = vec![ChannelID::new(), ChannelID::new()];
        self.id_map.insert(old_output, new_ids);
    }
}

#[cfg(test)]
pub mod test {
    use dam::{simulation::ProgramBuilder, utility_contexts::GeneratorContext};
    use hop::{hop::{function::{Function, Operation, Value}, graph::{nodes::Node, program_graph_2::ProgramGraph}}, primitives::elem::Elem};

    pub fn run_pass() -> Vec<Box<dyn Node>> {
        // Build a program graph with a zip node and an enumerate node.
        
        let mut ctx = ProgramBuilder::default();
        let mut pgm = ProgramGraph::new();

        // A = 0..10 
        // B = 0..10
        // C = zip(A, B)
        // D = map(A, B; a+b)
        // E = enumerate(D)        
        // F = map(A, B; a+b)

        let (gen_a, in_c_1) = ctx.unbounded();
        let (gen_b, in_c_2) = ctx.unbounded();
        let (out_c, in_d) = ctx.unbounded();
        let (out_d, in_f) = ctx.unbounded();
        let (out_f, in_e) = ctx.unbounded();
        let (out_e, in_check) = ctx.unbounded();

        ctx.add_child(GeneratorContext::new( || {
                (0..100024i32)
                    .map(|x| Elem::Val(Value::Int(x)))
                    .chain(std::iter::once(Elem::Stop(1)))
            },
            gen_a,
        ));

        ctx.add_child(GeneratorContext::new( || {
            (0..100024i32)
                .map(|x| Elem::Val(Value::Int(x)))
                .chain(std::iter::once(Elem::Stop(1)))
            },
            gen_b,
        ));

        let add = Function::<2, 1> {
            operations: vec![
                (Operation::Add(Box::new(Operation::Variable(0)), Box::new(Operation::Variable(1))), 0),
            ]
        };

        let zip_node = pgm.add_zip_node::<usize>(in_c_1, in_c_2, out_c);
        let map_node = pgm.add_map_node(in_d, out_d, add.clone());
        let enumerate_node = pgm.add_enumerate_node(in_f, out_f, 0);
        let map_node_2 = pgm.add_map_node(in_e, out_e, add);

        let nodes = pgm.nodes;
        let nodes = super::EliminateZips::run(nodes);

        // Only these nodes should be left.
        let map1 = nodes[0].as_any().downcast_ref::<hop::hop::graph::nodes::Map>().unwrap();
        let enumerate = nodes[1].as_any().downcast_ref::<hop::hop::graph::nodes::Enumerate>().unwrap();
        let map2 = nodes[2].as_any().downcast_ref::<hop::hop::graph::nodes::Map>().unwrap();
        
        // Outputs should be connected to each other.
        assert!(map1.get_outputs() == enumerate.get_inputs());
        assert!(enumerate.get_outputs() == map2.get_inputs());

        dbg!(&nodes);
        nodes
    }

    #[test]
    fn test_eliminate_zips() {
        run_pass();
    }

}