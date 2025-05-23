/// This pass goes through the graph and lowers the nodes to PCU and PMU nodes.

use core::panic;
use std::collections::{HashMap, HashSet};

use dam::channel::{ChannelID, Receiver, Sender};
use dam::simulation::ProgramBuilder;
use crate::hwsim::graph::function::{BaseOp, Operation, Value, ValueType};
use crate::hwsim::graph::node_visitor::NodeVisitor;
use crate::hwsim::graph::nodes::*;

use crate::hwsim::hwlib::allocate_vpmus::create_vpmu_grid;
use crate::hwsim::hwlib::pcu::new_pcu;
use crate::hwsim::hwlib::pmu_utils::config::PMU_N;
use crate::hwsim::hwlib::{pcu, stage};
use crate::hwsim::hwlib::stage::{ALUInput, ALUOp, StageHwConfig, StageHwOp, StageRtConfig, StageRtOp};
use crate::hwsim::scalar::Scalar;

use super::super::hwlib::ppmu::VPMU;
use super::super::types::ScalarVec;

pub struct Lowered<'a> {
    program_builder: Option<ProgramBuilder<'a>>,
    senders: HashMap<EdgeID, Sender<ScalarVec>>, // Maps from Graph EdgeID to Sender
    receivers: HashMap<EdgeID, Receiver<ScalarVec>>,  // Maps from Graph EdgeID to Receiver
    simd_map: HashMap<EdgeID, usize>, // Desired SIMD width for each channel
    
    pub pcus: Vec<pcu::PCU>,
    pub pmus: Vec<VPMU>,
    pub buf_ctr: usize
}

macro_rules! match_fold_operation {
    ($op:expr, $int_op:expr, $float_op:expr) => {
        match $op {
            BaseOp::Variable(_, ValueType::Int) => $int_op,
            BaseOp::Variable(_, ValueType::Float) => $float_op,
            _ => panic!("Unsupported operation: {:?}", $op),
        }
    };
}

fn get_fold_op(
    fold_op: Operation,
) -> ALUOp {
    match fold_op {
        Operation::Mul(input, _) => match_fold_operation!(input, ALUOp::MUL_I32, ALUOp::MUL_FP32),
        Operation::Add(input, _) => match_fold_operation!(input, ALUOp::ADD_I32, ALUOp::ADD_FP32),
        Operation::Sub(input, _) => match_fold_operation!(input, ALUOp::SUB_I32, ALUOp::SUB_FP32),
        Operation::Div(input, _) => match_fold_operation!(input, ALUOp::DIV_I32, ALUOp::DIV_FP32),
        Operation::Max(input, _) => match_fold_operation!(input, ALUOp::MAX_I32, ALUOp::MAX_FP32),
        Operation::Min(input, _) => match_fold_operation!(input, ALUOp::MIN_I32, ALUOp::MIN_FP32),
        Operation::Exp(input) => match_fold_operation!(input, ALUOp::EXP_I32, ALUOp::EXP_FP32),
        Operation::Identity(_) => ALUOp::ID,
        Operation::ScaleAdd(operation, _, _) => match_fold_operation!(operation, ALUOp::SCALE_ADD_I32, ALUOp::SCALE_ADD_FP32),
        _ => panic!("We don't support operation {:?} yet", fold_op),
    }
}

impl<'a> NodeVisitor for Lowered<'a> {
    fn visit_accum(&mut self, accum: &Accum) {
        // Either just use Map and some filter that only triggers on a stop token
        // Or modify the PCU so that it can hold output until a stop token arrives


        // We still need a way to reset the accumulator on a stop token. 
        // Idea: passing stop tokens of right type always reset all accumulators? 
        let function = &accum.fold;
        
        assert!(function.operations.len() == 1, "We only support single operation accumulators for now.");
        assert_eq!(*self.simd_map.get(&accum.output).unwrap_or(&1usize), 1, "Accumulator output only supports SIMD 1");

        let fold_op = get_fold_op(function.operations[0].0.clone());

        let hw_config = pcu::HwConfig {
            stage_configs: vec![
                stage::StageHwConfig {
                    supported_ops: HashSet::from([StageHwOp::ACCUMULATE(fold_op)])
                }],
            num_simd_lanes: self.simd_map.get(&accum.inputs[0]).unwrap_or(&1).clone(),
            num_register_sets: function.n_inputs,
            num_vector_input_ports: function.n_inputs - 1,
            num_vector_outputs: 1,
        };

        let formal_inputs = match function.operations[0].0.clone() {
            Operation::Add(base_op, base_op1) => vec![base_op],
            Operation::Sub(base_op, base_op1) => vec![base_op],
            Operation::Mul(base_op, base_op1) => vec![base_op],
            Operation::Div(base_op, base_op1) => vec![base_op],
            Operation::Max(base_op, base_op1) => vec![base_op],
            Operation::Min(base_op, base_op1) => vec![base_op],
            Operation::Lt(base_op, base_op1) => vec![base_op],
            Operation::Leq(base_op, base_op1) => vec![base_op],
            Operation::ScaleAdd(base_op, base_op1, base_op2) => vec![base_op, base_op1],
            _ => panic!("Operation not supported in accumulator"),
        };

        let aluops: Vec<_> = formal_inputs.clone().iter().map(|i| {
            match i {
                BaseOp::Variable(i, value_type) => ALUInput::PREV(*i),
                BaseOp::Constant(value) => match value {
                    Value::Int(x) => ALUInput::CONSTANT(Scalar::I32(*x)),
                    Value::Float(x) => ALUInput::CONSTANT(Scalar::FP32(*x)),
                    _ => panic!("Unsupported constant value type: {:?}", value),
                },
            }
        }).collect();

        let dequeue_from_inputs = formal_inputs.iter().map(|i| {
            match i {
                BaseOp::Variable(i, value_type) => *i,
                BaseOp::Constant(value) => todo!(),
            }
        }).collect::<HashSet<usize>>();

        let rt_config = pcu::RtConfig {
            stage_configs: vec![StageRtConfig {
                    op: StageRtOp::ACCUMULATE {
                        op: fold_op,
                        inputs: aluops,
                        output: 0,
                        rank: accum.rank,
                    },
                }],
            dequeue_from_inputs: dequeue_from_inputs,
            enqueue_to_outputs: HashSet::from([0]),
        };
    
        let inputs = accum.get_inputs().iter().map(|i| self.receivers.remove(i).unwrap()).collect::<Vec<_>>();
        println!("Accum: Input length: {}", inputs.len());
        let outputs = accum.get_outputs().iter().map(|o| self.senders.remove(o).unwrap()).collect::<Vec<_>>();
        new_pcu(self.program_builder.as_mut().unwrap(), inputs, outputs, hw_config, rt_config, accum.get_id());
    }
        
    fn visit_bufferize(&mut self, node: &Bufferize) {
        // TODO: This is sub-optimal
        let pmu = &mut self.pmus[self.buf_ctr];
        self.buf_ctr += 1;

        pmu.rt_data.data_input_from_pcu = node.data_inputs.iter().map(|i| self.receivers.remove(i).unwrap()).collect::<Vec<_>>();
        pmu.rt_data.data_output_to_pcu = node.data_outputs.iter().map(|o| self.senders.remove(o).unwrap()).collect::<Vec<_>>();
        pmu.rt_data.token_input = node.token_requests.iter().map(|i| self.receivers.remove(i).unwrap()).collect::<Vec<_>>();
        pmu.rt_data.token_output = node.token_outputs.iter().map(|o| Some(self.senders.remove(o).unwrap())).collect::<Vec<_>>();

        pmu.rt_data.data_input_from_pcu.iter().for_each(|receiver| receiver.attach_receiver(pmu));
        pmu.rt_data.data_output_to_pcu.iter().for_each(|sender| sender.attach_sender(pmu));
        pmu.rt_data.token_input.iter().for_each(|receiver| receiver.attach_receiver(pmu));
        pmu.rt_data.token_output.iter().filter_map(|sender| sender.as_ref()).
            for_each(|sender| sender.attach_sender(pmu));

        pmu.rt_config.stop_token = node.rank;
        pmu.permute = node.permute.clone();
        pmu.ppmu.hw_config.repeat_count = node.expand;
        pmu.ppmu.ppmu_id = Some(node.id);
    }

    fn visit_concatenate(&mut self, node: &Concatenate) {
        let hw_config = pcu::HwConfig {
            stage_configs: vec![StageHwConfig {
                supported_ops: HashSet::from([StageHwOp::CONCAT])
            }],
            num_simd_lanes: 1,
            num_register_sets: 2,
            num_vector_input_ports: 2,
            num_vector_outputs: 1,
        };

        let rt_config = pcu::RtConfig {
            stage_configs: vec![StageRtConfig {
                op: StageRtOp::CONCAT { input1: 0, input2: 1, output: 0, rank: node.rank },
            }],
            dequeue_from_inputs: HashSet::from([0, 1]),
            enqueue_to_outputs: HashSet::from([0])
        };

        let input_0 = self.receivers.remove(&node.inputs[0]).unwrap();
        let input_1 = self.receivers.remove(&node.inputs[1]).unwrap();
        let output = self.senders.remove(&node.output).unwrap();

        new_pcu(self.program_builder.as_mut().unwrap(), vec![input_0, input_1], vec![output], hw_config, rt_config, node.get_id());
    }
    
    fn visit_enumerate(&mut self, node: &Enumerate) {
        assert!(node.inputs.len() == 1, "Enumerate node should only have one input.");
        assert!(self.simd_map.get(&node.inputs[0]).unwrap_or(&1) == &1, "Enumerate input must have SIMD 1 for now");

        let hw_config = pcu::HwConfig {
            stage_configs: vec![
                StageHwConfig {
                    supported_ops: HashSet::from([StageHwOp::ENUMERATE])
                }],
            num_simd_lanes: 1,
            num_register_sets: 2,
            num_vector_input_ports: 2,
            num_vector_outputs: 2,
        };

        let rt_config = pcu::RtConfig {
            stage_configs: vec![
                StageRtConfig { 
                    op: StageRtOp::ENUMERATE { input: 0, outputs: vec![0, 1], rank: node.rank }
                }],
            dequeue_from_inputs: HashSet::from([0]),
            enqueue_to_outputs: HashSet::from([0, 1])
        };

        let inputs = node.get_inputs().iter().map(|i| self.receivers.remove(i).unwrap()).collect::<Vec<_>>();
        let outputs = node.get_outputs().iter().map(|o| self.senders.remove(o).unwrap()).collect::<Vec<_>>();

        new_pcu(self.program_builder.as_mut().unwrap(), inputs, outputs, hw_config, rt_config, node.get_id());
    }
    
    fn visit_flatmap(&mut self, node: &FlatMap) {
        // Just connect the flatmap input to the function output. 
        let hw_config = pcu::HwConfig {
            stage_configs: vec![StageHwConfig {
                supported_ops: HashSet::from([StageHwOp::FLATMAP])
            }],
            num_simd_lanes: 1,
            num_register_sets: 1,
            num_vector_input_ports: 1,
            num_vector_outputs: 1,
        };

        let rt_config = pcu::RtConfig {
            stage_configs: vec![StageRtConfig {
                op: StageRtOp::FLATMAP { input: 0, output: 0, rank: node.rank }
            }],
            dequeue_from_inputs: HashSet::from([0]),
            enqueue_to_outputs: HashSet::from([0])
        };

        let input = self.receivers.remove(&node.fn_rcv).unwrap();
        let output = self.senders.remove(&node.out_stream).unwrap();

        new_pcu(self.program_builder.as_mut().unwrap(), vec![input], vec![output], hw_config, rt_config, node.get_id());
    }
    
    fn visit_flatten(&mut self, node: &Flatten) {
        let hw_config = pcu::HwConfig {
            stage_configs: vec![StageHwConfig {
                supported_ops: HashSet::from([StageHwOp::FLATTEN])
            }],
            num_simd_lanes: 1,
            num_register_sets: 1,
            num_vector_input_ports: 1,
            num_vector_outputs: 1,
        };

        let rt_config = pcu::RtConfig {
            stage_configs: vec![StageRtConfig {
                op: StageRtOp::FLATTEN { 
                    input: 0, 
                    output: 0, 
                    ranks: node.ranks.clone() 
                }
            }],
            dequeue_from_inputs: HashSet::from([0]),
            enqueue_to_outputs: HashSet::from([0])
        };

        let input = self.receivers.remove(&node.input).unwrap();
        let output = self.senders.remove(&node.output).unwrap();

        new_pcu(self.program_builder.as_mut().unwrap(), vec![input], vec![output], hw_config, rt_config, node.get_id());
    }
    
    fn visit_fnblock(&mut self, _node: &FnBlock) {
        todo!("We need to implement this. This is a very important node.")
    }
    
    fn visit_map(&mut self, node: &Map) {
        node.inputs.iter().for_each(|i| {
            assert!(self.simd_map.get(i).unwrap_or(&1) == self.simd_map.get(&node.output).unwrap_or(&1), "Map step input and output must have same SIMD");
        });

        // Destination of the Map node
        let function = node.func.clone();

        assert_eq!(node.inputs.len(), function.n_inputs, "Error at node_id {}: #Map Inputs ({}) and #Function Inputs ({}) must match. Function: {:?}", node.get_id(), node.inputs.len(), function.n_inputs, function);
        assert_eq!(function.n_outputs, 1);

        macro_rules! handle_op {
            ($ops:expr, $impl_int:expr, $impl_fp:expr, $target:expr) => {
                {
                    let mut is_float = false;

                    let inputs = $ops.iter().map(|i| {
                        match i {
                            BaseOp::Variable(i, ValueType::Int) => {
                                is_float = false;
                                ALUInput::PREV(*i)
                            },
                            BaseOp::Variable(i, ValueType::Float) => {
                                is_float = true;
                                ALUInput::PREV(*i)
                            },
                            BaseOp::Constant(Value::UInt(_)) => {
                                is_float = false;
                                panic!("Not supported yet");
                            },
                            BaseOp::Constant(Value::Int(x)) => {
                                is_float = false;
                                ALUInput::CONSTANT(Scalar::I32(*x))
                            },
                            BaseOp::Constant(Value::Float(x)) => {
                                is_float = true;
                                ALUInput::CONSTANT(Scalar::FP32(*x))
                            },
                            _ => {
                                panic!("Not {:#?} supported yet", i);
                            }
                        }
                    }).collect::<Vec<_>>();

                    if is_float {
                        return ($impl_fp, inputs, $target.clone())
                    } else {
                        return ($impl_int, inputs, $target.clone())
                    };
                }
            }
        }

        let aluops: Vec<(ALUOp, Vec<ALUInput>, Vec<usize>)> = function.operations.iter().map(|(op, target)| {
            match op {
                Operation::Add(base_op1, base_op2) => handle_op!([base_op1, base_op2], ALUOp::ADD_I32, ALUOp::ADD_FP32, target),
                Operation::Sub(base_op1, base_op2) => handle_op!([base_op1, base_op2], ALUOp::SUB_I32, ALUOp::SUB_FP32, target),
                Operation::Mul(base_op1, base_op2) => handle_op!([base_op1, base_op2], ALUOp::MUL_I32, ALUOp::MUL_FP32, target),
                Operation::Div(base_op1, base_op2) => handle_op!([base_op1, base_op2], ALUOp::DIV_I32, ALUOp::DIV_FP32, target),
                Operation::Max(base_op1, base_op2) => handle_op!([base_op1, base_op2], ALUOp::MAX_I32, ALUOp::MAX_FP32, target),
                Operation::Min(base_op1, base_op2) => handle_op!([base_op1, base_op2], ALUOp::MIN_I32, ALUOp::MIN_FP32, target),
                Operation::Lt(base_op1, base_op2) =>  handle_op!([base_op1, base_op2], ALUOp::LT_I32, ALUOp::LT_FP32, target),
                Operation::ScaleAdd(base_op1, base_op2, base_op3) => handle_op!([base_op1, base_op2, base_op3], ALUOp::SCALE_ADD_I32, ALUOp::SCALE_ADD_FP32, target),
                Operation::Exp(base_op) => handle_op!([base_op], ALUOp::EXP_I32, ALUOp::EXP_FP32, target),
                Operation::Square(base_op) => handle_op!([base_op], ALUOp::SQUARE_I32, ALUOp::SQUARE_FP32, target),
                Operation::Pow(base_op, base_op1) => handle_op!([base_op1, base_op], ALUOp::POW_I32, ALUOp::POW_FP32, target),
                Operation::Tanh(base_op) => handle_op!([base_op], ALUOp::TANH_I32, ALUOp::TANH_FP32, target),
                Operation::Identity(base_op) => handle_op!([base_op], ALUOp::ID, ALUOp::ID, target),
                Operation::Leq(base_op, base_op1) => handle_op!([base_op1, base_op], ALUOp::LEQ_I32, ALUOp::LEQ_FP32, target),
                Operation::Negate(base_op) => handle_op!([base_op], ALUOp::NEGATE_I32, ALUOp::NEGATE_FP32, target),
                Operation::Sin(base_op) => handle_op!([base_op], ALUOp::SIN_I32, ALUOp::SIN_FP32, target),
                Operation::Cos(base_op) => handle_op!([base_op], ALUOp::COS_I32, ALUOp::COS_FP32, target),
                Operation::Modulo(base_op, base_op1) => handle_op!([base_op1, base_op], ALUOp::MODULO_I32, ALUOp::MODULO_FP32, target),

                Operation::RepeatStatic(_) | Operation::ExpandStatic(_, _) | Operation::Permute(_, _) => {
                    panic!("These nodes should not exist anymore at this point")
                },
            }
        }).collect::<Vec<_>>();

        // Either we need no_inputs registers, or even more. Then, build registers up to the highest used index for storing.
        let num_register_sets = function.operations.iter().flat_map(|op| op.1.iter().map(|i| i+1) /* because we're using lengths, not indexes */).chain(std::iter::once(function.n_inputs)).max().unwrap();

        let hw_config = pcu::HwConfig {
            stage_configs: aluops.iter().map(|(op, _, _)| StageHwConfig{ supported_ops: HashSet::from([StageHwOp::MAP(*op)])}).collect(),
            num_simd_lanes: self.simd_map.get(&node.output).unwrap_or(&1).clone(),
            num_register_sets,
            num_vector_input_ports: node.inputs.len(),
            num_vector_outputs: 1,
        };

        let rt_config = pcu::RtConfig {
            stage_configs: aluops.into_iter().flat_map(|(op, inputs, target)| 
                if target.len() == 1 {
                    vec![StageRtConfig {
                        op: StageRtOp::MAP { op, inputs, output: target[0] }
                    }]
                } else {
                    vec![
                        StageRtConfig {
                            op: StageRtOp::MAP { op, inputs, output: target[0] }
                        }, 
                        StageRtConfig {
                            op: StageRtOp::BROADCAST { input: target[0], outputs: target.clone() }
                        }
                    ]
                }
            ).collect(),
            dequeue_from_inputs: (0..node.inputs.len()).collect(),
            enqueue_to_outputs: HashSet::from([0])
        };

        let inputs = node.get_inputs().iter().map(|i| self.receivers.remove(i).unwrap()).collect::<Vec<_>>();
        let outputs = node.get_outputs().iter().map(|o| self.senders.remove(o).unwrap()).collect::<Vec<_>>();

        new_pcu(self.program_builder.as_mut().unwrap(), inputs, outputs, hw_config, rt_config, node.get_id());
    }
    
    fn visit_partition(&mut self, _node: &Partition) {
        todo!("Need to do this eventually. Naive attention does not require this, though.")
    }
    
    fn visit_parallelize(&mut self, node: &Parallelize) {
        let hw_config = pcu::HwConfig {
            stage_configs: vec![StageHwConfig {
                supported_ops: HashSet::from([StageHwOp::PARALLELIZE])
            }],
            num_simd_lanes: 1,
            num_register_sets: node.par_factor,
            num_vector_input_ports: 1,
            num_vector_outputs: node.par_factor,
        };
        

        let rt_config = pcu::RtConfig {
            stage_configs: vec![StageRtConfig {
                op: StageRtOp::PARALLELIZE {
                    input: 0,
                    outputs: (0..node.par_factor).collect::<Vec<_>>(),
                    rank: node.parallelized_dim,
                }
            }],
            dequeue_from_inputs: HashSet::from([0]),
            enqueue_to_outputs: (0..node.par_factor).collect::<HashSet<_>>(),
        };

        let input = self.receivers.remove(&node.input).unwrap();
        let outputs = node.outputs.iter().map(|o| self.senders.remove(&o).unwrap()).collect::<Vec<_>>();

        new_pcu(self.program_builder.as_mut().unwrap(), vec![input], outputs, hw_config, rt_config, node.get_id());
    }

    fn visit_promote(&mut self, node: &Promote) {
        let hw_config = pcu::HwConfig {
            stage_configs: vec![StageHwConfig {
                supported_ops: HashSet::from([StageHwOp::PROMOTE])
            }],
            num_simd_lanes: 1,
            num_register_sets: 1,
            num_vector_input_ports: 1,
            num_vector_outputs: 1,
        };

        let rt_config = pcu::RtConfig {
            stage_configs: vec![StageRtConfig {
                op: StageRtOp::PROMOTE { input: 0, output: 0, rank: node.rank }
            }],
            dequeue_from_inputs: HashSet::from([0]),
            enqueue_to_outputs: HashSet::from([0])
        };

        let input = self.receivers.remove(&node.input).unwrap();
        let output = self.senders.remove(&node.output).unwrap();

        new_pcu(self.program_builder.as_mut().unwrap(), vec![input], vec![output], hw_config, rt_config, node.get_id());
    }
    
    fn visit_reassemble(&mut self, _node: &Reassemble) {
        
        todo!("Need to do this eventually. Naive attention does not require this, though.")
    }
    
    fn visit_repeat(&mut self, node: &Repeat) {
        let hw_config = pcu::HwConfig {
            stage_configs: vec![StageHwConfig {
                supported_ops: HashSet::from([StageHwOp::REPEAT_N])
            }],
            num_simd_lanes: 1,
            num_register_sets: 2,
            num_vector_input_ports: 2,
            num_vector_outputs: 1,
        };

        let rt_config = pcu::RtConfig {
            stage_configs: vec![StageRtConfig {
                op: StageRtOp::REPEAT_N { input: 0, count: 1, output: 0 },
        }],
            dequeue_from_inputs: HashSet::from([0, 1]),
            enqueue_to_outputs: HashSet::from([0])
        };

        let input_data = self.receivers.remove(&node.input).unwrap();
        let input_count = self.receivers.remove(&node.count).unwrap();
        let output_data = self.senders.remove(&node.output).unwrap();
        

        new_pcu(self.program_builder.as_mut().unwrap(), vec![input_data, input_count], vec![output_data], hw_config, rt_config, node.get_id());
    }

    fn visit_repeat_ref(&mut self, node: &RepeatRef) {
        assert!(self.simd_map.get(&node.count).unwrap_or(&1) == self.simd_map.get(&node.output).unwrap_or(&1), "RepeatRef count and output must have same SIMD");
        assert_eq!(*self.simd_map.get(&node.input).unwrap_or(&1), 1, "RepeatRef input must have SIMD 1");

        let hw_config = pcu::HwConfig {
            stage_configs: vec![StageHwConfig { supported_ops: HashSet::from([StageHwOp::REPEAT_REF]) }],
            num_simd_lanes: self.simd_map.get(&node.output).unwrap_or(&1).clone(),
            num_register_sets: 2,
            num_vector_input_ports: 2,
            num_vector_outputs: 1,
        };

        let rt_config = pcu::RtConfig {
            stage_configs: vec![StageRtConfig { 
                op: StageRtOp::REPEAT_REF { input: 0, reference: 1, output: 0, rank: node.rank } 
            }],
            dequeue_from_inputs: vec![0, 1].into_iter().collect(),
            enqueue_to_outputs: vec![0].into_iter().collect()
        };

        let input = self.receivers.remove(&node.input).unwrap();
        let ref_input = self.receivers.remove(&node.count).unwrap();
        let output = self.senders.remove(&node.output).unwrap();

        new_pcu(self.program_builder.as_mut().unwrap(), vec![input, ref_input], vec![output], hw_config, rt_config, node.get_id());
    }

    fn visit_repeat_static(&mut self, node: &RepeatStatic) {
        let hw_config = pcu::HwConfig {
            stage_configs: vec![StageHwConfig { supported_ops: HashSet::from([StageHwOp::REPEAT_STATIC]) }],
            num_simd_lanes: self.simd_map.get(&node.input).unwrap_or(&1).clone(),
            num_register_sets: 1,
            num_vector_input_ports: 1,
            num_vector_outputs: 1,
        };

        let input = self.receivers.remove(&node.input).unwrap();
        let output = self.senders.remove(&node.output).unwrap();

        let repeat_config = pcu::RtConfig {
            stage_configs: vec![StageRtConfig { 
                op: StageRtOp::REPEAT_STATIC { input: 0, output: 0, count: node.count } 
            }],
            dequeue_from_inputs: HashSet::from([0]),
            enqueue_to_outputs: HashSet::from([0]),
        };

        new_pcu(self.program_builder.as_mut().unwrap(), vec![input], vec![output], hw_config, repeat_config, node.get_id());
    }

    fn visit_reshape(&mut self, node: &Reshape) {
        let hw_config = pcu::HwConfig {
            stage_configs: vec![StageHwConfig {
                supported_ops: HashSet::from([StageHwOp::RESHAPE]),
            }],
            num_simd_lanes: self.simd_map.get(&node.input).unwrap_or(&1).clone(),
            num_register_sets: 1,
            num_vector_input_ports: 1,
            num_vector_outputs: 1,
        };

        let elem: Option<ScalarVec> = node.elem.iter().map(|e|
            ScalarVec { data: vec!(e.clone()) }
            
        ).next();

        let rt_config = pcu::RtConfig {
            stage_configs: vec![StageRtConfig {
                op: StageRtOp::RESHAPE {
                    input: 0,
                    output: 0,
                    split_dims: node.split_dims.clone(),
                    chunk_sizes: node.chunk_sizes.clone(),
                    elem,
                },
            }],
            dequeue_from_inputs: HashSet::from([0]),
            enqueue_to_outputs: HashSet::from([0]),
        };

        let input = self.receivers.remove(&node.input).unwrap();
        let output = self.senders.remove(&node.output).unwrap();

        new_pcu(self.program_builder.as_mut().unwrap(), vec![input], vec![output], hw_config, rt_config, node.get_id());

    }
    
    fn visit_scan(&mut self, node: &Scan) {
        let function = node.scan_fn.clone();

        assert!(function.operations.len() == 1, "We only support single operation scans for now because of II issues.");
        let fold_op = get_fold_op(function.operations[0].0.clone());

        let hw_config = pcu::HwConfig {
            stage_configs: vec![
                stage::StageHwConfig {
                    supported_ops: HashSet::from([StageHwOp::SCAN(fold_op)])
                }],
            num_simd_lanes: self.simd_map.get(&node.input).unwrap_or(&1).clone(),
            num_register_sets: 1,
            num_vector_input_ports: 1,
            num_vector_outputs: 1,
        };

        assert!(node.init_fn.is_none(), "We currently do not support init functions for scans.");
        let init = None;

        let rt_config = pcu::RtConfig {
            stage_configs: vec![StageRtConfig {
                    op: StageRtOp::SCAN {
                        op: fold_op,
                        inputs: vec![stage::ALUInput::PREV(0)],
                        output: 0,
                        init,
                        rank: node.rank,
                    },
                    
                }],
            dequeue_from_inputs: HashSet::from([0]),
            enqueue_to_outputs: HashSet::from([0]),
        };

        let inputs = node.get_inputs().iter().map(|i| self.receivers.remove(i).unwrap()).collect::<Vec<_>>();
        let outputs = node.get_outputs().iter().map(|o| self.senders.remove(o).unwrap()).collect::<Vec<_>>();
        new_pcu(self.program_builder.as_mut().unwrap(), inputs, outputs, hw_config, rt_config, node.get_id());


    }
    
    fn visit_streamify(&mut self, _: &Streamify) { panic!("Streamify nodes should not be present in the graph. The pass eliminate_streamify should have removed them.");}
    fn visit_unzip(&mut self, _: &Unzip)         { panic!(    "Unzip nodes should not be present in the graph. The pass eliminate_zip_nodes should have removed them.");}
    fn visit_zip(&mut self, _: &Zip)             { panic!(      "Zip nodes should not be present in the graph. The pass eliminate_zip_nodes should have removed them.");}
    
    fn visit_broadcast(&mut self, node: &Broadcast) {
        node.outputs.iter().for_each(|o| {
            assert!(self.simd_map.get(&node.input).unwrap_or(&1) == self.simd_map.get(&o).unwrap_or(&1), "Broadcast input and output must have same SIMD");
        });
        
        let hw_config = pcu::HwConfig {
            stage_configs: vec![StageHwConfig{ supported_ops: HashSet::from([StageHwOp::BROADCAST])}],
            num_simd_lanes: self.simd_map.get(&node.input).unwrap_or(&1).clone(),
            num_register_sets: node.outputs.len(),
            num_vector_input_ports: 1,
            num_vector_outputs: node.outputs.len(),
        };

        let rt_config = pcu::RtConfig {
            stage_configs: vec![StageRtConfig { 
                op: StageRtOp::BROADCAST { 
                    input: 0, 
                    outputs: (0..node.outputs.len()).collect() 
                } 
            }],
            dequeue_from_inputs: vec![0].into_iter().collect(),
            enqueue_to_outputs: (0..node.outputs.len()).collect(),
        };

        let inputs = node.get_inputs().iter().map(|i| self.receivers.remove(i).unwrap()).collect::<Vec<_>>();
        let outputs = node.get_outputs().iter().map(|o| self.senders.remove(o).unwrap()).collect::<Vec<_>>();

        new_pcu(self.program_builder.as_mut().unwrap(), inputs, outputs, hw_config, rt_config, node.get_id());
    }
}

impl<'a> Lowered<'a> {
    pub fn new(nodes: &Vec<Box<dyn Node>>, 
        mut pgm: ProgramBuilder<'a>, 
        simd_map: &HashMap<EdgeID, usize>) -> 
        (   
            ProgramBuilder<'a>,
            HashMap<EdgeID, Sender<ScalarVec>>, 
            HashMap<EdgeID, Receiver<ScalarVec>>,
            HashMap<EdgeID, ChannelID>
        ) {
        
        // Construct all channels.
        let vpmu_grid = create_vpmu_grid(PMU_N, &mut pgm); 
        let pmus = vpmu_grid.into_iter().flatten().flatten().collect::<Vec<_>>();

        let (
            edge_ids_to_channel_ids,
            external_inputs, 
            internal_inputs, 
            external_outputs, 
            internal_outputs) = Lowered::init_channels(&nodes, &mut pgm);
        
        // Use internal channels to instantiate the nodes
        let mut lowered = Lowered {
            pcus: Vec::new(), pmus: pmus, senders: internal_outputs, receivers: internal_inputs, simd_map: simd_map.clone(), buf_ctr: 0,
            program_builder: Some(pgm),
        };

        nodes.iter().for_each(|n| {
            n.accept(&mut lowered)
        });

        lowered.pmus.into_iter().for_each(|pmu| {
            lowered.program_builder.as_mut().unwrap().add_child(pmu);
        });

        // Pass external channels to the caller
        (lowered.program_builder.take().unwrap(), external_inputs, external_outputs, edge_ids_to_channel_ids)
    }

    // Returns input channels and output channels.
    fn init_channels(
        nodes: &Vec<Box<dyn Node>>, pgm: &mut ProgramBuilder) -> (
            HashMap<EdgeID, ChannelID>,
            HashMap<EdgeID, Sender<ScalarVec>>, HashMap<EdgeID, Receiver<ScalarVec>>,
            HashMap<EdgeID, Receiver<ScalarVec>>, HashMap<EdgeID, Sender<ScalarVec>>
        ) {
        let mut channels = HashSet::new();
        let mut senders = HashMap::new();
        let mut receivers = HashMap::new();

        for n in nodes {
            let inputs = n.get_inputs();
            let outputs = n.get_outputs();
            
            inputs.iter().chain(outputs.iter()).for_each(|c| {                
                channels.insert(*c);
            });
        }

        channels.iter().for_each(|c| {
            let (sender, receiver) = pgm.unbounded();
            println!("Hop Lower: Created channel {:?} for ChannelID {:?}", sender.id(), c);

            senders.insert(*c, sender);
            receivers.insert(*c, receiver);
        });

        let edge_ids_to_channel_ids: HashMap<EdgeID, ChannelID> = senders.iter().map(|(k, v)| (*k, v.id())).collect();

        let all_input_ids: HashSet<_> = nodes.iter().flat_map(|n| n.get_inputs()).collect(); // All channels that are not in the output of any node
        let all_output_ids: HashSet<_> = nodes.iter().flat_map(|n| n.get_outputs()).collect(); // All channels that are not in the input of any node
        
        let external_input_ids: HashSet<_> = all_input_ids.iter().filter_map(|c| if !all_output_ids.contains(c) { Some(*c) } else { None }).collect();
        let external_output_ids: HashSet<_> = all_output_ids.iter().filter_map(|c| if !all_input_ids.contains(c) { Some(*c) } else { None }).collect();

        let external_inputs: HashMap<_, _> = external_input_ids.iter().map(|c| (c.clone(), senders.remove(c).unwrap())).collect();
        let external_outputs: HashMap<_, _> = external_output_ids.iter().map(|c| (c.clone(), receivers.remove(c).unwrap())).collect();

        let internal_inputs = receivers;
        let internal_outputs = senders;

        (edge_ids_to_channel_ids, external_inputs, internal_inputs, external_outputs, internal_outputs)
    }
}