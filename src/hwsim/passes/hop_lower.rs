/// This pass goes through the graph and lowers the nodes to PCU and PMU nodes.

use core::panic;
use std::collections::{HashMap, HashSet};
use std::sync::atomic::Ordering;

use dam::channel::{ChannelID, Receiver, Sender};
use dam::simulation::ProgramBuilder;
use crate::hwsim::graph::function::{Operation, Value, ValueType};
use crate::hwsim::graph::node_visitor::NodeVisitor;
use crate::hwsim::graph::nodes::*;

use crate::hwsim::hwlib::{pcu, stage};
use crate::hwsim::hwlib::stage::{ALUInput, ALUOp, StageHwConfig, StageHwOp, StageRtConfig, StageRtOp};
use crate::hwsim::scalar::Scalar;

use super::super::hwlib::primitive_pmu::{self, PrimitivePMU, PrimitivePMUHwConfig};
use super::super::types::ScalarVec;

pub struct Lowered {
    senders: HashMap<EdgeID, Sender<ScalarVec>>, // Maps from Graph EdgeID to Sender
    receivers: HashMap<EdgeID, Receiver<ScalarVec>>,  // Maps from Graph EdgeID to Receiver
    simd_map: HashMap<EdgeID, usize>, // Desired SIMD width for each channel
    
    pub pcus: Vec<pcu::PCU>,
    pub pmus: Vec<primitive_pmu::PrimitivePMU>
}

fn get_fold_op(
    fold_op: Operation,
) -> ALUOp {
    match fold_op {
        Operation::Add(input, _) => {
                        match input.as_ref() {
                            Operation::Variable(_, ValueType::Int) => ALUOp::ADD_I32,
                            Operation::Variable(_, ValueType::Float) => ALUOp::ADD_FP32,
                            _ => panic!("We don't support this operation yet")
                        }
            },
        Operation::Mul(input, _) => {
                match input.as_ref() {
                    Operation::Variable(_, ValueType::Int) => ALUOp::MUL_I32,
                    Operation::Variable(_, ValueType::Float) => ALUOp::MUL_FP32,
                    _ => panic!("We don't support this operation yet")
                }
            },
        Operation::Sub(input, _) => {
                match input.as_ref() {
                    Operation::Variable(_, ValueType::Int) => ALUOp::SUB_I32,
                    Operation::Variable(_, ValueType::Float) => ALUOp::SUB_FP32,
                    _ => panic!("We don't support this operation yet")
                }
            },
        Operation::Div(input, _) => {
                match input.as_ref() {
                    Operation::Variable(_, ValueType::Int) => ALUOp::DIV_I32,
                    Operation::Variable(_, ValueType::Float) => ALUOp::DIV_FP32,
                    _ => panic!("We don't support this operation yet")
                }
            },
        Operation::Max(input, _) => {
                match input.as_ref() {
                    Operation::Variable(_, ValueType::Int) => ALUOp::MAX_I32,
                    Operation::Variable(_, ValueType::Float) => ALUOp::MAX_FP32,
                    _ => panic!("We don't support this operation yet")
                }
            },
        Operation::Min(input, _) => {
                match input.as_ref() {
                    Operation::Variable(_, ValueType::Int) => ALUOp::MIN_I32,
                    Operation::Variable(_, ValueType::Float) => ALUOp::MIN_FP32,
                    _ => panic!("We don't support this operation yet")
                }
            },
        Operation::Exp(input) => {
                match input.as_ref() {
                    Operation::Variable(_, ValueType::Int) => ALUOp::EXP_I32,
                    Operation::Variable(_, ValueType::Float) => ALUOp::EXP_FP32,
                    _ => panic!("We don't support this operation yet")
                }
            },
        Operation::Identity(_) => {
                ALUOp::ID
            },
        Operation::ScaleAdd(operation, _operation1, _operation2) => {
            match operation.as_ref() { // TODO: This is probably trash...
                Operation::Variable(_, ValueType::Int) => ALUOp::SCALE_ADD_I32,
                Operation::Variable(_, ValueType::Float) => ALUOp::SCALE_ADD_FP32,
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
    
    fn visit_bufferize(&mut self, node: &Bufferize) {
        let simd_values: Vec<_> = node.data_outputs.iter().map(|o| *self.simd_map.get(&o).unwrap_or(&1)).collect();
        assert!(simd_values.windows(2).all(|w| w[0] == w[1]), "All SIMD values must be equal");

        let primitive_pmu_hw = PrimitivePMUHwConfig {
            storage_num_values: 0,
            input_simd:  node.data_inputs. iter().map(|din|  *self.simd_map.get(din ).unwrap_or(&1)).collect(),
            output_simd: node.data_outputs.iter().map(|dout| *self.simd_map.get(dout).unwrap_or(&1)).collect(),
            num_outputs: node.data_outputs.len(),
            num_inputs: node.data_inputs.len(),
        };

        let primitive_pmu_rt = primitive_pmu::PrimitivePMURtConfig {
            stop_tokens: vec![node.rank],
        };

        let data_input = node.data_inputs.iter().map(|i| self.receivers.remove(i).unwrap()).collect();
        let token_output = node.token_outputs.iter().map(|o| self.senders.remove(o).unwrap()).collect();

        let token_requests = node.token_requests.iter().map(|i| self.receivers.remove(i).unwrap()).collect::<Vec<_>>();
        let data_outputs = node.data_outputs.iter().map(|o| self.senders.remove(o).unwrap()).collect::<Vec<_>>();

        let pmu = PrimitivePMU::new(primitive_pmu_hw, primitive_pmu_rt, data_input, token_output, token_requests, data_outputs);
        self.pmus.push(pmu);
    }

    fn visit_concatenate(&mut self, node: &Concatenate) {
        let hw_pcu = pcu::HwConfig {
            stage_configs: vec![StageHwConfig {
                supported_ops: HashSet::from([StageHwOp::CONCAT])
            }],
            num_simd_lanes: 1,
            num_register_sets: 1,
            num_vector_input_ports: 1,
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
                    supported_ops: HashSet::from([StageHwOp::MAP(ALUOp::ADD_I32), StageHwOp::MAP(ALUOp::MUL_I32)])
                }],
            num_simd_lanes: 1,
            num_register_sets: 2,
            num_vector_input_ports: 2,
            num_vector_outputs: 2,
        };

        let rt_pcu = pcu::RtConfig {
            stage_configs: vec![
                StageRtConfig { 
                    op: StageRtOp::MAP(ALUOp::ADD_I32, 
                    vec![ALUInput::CONSTANT(Scalar::I32(1)),
                    ALUInput::PREV(1)],
                    1
                )}],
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
        // TODO: Handle this properly...

        node.inputs.iter().for_each(|i| {
            assert!(self.simd_map.get(i).unwrap_or(&1) == self.simd_map.get(&node.output).unwrap_or(&1), "Map step input and output must have same SIMD");
        });

        // Destination of the Map node
        let function = node.func.clone();

        assert_eq!(function.n_outputs, 1);
        
        struct RegisterAllocator {
            allocated_registers: usize
        }

        impl RegisterAllocator {
            fn aquire_register(&mut self) -> usize {
                let new_id = self.allocated_registers;
                self.allocated_registers += 1;
                new_id
            }
        }

        fn build_aluops(op: Operation, aluops: &mut Vec<(ALUOp, Vec<usize>, usize)>, allocator: &mut RegisterAllocator) -> (ValueType, usize) {
            macro_rules! handle_op {
                ($inputs:expr, $int_op:expr, $float_op:expr) => {
                    {
                        let input_registers = $inputs.iter()
                            .map(|input| build_aluops(*input.clone(), aluops, allocator))
                            .collect::<Vec<_>>();

                        let out = allocator.aquire_register();

                        let value_type = input_registers.iter()
                            .map(|(t, _)| t)
                            .fold(None, |acc, &t| match acc {
                                None => Some(t),
                                Some(prev) if prev == t => Some(t),
                                _ => panic!("Mismatched input types for operation"),
                            })
                            .expect("No inputs provided");

                        match value_type {
                            ValueType::Int => {
                                aluops.push(($int_op, input_registers.iter().map(|(_, r)| *r).collect(), out));
                                (ValueType::Int, out)
                            },
                            ValueType::Float => {
                                aluops.push(($float_op, input_registers.iter().map(|(_, r)| *r).collect(), out));
                                (ValueType::Float, out)
                            },
                            _ => panic!("We don't support this operation yet"),
                        }
                    }
                };
            }

            match op {
                Operation::Add(i1, i2) => { handle_op!(vec![i1, i2], ALUOp::ADD_I32, ALUOp::ADD_FP32) }
                Operation::Sub(i1, i2) => { handle_op!(vec![i1, i2], ALUOp::SUB_I32, ALUOp::SUB_FP32) }
                Operation::Mul(i1, i2) => { handle_op!(vec![i1, i2], ALUOp::MUL_I32, ALUOp::MUL_FP32) }
                Operation::Div(i1, i2) => { handle_op!(vec![i1, i2], ALUOp::DIV_I32, ALUOp::DIV_FP32) }
                Operation::Lt(i1, i2) => { handle_op!(vec![i1, i2], ALUOp::LT_I32, ALUOp::LT_FP32) }
                Operation::Max(i1, i2) => { handle_op!(vec![i1, i2], ALUOp::MAX_I32, ALUOp::MAX_FP32) }
                Operation::Min(i1, i2) => { handle_op!(vec![i1, i2], ALUOp::MIN_I32, ALUOp::MIN_FP32) }
                Operation::Exp(i1) => { handle_op!(vec![i1], ALUOp::EXP_I32, ALUOp::EXP_FP32) }
                Operation::Identity(i1) => { handle_op!(vec![i1], ALUOp::ID, ALUOp::ID) }
                Operation::Constant(value) => {
                                match value {
                                    Value::Int(_) => (ValueType::Int, allocator.aquire_register()),
                                    Value::Float(_) => (ValueType::Float, allocator.aquire_register()),
                                    _ => panic!("We don't support this operation yet")
                                }
                            },
                Operation::Variable(v, value_type) => {(value_type, v)},
                Operation::Square(operation) => { handle_op!(vec![operation], ALUOp::SQUARE_I32, ALUOp::SQUARE_FP32) }
                Operation::Pow(operation, operation1) => { handle_op!(vec![operation, operation1], ALUOp::POW_I32, ALUOp::POW_FP32) }
                Operation::Tanh(operation) => { handle_op!(vec![operation], ALUOp::TANH_I32, ALUOp::TANH_FP32) },
                Operation::ScaleAdd(_operation, _operation1, _operation2) => todo!(),
                Operation::RepeatStatic(_) => panic!("This node should have been eliminated."),
                Operation::ExpandStatic(_, _) => panic!("This node should have been eliminated."),
                Operation::Permute(_, _) => panic!("This node should have been eliminated."),

            }
        }

        let mut aluops = Vec::new();
        let mut allocator = RegisterAllocator { allocated_registers: function.n_inputs };

        let _ = build_aluops(node.func.operations[0].0.clone(), &mut aluops, &mut allocator);

        // Set output register of last map operation to 0
        if let Some(last) = aluops.last_mut() {
            last.2 = 0;
        }

        let hw_ops = aluops.iter().map(|(op, _input, _out)| StageHwOp::MAP(*op)).collect::<HashSet<_>>();
        let hw_pcu = pcu::HwConfig {
            stage_configs: vec![
                StageHwConfig {
                    supported_ops: hw_ops
                }],
            num_simd_lanes: self.simd_map.get(&node.output).unwrap_or(&1).clone(),
            num_register_sets: allocator.allocated_registers,
            num_vector_input_ports: function.n_inputs,
            num_vector_outputs: function.n_outputs
        };

        let ops = aluops.iter().map(|(op, input, out)| StageRtConfig{ op: StageRtOp::MAP(*op, input.iter().map(|i| ALUInput::PREV(*i)).collect(), *out) }).collect();
        let rt_pcu = pcu::RtConfig {
            stage_configs: ops,
            dequeue_from_inputs: (0..function.n_inputs).collect::<HashSet<_>>(),
            enqueue_to_outputs: HashSet::from([0])
        };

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
            num_register_sets: 1,
            num_vector_input_ports: 1,
            num_vector_outputs: node.par_factor,
        };
        

        let rt_pcu = pcu::RtConfig {
            stage_configs: vec![StageRtConfig {
                op: StageRtOp::PARALLELIZE(0, (0..node.par_factor).collect::<Vec<_>>(), node.parallelized_dim)
            }],
            dequeue_from_inputs: HashSet::from([0]),
            enqueue_to_outputs: HashSet::from([0])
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
            stage_configs: vec![StageHwConfig { supported_ops: HashSet::from([StageHwOp::REPEAT_N]) }],
            num_simd_lanes: self.simd_map.get(&node.output).unwrap_or(&1).clone(),
            num_register_sets: 1,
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
            num_register_sets: 1,
            num_vector_input_ports: 1,
            num_vector_outputs: node.outputs.len(),
        };

        let rt_config = pcu::RtConfig {
            stage_configs: vec![StageRtConfig{ op: StageRtOp::BROADCAST(0, 0, 1) }],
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
        let (mut senders, mut receivers) = Lowered::init_channels(&nodes, pgm);
        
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
            pcus: Vec::new(), pmus: Vec::new(), senders: internal_outputs, receivers: internal_inputs, simd_map: simd_map.clone()
        };

        nodes.iter().for_each(|n| {
            println!("Lowering node: {:?}", n);
            n.accept(&mut lowered)
        });

        // Pass external channels to the caller
        (lowered, external_inputs, external_outputs, edge_ids_to_channel_ids)
    }

    // Returns input channels and output channels.
    fn init_channels(nodes: &Vec<Box<dyn Node>>, pgm: &mut ProgramBuilder) -> (HashMap<EdgeID, Sender<ScalarVec>>, HashMap<EdgeID, Receiver<ScalarVec>>) {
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
}