/// This pass goes through the graph and lowers the nodes to PCU and PMU nodes.

use core::panic;
use std::collections::{HashMap, HashSet};
use std::mem;
use std::sync::atomic::Ordering;

use dam::channel::{ChannelID, Receiver, Sender};
use dam::simulation::ProgramBuilder;
use dam::utility_contexts::{BroadcastContext, CheckerContext, ConsumerContext, GeneratorContext};
use itertools::Itertools;
use crate::hwsim::graph::function::{BaseOp, Operation, Value, ValueType};
use crate::hwsim::graph::node_visitor::NodeVisitor;
use crate::hwsim::graph::nodes::*;

use crate::hwsim::hwlib::allocate_vpmus::create_vpmu_grid;
use crate::hwsim::hwlib::pmu_utils::config::PMU_N;
use crate::hwsim::hwlib::{pcu, stage};
use crate::hwsim::hwlib::stage::{ALUInput, ALUOp, StageHwConfig, StageHwOp, StageRtConfig, StageRtOp};
use crate::hwsim::scalar::Scalar;

// use super::super::hwlib::primitive_pmu::{self, PrimitivePMU, PrimitivePMUHwConfig};
use super::super::hwlib::ppmu::VPMU;
use super::super::types::ScalarVec;

pub struct Lowered {
    senders: HashMap<EdgeID, Sender<ScalarVec>>, // Maps from Graph EdgeID to Sender
    receivers: HashMap<EdgeID, Receiver<ScalarVec>>,  // Maps from Graph EdgeID to Receiver
    simd_map: HashMap<EdgeID, usize>, // Desired SIMD width for each channel
    
    pub pcus: Vec<pcu::PCU>,
    // pub pmus: Vec<primitive_pmu::PrimitivePMU>,
    pub pmus: Vec<VPMU>,
    // pub vpmu_grid: Vec<Vec<Option<(VPMU, Sender<ScalarVec>, Receiver<ScalarVec>, Vec<Sender<ScalarVec>>, Vec<Receiver<ScalarVec>>)>>>,
}

fn get_fold_op(
    fold_op: Operation,
) -> ALUOp {
    match fold_op {
        Operation::Add(input, _) => {
                match input {
                    BaseOp::Variable(_, ValueType::Int) => ALUOp::ADD_I32,
                    BaseOp::Variable(_, ValueType::Float) => ALUOp::ADD_FP32,
                    _ => panic!("We don't support this operation yet")
                }
            },
        Operation::Mul(input, _) => {
                match input {
                    BaseOp::Variable(_, ValueType::Int) => ALUOp::MUL_I32,
                    BaseOp::Variable(_, ValueType::Float) => ALUOp::MUL_FP32,
                    _ => panic!("We don't support this operation yet")
                }
            },
        Operation::Sub(input, _) => {
                match input {
                    BaseOp::Variable(_, ValueType::Int) => ALUOp::SUB_I32,
                    BaseOp::Variable(_, ValueType::Float) => ALUOp::SUB_FP32,
                    _ => panic!("We don't support this operation yet")
                }
            },
        Operation::Div(input, _) => {
                match input {
                    BaseOp::Variable(_, ValueType::Int) => ALUOp::DIV_I32,
                    BaseOp::Variable(_, ValueType::Float) => ALUOp::DIV_FP32,
                    _ => panic!("We don't support this operation yet")
                }
            },
        Operation::Max(input, _) => {
                match input {
                    BaseOp::Variable(_, ValueType::Int) => ALUOp::MAX_I32,
                    BaseOp::Variable(_, ValueType::Float) => ALUOp::MAX_FP32,
                    _ => panic!("We don't support this operation yet")
                }
            },
        Operation::Min(input, _) => {
                match input {
                    BaseOp::Variable(_, ValueType::Int) => ALUOp::MIN_I32,
                    BaseOp::Variable(_, ValueType::Float) => ALUOp::MIN_FP32,
                    _ => panic!("We don't support this operation yet")
                }
            },
        Operation::Exp(input) => {
                match input {
                    BaseOp::Variable(_, ValueType::Int) => ALUOp::EXP_I32,
                    BaseOp::Variable(_, ValueType::Float) => ALUOp::EXP_FP32,
                    _ => panic!("We don't support this operation yet")
                }
            },
        Operation::Identity(_) => {
                ALUOp::ID
            },
        Operation::ScaleAdd(operation, _operation1, _operation2) => {
            match operation { // TODO: This is probably trash...
                BaseOp::Variable(_, ValueType::Int) => ALUOp::SCALE_ADD_I32,
                BaseOp::Variable(_, ValueType::Float) => ALUOp::SCALE_ADD_FP32,
                _ => panic!("We don't support this operation yet")
                }
            },
        _ => panic!("We don't support operation {:?} yet", fold_op)
    }
}

impl NodeVisitor for Lowered {
    fn visit_accum(&mut self, accum: &Accum) {
        // Either just use Map and some filter that only triggers on a stop token
        // Or modify the PCU so that it can hold output until a stop token arrives


        // We still need a way to reset the accumulator on a stop token. 
        // Idea: passing stop tokens of right type always reset all accumulators? 
        let function = &accum.fold;
        
        assert!(function.operations.len() == 1, "We only support single operation accumulators for now.");
        assert!(function.n_outputs == 1, "We only support single output accumulator functions for now.");
        assert!(function.n_inputs == 2, "We only support single input accumulator functions (input + acc feedback) for now.");
        assert_eq!(*self.simd_map.get(&accum.output).unwrap_or(&1usize), 1, "Accumulator output only supports SIMD 1");

        let fold_op = get_fold_op(function.operations[0].0.clone());

        let hw_pcu = pcu::HwConfig {
            stage_configs: vec![
                stage::StageHwConfig {
                    supported_ops: HashSet::from([StageHwOp::ACCUMULATE(fold_op)])
                }],
            num_simd_lanes: self.simd_map.get(&accum.input[0]).unwrap_or(&1).clone(),
            num_register_sets: 1,
            num_vector_input_ports: 1,
            num_vector_outputs: 1,
        };

        let rt_pcu = pcu::RtConfig {
            stage_configs: vec![StageRtConfig {
                    
                    op: StageRtOp::ACCUMULATE(fold_op, vec![stage::ALUInput::PREV(0)], 0, accum.rank),
                    
                }],
            dequeue_from_inputs: HashSet::from([0]),
            enqueue_to_outputs: HashSet::from([0]),
        };
    
        let inputs = accum.get_inputs().iter().map(|i| self.receivers.remove(i).unwrap()).collect::<Vec<_>>();
        let outputs = accum.get_outputs().iter().map(|o| self.senders.remove(o).unwrap()).collect::<Vec<_>>();
        let pcu = pcu::PCU::new(hw_pcu, rt_pcu, inputs, outputs);
        self.pcus.push(pcu);
    }
    
    fn visit_bufferize(&mut self, _node: &Bufferize) {}

    fn visit_concatenate(&mut self, node: &Concatenate) {
        let hw_pcu = pcu::HwConfig {
            stage_configs: vec![StageHwConfig {
                supported_ops: HashSet::from([StageHwOp::CONCAT])
            }],
            num_simd_lanes: 1,
            num_register_sets: 2,
            num_vector_input_ports: 2,
            num_vector_outputs: 1,
        };

        let rt_pcu = pcu::RtConfig {
            stage_configs: vec![StageRtConfig {
                op: StageRtOp::CONCAT(0, 1, 0, node.rank)
            }],
            dequeue_from_inputs: HashSet::from([0, 1]),
            enqueue_to_outputs: HashSet::from([0])
        };

        let input_0 = self.receivers.remove(&node.inputs[0]).unwrap();
        let input_1 = self.receivers.remove(&node.inputs[1]).unwrap();
        let output = self.senders.remove(&node.output).unwrap();

        let pcu = pcu::PCU::new(hw_pcu, rt_pcu, vec![input_0, input_1], vec![output]);
        self.pcus.push(pcu);
    }
    
    fn visit_enumerate(&mut self, node: &Enumerate) {
        assert!(node.inputs.len() == 1, "Enumerate node should only have one input.");
        assert!(self.simd_map.get(&node.inputs[0]).unwrap_or(&1) == &1, "Enumerate input must have SIMD 1 for now");

        let hw_pcu = pcu::HwConfig {
            stage_configs: vec![
                StageHwConfig {
                    supported_ops: HashSet::from([StageHwOp::ENUMERATE])
                }],
            num_simd_lanes: 1,
            num_register_sets: 2,
            num_vector_input_ports: 2,
            num_vector_outputs: 2,
        };

        let rt_pcu = pcu::RtConfig {
            stage_configs: vec![
                StageRtConfig { 
                    op: StageRtOp::ENUMERATE(0, vec![0, 1], node.size)
                }],
            dequeue_from_inputs: HashSet::from([0]),
            enqueue_to_outputs: HashSet::from([0, 1])
        };

        let inputs = node.get_inputs().iter().map(|i| self.receivers.remove(i).unwrap()).collect::<Vec<_>>();
        let outputs = node.get_outputs().iter().map(|o| self.senders.remove(o).unwrap()).collect::<Vec<_>>();

        let pcu = pcu::PCU::new(hw_pcu, rt_pcu, inputs, outputs);
        self.pcus.push(pcu);
    }
    
    fn visit_flatmap(&mut self, node: &FlatMap) {
        // Just connect the flatmap input to the function output. 
        let hw_pcu = pcu::HwConfig {
            stage_configs: vec![StageHwConfig {
                supported_ops: HashSet::from([StageHwOp::FLATMAP])
            }],
            num_simd_lanes: 1,
            num_register_sets: 1,
            num_vector_input_ports: 1,
            num_vector_outputs: 1,
        };

        let rt_pcu = pcu::RtConfig {
            stage_configs: vec![StageRtConfig {
                op: StageRtOp::FLATMAP(0, 0, node.rank)
            }],
            dequeue_from_inputs: HashSet::from([0]),
            enqueue_to_outputs: HashSet::from([0])
        };

        let input = self.receivers.remove(&node.fn_rcv).unwrap();
        let output = self.senders.remove(&node.out_stream).unwrap();

        let pcu = pcu::PCU::new(hw_pcu, rt_pcu, vec![input], vec![output]);
        self.pcus.push(pcu);
    }
    
    fn visit_flatten(&mut self, node: &Flatten) {
        let hw_pcu = pcu::HwConfig {
            stage_configs: vec![StageHwConfig {
                supported_ops: HashSet::from([StageHwOp::FLATTEN])
            }],
            num_simd_lanes: 1,
            num_register_sets: 1,
            num_vector_input_ports: 1,
            num_vector_outputs: 1,
        };

        let rt_pcu = pcu::RtConfig {
            stage_configs: vec![StageRtConfig {
                op: StageRtOp::FLATTEN(0, 0, node.sizes.clone()) // TODO: This should maybe be multiple stages instead.
            }],
            dequeue_from_inputs: HashSet::from([0]),
            enqueue_to_outputs: HashSet::from([0])
        };

        let input = self.receivers.remove(&node.input).unwrap();
        let output = self.senders.remove(&node.output).unwrap();

        let pcu = pcu::PCU::new(hw_pcu, rt_pcu, vec![input], vec![output]);
        self.pcus.push(pcu);
    }
    
    fn visit_fnblock(&mut self, _node: &FnBlock) {
        todo!("We need to implement this. This is a very important node.")
    }
    
    fn visit_map(&mut self, node: &Map) {
        // println!("Building Map for node {}: {:#?}", node.id, node.func);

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
                        return ($impl_fp, inputs, *$target)
                    } else {
                        return ($impl_int, inputs, *$target)
                    };
                }
            }
        }

        let aluops: Vec<(ALUOp, Vec<ALUInput>, usize)> = function.operations.iter().map(|(op, target)| {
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
        let num_register_sets = function.operations.iter().map(|op| op.1+1 /* because we're using lengths, not indexes */).chain(std::iter::once(function.n_inputs)).max().unwrap();

        let hw_pcu = pcu::HwConfig {
            stage_configs: aluops.iter().map(|(op, _, _)| StageHwConfig{ supported_ops: HashSet::from([StageHwOp::MAP(*op)])}).collect(),
            num_simd_lanes: self.simd_map.get(&node.output).unwrap_or(&1).clone(),
            num_register_sets,
            num_vector_input_ports: node.inputs.len(),
            num_vector_outputs: 1,
        };

        let rt_pcu = pcu::RtConfig {
            stage_configs: aluops.into_iter().map(|(op, inputs, target)| StageRtConfig {
                op: StageRtOp::MAP(op, inputs, target)
            }).collect(),
            dequeue_from_inputs: (0..node.inputs.len()).collect(),
            enqueue_to_outputs: HashSet::from([0])
        };

        // println!("HW Config: {:#?}", hw_pcu);
        // println!("RT Config: {:#?}", rt_pcu);

        let inputs = node.get_inputs().iter().map(|i| self.receivers.remove(i).unwrap()).collect::<Vec<_>>();
        let outputs = node.get_outputs().iter().map(|o| self.senders.remove(o).unwrap()).collect::<Vec<_>>();

        let pcu = pcu::PCU::new(hw_pcu, rt_pcu, inputs, outputs);
        self.pcus.push(pcu);
    }
    
    fn visit_partition(&mut self, _node: &Partition) {
        todo!("Need to do this eventually. Naive attention does not require this, though.")
    }
    
    fn visit_parallelize(&mut self, node: &Parallelize) {
        let hw_pcu = pcu::HwConfig {
            stage_configs: vec![StageHwConfig {
                supported_ops: HashSet::from([StageHwOp::PARALLELIZE])
            }],
            num_simd_lanes: 1,
            num_register_sets: node.par_factor,
            num_vector_input_ports: 1,
            num_vector_outputs: node.par_factor,
        };
        

        let rt_pcu = pcu::RtConfig {
            stage_configs: vec![StageRtConfig {
                op: StageRtOp::PARALLELIZE(0, (0..node.par_factor).collect::<Vec<_>>(), node.parallelized_dim)
            }],
            dequeue_from_inputs: HashSet::from([0]),
            enqueue_to_outputs: (0..node.par_factor).collect::<HashSet<_>>(),
        };

        let input = self.receivers.remove(&node.input).unwrap();
        let outputs = node.outputs.iter().map(|o| self.senders.remove(&o).unwrap()).collect::<Vec<_>>();

        let pcu = pcu::PCU::new(hw_pcu, rt_pcu, vec![input], outputs);
        self.pcus.push(pcu);
    }

    fn visit_promote(&mut self, node: &Promote) {
        let hw_pcu = pcu::HwConfig {
            stage_configs: vec![StageHwConfig {
                supported_ops: HashSet::from([StageHwOp::PROMOTE])
            }],
            num_simd_lanes: 1,
            num_register_sets: 1,
            num_vector_input_ports: 1,
            num_vector_outputs: 1,
        };

        let rt_pcu = pcu::RtConfig {
            stage_configs: vec![StageRtConfig {
                op: StageRtOp::PROMOTE(0, 0, node.st)
            }],
            dequeue_from_inputs: HashSet::from([0]),
            enqueue_to_outputs: HashSet::from([0])
        };

        let input = self.receivers.remove(&node.input).unwrap();
        let output = self.senders.remove(&node.output).unwrap();

        let pcu = pcu::PCU::new(hw_pcu, rt_pcu, vec![input], vec![output]);
        self.pcus.push(pcu);
    }
    
    fn visit_reassemble(&mut self, _node: &Reassemble) {
        
        todo!("Need to do this eventually. Naive attention does not require this, though.")
    }
    
    fn visit_repeat(&mut self, node: &Repeat) {
        let hw_cfg = pcu::HwConfig {
            stage_configs: vec![StageHwConfig {
                supported_ops: HashSet::from([StageHwOp::REPEAT_N])
            }],
            num_simd_lanes: 1,
            num_register_sets: 2,
            num_vector_input_ports: 2,
            num_vector_outputs: 1,
        };

        let rt_cfg = pcu::RtConfig {
            stage_configs: vec![StageRtConfig {
                op: StageRtOp::REPEAT_N(0, 1, 0)
            }],
            dequeue_from_inputs: HashSet::from([0, 1]),
            enqueue_to_outputs: HashSet::from([0])
        };

        let input_data = self.receivers.remove(&node.input).unwrap();
        let input_count = self.receivers.remove(&node.count).unwrap();
        let output_data = self.senders.remove(&node.output).unwrap();
        

        let pcu = pcu::PCU::new(hw_cfg, rt_cfg, vec![input_data, input_count], vec![output_data]);
        self.pcus.push(pcu);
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
            stage_configs: vec![StageRtConfig { op: StageRtOp::REPEAT_REF(0, 1, 0) }],
            dequeue_from_inputs: vec![0, 1].into_iter().collect(),
            enqueue_to_outputs: vec![0].into_iter().collect()
        };

        let input = self.receivers.remove(&node.input).unwrap();
        let ref_input = self.receivers.remove(&node.count).unwrap();
        let output = self.senders.remove(&node.output).unwrap();

        let pcu = pcu::PCU::new(hw_config, rt_config, vec![input, ref_input], vec![output]);
        self.pcus.push(pcu);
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
            stage_configs: vec![StageRtConfig { op: StageRtOp::REPEAT_STATIC(0, 0, node.count) }],
            dequeue_from_inputs: HashSet::from([0]),
            enqueue_to_outputs: HashSet::from([0]),
        };

        let pcu = pcu::PCU::new(hw_config, repeat_config, vec![input], vec![output]);
        self.pcus.push(pcu);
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
            match e {
                hop::primitives::elem::Elem::Val(x) => {
                    let content = match x {
                        Value::UInt(x) => Scalar::U32(*x),
                        Value::Int(x) => Scalar::I32(*x),
                        Value::Float(x) => Scalar::FP32(*x),
                    };
                    ScalarVec::new(vec![content])
                },
                hop::primitives::elem::Elem::Stop(x) => ScalarVec::new(vec![Scalar::StopToken(*x)]),
            }
        ).next();

        let rt_config = pcu::RtConfig {
            stage_configs: vec![StageRtConfig {
                op: StageRtOp::RESHAPE(0, 0, node.split_dims.clone(), node.chunk_sizes.clone(), elem),
            }],
            dequeue_from_inputs: HashSet::from([0]),
            enqueue_to_outputs: HashSet::from([0]),
        };

        let input = self.receivers.remove(&node.input).unwrap();
        let output = self.senders.remove(&node.output).unwrap();

        let pcu = pcu::PCU::new(hw_config, rt_config, vec![input], vec![output]);
        self.pcus.push(pcu);
    }
    
    fn visit_scan(&mut self, node: &Scan) {
        let function = node.scan_fn.clone();

        assert!(function.operations.len() == 1, "We only support single operation scans for now because of II issues.");
        let fold_op = get_fold_op(function.operations[0].0.clone());

        let hw_pcu = pcu::HwConfig {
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

        let rt_pcu = pcu::RtConfig {
            stage_configs: vec![StageRtConfig {
                    
                    op: StageRtOp::SCAN(fold_op, vec![stage::ALUInput::PREV(0)], 0, init, node.rank),
                    
                }],
            dequeue_from_inputs: HashSet::from([0]),
            enqueue_to_outputs: HashSet::from([0]),
        };

        let inputs = node.get_inputs().iter().map(|i| self.receivers.remove(i).unwrap()).collect::<Vec<_>>();
        let outputs = node.get_outputs().iter().map(|o| self.senders.remove(o).unwrap()).collect::<Vec<_>>();
        let pcu = pcu::PCU::new(hw_pcu, rt_pcu, inputs, outputs);
        self.pcus.push(pcu);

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
            stage_configs: vec![StageRtConfig{ op: StageRtOp::BROADCAST(0, (0..node.outputs.len()).collect()) }],
            dequeue_from_inputs: vec![0].into_iter().collect(),
            enqueue_to_outputs: (0..node.outputs.len()).collect(),
        };

        let inputs = node.get_inputs().iter().map(|i| self.receivers.remove(i).unwrap()).collect::<Vec<_>>();
        let outputs = node.get_outputs().iter().map(|o| self.senders.remove(o).unwrap()).collect::<Vec<_>>();

        let pcu = pcu::PCU::new(hw_config, rt_config, inputs, outputs);
        self.pcus.push(pcu);
    }
}

impl Lowered {
    pub fn new(nodes: &Vec<Box<dyn Node>>, 
        pgm: &mut ProgramBuilder, 
        simd_map: &HashMap<EdgeID, usize>) -> 
        (Self, 
            HashMap<EdgeID, Sender<ScalarVec>>, 
            HashMap<EdgeID, Receiver<ScalarVec>>,
            HashMap<EdgeID, ChannelID>
        ) {
        
        // Construct all channels.
        let vpmu_grid = create_vpmu_grid(PMU_N, pgm); 
        let mut pmus = Vec::new();
        let (mut senders, mut receivers) = Lowered::init_channels(&mut pmus, vpmu_grid, &nodes, pgm);
        
        let edge_ids_to_channel_ids: HashMap<EdgeID, ChannelID> = senders.iter().map(|(k, v)| (*k, v.id())).collect();

        let all_input_ids: HashSet<_> = nodes.iter().flat_map(|n| n.get_inputs()).collect(); // All channels that are not in the output of any node
        let all_output_ids: HashSet<_> = nodes.iter().flat_map(|n| n.get_outputs()).collect(); // All channels that are not in the input of any node
        
        let external_input_ids: HashSet<_> = all_input_ids.iter().filter(|c| !all_output_ids.contains(c)).map(|c| c.clone()).collect();
        let external_output_ids: HashSet<_> = all_output_ids.iter().filter(|c| !all_input_ids.contains(c)).map(|c| c.clone()).collect();

        let external_inputs: HashMap<_, _> = external_input_ids.iter().map(|c| (c.clone(), senders.remove(c).unwrap())).collect();
        let external_outputs: HashMap<_, _> = external_output_ids.iter().map(|c| (c.clone(), receivers.remove(c).unwrap())).collect();

        let internal_inputs = receivers;
        let internal_outputs = senders;

        // Reset internal state of PCU.rs
        pcu::CHANNEL_MAP.lock().unwrap().clear();
        pcu::PCU_FP_OP_COUNTER.store(0, Ordering::SeqCst);
        pcu::PCU_META_OP_COUNTER.store(0, Ordering::SeqCst);

        // Use internal channels to instantiate the nodes
        let mut lowered = Lowered {
            pcus: Vec::new(), pmus, senders: internal_outputs, receivers: internal_inputs, simd_map: simd_map.clone()
        };

        nodes.iter().for_each(|n| {
            n.accept(&mut lowered)
        });

        let senders = mem::take(&mut lowered.senders);
        let pmus = &mut lowered.pmus;
        
        for s in senders.iter() {
            let r = lowered.receivers.remove(&s.0).unwrap();

            let (input_send, input_recv) = pgm.unbounded();
            let mut input_recv = Some(input_recv);
            let mut input_send = Some(input_send);

            for pmu in pmus.iter_mut() {
                for (i, input) in pmu.rt_data.data_input_from_pcu.iter().enumerate() {
                    if input.id() == s.1.id() {
                        pmu.rt_data.data_input_from_pcu[i] = input_recv.take().expect("input_recv already used");
                        pmu.rt_data.data_input_from_pcu[i].attach_receiver(pmu);

                        s.1.attach_sender(pmu);
                        r.attach_receiver(pmu);
                        break;
                    }
                }
                for (i, output) in pmu.rt_data.data_output_to_pcu.iter().enumerate() {
                    if output.id() == s.1.id() {
                        pmu.rt_data.data_output_to_pcu[i] = input_send.take().expect("input_send already used");
                        pmu.rt_data.data_output_to_pcu[i].attach_sender(pmu);
                        break;
                    }
                }
            }
            // let mut broadcast = BroadcastContext::new(r);
            // broadcast.add_target(s.1);
            // pgm.add_child(broadcast);
        }

        // Pass external channels to the caller
        (lowered, external_inputs, external_outputs, edge_ids_to_channel_ids)
    }

    // Returns input channels and output channels.
    fn init_channels(pmus: &mut Vec<VPMU>, mut vpmus: Vec<Vec<Option<(VPMU, Vec<Sender<ScalarVec>>, Vec<Receiver<ScalarVec>>, Vec<Sender<ScalarVec>>, Vec<Receiver<ScalarVec>>)>>>, nodes: &Vec<Box<dyn Node>>, pgm: &mut ProgramBuilder) -> (HashMap<EdgeID, Sender<ScalarVec>>, HashMap<EdgeID, Receiver<ScalarVec>>) {
        let mut channels = HashSet::new();
        let mut senders = HashMap::new();
        let mut receivers = HashMap::new();

        for (index, n) in nodes.iter().enumerate() {
            if let Some(buf) = n.as_any().downcast_ref::<Bufferize>() {
                let row = index / PMU_N;
                let col = index % PMU_N;
                let vpmu_tuple = std::mem::replace(&mut vpmus[row][col], None);
                if let Some((mut vpmu, input_send, token_recv, data_req_senders, data_recvs)) = vpmu_tuple {
                    vpmu.rt_config.stop_token = n.get_rank();
                    pmus.push(vpmu);

                    // Move into iterators
                    let mut token_recv_iter = token_recv.into_iter();
                    let mut input_send_iter = input_send.into_iter();
                    let mut data_req_senders_iter = data_req_senders.into_iter();
                    let mut data_recvs_iter = data_recvs.into_iter();
                
                    let mut token_senders = HashMap::new();
                    let mut token_receivers = HashMap::new();
                    // token senders go to token_recv
                    for (c, recv) in buf.token_outputs.iter().zip(&mut token_recv_iter) {
                        token_receivers.insert(*c, recv);
                    }
                    // token receiver send from data_req_sender
                    for (c, sender) in buf.token_requests.iter().zip(&mut data_req_senders_iter) {
                        token_senders.insert(*c, sender);
                    }

                    for c in buf.token_outputs.iter().chain(buf.token_requests.iter()) {
                        let recv = token_receivers.remove(c);
                        let send = token_senders.remove(c);

                        match (recv, send) {
                            (Some(recv), Some(send)) => {
                                let mut broadcast = BroadcastContext::new(recv);
                                broadcast.add_target(send);
                                pgm.add_child(broadcast);
                            }
                            (Some(recv), None) => {
                                receivers.insert(*c, recv);
                            }
                            (None, Some(send)) => {
                                senders.insert(*c, send);
                            }
                            (None, None) => {}
                        }
                    }

                    // connect input of pmu
                    for (c, receiver) in buf.data_inputs.iter().zip(&mut input_send_iter) {
                        senders.insert(*c, receiver);
                    }

                    // connect output
                    for (c, receiver) in buf.data_outputs.iter().zip(&mut data_recvs_iter) {
                        receivers.insert(*c, receiver);
                    }

                    // Now you can still access leftovers
                    remove_unused_channels(pgm, input_send_iter.collect(), token_recv_iter.collect(), data_req_senders_iter.collect(), data_recvs_iter.collect(),
                    );
                }
            } else {
                let inputs = n.get_inputs();
                let outputs = n.get_outputs();
                
                inputs.iter().chain(outputs.iter()).for_each(|c| {
                    channels.insert(*c);
                });
            }
            
        }

        for index in 0..PMU_N * PMU_N {
            
            // Create generator that sends data to this VPMU
            let row = index / PMU_N;
            let col = index % PMU_N;
            let vpmu_tuple = std::mem::replace(&mut vpmus[row][col], None);
            if let Some((vpmu, input_send, token_recv, data_req_senders, data_recvs)) = vpmu_tuple {
                pmus.push(vpmu);

                remove_unused_channels(pgm, input_send, token_recv, data_req_senders, data_recvs);
            }
        }

        channels.iter().for_each(|c| {
            if senders.contains_key(c) || receivers.contains_key(c) {
                return;
            }
            let (sender, receiver) = pgm.unbounded();
            senders.insert(*c, sender);
            receivers.insert(*c, receiver);
        });

        (senders, receivers)
    }
}

fn remove_unused_channels(pgm: &mut ProgramBuilder<'_>, mut input_send: Vec<Sender<ScalarVec>>, mut token_recv: Vec<Receiver<ScalarVec>>, mut data_req_senders: Vec<Sender<ScalarVec>>, mut data_recvs: Vec<Receiver<ScalarVec>>) {
    while token_recv.len() > 0 {
        let mut broadcast = BroadcastContext::new(token_recv.remove(0));
        broadcast.add_target(data_req_senders.remove(0));
        pgm.add_child(broadcast);
    }

    while input_send.len() > 0 {
        let gen = GeneratorContext::new(
            move || {
                (0..0).map(move |x| ScalarVec { data: vec![Scalar::I32((x) as i32)] })
            },
            input_send.remove(0)
        );
        pgm.add_child(gen);
    }
                
    // Create checker that verifies output from this VPMU
    while data_recvs.len() > 0 {
        let check = ConsumerContext::new(
            data_recvs.remove(0)
        );
        pgm.add_child(check);
    }
}