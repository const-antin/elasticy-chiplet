use std::collections::HashMap;

use dam::{channel::ChannelID, types::DAMType};
use hop::hop::graph::node_visitor::NodeVisitor;
use hop::hop::graph::program_graph_2::*;
use hop::hop::graph::nodes::*;
use hop::hop::graph::program_graph_2::ProgramGraph;

struct Lowered {
    channel_id_to_number: HashMap<ChannelID, usize>,
}

impl NodeVisitor for Lowered {
    fn visit_accum(&mut self, accum: &Accum) {
        todo!()
    }
    
    fn visit_bufferize(&mut self, node: &Bufferize) {
        todo!()
    }
    
    fn visit_enumerate(&mut self, node: &Enumerate) {
        todo!()
    }
    
    fn visit_flatmap(&mut self, node: &FlatMap) {
        todo!()
    }
    
    fn visit_flatten(&mut self, node: &Flatten) {
        todo!()
    }
    
    fn visit_fnblock(&mut self, node: &FnBlock) {
        todo!()
    }
    
    fn visit_map(&mut self, node: &Map) {
        dbg!(node);
        todo!()
    }
    
    fn visit_partition(&mut self, node: &Partition) {
        todo!()
    }
    
    fn visit_promote(&mut self, node: &Promote) {
        todo!()
    }
    
    fn visit_reassemble(&mut self, node: &Reassemble) {
        todo!()
    }
    
    fn visit_repeat(&mut self, node: &Repeat) {
        todo!()
    }
    
    fn visit_reshape(&mut self, node: &Reshape) {
        todo!()
    }
    
    fn visit_scan(&mut self, node: &Scan) {
        todo!()
    }
    
    fn visit_unzip(&mut self, node: &Unzip) {
        todo!()
    }
    
    fn visit_zip(&mut self, node: &Zip) {
        node.accept(self);
        todo!()
    }

    
}

impl Lowered {
    fn new() -> Self {
        Lowered {channel_id_to_number: HashMap::new()}
    }

    fn register_channel_id(&mut self, channel_id: &ChannelID) -> usize {
        let len = self.channel_id_to_number.len();
        *self.channel_id_to_number.entry(channel_id.clone()).or_insert(len)
    }

    fn get_sender(&mut self, channel_id: &ChannelID) -> usize {
        self.register_channel_id(channel_id)
    }

    pub fn lower_hop_to_hwsim(&mut self, graph: &ProgramGraph) {
        graph.nodes.iter().for_each(|node| self.lower_hop_node(node));
    }
    
    fn lower_hop_node(&mut self, node: &Box<dyn Node>) {
        // Check which node is passed as an argument and call the corresponding function
        node.accept(self);
    }
}

#[cfg(test)]
mod tests {
    use dam::utility_contexts::{CheckerContext, GeneratorContext};
    use hop::{hop::{function::{Operation, StaticArray, Value}, graph::program_graph_2::ProgramGraph}, primitives::elem::Elem};
    use dam::simulation::ProgramBuilder;
    use hop::hop::function::Function;

    use crate::hop_lower::Lowered;
    

    #[test]
    fn hop_lower_test() {
        let mut ctx = ProgramBuilder::default();
    
        let (in0_snd, in0_rcv) = ctx.unbounded();
        let (in1_snd, in1_rcv) = ctx.unbounded();

        let (inner_snd, inner_rcv) = ctx.unbounded();

        let (out_snd, out_rcv) = ctx.unbounded();
    
        let mut pgm = ProgramGraph::new();
    
        // My next program: 
        // x[0..10] ->
        //             Zip(x, y) -> Map((x, y) => x + y + 1) -> output
        // y[0..10] -> 

        for j in [in0_snd, in1_snd].into_iter() {
            ctx.add_child(GeneratorContext::new(
                || {
                    (0..100024i32)
                        .map(|x| Elem::Val(StaticArray {data: [Value::Int(x);1]}))
                        .chain(std::iter::once(Elem::Stop(1)))
                },
                j,
            ));
        }

        ctx.add_child(CheckerContext::new(
            || {
                (11..100035i32)
                    .map(|x| Elem::Val(StaticArray { data: [Value::Int(x);1] }))
                    .chain(std::iter::once(Elem::Stop(1)))
            },
            out_rcv,
        ));
    
        let add_fn = Function::<2, 1> {
            operations: vec![
                (Operation::Add(
                    Box::new(Operation::Add(
                        Box::new(Operation::Variable(0)), Box::new(Operation::Constant(Value::Int(1))),
                    )), 
                    Box::new(Operation::Variable(1))
                ), 0)
            ]
        };
    
        let zip_node = pgm.add_zip_node(in0_rcv, in1_rcv, inner_snd);

        // let map_node = pgm.add_map_node(inner_rcv, out_snd, add_fn);

        let mut lowered = Lowered::new();
        lowered.lower_hop_to_hwsim(&pgm);

        dbg!(pgm.nodes);
    }
}