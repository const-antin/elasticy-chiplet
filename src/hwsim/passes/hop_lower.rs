use core::panic;
use std::collections::{HashMap, HashSet};
use std::process::Output;

use dam::channel::{ChannelID, Receiver, Sender};
use dam::simulation::ProgramBuilder;
use hop::hop::function::{Operation, Value};
use hop::hop::graph::node_visitor::NodeVisitor;
use hop::hop::graph::nodes::*;

use crate::hwsim::alu::{self, ALUHwConfig, ALUInput, ALUOp, ALURtConfig};
use crate::hwsim::pcu::PCUAccumConfig;
use crate::hwsim::pcu;
use crate::hwsim::scalar::Scalar;

use super::super::primitive_pmu::{self, PrimitivePMU, PrimitivePMUHwConfig};
use super::super::types::ScalarVec;

// 1. Idea: Build all Channels <of type Value> and then instantiate the nodes later. 
pub struct Lowered {
    senders: HashMap<ChannelID, Sender<ScalarVec>>, // Note: The ChannelID is not Sender.ChannelID, but the ChannelID of the channel in the IR
    receivers: HashMap<ChannelID, Receiver<ScalarVec>>,  // Note: The ChannelID is not Receiver.ChannelID, but the ChannelID of the channel in the IR
    
    pub pcus: Vec<pcu::PCU>,
    pub pmus: Vec<primitive_pmu::PrimitivePMU>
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

        let fold_op = match function.operations[0].0 {
            Operation::Add(_, _) => ALUOp::ADD_I32,
            Operation::Mul(_, _) => ALUOp::MUL_I32,
            Operation::Sub(_, _) => ALUOp::SUB_I32,
            Operation::Div(_, _) => ALUOp::DIV_I32,
            Operation::Exp(_) => ALUOp::EXP_I32,
            Operation::Identity(_) => ALUOp::ID_A,
            _ => panic!("We don't support this operation yet")
        };

        let hw_pcu = pcu::HwConfig {
            alu_configs: vec![
                ALUHwConfig {
                    supported_ops: HashSet::from([fold_op])
                }],
            num_simd_lanes: 1,
            num_register_sets: 1,
            num_vector_input_ports: 1,
            num_vector_outputs: 1,
        };

        let rt_pcu = pcu::RtConfig {
            alu_configs: vec![ALURtConfig {
                    op: fold_op,
                    in_a: ALUInput::PREV(0),
                    in_b: ALUInput::NEXT(0),
                    target: 0
                }],
            dequeue_from_inputs: HashSet::from([0]),
            enqueue_to_outputs: HashSet::from([0]),
            accumulate_config: vec![Some(PCUAccumConfig {
                init: match accum.init_accum[0] {
                    Value::Int(x) => Scalar::I32(x),
                    Value::Float(x) => Scalar::FP32(x),
                    Value::UInt(_) => panic!("We don't support unsigned integers yet"),
                    
                },
                rank: accum.rank,
                output_intermediate_results: false,
            })],
            repeat_configs: vec![None],
        };
    
        let inputs = accum.get_inputs().iter().map(|i| self.receivers.remove(i).unwrap()).collect::<Vec<_>>();
        let outputs = accum.get_outputs().iter().map(|o| self.senders.remove(o).unwrap()).collect::<Vec<_>>();
        let pcu = pcu::PCU::new(hw_pcu, rt_pcu, inputs, outputs);
        self.pcus.push(pcu);
    }
    
    fn visit_bufferize(&mut self, node: &Bufferize) {
        let primitive_pmu_hw = PrimitivePMUHwConfig {
            storage_num_values: 0,
            input_simd: 1,
            output_simd: 1,
            num_outputs: node.data_outputs.len(),
        };

        let primitive_pmu_rt = primitive_pmu::PrimitivePMURtConfig {
            stop_token: node.rank,
        };

        let data_input = self.receivers.remove(&node.data_input).unwrap();
        let token_output = self.senders.remove(&node.token_output).unwrap();

        let token_requests = node.token_requests.iter().map(|i| self.receivers.remove(i).unwrap()).collect::<Vec<_>>();
        let data_outputs = node.data_outputs.iter().map(|o| self.senders.remove(o).unwrap()).collect::<Vec<_>>();

        let pmu = PrimitivePMU::new(primitive_pmu_hw, primitive_pmu_rt, data_input, token_output, token_requests, data_outputs);
        self.pmus.push(pmu);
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
                op: crate::hwsim::alu::ALUOp::ADD_I32, 
                in_a: ALUInput::CONSTANT(Scalar::I32(1)),
                in_b: ALUInput::PREV(1),
                target: 1}],
            dequeue_from_inputs: HashSet::from([0]),
            enqueue_to_outputs: HashSet::from([0, 1]),
            accumulate_config: vec![None],
            repeat_configs: vec![None],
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
                    Operation::Sub(_, _) => ALUOp::SUB_I32,
                    Operation::Div(_, _) => ALUOp::DIV_I32,
                    Operation::Exp(_) => ALUOp::EXP_I32,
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
            accumulate_config: vec![None],
            repeat_configs: vec![None],
        };

        let inputs = node.get_inputs().iter().map(|i| self.receivers.remove(i).unwrap()).collect::<Vec<_>>();
        let outputs = node.get_outputs().iter().map(|o| self.senders.remove(o).unwrap()).collect::<Vec<_>>();

        let pcu = pcu::PCU::new(hw_pcu, rt_pcu, inputs, outputs);
        self.pcus.push(pcu);
    }
    
    fn visit_partition(&mut self, node: &Partition) {
        todo!("Need to do this eventually. Naive attention does not require this, though.")
    }
    
    fn visit_promote(&mut self, node: &Promote) {
        todo!("Not yet")
    }
    
    fn visit_reassemble(&mut self, node: &Reassemble) {
        
        todo!("Need to do this eventually. Naive attention does not require this, though.")
    }
    
    fn visit_repeat(&mut self, node: &Repeat) {
        let hw_cfg = pcu::HwConfig {
            alu_configs: vec![ALUHwConfig {
                supported_ops: HashSet::from([ALUOp::ID_A])
            }],
            num_simd_lanes: 1,
            num_register_sets: 2,
            num_vector_input_ports: 2,
            num_vector_outputs: 1,
        };

        let rt_cfg = pcu::RtConfig {
            alu_configs: vec![ALURtConfig {
                op: ALUOp::ID_A,
                in_a: ALUInput::PREV(0),
                in_b: ALUInput::PREV(0),
                target: 0
            }],
            dequeue_from_inputs: HashSet::from([0, 1]),
            enqueue_to_outputs: HashSet::from([0]),
            repeat_configs: vec![Some(1)],
            accumulate_config: todo!(),
        };

        let input_data = self.receivers.remove(&node.input).unwrap();
        let input_count = self.receivers.remove(&node.count).unwrap();
        let output_data = self.senders.remove(&node.output).unwrap();
        

        let pcu = pcu::PCU::new(hw_cfg, rt_cfg, vec![input_data, input_count], vec![output_data]);
        self.pcus.push(pcu);
    }
    
    fn visit_reshape(&mut self, node: &Reshape) {
        todo!("Need to do this eventually. Naive attention does not require this, though.")
    }
    
    fn visit_scan(&mut self, node: &Scan) {
        todo!("Need to do this eventually. Naive attention does not require this, though.")
    }
    
    fn visit_streamify(&mut self, _: &Streamify) { panic!("Streamify nodes should not be present in the graph. The pass eliminate_streamify should have removed them.");}
    fn visit_unzip(&mut self, _: &Unzip)         { panic!(    "Unzip nodes should not be present in the graph. The pass eliminate_zip_nodes should have removed them.");}
    fn visit_zip(&mut self, _: &Zip)             { panic!(      "Zip nodes should not be present in the graph. The pass eliminate_zip_nodes should have removed them.");}
    
    fn visit_broadcast(&mut self, node: &Broadcast) {
        let hw_config = pcu::HwConfig {
            alu_configs: vec![],
            num_simd_lanes: 1,
            num_register_sets: 1,
            num_vector_input_ports: 1,
            num_vector_outputs: node.outputs.len(),
        };

        let rt_config = pcu::RtConfig {
            alu_configs: vec![],
            repeat_configs: vec![],
            dequeue_from_inputs: vec![0].into_iter().collect(),
            enqueue_to_outputs: (0..node.outputs.len()).collect(),
            accumulate_config: vec![],
        };

        let inputs = node.get_inputs().iter().map(|i| self.receivers.remove(i).unwrap()).collect::<Vec<_>>();
        let outputs = node.get_outputs().iter().map(|o| self.senders.remove(o).unwrap()).collect::<Vec<_>>();

        let pcu = pcu::PCU::new(hw_config, rt_config, inputs, outputs);
        self.pcus.push(pcu);
    }
    
    fn visit_repeat_ref(&mut self, node: &RepeatRef) {
        let hw_config = pcu::HwConfig {
            alu_configs: vec![ALUHwConfig {
                supported_ops: HashSet::from([ALUOp::ADD_I32])
            }],
            num_simd_lanes: 1,
            num_register_sets: 1,
            num_vector_input_ports: 1,
            num_vector_outputs: 1,
        };

        let rt_config = pcu::RtConfig {
            alu_configs: vec![ALURtConfig {
                op: ALUOp::ADD_I32,
                in_a: ALUInput::PREV(0),
                in_b: ALUInput::NEXT(0),
                target: 0
            }],
            repeat_configs: vec![None],
            dequeue_from_inputs: vec![0, 1].into_iter().collect(),
            enqueue_to_outputs: vec![0].into_iter().collect(),
            accumulate_config: vec![],
        };

        let input = self.receivers.remove(&node.input).unwrap();
        let ref_input = self.receivers.remove(&node.count).unwrap();
        let output = self.senders.remove(&node.output).unwrap();

        let pcu = pcu::PCU::new(hw_config, rt_config, vec![input, ref_input], vec![output]);
        self.pcus.push(pcu);
    }
}

impl Lowered {
    pub fn new(nodes: Vec<Box<dyn Node>>, pgm: &mut ProgramBuilder) -> (Self, HashMap<ChannelID, Sender<ScalarVec>>, HashMap<ChannelID, Receiver<ScalarVec>>) {
        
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
    fn init_channels(nodes: &Vec<Box<dyn Node>>, pgm: &mut ProgramBuilder) -> (HashMap<ChannelID, Sender<ScalarVec>>, HashMap<ChannelID, Receiver<ScalarVec>>) {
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