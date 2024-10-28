use std::collections::{HashMap, HashSet};

use dam::channel::{ChannelID, Receiver, Sender};
use dam::simulation::ProgramBuilder;
use hop::hop::function::{Operation, Value};
use hop::hop::graph::node_visitor::NodeVisitor;
use hop::hop::graph::nodes::*;

use crate::alu::{ALUHwConfig, ALUOp, ALURtConfig, ALUInput};
use crate::pcu::{PCUAccumConfig, PCUData};
use crate::{pcu, pmu};
use crate::scalar::Scalar;

type PMU = usize; // TODO: This is just a filler. We need to define this properly


// 1. Idea: Build all Channels <of type Value> and then instantiate the nodes later. 
struct Lowered {
    senders: HashMap<ChannelID, Sender<PCUData>>, // Note: The ChannelID is not Sender.ChannelID, but the ChannelID of the channel in the IR
    receivers: HashMap<ChannelID, Receiver<PCUData>>,  // Note: The ChannelID is not Receiver.ChannelID, but the ChannelID of the channel in the IR
    
    pcus: Vec<pcu::PCU>,
    pmus: Vec<PMU>
}

impl NodeVisitor for Lowered {
    fn visit_accum(&mut self, accum: &Accum) {
        // Either just use Map and some filter that only triggers on a stop token
        // Or modify the PCU so that it can hold output until a stop token arrives


        // We still need a way to reset the accumulator on a stop token. 
        // Idea: passing stop tokens of right type always reset all accumulators? 
        let function = &accum.fold;
        
        assert!(function.operations.len() == 1);
        assert!(function.operations[0].0 == Operation::Add(Box::new(Operation::Variable(0)), Box::new(Operation::Variable(1))));

        let hw_pcu = pcu::HwConfig {
            alu_configs: vec![
                ALUHwConfig {
                    supported_ops: HashSet::from([ALUOp::ADD_I32])
                }],
            num_simd_lanes: 2,
            num_register_sets: 2,
            num_vector_input_ports: 2,
            num_vector_outputs: 2,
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
            num_vector_outputs: 2,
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

        let inputs = node.get_inputs().iter().map(|i| self.receivers.remove(i).unwrap()).collect::<Vec<_>>();
        let outputs = node.get_outputs().iter().map(|o| self.senders.remove(o).unwrap()).collect::<Vec<_>>();

        let pcu = pcu::PCU::new(hw_pcu, rt_pcu, inputs, outputs);
        self.pcus.push(pcu);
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
        // Destination of the Map node
        const SIMD: usize = 1;

        let function = node.func.clone();

        assert_eq!(function.operations.len(), 1);
        let (op, output_idx) = function.operations.get(0).unwrap();
        assert_eq!(*output_idx, 0);

        let aluop = match op {
                    Operation::Add(_, _) => ALUOp::ADD_I32,
                    Operation::Mul(_, _) => ALUOp::MUL_I32,
                    Operation::Identity(_) => todo!(),
                    Operation::Constant(_) => todo!(),
                    Operation::Variable(_) => todo!(),
                };

        let hw_pcu = pcu::HwConfig {
            alu_configs: vec![
                ALUHwConfig {
                    supported_ops: HashSet::from([aluop])
                }],
            num_simd_lanes: SIMD,
            num_register_sets: function.n_inputs,
            num_vector_input_ports: function.n_inputs,
            num_vector_outputs: function.n_outputs
        };

        let rt_pcu = pcu::RtConfig {
            alu_configs: vec![ALURtConfig {
                op: aluop,
                in_a: ALUInput::PREV(0),
                in_b: ALUInput::PREV(1),
                target: 0
            }],
            dequeue_from_inputs: (0..function.n_inputs).collect::<HashSet<_>>(),
            enqueue_to_outputs: (0..function.n_outputs).collect::<HashSet<_>>(),
            hold_until_stop: None,
        };

        dbg!(&self.receivers.iter().map(|(k, v)| k).collect::<Vec<_>>());
        let inputs = node.get_inputs().iter().map(|i| self.receivers.remove(i).unwrap()).collect::<Vec<_>>();
        let outputs = node.get_outputs().iter().map(|o| self.senders.remove(o).unwrap()).collect::<Vec<_>>();

        let pcu = pcu::PCU::new(hw_pcu, rt_pcu, inputs, outputs);
        self.pcus.push(pcu);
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
        panic!("Unzip nodes should not be present in the graph. The pass eliminate_zip_nodes should have removed them.");
    }
    
    fn visit_zip(&mut self, node: &Zip) {
        panic!("Zip nodes should not be present in the graph. The pass eliminate_zip_nodes should have removed them.");
    }

    
}

impl Lowered {
    fn new(nodes: Vec<Box<dyn Node>>, pgm: &mut ProgramBuilder) -> (Self, HashMap<ChannelID, Sender<PCUData>>, HashMap<ChannelID, Receiver<PCUData>>) {
        
        // Construct all channels.
        let (mut senders, mut receivers) = Lowered::init_channels(&nodes, pgm);
        
        let all_input_ids: HashSet<_> = nodes.iter().flat_map(|n| n.get_inputs()).collect(); // All channels that are not in the output of any node
        let all_output_ids: HashSet<_> = nodes.iter().flat_map(|n| n.get_outputs()).collect(); // All channels that are not in the input of any node
        
        let external_input_ids: HashSet<_> = all_input_ids.iter().filter(|c| !all_output_ids.contains(c)).map(|c| c.clone()).collect();
        let external_output_ids: HashSet<_> = all_output_ids.iter().filter(|c| !all_input_ids.contains(c)).map(|c| c.clone()).collect();

        let external_inputs: HashMap<_, _> = external_input_ids.iter().map(|c| (c.clone(), senders.remove(c).unwrap())).collect();
        let external_outputs: HashMap<_, _> = external_output_ids.iter().map(|c| (c.clone(), receivers.remove(c).unwrap())).collect();

        let internal_inputs = receivers;
        let internal_outputs = senders;

        // Use internal channels to instantiate the nodes
        let mut lowered = Lowered {
            pcus: Vec::new(), pmus: Vec::new(), senders: internal_outputs, receivers: internal_inputs };

        nodes.iter().for_each(|n| lowered.lower_hop_node(n));

        // Pass external channels to the caller
        (lowered, external_inputs, external_outputs)
    }

    // Returns input channels and output channels.
    fn init_channels(nodes: &Vec<Box<dyn Node>>, pgm: &mut ProgramBuilder) -> (HashMap<ChannelID, Sender<PCUData>>, HashMap<ChannelID, Receiver<PCUData>>) {
        let mut channels = HashSet::new();
        nodes.iter().for_each(|n| {
            let inputs = n.get_inputs();
            let outputs = n.get_outputs();
            
            inputs.iter().chain(outputs.iter()).for_each(|c| {
                channels.insert(*c);
            });
        });

        let mut senders = HashMap::new();
        let mut receivers = HashMap::new();

        channels.iter().for_each(|c| {
            let (sender, receiver) = pgm.unbounded();
            senders.insert(*c, sender);
            receivers.insert(*c, receiver);
        });

        (senders, receivers)
        
    }
    
    fn lower_hop_node(&mut self, node: &Box<dyn Node>) {
        // Check which node is passed as an argument and call the corresponding function
        node.accept(self);
    }
}

#[cfg(test)]
mod tests {
    use dam::{channel::ChannelID, simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions}, utility_contexts::{GeneratorContext, PrinterContext}};

    use crate::{eliminate, hop_lower::Lowered, pcu::PCUData, scalar::Scalar};

    #[test]
    fn hop_lower_test() {
        let mut pgm = ProgramBuilder::default();
        let nodes = eliminate::test::run_pass();
        let (lowered, mut senders, mut receivers) = Lowered::new(nodes, &mut pgm);

        let sender_ids = senders.iter().map(|(k, _)| k.clone()).collect::<Vec<_>>();
        let receiver_ids = receivers.iter().map(|(k, _)| k.clone()).collect::<Vec<_>>();

        dbg!(&sender_ids);
        dbg!(&receiver_ids);
        dbg!(&lowered.pcus.iter().map(|p| (p.hw_config.clone(), p.rt_config.clone())).collect::<Vec<_>>());

        for i in 0..2 {
            let gen = GeneratorContext::new(
                || {
                    (0..10).map(|x| PCUData {
                        data: vec![Scalar::I32(x)],
                    })
                },
                senders.remove(&sender_ids[i]).unwrap(),
            );
            pgm.add_child(gen);
        }
        
        let pc = PrinterContext::new(receivers.remove(&receiver_ids[0]).unwrap());
        pgm.add_child(pc);

        for pcu in lowered.pcus {
            pgm.add_child(pcu);
        }

        let executed = pgm
        .initialize(InitializationOptionsBuilder::default().build().unwrap())
        .unwrap()
        .run(RunOptions::default());
        executed.dump_failures();
        assert!(executed.passed());
    }
}