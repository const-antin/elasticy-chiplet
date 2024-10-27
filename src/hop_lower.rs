use std::collections::{HashMap, HashSet};

use dam::{channel::ChannelID, types::DAMType};
use hop::hop::function::{Operation, Value};
use hop::hop::graph::node_visitor::NodeVisitor;
use hop::hop::graph::nodes::*;
use hop::hop::graph::program_graph_2::ProgramGraph;

use crate::alu::{ALUHwConfig, ALUOp, ALURtConfig, ALUInput};
use crate::pcu::PCUAccumConfig;
use crate::{pcu, pmu};
use crate::scalar::Scalar;

type PMU = usize; // TODO: This is just a filler. We need to define this properly

struct Lowered {
    nodes: Vec<Box<dyn Node>>,
    hop_channel_id_to_node: HashMap<ChannelID, usize>,
    pcus: Vec<pcu::PCU>,
    pmus: Vec<PMU>
}

impl NodeVisitor for Lowered {
    fn visit_accum(&mut self, accum: &Accum) {
        // Either just use Map and some filter that only triggers on a stop token
        // Or modify the PCU so that it can hold output until a stop token arrives


        // We still need a way to reset the accumulator on a stop token. 
        // Idea: passing stop tokens of right type always reset all accumulators? 
        
        let input_channel: ChannelID = accum.input.clone();
        let output_channel: ChannelID = accum.output.clone();

        let function = &accum.fold;
        
        assert!(function.operations.len() == 1);
        assert!(function.operations[0].0 == Operation::Add(Box::new(Operation::Variable(0)), Box::new(Operation::Variable(1))));

        let hw_pcu = pcu::HwConfig {
            alu_configs: vec![
                ALUHwConfig {
                    supported_ops: HashSet::from([ALUOp::ADD_I32])
                }],
            num_simd_lanes: 1,
            num_register_sets: 2,
            num_vector_input_ports: 2,
            num_vector_outputs: 1,
        };

        let rt_pcu = pcu::RtConfig {
            alu_configs: vec![ALURtConfig {
                    op: ALUOp::ADD_I32,
                    in_a: ALUInput::PREV(0),
                    in_b: ALUInput::NEXT(1),
                    target: 0
                }],
            dequeue_from_inputs: HashSet::from([0]),
            enqueue_to_outputs: HashSet::from([0]),
            hold_until_stop: Some(PCUAccumConfig {
                init: match accum.init_accum[0] {
                    Value::Int(x) => Scalar::I32(x),
                    Value::Float(x) => Scalar::FP32(x),
                    Value::UInt(x) => panic!("We don't support unsigned integers yet"),
                    
                },
                rank: accum.rank,
            }),
        };
    
        todo!("We need to implement this. This is a very important node.")
    }
    
    fn visit_bufferize(&mut self, node: &Bufferize) {
        todo!("We need to implement this. This is a very important node.")
    }
    
    fn visit_enumerate(&mut self, node: &Enumerate) {
        let hw_pcu = pcu::HwConfig {
            alu_configs: vec![
                ALUHwConfig {
                    supported_ops: HashSet::from([ALUOp::ADD_I32, ALUOp::MUL_I32])
                }],
            num_simd_lanes: 1,
            num_register_sets: 2,
            num_vector_input_ports: 2,
            num_vector_outputs: 1,
        };

        let rt_pcu = pcu::RtConfig {
            alu_configs: vec![ALURtConfig { 
                op: crate::alu::ALUOp::ADD_I32, 
                in_a: ALUInput::CONSTANT(Scalar::I32(1)),
                in_b: ALUInput::PREV(1),
                target: 1}],
            dequeue_from_inputs: HashSet::from([0]),
            enqueue_to_outputs: HashSet::from([0, 1]),
            hold_until_stop: None,
        };

        // Input[0]: Data to be enumerated
        // Output[0]: Data to be enumerated
        // Output[1]: Enumerate indices
    }
    
    fn visit_flatmap(&mut self, node: &FlatMap) {
        todo!("We need to implement this. This is a very important node.")
    }
    
    fn visit_flatten(&mut self, node: &Flatten) {
        todo!("Need to do this eventually. Naive attention does not require this, though.")
    }
    
    fn visit_fnblock(&mut self, node: &FnBlock) {
        todo!("We need to implement this. This is a very important node.")
    }
    
    fn visit_map(&mut self, node: &Map) {
        // The Input to this MUST be a Zip(Zip(...), Zip(...))
        // The Output of this MUST be a singular number (for now)
        
        let zip_id = self.hop_channel_id_to_node.get(&node.step_input).unwrap();
        let zip_node = self.nodes.get(*zip_id).unwrap().as_any().downcast_ref::<Zip>().unwrap();

        // Sources to the Map node
        let (input1, input2) = get_map_inputs(zip_node);

        // Destination of the Map node
        let output = node.output;

        let function = node.func.clone();

        assert_eq!(function.operations.len(), 1);
        let (op, output_idx) = function.operations.get(0).unwrap();
        assert_eq!(*output_idx, 0);

        let aluop = match op {
                    Operation::Add(_, _) => ALUOp::ADD_I32,
                    Operation::Mul(_, _) => ALUOp::MUL_I32,
                    Operation::Identity(_) => ALUOp::ID_A,
                    Operation::Constant(_) => todo!(),
                    Operation::Variable(_) => todo!(),
                };

        let hw_pcu = pcu::HwConfig {
            alu_configs: vec![
                ALUHwConfig {
                    supported_ops: HashSet::from([aluop])
                }],
            num_simd_lanes: 1,
            num_register_sets: 2,
            num_vector_input_ports: 2,
            num_vector_outputs: 1
        };

        let sw_pcu = pcu::RtConfig {
            alu_configs: vec![ALURtConfig {
                op: aluop,
                in_a: ALUInput::PREV(0),
                in_b: ALUInput::PREV(1),
                target: 0
            }],
            dequeue_from_inputs: HashSet::from([0, 1]),
            enqueue_to_outputs: HashSet::from([0]),
            hold_until_stop: None,
        };

        fn get_map_inputs(zipnode: &Zip) -> (ChannelID, ChannelID) {
            (zipnode.input1, zipnode.input2)
        }
    }
    
    fn visit_partition(&mut self, node: &Partition) {
        todo!("Need to do this eventually. Naive attention does not require this, though.")
    }
    
    fn visit_promote(&mut self, node: &Promote) {
        todo!("We need to implement this. This is a very important node.")
    }
    
    fn visit_reassemble(&mut self, node: &Reassemble) {
        todo!("Need to do this eventually. Naive attention does not require this, though.")
    }
    
    fn visit_repeat(&mut self, node: &Repeat) {
        todo!("We actually need to implement this. This is a very important node.")
        // Implement this in a switch node, I think
    }
    
    fn visit_reshape(&mut self, node: &Reshape) {
        todo!("Need to do this eventually. Naive attention does not require this, though.")
    }
    
    fn visit_scan(&mut self, node: &Scan) {
        todo!("Need to do this eventually. Naive attention does not require this, though.")
    }
    
    fn visit_unzip(&mut self, node: &Unzip) {
        // Just register those streams as unzipped streams
        todo!("Need to do this eventually. Naive attention does not require this, though.");
    }
    
    fn visit_zip(&mut self, node: &Zip) {
        return;
    }

    
}

impl Lowered {
    fn new(nodes: Vec<Box<dyn Node>>) -> Self {
        Lowered {nodes, hop_channel_id_to_node: HashMap::new(), pcus: Vec::new(), pmus: Vec::new()}
    }

    fn register_channel_id(&mut self, channel_id: &ChannelID) -> usize {
        let len = self.hop_channel_id_to_node.len();
        *self.hop_channel_id_to_node.entry(channel_id.clone()).or_insert(len)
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
    use hop::{hop::{accum, function::{Operation, StaticArray, Value}, graph::program_graph_2::ProgramGraph}, primitives::elem::Elem};
    use dam::simulation::ProgramBuilder;
    use hop::hop::function::Function;

    use crate::hop_lower::Lowered;

    #[test]
    fn hop_lower_test() {
        let mut ctx = ProgramBuilder::default();
    
        let (in_snd, in_rcv) = ctx.unbounded();
        let (out_snd, out_rcv) = ctx.unbounded();
    
        let mut pgm = ProgramGraph::new();
    
        ctx.add_child(GeneratorContext::new(
            || {
                (0..100024i32)
                    .map(|x| Elem::Val(StaticArray {data: [Value::Int(x);1]}))
                    .chain(std::iter::once(Elem::Stop(1)))
            },
            in_snd,
        ));
        ctx.add_child(CheckerContext::new(
            || {
                std::iter::once((10..100034i32)
                    .into_iter()
                    .sum::<i32>())
                    .map(|x| Elem::Val(StaticArray { data: [Value::Int(x);1] }))
                    .chain(std::iter::once(Elem::Stop(1)))
            },
            out_rcv,
        ));
    
        let mul = Function {
            operations: vec![
                (Operation::Mul(Box::new(Operation::Variable(0)), Box::new(Operation::Constant(Value::Int(1)))), 0)
            ]
        };
    
        let (add_snd, mul_rcv) = ctx.unbounded();

        let map_node = pgm.add_map_node(in_rcv, add_snd, mul);
        ctx.add_child(map_node); 

        
        let accum = Function {
            operations: vec![
                (Operation::Add(Box::new(Operation::Variable(0)), Box::new(Operation::Variable(1))), 0)
            ]
        };

        let init = Function {
            operations: vec![
                (Operation::Constant(Value::Int(0)), 0)
            ]
        };

        let accum_node = pgm.add_accum_node::<usize, 1, 1, 2>(mul_rcv, out_snd, accum, init, 0);

        ctx.add_child(accum_node);

        dbg!(&pgm.nodes);

        let mut lowered = Lowered::new(pgm.nodes);
    }
}