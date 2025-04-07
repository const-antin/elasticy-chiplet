/// This pass goes through the graph and lowers the nodes to PCU and PMU nodes.

use core::panic;
use std::collections::{HashMap, HashSet};
use std::sync::atomic::Ordering;

use dam::channel::{ChannelID, Receiver, Sender};
use dam::simulation::ProgramBuilder;
use dam::utility_contexts::{BroadcastContext, CheckerContext, ConsumerContext, GeneratorContext};
use crate::hwsim::graph::function::{Operation, Value, ValueType};
use crate::hwsim::graph::node_visitor::NodeVisitor;
use crate::hwsim::graph::nodes::*;

use crate::hwsim::hwlib::allocate_vpmus::create_vpmu_grid;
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

        let fold_op = match function.operations[0].0.clone() {
            Operation::Pow(input, _) => {
                match input.as_ref() {
                    Operation::Variable(_, ValueType::Int) => ALUOp::POW_I32,
                    Operation::Variable(_, ValueType::Float) => ALUOp::POW_FP32,
                    _ => panic!("We don't support this operation yet")
                }
            },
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
            _ => panic!("We don't support this operation yet")
        };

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
                    
                    op: StageRtOp::Accumulate(fold_op, vec![stage::ALUInput::PREV(0)], 0, accum.rank),
                    
                }],
            dequeue_from_inputs: HashSet::from([0]),
            enqueue_to_outputs: HashSet::from([0]),
        };
    
        let inputs = accum.get_inputs().iter().map(|i| self.receivers.remove(i).unwrap()).collect::<Vec<_>>();
        let outputs = accum.get_outputs().iter().map(|o| self.senders.remove(o).unwrap()).collect::<Vec<_>>();
        let pcu = pcu::PCU::new(hw_pcu, rt_pcu, inputs, outputs);
        self.pcus.push(pcu);
    }
    
    fn visit_bufferize(&mut self, _node: &Bufferize) {
        // PMUs are now instantiated separately, there's no need to work with them here at all

        

        // let simd_values: Vec<_> = node.data_outputs.iter().map(|o| *self.simd_map.get(&o).unwrap_or(&1)).collect();
        // assert!(simd_values.windows(2).all(|w| w[0] == w[1]), "All SIMD values must be equal");

        // let primitive_pmu_hw = PrimitivePMUHwConfig {
        //     storage_num_values: 0,
        //     input_simd: self.simd_map.get(&node.data_input).unwrap_or(&1).clone(),
        //     output_simd: self.simd_map.get(&node.data_outputs[0]).unwrap_or(&1).clone(),
        //     num_outputs: node.data_outputs.len(),
        // };

        // let primitive_pmu_rt = primitive_pmu::PrimitivePMURtConfig {
        //     stop_token: node.rank,
        // };

        // let data_input = self.receivers.remove(&node.data_input).unwrap();
        // let token_output = self.senders.remove(&node.token_output).unwrap();

        // let token_requests = node.token_requests.iter().map(|i| self.receivers.remove(i).unwrap()).collect::<Vec<_>>();
        // let data_outputs = node.data_outputs.iter().map(|o| self.senders.remove(o).unwrap()).collect::<Vec<_>>();

        // let pmu = PrimitivePMU::new(primitive_pmu_hw, primitive_pmu_rt, data_input, token_output, token_requests, data_outputs);
        // let pmu = VPMU::new();
        // self.pmus.push(pmu);
    }
    
    fn visit_enumerate(&mut self, node: &Enumerate) {
        assert!(self.simd_map.get(&node.input).unwrap_or(&1) == &1, "Enumerate input must have SIMD 1 for now");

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
    
    fn visit_flatten(&mut self, _node: &Flatten) {
        todo!("Need to do this eventually. Naive attention does not require this, though.")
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

        assert_eq!(function.operations.len(), 1);
        assert_eq!(function.n_outputs, 1);

        let (_op, output_idx) = function.operations.get(0).unwrap();
        assert_eq!(*output_idx, 0);
        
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
            match op {
                Operation::Add(i1, i2) => {
                    let (t1, r1) = build_aluops(*i1, aluops, allocator);
                    let (t2, r2) = build_aluops(*i2, aluops, allocator);

                    let out = allocator.aquire_register();

                    match (t1, t2) {
                        (ValueType::Int, ValueType::Int) => {
                            aluops.push((ALUOp::ADD_I32, vec![r1, r2], out));
                            (ValueType::Int, out)
                        },
                        (ValueType::Float, ValueType::Float) => {
                            aluops.push((ALUOp::ADD_FP32, vec![r1, r2], out));
                            (ValueType::Float, out)
                        },
                        _ => panic!("We don't support this operation yet")
                    }
                    
                }
                Operation::Sub(i1, i2) => {
                    let (t1, r1) = build_aluops(*i1, aluops, allocator);
                    let (t2, r2) = build_aluops(*i2, aluops, allocator);

                    let out = allocator.aquire_register();
                    
                    match (t1, t2) {
                        (ValueType::Int, ValueType::Int) => {
                            aluops.push((ALUOp::SUB_I32, vec![r1, r2], out));
                            (ValueType::Int, out)
                        },
                        (ValueType::Float, ValueType::Float) => {
                            aluops.push((ALUOp::SUB_FP32, vec![r1, r2], out));
                            (ValueType::Float, out)
                        },
                        _ => panic!("We don't support this operation yet")
                    }
                },
                Operation::Mul(i1, i2) => {
                    let (t1, r1) = build_aluops(*i1, aluops, allocator);
                    let (t2, r2) = build_aluops(*i2, aluops, allocator);

                    let out = allocator.aquire_register();

                    match (t1, t2) {
                        (ValueType::Int, ValueType::Int) => {
                            aluops.push((ALUOp::MUL_I32, vec![r1, r2], out));
                            (ValueType::Int, out)
                        },
                        (ValueType::Float, ValueType::Float) => {
                            aluops.push((ALUOp::MUL_FP32, vec![r1, r2], out));
                            (ValueType::Float, out)
                        },
                        _ => panic!("We don't support this operation yet")
                    }
                },
                Operation::Div(i1, i2) => {
                    let (t1, r1) = build_aluops(*i1, aluops, allocator);
                    let (t2, r2) = build_aluops(*i2, aluops, allocator);

                    let out = allocator.aquire_register();

                    match (t1, t2) {
                        (ValueType::Int, ValueType::Int) => {
                            aluops.push((ALUOp::DIV_I32, vec![r1, r2], out));
                            (ValueType::Int, out)
                        },
                        (ValueType::Float, ValueType::Float) => {
                            aluops.push((ALUOp::DIV_FP32, vec![r1, r2], out));
                            (ValueType::Float, out)
                        },
                        _ => panic!("We don't support this operation yet")
                    }
                },
                Operation::Max(i1, i2) => {
                    let (t1, r1) = build_aluops(*i1, aluops, allocator);
                    let (t2, r2) = build_aluops(*i2, aluops, allocator);

                    let out = allocator.aquire_register();

                    match (t1, t2) {
                        (ValueType::Int, ValueType::Int) => {
                            aluops.push((ALUOp::MAX_I32, vec![r1, r2], out));
                            (ValueType::Int, out)
                        },
                        (ValueType::Float, ValueType::Float) => {
                            aluops.push((ALUOp::MAX_FP32, vec![r1, r2], out));
                            (ValueType::Float, out)
                        },
                        _ => panic!("We don't support this operation yet")
                    }
                },
                Operation::Min(i1, i2) => {
                    let (t1, r1) = build_aluops(*i1, aluops, allocator);
                    let (t2, r2) = build_aluops(*i2, aluops, allocator);

                    let out = allocator.aquire_register();

                    match (t1, t2) {
                        (ValueType::Int, ValueType::Int) => {
                            aluops.push((ALUOp::MIN_I32, vec![r1, r2], out));
                            (ValueType::Int, out)
                        },
                        (ValueType::Float, ValueType::Float) => {
                            aluops.push((ALUOp::MIN_FP32, vec![r1, r2], out));
                            (ValueType::Float, out)
                        },
                        _ => panic!("We don't support this operation yet")
                    }
                },
                Operation::Exp(i1) => {
                    let (t1, r1) = build_aluops(*i1, aluops, allocator);

                    let out = allocator.aquire_register();

                    match t1 {
                        ValueType::Int => {
                            aluops.push((ALUOp::EXP_I32, vec![r1], out));
                            (ValueType::Int, out)
                        },
                        ValueType::Float => {
                            aluops.push((ALUOp::EXP_FP32, vec![r1], out));
                            (ValueType::Float, out)
                        },
                        _ => panic!("We don't support this operation yet")
                    }
                },
                Operation::Pow(i1, i2) => {
                    let (t1, r1) = build_aluops(*i1, aluops, allocator);
                    let (t2, r2) = build_aluops(*i2, aluops, allocator);

                    let out = allocator.aquire_register();

                    match (t1, t2) {
                        (ValueType::Int, ValueType::Int) => {
                            aluops.push((ALUOp::POW_I32, vec![r1, r2], out));
                            (ValueType::Int, out)
                        },
                        (ValueType::Float, ValueType::Float) => {
                            aluops.push((ALUOp::POW_FP32, vec![r1, r2], out));
                            (ValueType::Float, out)
                        },
                        _ => panic!("We don't support this operation yet")
                    }
                },
                Operation::Cos(i1) => {
                    let (t1, r1) = build_aluops(*i1, aluops, allocator);

                    let out = allocator.aquire_register();

                    match t1 {
                        ValueType::Int => {
                            aluops.push((ALUOp::COS_I32, vec![r1], out));
                            (ValueType::Int, out)
                        },
                        ValueType::Float => {
                            aluops.push((ALUOp::COS_FP32, vec![r1], out));
                            (ValueType::Float, out)
                        },
                        _ => panic!("We don't support this operation yet")
                    }
                },
                Operation::Negate(i1) => {
                    let (t1, r1) = build_aluops(*i1, aluops, allocator);

                    let out = allocator.aquire_register();

                    match t1 {
                        ValueType::Int => {
                            aluops.push((ALUOp::NEGATE_I32, vec![r1], out));
                            (ValueType::Int, out)
                        },
                        ValueType::Float => {
                            aluops.push((ALUOp::NEGATE_FP32, vec![r1], out));
                            (ValueType::Float, out)
                        },
                        _ => panic!("We don't support this operation yet")
                    }
                },
                Operation::Sin(i1) => {
                    let (t1, r1) = build_aluops(*i1, aluops, allocator);

                    let out = allocator.aquire_register();

                    match t1 {
                        ValueType::Int => {
                            aluops.push((ALUOp::SIN_I32, vec![r1], out));
                            (ValueType::Int, out)
                        },
                        ValueType::Float => {
                            aluops.push((ALUOp::SIN_FP32, vec![r1], out));
                            (ValueType::Float, out)
                        },
                        _ => panic!("We don't support this operation yet")
                    }
                },
                Operation::Leq(i1, i2) => {
                    let (t1, r1) = build_aluops(*i1, aluops, allocator);
                    let (t2, r2) = build_aluops(*i2, aluops, allocator);

                    let out = allocator.aquire_register();

                    match (t1, t2) {
                        (ValueType::Int, ValueType::Int) => {
                            aluops.push((ALUOp::LEQ_I32, vec![r1, r2], out));
                            (ValueType::Int, out)
                        },
                        (ValueType::Float, ValueType::Float) => {
                            aluops.push((ALUOp::LEQ_FP32, vec![r1, r2], out));
                            (ValueType::Float, out)
                        },
                        _ => panic!("We don't support this operation yet")
                    }
                },
                Operation::Modulo(i1, i2) => {
                    let (t1, r1) = build_aluops(*i1, aluops, allocator);
                    let (t2, r2) = build_aluops(*i2, aluops, allocator);

                    let out = allocator.aquire_register();

                    match (t1, t2) {
                        (ValueType::Int, ValueType::Int) => {
                            aluops.push((ALUOp::MODULO_I32, vec![r1, r2], out));
                            (ValueType::Int, out)
                        },
                        (ValueType::Float, ValueType::Float) => {
                            aluops.push((ALUOp::MODULO_FP32, vec![r1, r2], out));
                            (ValueType::Float, out)
                        },
                        _ => panic!("We don't support this operation yet")
                    }
                },
                Operation::Identity(i1) => {
                    let t = build_aluops(*i1, aluops, allocator);
                    t
                },
                Operation::Constant(value) => {
                    match value {
                        Value::Int(_) => (ValueType::Int, allocator.aquire_register()),
                        Value::Float(_) => (ValueType::Float, allocator.aquire_register()),
                        _ => panic!("We don't support this operation yet")
                    }
                },
                Operation::Variable(v, value_type) => {
                    (value_type, v)
                },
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

    fn visit_reshape(&mut self, _node: &Reshape) {
        todo!("Need to do this eventually. Naive attention does not require this, though.")
    }
    
    fn visit_scan(&mut self, _node: &Scan) {
        todo!("Need to do this eventually. Naive attention does not require this, though.")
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
        let vpmu_grid = create_vpmu_grid(5, pgm); 
        let (mut senders, mut receivers) = Lowered::init_channels(vpmu_grid, &nodes, pgm);
        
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

        // Naive attention needs 18 pcus, so im assuming a 5x5 grid
        // This is really arbitrary, but I'm assuming that the 3 bufferizes are at locations: 6, 16, 18. Roughly corresponding to depth in the dot graph
        // Need to actually map pcus to hardware someday

        // let mut idx = 0;
        // let mut buf0_out0;
        // let mut buf0_in;
        // let mut buf1_out0;
        // let mut buf1_in;
        // let mut buf2_out0;
        // let mut buf2_in;
        // for row in 0..5 {
        //     let row_components = std::mem::take(&mut vpmu_grid[row]);
        //     for (vpmu, input_send, token_recv, data_req_senders, data_recvs) in row_components {
        //         let mut broadcast = BroadcastContext::new(token_recv);
        //         for sender in data_req_senders {
        //             broadcast.add_target(sender);
        //         }
        //         pgm.add_child(broadcast);

        //         if idx == 6  {
        //             let mut data_recvs_vec = data_recvs;
        //             buf0_out0 = data_recvs_vec.remove(0);
        //             let buf0_val1 = data_recvs_vec.remove(0);
                    
        //             let _consume = ConsumerContext::new(
        //                 buf0_val1
        //             );
        //             buf0_in = input_send;
                    
        //         } else if idx == 16 {
        //             let mut data_recvs_vec = data_recvs;
        //             buf1_out0 = data_recvs_vec.remove(0);
        //             let buf1_val1 = data_recvs_vec.remove(0);
                    
        //             let _consume = ConsumerContext::new(
        //                 buf1_val1
        //             );
        //             buf1_in = input_send;
        //         } else if idx == 18 {
        //             let mut data_recvs_vec = data_recvs;
        //             buf2_out0 = data_recvs_vec.remove(0);
        //             let buf2_val1 = data_recvs_vec.remove(0);
                    
        //             let _consume = ConsumerContext::new(
        //                 buf2_val1
        //             );
        //             buf2_in = input_send;
        //         } else {
        //             // Create generator that sends data to this VPMU
        //             let gen = GeneratorContext::new(
        //                 move || {
        //                     (0..0).map(move |x| ScalarVec { data: vec![Scalar::I32((x + idx * 10) as i32)] })
        //                 },
        //                 input_send
        //             );
                    
        //             // Extract a data receiver - assuming we have at least one
        //             let mut data_recv_vec = data_recvs;
                    
        //             // Create checker that verifies output from this VPMU
        //             let check = CheckerContext::new(
        //                 move || {
        //                     (0..0).map(move |x| ScalarVec { data: vec![Scalar::I32((x + idx * 10) as i32)] })
        //                     // .chain(std::iter::once(ScalarVec { data: vec![Scalar::StopToken(1)] }))
        //                 },
        //                 data_recv_vec.remove(0)
        //             );

        //             let check1 = CheckerContext::new(
        //                 move || {
        //                     (0..0).map(move |x| ScalarVec { data: vec![Scalar::I32((x + idx * 10) as i32)] })
        //                     // .chain(std::iter::once(ScalarVec { data: vec![Scalar::StopToken(1)] }))
        //                 },
        //                 data_recv_vec.remove(0)
        //             );

        //             // Store components
        //             pgm.add_child(gen);
        //             pgm.add_child(check);
        //             pgm.add_child(check1);
                    
        //         }
        //         pgm.add_child(vpmu);

        //         idx += 1;
        //     }
        // }

        nodes.iter().for_each(|n| {
            n.accept(&mut lowered);
        });

        // Pass external channels to the caller
        (lowered, external_inputs, external_outputs, edge_ids_to_channel_ids)
    }

    // Returns input channels and output channels.
    fn init_channels(mut vpmus: Vec<Vec<Option<(VPMU, Sender<ScalarVec>, Receiver<ScalarVec>, Vec<Sender<ScalarVec>>, Vec<Receiver<ScalarVec>>)>>>, nodes: &Vec<Box<dyn Node>>, pgm: &mut ProgramBuilder) -> (HashMap<EdgeID, Sender<ScalarVec>>, HashMap<EdgeID, Receiver<ScalarVec>>) {

        let mut channels = HashSet::new();
        let mut senders = HashMap::new();
        let mut receivers = HashMap::new();

        let mut processed_vpmus = std::collections::HashSet::new();

        nodes.iter().enumerate().for_each(|(index, n)| {
            if n.is_bufferize() {
                processed_vpmus.insert(index);

                let row = index / 5;
                let col = index % 5;
                let vpmu_tuple = std::mem::replace(&mut vpmus[row][col], None);
                if let Some((_vpmu, input_send, token_recv, data_req_senders, mut data_recvs)) = vpmu_tuple {
                    for elem in data_recvs.iter() {
                        println!("Found a bufferize node: {:?}", elem.id());
                    }
                    let mut inputs = n.get_inputs();
                    let mut outputs = n.get_outputs();

                    let mut broadcast = BroadcastContext::new(token_recv);
                    for sender in data_req_senders {
                        broadcast.add_target(sender);
                    }
                    pgm.add_child(broadcast);         

                    // connect the input of the pmu
                    let input_channel = inputs.remove(0);
                    senders.insert(input_channel, input_send);
                    // let (_sender_dummy, receiver_dummy) = pgm.unbounded();
                    // receivers.insert(input_channel, receiver_dummy);

                    // connect the output of the pmu
                    outputs.remove(0);
                    println!("Output length: {:?}, data receivers length: {:?}", outputs.len(), data_recvs.len());
                    outputs.iter().for_each(|c| {
                        // let (sender_dummy, _receiver_dummy) = pgm.unbounded();
                        receivers.insert(*c, data_recvs.remove(0));
                        // senders.insert(*c, sender_dummy);
                    });

                }
            } else {
                let inputs = n.get_inputs();
                let outputs = n.get_outputs();
                
                inputs.iter().chain(outputs.iter()).for_each(|c| {
                    channels.insert(*c);
                });
            }
            
        });

        for (index, _) in nodes.iter().enumerate() {
            if processed_vpmus.contains(&index) {
                continue;
            }
            // Create generator that sends data to this VPMU
            let row = index / 5;
            let col = index % 5;
            let vpmu_tuple = std::mem::replace(&mut vpmus[row][col], None);
            if let Some((_vpmu, input_send, token_recv, data_req_senders, data_recvs)) = vpmu_tuple {

                let mut broadcast = BroadcastContext::new(token_recv);
                for sender in data_req_senders {
                    broadcast.add_target(sender);
                }
                pgm.add_child(broadcast);

                let gen = GeneratorContext::new(
                    move || {
                        (0..0).map(move |x| ScalarVec { data: vec![Scalar::I32((x) as i32)] })
                    },
                    input_send
                );
                
                // Extract a data receiver - assuming we have at least one
                let mut data_recv_vec = data_recvs;
                
                // Create checker that verifies output from this VPMU
                let check = CheckerContext::new(
                    move || {
                        (0..0).map(move |x| ScalarVec { data: vec![Scalar::I32((x) as i32)] })
                        // .chain(std::iter::once(ScalarVec { data: vec![Scalar::StopToken(1)] }))
                    },
                    data_recv_vec.remove(0)
                );

                // Store components
                pgm.add_child(gen);
                pgm.add_child(check);
            }
        }

        channels.iter().for_each(|c| {
            let (sender, receiver) = pgm.unbounded();
            senders.insert(*c, sender);
            receivers.insert(*c, receiver);
        });
        
        (senders, receivers)
    }
}