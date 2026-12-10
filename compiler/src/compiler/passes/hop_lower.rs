/// This pass goes through the graph and lowers the nodes to PCU and PMU nodes.
use core::panic;
use std::any::Any;
use std::collections::{HashMap, HashSet};

use crate::compiler::graph::function::{BaseOp, Operation, Value, ValueType};
use crate::compiler::graph::node_visitor::NodeVisitor;
use crate::compiler::graph::nodes::*;
use dam::channel::ChannelID;

use crate::compiler::hwlib::instruction_table::{InstructionIdx, InstructionTable, PortIdx};
use crate::compiler::hwlib::pmu_utils::enums::PMURepeatConfig;
use crate::compiler::hwlib::stage::{
    ALUInput, ALUOp, StageHwConfig, StageHwOp, StageRtConfig, StageRtOp,
};
use crate::compiler::hwlib::{pcu, pmu, stage};
use crate::compiler::scalar::Scalar;
use crate::compiler::types::Tile;

#[derive(Debug)]
pub struct PCUInstruction {
    pub hw_pcu: pcu::HwConfig,
    pub rt_pcu: pcu::RtConfig,
    pub input_channels: Vec<ChannelID>,
    pub output_channels: Vec<ChannelID>,
}

impl PCUInstruction {
    pub fn new(
        hw_pcu: pcu::HwConfig,
        rt_pcu: pcu::RtConfig,
        input_channels: Vec<ChannelID>,
        output_channels: Vec<ChannelID>,
    ) -> Self {
        Self {
            hw_pcu,
            rt_pcu,
            input_channels,
            output_channels,
        }
    }
}

pub struct PMUInstruction {
    pub hw_pmu: pmu::HwConfig,
    pub rt_pmu: pmu::RtConfig,
    pub data_input_channels: Vec<ChannelID>,
    pub data_output_channels: Vec<ChannelID>,
    pub token_input_channels: Vec<ChannelID>,
    pub token_output_channels: Vec<ChannelID>,
}

impl PMUInstruction {
    pub fn new(
        hw_pmu: pmu::HwConfig,
        rt_pmu: pmu::RtConfig,
        data_input_channels: Vec<ChannelID>,
        data_output_channels: Vec<ChannelID>,
        token_input_channels: Vec<ChannelID>,
        token_output_channels: Vec<ChannelID>,
    ) -> Self {
        Self {
            hw_pmu,
            rt_pmu,
            data_input_channels,
            data_output_channels,
            token_input_channels,
            token_output_channels,
        }
    }
}

pub struct Lowered {
    pub pcu_instructions: Vec<PCUInstruction>,
    pub pmu_instructions: Vec<PMUInstruction>,
    pub tile_size: usize,
    pub buf_ctr: usize,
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

fn get_fold_op(fold_op: Operation) -> ALUOp {
    match fold_op {
        Operation::Mul(input, _) => match_fold_operation!(input, ALUOp::MUL_I32, ALUOp::MUL_FP32),
        Operation::Add(input, _) => match_fold_operation!(input, ALUOp::ADD_I32, ALUOp::ADD_FP32),
        Operation::Sub(input, _) => match_fold_operation!(input, ALUOp::SUB_I32, ALUOp::SUB_FP32),
        Operation::Div(input, _) => match_fold_operation!(input, ALUOp::DIV_I32, ALUOp::DIV_FP32),
        Operation::Max(input, _) => match_fold_operation!(input, ALUOp::MAX_I32, ALUOp::MAX_FP32),
        Operation::Min(input, _) => match_fold_operation!(input, ALUOp::MIN_I32, ALUOp::MIN_FP32),
        Operation::Exp(input) => match_fold_operation!(input, ALUOp::EXP_I32, ALUOp::EXP_FP32),
        Operation::Identity(_) => ALUOp::ID,
        Operation::ScaleAdd(operation, _, _) => {
            match_fold_operation!(operation, ALUOp::SCALE_ADD_I32, ALUOp::SCALE_ADD_FP32)
        }
        _ => panic!("We don't support operation {:?} yet", fold_op),
    }
}

impl NodeVisitor for Lowered {
    fn visit_accum(&mut self, accum: &Accum) -> Box<dyn Any> {
        // Either just use Map and some filter that only triggers on a stop token
        // Or modify the PCU so that it can hold output until a stop token arrives

        // We still need a way to reset the accumulator on a stop token.
        // Idea: passing stop tokens of right type always reset all accumulators?
        let function = &accum.fold;

        assert!(
            function.operations.len() == 1,
            "We only support single operation accumulators for now."
        );

        let fold_op = get_fold_op(function.operations[0].0.clone());

        let hw_config = pcu::HwConfig {
            stage_configs: vec![stage::StageHwConfig {
                supported_ops: HashSet::from([StageHwOp::ACCUMULATE(fold_op)]),
            }],
            tile_size: self.tile_size,
            num_register_sets: function.n_inputs,
            num_vector_input_ports: function.n_inputs - 1,
            num_vector_outputs: 1,
        };

        let increment_inputs = match function.operations[0].0.clone() {
            Operation::Add(base_op, _base_op1) => vec![base_op],
            Operation::Sub(base_op, _base_op1) => vec![base_op],
            Operation::Mul(base_op, _base_op1) => vec![base_op],
            Operation::Div(base_op, _base_op1) => vec![base_op],
            Operation::Max(base_op, _base_op1) => vec![base_op],
            Operation::Min(base_op, _base_op1) => vec![base_op],
            Operation::Lt(base_op, _base_op1) => vec![base_op],
            Operation::Leq(base_op, _base_op1) => vec![base_op],
            Operation::ScaleAdd(base_op, base_op1, _base_op2) => vec![base_op, base_op1],
            _ => panic!("Operation not supported in accumulator"),
        };

        let aluops: Vec<_> = increment_inputs
            .clone()
            .iter()
            .map(|i| match i {
                BaseOp::Variable(i, _value_type) => ALUInput::PREV(*i),
                BaseOp::Constant(value) => match value {
                    Value::Int(x) => ALUInput::CONSTANT(Scalar::I32(*x)),
                    Value::Float(x) => ALUInput::CONSTANT(Scalar::FP32(*x)),
                    _ => panic!("Unsupported constant value type: {:?}", value),
                },
            })
            .collect();

        let dequeue_from_inputs = increment_inputs
            .iter()
            .map(|i| match i {
                BaseOp::Variable(i, _value_type) => *i,
                BaseOp::Constant(_value) => todo!(),
            })
            .collect::<HashSet<usize>>();

        let rt_config = pcu::RtConfig {
            stage_configs: vec![StageRtConfig(StageRtOp::ACCUMULATE {
                op: fold_op,
                inputs: aluops,
                output: 0, // this here also is the aggregated input
                rank: accum.rank,
                id: accum.get_id(),
                init: accum.init,
            })],
            dequeue_from_inputs: dequeue_from_inputs,
            enqueue_to_outputs: HashSet::from([0]),
            debug_id: accum.get_id(),
        };

        self.pcu_instructions.push(PCUInstruction::new(
            hw_config.clone(),
            rt_config.clone(),
            accum.inputs.clone(),
            vec![accum.output],
        ));
        Box::new(())
    }

    fn visit_accum_retile(&mut self, _node: &AccumRetile) -> Box<dyn Any> {
        panic!("hop_lower: AccumRetile is not implemented (use df-sim / packed meta path)");
    }

    fn visit_accum_big_tile(&mut self, accum: &AccumBigTile) -> Box<dyn Any> {
        let op = get_fold_op(accum.fold.operations[0].0.clone());

        let increment_inputs = match accum.fold.operations[0].0.clone() {
            Operation::Add(base_op, base_op1) => vec![base_op, base_op1],
            Operation::Sub(base_op, base_op1) => vec![base_op, base_op1],
            Operation::Mul(base_op, base_op1) => vec![base_op, base_op1],
            Operation::Div(base_op, base_op1) => vec![base_op, base_op1],
            Operation::Max(base_op, base_op1) => vec![base_op, base_op1],
            Operation::Min(base_op, base_op1) => vec![base_op, base_op1],
            Operation::Lt(base_op, base_op1) => vec![base_op, base_op1],
            Operation::Leq(base_op, base_op1) => vec![base_op, base_op1],
            Operation::ScaleAdd(base_op, base_op1, _base_op2) => vec![base_op, base_op1],
            _ => panic!("Operation not supported in accumulator"),
        };

        let dequeue_from_inputs = increment_inputs
            .iter()
            .map(|i| match i {
                BaseOp::Variable(i, _value_type) => *i,
                BaseOp::Constant(_value) => todo!(),
            })
            .collect::<HashSet<usize>>();

        let hw_config = pcu::HwConfig {
            stage_configs: vec![stage::StageHwConfig {
                supported_ops: HashSet::from([StageHwOp::ACCUMULATE_BIG_TILE(op)]),
            }],
            tile_size: self.tile_size,
            num_register_sets: accum.fold.n_inputs,
            num_vector_input_ports: accum.fold.n_inputs,
            num_vector_outputs: accum.fold.n_outputs + 1,
        };

        let rt_config = pcu::RtConfig {
            stage_configs: vec![StageRtConfig(StageRtOp::ACCUMULATE_BIG_TILE {
                op: op,
                input_in: 0,
                input_partial_sum: 1,
                output_partial_sum: 0,
                sum: 1,
                rank: accum.rank,
                id: accum.get_id(),
            })],
            dequeue_from_inputs: dequeue_from_inputs,
            enqueue_to_outputs: HashSet::from([0, 1]),
            debug_id: accum.get_id(),
        };
        self.pcu_instructions.push(PCUInstruction::new(
            hw_config.clone(),
            rt_config.clone(),
            accum.get_inputs().clone(),
            accum.get_outputs().clone(),
        ));
        Box::new(())
    }

    fn visit_bufferize(&mut self, node: &Bufferize) -> Box<dyn Any> {
        self.pmu_instructions.push(PMUInstruction {
            hw_pmu: pmu::HwConfig {
                num_data_inputs: node.data_inputs.len(),
                num_data_outputs: node.data_outputs.len(),
                num_token_inputs: node.token_requests.len(),
                num_token_outputs: node.token_outputs.len(),
            },
            rt_pmu: pmu::RtConfig {
                rank: node.rank,
                transpose: false,                  // TODO
                permute: Vec::new(),               // TODO
                debug_id: node.get_id(),           // TODO
                repeat: PMURepeatConfig::NoRepeat, // TODO
                fifo: false,                       // TODO
            },
            data_input_channels: node.data_inputs.clone(),
            data_output_channels: node.data_outputs.clone(),
            token_input_channels: node.token_requests.clone(),
            token_output_channels: node.token_outputs.clone(),
        });
        // TODO: This is sub-optimal
        // let _pmu = &mut self.pmus[self.buf_ctr];
        // self.buf_ctr += 1;

        // pmu.rt_data.data_input_from_pcu = node.data_inputs.iter().map(|i| self.receivers.remove(i).unwrap()).collect::<Vec<_>>();
        // pmu.rt_data.data_output_to_pcu = node.data_outputs.iter().map(|o| self.senders.remove(o).unwrap()).collect::<Vec<_>>();
        // pmu.rt_data.token_input = node.token_requests.iter().map(|i| self.receivers.remove(i).unwrap()).collect::<Vec<_>>();
        // pmu.rt_data.token_output = node.token_outputs.iter().map(|o| Some(self.senders.remove(o).unwrap())).collect::<Vec<_>>();
        //
        // pmu.rt_data.data_input_from_pcu.iter().for_each(|receiver| receiver.attach_receiver(pmu));
        // pmu.rt_data.data_output_to_pcu.iter().for_each(|sender| sender.attach_sender(pmu));
        // pmu.rt_data.token_input.iter().for_each(|receiver| receiver.attach_receiver(pmu));
        // pmu.rt_data.token_output.iter().filter_map(|sender| sender.as_ref()).
        //     for_each(|sender| sender.attach_sender(pmu));
        Box::new(())
    }

    fn visit_concatenate(&mut self, node: &Concatenate) -> Box<dyn Any> {
        let hw_config = pcu::HwConfig {
            stage_configs: vec![StageHwConfig {
                supported_ops: HashSet::from([StageHwOp::CONCAT]),
            }],
            tile_size: 1,
            num_register_sets: 2,
            num_vector_input_ports: 2,
            num_vector_outputs: 1,
        };

        let rt_config = pcu::RtConfig {
            stage_configs: vec![StageRtConfig(StageRtOp::CONCAT {
                input1: 0,
                input2: 1,
                output: 0,
                rank: node.rank,
                id: node.get_id(),
            })],
            dequeue_from_inputs: HashSet::from([0, 1]),
            enqueue_to_outputs: HashSet::from([0]),
            debug_id: node.get_id(),
        };

        self.pcu_instructions.push(PCUInstruction::new(
            hw_config.clone(),
            rt_config.clone(),
            node.inputs.clone(),
            vec![node.output],
        ));
        Box::new(())
    }

    fn visit_enumerate(&mut self, node: &Enumerate) -> Box<dyn Any> {
        assert_eq!(
            node.inputs.len(),
            1,
            "Enumerate node should only have one input."
        );
        assert_eq!(
            self.tile_size, 1,
            "Enumerate input must have SIMD 1 for now"
        );

        let hw_config = pcu::HwConfig {
            stage_configs: vec![StageHwConfig {
                supported_ops: HashSet::from([StageHwOp::ENUMERATE]),
            }],
            tile_size: 1,
            num_register_sets: 2,
            num_vector_input_ports: 2,
            num_vector_outputs: 2,
        };

        let rt_config = pcu::RtConfig {
            stage_configs: vec![StageRtConfig(StageRtOp::ENUMERATE {
                input: 0,
                outputs: vec![0, 1],
                rank: node.rank,
                id: node.get_id(),
            })],
            dequeue_from_inputs: HashSet::from([0]),
            enqueue_to_outputs: HashSet::from([0, 1]),
            debug_id: node.get_id(),
        };

        println!("Outputs: {:?}", node.outputs);

        self.pcu_instructions.push(PCUInstruction::new(
            hw_config.clone(),
            rt_config.clone(),
            vec![node.inputs[0]],
            node.outputs.clone(),
        ));
        Box::new(())
    }

    fn visit_flatmap(&mut self, node: &FlatMap) -> Box<dyn Any> {
        // Just connect the flatmap input to the function output.
        let hw_config = pcu::HwConfig {
            stage_configs: vec![StageHwConfig {
                supported_ops: HashSet::from([StageHwOp::FLATMAP]),
            }],
            tile_size: 1,
            num_register_sets: 1,
            num_vector_input_ports: 1,
            num_vector_outputs: 1,
        };

        let rt_config = pcu::RtConfig {
            stage_configs: vec![StageRtConfig(StageRtOp::FLATMAP {
                input: 0,
                output: 0,
                rank: node.rank,
                id: node.get_id(),
            })],
            dequeue_from_inputs: HashSet::from([0]),
            enqueue_to_outputs: HashSet::from([0]),
            debug_id: node.get_id(),
        };

        self.pcu_instructions.push(PCUInstruction::new(
            hw_config.clone(),
            rt_config.clone(),
            vec![node.fn_rcv],
            vec![node.out_stream],
        ));
        Box::new(())
    }

    fn visit_flatten(&mut self, node: &Flatten) -> Box<dyn Any> {
        let hw_config = pcu::HwConfig {
            stage_configs: vec![StageHwConfig {
                supported_ops: HashSet::from([StageHwOp::FLATTEN]),
            }],
            tile_size: 1,
            num_register_sets: 1,
            num_vector_input_ports: 1,
            num_vector_outputs: 1,
        };

        let rt_config = pcu::RtConfig {
            stage_configs: vec![StageRtConfig(StageRtOp::FLATTEN {
                input: 0,
                output: 0,
                ranks: node.ranks.clone(),
                id: node.get_id(),
            })],
            dequeue_from_inputs: HashSet::from([0]),
            enqueue_to_outputs: HashSet::from([0]),
            debug_id: node.get_id(),
        };

        self.pcu_instructions.push(PCUInstruction::new(
            hw_config.clone(),
            rt_config.clone(),
            vec![node.input],
            vec![node.output],
        ));
        Box::new(())
    }

    fn visit_fnblock(&mut self, _node: &FnBlock) -> Box<dyn Any> {
        todo!("We need to implement this. This is a very important node.")
    }

    fn visit_map(&mut self, node: &Map) -> Box<dyn Any> {
        // Destination of the Map node
        let function = node.func.clone();

        assert_eq!(node.inputs.len(), function.n_inputs, "Error at node_id {}: #Map Inputs ({}) and #Function Inputs ({}) must match. Function: {:?}", node.get_id(), node.inputs.len(), function.n_inputs, function);
        assert_eq!(function.n_outputs, 1);

        macro_rules! handle_op {
            ($ops:expr, $impl_int:expr, $impl_fp:expr, $target:expr) => {{
                let mut is_float = false;

                let inputs = $ops
                    .iter()
                    .map(|i| match i {
                        BaseOp::Variable(i, ValueType::Int) => {
                            is_float = false;
                            ALUInput::PREV(*i)
                        }
                        BaseOp::Variable(i, ValueType::Float) => {
                            is_float = true;
                            ALUInput::PREV(*i)
                        }
                        BaseOp::Constant(Value::UInt(_)) => {
                            is_float = false;
                            panic!("Not supported yet");
                        }
                        BaseOp::Constant(Value::Int(x)) => {
                            is_float = false;
                            ALUInput::CONSTANT(Scalar::I32(*x))
                        }
                        BaseOp::Constant(Value::Float(x)) => {
                            is_float = true;
                            ALUInput::CONSTANT(Scalar::FP32(*x))
                        }
                        _ => {
                            panic!("Not {:#?} supported yet", i);
                        }
                    })
                    .collect::<Vec<_>>();

                if is_float {
                    return ($impl_fp, inputs, $target.clone());
                } else {
                    return ($impl_int, inputs, $target.clone());
                };
            }};
        }

        let aluops: Vec<(ALUOp, Vec<ALUInput>, Vec<usize>)> = function
            .operations
            .iter()
            .map(|(op, target)| match op {
                Operation::Add(base_op1, base_op2) => handle_op!(
                    [base_op1, base_op2],
                    ALUOp::ADD_I32,
                    ALUOp::ADD_FP32,
                    target
                ),
                Operation::Sub(base_op1, base_op2) => handle_op!(
                    [base_op1, base_op2],
                    ALUOp::SUB_I32,
                    ALUOp::SUB_FP32,
                    target
                ),
                Operation::Mul(base_op1, base_op2) => handle_op!(
                    [base_op1, base_op2],
                    ALUOp::MUL_I32,
                    ALUOp::MUL_FP32,
                    target
                ),
                Operation::Div(base_op1, base_op2) => handle_op!(
                    [base_op1, base_op2],
                    ALUOp::DIV_I32,
                    ALUOp::DIV_FP32,
                    target
                ),
                Operation::Max(base_op1, base_op2) => handle_op!(
                    [base_op1, base_op2],
                    ALUOp::MAX_I32,
                    ALUOp::MAX_FP32,
                    target
                ),
                Operation::Min(base_op1, base_op2) => handle_op!(
                    [base_op1, base_op2],
                    ALUOp::MIN_I32,
                    ALUOp::MIN_FP32,
                    target
                ),
                Operation::Lt(base_op1, base_op2) => {
                    handle_op!([base_op1, base_op2], ALUOp::LT_I32, ALUOp::LT_FP32, target)
                }
                Operation::ScaleAdd(base_op1, base_op2, base_op3) => handle_op!(
                    [base_op1, base_op2, base_op3],
                    ALUOp::SCALE_ADD_I32,
                    ALUOp::SCALE_ADD_FP32,
                    target
                ),
                Operation::Exp(base_op) => {
                    handle_op!([base_op], ALUOp::EXP_I32, ALUOp::EXP_FP32, target)
                }
                Operation::Square(base_op) => {
                    handle_op!([base_op], ALUOp::SQUARE_I32, ALUOp::SQUARE_FP32, target)
                }
                Operation::Pow(base_op, base_op1) => {
                    handle_op!([base_op1, base_op], ALUOp::POW_I32, ALUOp::POW_FP32, target)
                }
                Operation::Tanh(base_op) => {
                    handle_op!([base_op], ALUOp::TANH_I32, ALUOp::TANH_FP32, target)
                }
                Operation::Identity(base_op) => handle_op!([base_op], ALUOp::ID, ALUOp::ID, target),
                Operation::Leq(base_op, base_op1) => {
                    handle_op!([base_op1, base_op], ALUOp::LEQ_I32, ALUOp::LEQ_FP32, target)
                }
                Operation::Negate(base_op) => {
                    handle_op!([base_op], ALUOp::NEGATE_I32, ALUOp::NEGATE_FP32, target)
                }
                Operation::Sin(base_op) => {
                    handle_op!([base_op], ALUOp::SIN_I32, ALUOp::SIN_FP32, target)
                }
                Operation::Cos(base_op) => {
                    handle_op!([base_op], ALUOp::COS_I32, ALUOp::COS_FP32, target)
                }
                Operation::Matmul(base_op, base_op1) => handle_op!(
                    [base_op1, base_op],
                    ALUOp::MATMUL_I32,
                    ALUOp::MATMUL_FP32,
                    target
                ),
                Operation::MatmulT(base_op, base_op1) => handle_op!(
                    [base_op1, base_op],
                    ALUOp::MATMUL_T_I32,
                    ALUOp::MATMUL_T_FP32,
                    target
                ),
                Operation::Modulo(base_op, base_op1) => handle_op!(
                    [base_op1, base_op],
                    ALUOp::MODULO_I32,
                    ALUOp::MODULO_FP32,
                    target
                ),
                Operation::Softplus(_) => {
                    panic!("Softplus hardware lowering is not implemented; supported only for structural dfsim")
                }
                Operation::Silu(base_op) => {
                    handle_op!([base_op], ALUOp::SILU_I32, ALUOp::SILU_FP32, target)
                }
                Operation::RepeatStatic(_)
                | Operation::ExpandStatic(_, _)
                | Operation::Permute { .. } => {
                    panic!("These nodes should not exist anymore at this point")
                }
                Operation::RetileRow(_base_op) => panic!("RetileRow is not supported"),
                Operation::RetileCol(_base_op) => panic!("RetileCol is not supported"),
                e => panic!("{:?} is not supported", e),
            })
            .collect::<Vec<_>>();

        // Either we need no_inputs registers, or even more. Then, build registers up to the highest used index for storing.
        let num_register_sets = function
            .operations
            .iter()
            .flat_map(
                |op| op.1.iter().map(|i| i + 1), /* because we're using lengths, not indexes */
            )
            .chain(std::iter::once(function.n_inputs))
            .max()
            .unwrap();

        let hw_config = pcu::HwConfig {
            stage_configs: aluops
                .iter()
                .map(|(op, _, _)| StageHwConfig {
                    supported_ops: HashSet::from([StageHwOp::MAP(*op)]),
                })
                .collect(),
            tile_size: self.tile_size,
            num_register_sets,
            num_vector_input_ports: node.inputs.len(),
            num_vector_outputs: 1,
        };

        let rt_config = pcu::RtConfig {
            stage_configs: aluops
                .into_iter()
                .flat_map(|(op, inputs, target)| {
                    if target.len() == 1 {
                        vec![StageRtConfig(StageRtOp::MAP {
                            op,
                            inputs,
                            output: target[0],
                            id: node.get_id(),
                        })]
                    } else {
                        vec![
                            StageRtConfig(StageRtOp::MAP {
                                op,
                                inputs,
                                output: target[0],
                                id: node.get_id(),
                            }),
                            StageRtConfig(StageRtOp::BROADCAST {
                                input: target[0],
                                outputs: target.clone(),
                                id: node.get_id(),
                            }),
                        ]
                    }
                })
                .collect(),
            dequeue_from_inputs: (0..node.inputs.len()).collect(),
            enqueue_to_outputs: HashSet::from([0]),
            debug_id: node.get_id(),
        };

        self.pcu_instructions.push(PCUInstruction::new(
            hw_config.clone(),
            rt_config.clone(),
            node.inputs.clone(),
            vec![node.output],
        ));
        Box::new(())
    }

    fn visit_matmul_t(&mut self, node: &MatmulT) -> Box<dyn Any> {
        self.push_spatial_matmul_t(node);
        Box::new(())
    }

    fn visit_systolic_array(&mut self, sa: &SystolicArray) -> Box<dyn Any> {
        let p = sa.n;
        assert_eq!(sa.a_inputs.len(), p);
        assert_eq!(sa.w_inputs.len(), p);
        assert_eq!(sa.c_outputs.len(), p);

        let mut a_out_ch: Vec<Vec<Option<ChannelID>>> = vec![vec![None; p]; p];
        let mut b_out_ch: Vec<Vec<Option<ChannelID>>> = vec![vec![None; p]; p];
        let mut psum_out_ch: Vec<Vec<ChannelID>> = vec![vec![ChannelID::new(); p]; p];

        for m in 0..p {
            for n in 0..p {
                if m > 0 {
                    a_out_ch[m][n] = Some(ChannelID::new());
                }
                if m < p - 1 {
                    b_out_ch[m][n] = Some(ChannelID::new());
                }
                if n < p - 1 {
                    psum_out_ch[m][n] = ChannelID::new();
                } else {
                    psum_out_ch[m][n] = sa.c_outputs[m];
                }
            }
        }

        for m in 0..p {
            for n in 0..p {
                let a_in = if m == p - 1 {
                    sa.a_inputs[n]
                } else {
                    a_out_ch[m + 1][n].unwrap()
                };
                let a_out = a_out_ch[m][n];
                let w_in = if m == 0 {
                    sa.w_inputs[n]
                } else {
                    b_out_ch[m - 1][n].unwrap()
                };
                let w_out = b_out_ch[m][n];
                let psum_in = if n == 0 {
                    None
                } else {
                    Some(psum_out_ch[m][n - 1])
                };
                let psum_out = psum_out_ch[m][n];

                let pe = MatmulT::new(
                    a_in,
                    a_out,
                    psum_in,
                    psum_out,
                    w_in,
                    w_out,
                    m,
                    p,
                    m == p - 1 && n == p - 1,
                );
                self.push_spatial_matmul_t(&pe);
            }
        }
        Box::new(())
    }

    fn visit_partition(&mut self, _node: &Partition) -> Box<dyn Any> {
        todo!("Need to do this eventually. Naive attention does not require this, though.")
    }

    fn visit_parallelize(&mut self, node: &Parallelize) -> Box<dyn Any> {
        let hw_config = pcu::HwConfig {
            stage_configs: vec![StageHwConfig {
                supported_ops: HashSet::from([StageHwOp::PARALLELIZE]),
            }],
            tile_size: 1,
            num_register_sets: node.par_factor,
            num_vector_input_ports: 1,
            num_vector_outputs: node.par_factor,
        };

        let rt_config = pcu::RtConfig {
            stage_configs: vec![StageRtConfig(StageRtOp::PARALLELIZE {
                input: 0,
                outputs: (0..node.par_factor).collect::<Vec<_>>(),
                rank: node.parallelized_dim,
                id: node.get_id(),
            })],
            dequeue_from_inputs: HashSet::from([0]),
            enqueue_to_outputs: (0..node.par_factor).collect::<HashSet<_>>(),
            debug_id: node.get_id(),
        };

        self.pcu_instructions.push(PCUInstruction::new(
            hw_config.clone(),
            rt_config.clone(),
            vec![node.input],
            node.outputs.clone(),
        ));
        Box::new(())
    }

    fn visit_parallelism_rescale(&mut self, node: &ParallelismRescale) -> Box<dyn Any> {
        // Passthrough: IR carries (from,to) parallelism; use Promote rank-0 until a dedicated HW op exists.
        todo!("ParallelismRescale is not supported yet");
        Box::new(())
    }

    fn visit_promote(&mut self, node: &Promote) -> Box<dyn Any> {
        let hw_config = pcu::HwConfig {
            stage_configs: vec![StageHwConfig {
                supported_ops: HashSet::from([StageHwOp::PROMOTE]),
            }],
            tile_size: 1,
            num_register_sets: 1,
            num_vector_input_ports: 1,
            num_vector_outputs: 1,
        };

        let rt_config = pcu::RtConfig {
            stage_configs: vec![StageRtConfig(StageRtOp::PROMOTE {
                input: 0,
                output: 0,
                rank: node.rank,
                id: node.get_id(),
            })],
            dequeue_from_inputs: HashSet::from([0]),
            enqueue_to_outputs: HashSet::from([0]),
            debug_id: node.get_id(),
        };

        self.pcu_instructions.push(PCUInstruction::new(
            hw_config.clone(),
            rt_config.clone(),
            vec![node.input],
            vec![node.output],
        ));
        Box::new(())
    }

    fn visit_reassemble(&mut self, _node: &Reassemble) -> Box<dyn Any> {
        todo!("Need to do this eventually. Naive attention does not require this, though.")
    }

    fn visit_repeat(&mut self, node: &Repeat) -> Box<dyn Any> {
        let hw_config = pcu::HwConfig {
            stage_configs: vec![StageHwConfig {
                supported_ops: HashSet::from([StageHwOp::REPEAT_N]),
            }],
            tile_size: 1,
            num_register_sets: 2,
            num_vector_input_ports: 2,
            num_vector_outputs: 1,
        };

        let rt_config = pcu::RtConfig {
            stage_configs: vec![StageRtConfig(StageRtOp::REPEAT_N {
                input: 0,
                count: 1,
                output: 0,
                id: node.get_id(),
            })],
            dequeue_from_inputs: HashSet::from([0, 1]),
            enqueue_to_outputs: HashSet::from([0]),
            debug_id: node.get_id(),
        };

        self.pcu_instructions.push(PCUInstruction::new(
            hw_config.clone(),
            rt_config.clone(),
            vec![node.input, node.count],
            vec![node.output],
        ));
        Box::new(())
    }

    fn visit_repeat_ref(&mut self, node: &RepeatRef) -> Box<dyn Any> {
        let hw_config = pcu::HwConfig {
            stage_configs: vec![StageHwConfig {
                supported_ops: HashSet::from([StageHwOp::REPEAT_REF]),
            }],
            tile_size: self.tile_size,
            num_register_sets: 2,
            num_vector_input_ports: 2,
            num_vector_outputs: 1,
        };

        let rt_config = pcu::RtConfig {
            stage_configs: vec![StageRtConfig(StageRtOp::REPEAT_REF {
                input: 0,
                reference: 1,
                output: 0,
                rank: node.rank,
                id: node.get_id(),
            })],
            dequeue_from_inputs: vec![0, 1].into_iter().collect(),
            enqueue_to_outputs: vec![0].into_iter().collect(),
            debug_id: node.get_id(),
        };

        self.pcu_instructions.push(PCUInstruction::new(
            hw_config.clone(),
            rt_config.clone(),
            vec![node.input, node.count],
            vec![node.output],
        ));
        Box::new(())
    }

    fn visit_repeat_static(&mut self, node: &RepeatStatic) -> Box<dyn Any> {
        let hw_config = pcu::HwConfig {
            stage_configs: vec![StageHwConfig {
                supported_ops: HashSet::from([StageHwOp::REPEAT_STATIC]),
            }],
            tile_size: self.tile_size,
            num_register_sets: 1,
            num_vector_input_ports: 1,
            num_vector_outputs: 1,
        };

        let rt_config = pcu::RtConfig {
            stage_configs: vec![StageRtConfig(StageRtOp::REPEAT_STATIC {
                input: 0,
                output: 0,
                count: node.count,
                id: node.get_id(),
            })],
            dequeue_from_inputs: HashSet::from([0]),
            enqueue_to_outputs: HashSet::from([0]),
            debug_id: node.get_id(),
        };

        self.pcu_instructions.push(PCUInstruction::new(
            hw_config.clone(),
            rt_config.clone(),
            vec![node.input],
            vec![node.output],
        ));
        Box::new(())
    }

    fn visit_reshape(&mut self, node: &Reshape) -> Box<dyn Any> {
        let hw_config = pcu::HwConfig {
            stage_configs: vec![StageHwConfig {
                supported_ops: HashSet::from([StageHwOp::RESHAPE]),
            }],
            tile_size: self.tile_size,
            num_register_sets: 1,
            num_vector_input_ports: 1,
            num_vector_outputs: 1,
        };

        let rt_config = pcu::RtConfig {
            stage_configs: vec![StageRtConfig(StageRtOp::RESHAPE {
                input: 0,
                output: 0,
                split_dims: node.split_dims.clone(),
                chunk_sizes: node.chunk_sizes.clone(),
                elem: node.elem.and_then(|x| Some(Tile::from_scalar(x))),
                id: node.get_id(),
            })],
            dequeue_from_inputs: HashSet::from([0]),
            enqueue_to_outputs: HashSet::from([0]),
            debug_id: node.get_id(),
        };

        self.pcu_instructions.push(PCUInstruction::new(
            hw_config.clone(),
            rt_config.clone(),
            vec![node.input],
            vec![node.output],
        ));
        Box::new(())
    }

    fn visit_rotate(&mut self, node: &Rotate) -> Box<dyn Any> {
        let hw_config = pcu::HwConfig {
            stage_configs: vec![StageHwConfig {
                supported_ops: HashSet::from([StageHwOp::ROTATE]),
            }],
            tile_size: self.tile_size,
            num_register_sets: 1,
            num_vector_input_ports: 1,
            num_vector_outputs: node.outputs.len(),
        };

        let rt_config = pcu::RtConfig {
            stage_configs: vec![StageRtConfig(StageRtOp::ROTATE {
                input: 0,
                outputs: (0..node.outputs.len()).collect::<Vec<_>>(),
                reset_rank: node.reset_rank.unwrap_or(0),
                id: node.get_id(),
            })],
            dequeue_from_inputs: HashSet::from([0]),
            enqueue_to_outputs: (0..node.outputs.len()).collect::<HashSet<_>>(),
            debug_id: node.get_id(),
        };

        self.pcu_instructions.push(PCUInstruction::new(
            hw_config.clone(),
            rt_config.clone(),
            vec![node.input],
            node.outputs.clone(),
        ));
        Box::new(())
    }

    fn visit_scan(&mut self, node: &Scan) -> Box<dyn Any> {
        let function = node.scan_fn.clone();

        assert!(
            function.operations.len() == 1,
            "We only support single operation scans for now because of II issues."
        );
        let fold_op = get_fold_op(function.operations[0].0.clone());

        let hw_config = pcu::HwConfig {
            stage_configs: vec![stage::StageHwConfig {
                supported_ops: HashSet::from([StageHwOp::SCAN(fold_op)]),
            }],
            tile_size: self.tile_size,
            num_register_sets: 1,
            num_vector_input_ports: 1,
            num_vector_outputs: 1,
        };

        let rt_config = pcu::RtConfig {
            stage_configs: vec![StageRtConfig(StageRtOp::SCAN {
                op: fold_op,
                inputs: vec![stage::ALUInput::PREV(0)],
                output: 0,
                init: node.init.clone(),
                rank: node.rank,
                id: node.get_id(),
            })],
            dequeue_from_inputs: HashSet::from([0]),
            enqueue_to_outputs: HashSet::from([0]),
            debug_id: node.get_id(),
        };

        self.pcu_instructions.push(PCUInstruction::new(
            hw_config.clone(),
            rt_config.clone(),
            vec![node.input],
            vec![node.output],
        ));
        Box::new(())
    }

    fn visit_streamify(&mut self, _: &Streamify) -> Box<dyn Any> {
        panic!("Streamify nodes should not be present in the graph. The pass eliminate_streamify should have removed them.");
    }
    fn visit_unzip(&mut self, _: &Unzip) -> Box<dyn Any> {
        panic!(    "Unzip nodes should not be present in the graph. The pass eliminate_zip_nodes should have removed them.");
    }
    fn visit_zip(&mut self, _: &Zip) -> Box<dyn Any> {
        panic!(      "Zip nodes should not be present in the graph. The pass eliminate_zip_nodes should have removed them.");
    }

    fn visit_broadcast(&mut self, node: &Broadcast) -> Box<dyn Any> {
        println!("Visit broadcast {:?}", node);

        let hw_config = pcu::HwConfig {
            stage_configs: vec![StageHwConfig {
                supported_ops: HashSet::from([StageHwOp::BROADCAST]),
            }],
            tile_size: self.tile_size,
            num_register_sets: node.outputs.len(),
            num_vector_input_ports: 1,
            num_vector_outputs: node.outputs.len(),
        };

        let rt_config = pcu::RtConfig {
            stage_configs: vec![StageRtConfig(StageRtOp::BROADCAST {
                input: 0,
                outputs: (0..node.outputs.len()).collect(),
                id: node.get_id(),
            })],
            dequeue_from_inputs: vec![0].into_iter().collect(),
            enqueue_to_outputs: (0..node.outputs.len()).collect(),
            debug_id: node.get_id(),
        };

        self.pcu_instructions.push(PCUInstruction::new(
            hw_config.clone(),
            rt_config.clone(),
            vec![node.input],
            node.outputs.clone(),
        ));
        Box::new(())
    }

    fn default(&mut self, node: &dyn Node) -> Box<dyn Any> {
        panic!("Unimplemented node: {:?}", node);
    }
}

// Input: Set of PCU configs
// Output: A PCU that can support all of them
pub fn get_generic_pcu_config(configs: Vec<&pcu::HwConfig>, tile_size: usize) -> pcu::HwConfig {
    let num_register_sets = configs
        .iter()
        .map(|c| c.num_register_sets)
        .max()
        .unwrap_or(1);
    let num_vector_input_ports = configs
        .iter()
        .map(|c| c.num_vector_input_ports)
        .max()
        .unwrap_or(1);
    let num_vector_outputs = configs
        .iter()
        .map(|c| c.num_vector_outputs)
        .max()
        .unwrap_or(1);

    let num_register_sets = num_register_sets
        .max(num_vector_input_ports)
        .max(num_vector_outputs); // I think this is a reasonable restriction.

    let pcu_depth = configs
        .iter()
        .map(|c| c.stage_configs.len())
        .max()
        .unwrap_or(1);

    let stage_configs = (0..pcu_depth)
        .map(|i| {
            let mut supported_ops = HashSet::new();
            configs.iter().for_each(|c| {
                if i < c.stage_configs.len() {
                    supported_ops.extend(c.stage_configs[i].supported_ops.clone());
                }
            });
            StageHwConfig { supported_ops }
        })
        .collect::<Vec<_>>();

    return pcu::HwConfig {
        stage_configs,
        num_register_sets,
        num_vector_input_ports,
        num_vector_outputs,
        tile_size,
    };
}

impl<'a> Lowered {
    fn push_spatial_matmul_t(&mut self, node: &MatmulT) {
        let hw_config = pcu::HwConfig {
            stage_configs: vec![StageHwConfig {
                supported_ops: HashSet::from([StageHwOp::SPATIAL_MATMUL_T]),
            }],
            tile_size: self.tile_size,
            num_register_sets: 1,
            num_vector_input_ports: 3,
            num_vector_outputs: 3,
        };

        let inputs = std::iter::once(&node.a_in)
            .chain(std::iter::once(&node.b_in))
            .chain(node.psum_in.iter())
            .collect::<Vec<_>>();
        let outputs = node
            .a_out
            .iter()
            .chain(node.b_out.iter())
            .chain(std::iter::once(&node.psum_out))
            .collect::<Vec<_>>();

        let cid_to_input = inputs
            .iter()
            .enumerate()
            .map(|(i, cid)| (*cid, i))
            .collect::<HashMap<_, _>>();
        let cid_to_output = outputs
            .iter()
            .enumerate()
            .map(|(i, cid)| (*cid, i))
            .collect::<HashMap<_, _>>();

        let rt_config = pcu::RtConfig {
            stage_configs: vec![StageRtConfig(StageRtOp::SPATIAL_MATMUL_T {
                a_in: cid_to_input[&node.a_in],
                a_out: node.a_out.and_then(|x| Some(cid_to_output[&x])),
                psum_in: node.psum_in.and_then(|x| Some(cid_to_input[&x])),
                psum_out: cid_to_output[&node.psum_out],
                b_in: cid_to_input[&node.b_in],
                b_out: node.b_out.and_then(|x| Some(cid_to_output[&x])),
                row_position: node.row_position,
                num_rows: node.num_rows,
                bottom_right: node.bottom_right,
                id: node.get_id(),
            })],
            dequeue_from_inputs: cid_to_input.values().cloned().collect::<HashSet<_>>(),
            enqueue_to_outputs: cid_to_output.values().cloned().collect::<HashSet<_>>(),
            debug_id: node.get_id(),
        };

        self.pcu_instructions.push(PCUInstruction::new(
            hw_config.clone(),
            rt_config.clone(),
            node.get_inputs(),
            node.get_outputs(),
        ));
    }

    pub fn new(
        nodes: &Vec<Box<dyn Node>>,
        tile_size: usize,
    ) -> (
        pcu::HwConfig,
        InstructionTable,
        HashMap<EdgeID, (InstructionIdx, PortIdx)>,
        HashMap<PortIdx, EdgeID>,
    ) {
        println!("Hop lower: {:?}", nodes);

        let all_inputs = nodes
            .iter()
            .flat_map(|n| n.get_inputs())
            .collect::<Vec<_>>();
        let all_outputs = nodes
            .iter()
            .flat_map(|n| n.get_outputs())
            .collect::<Vec<_>>();

        let actual_inputs: Vec<EdgeID> = all_inputs
            .iter()
            .cloned()
            .filter(|i| !all_outputs.contains(i))
            .collect::<Vec<_>>();
        let actual_outputs: Vec<EdgeID> = all_outputs
            .into_iter()
            .filter(|o| !all_inputs.contains(o))
            .collect::<Vec<_>>();

        // Use internal channels to instantiate the nodes
        let mut lowered = Lowered {
            tile_size,
            buf_ctr: 0,
            pcu_instructions: Vec::new(),
            pmu_instructions: Vec::new(),
        };

        nodes.iter().for_each(|n| {
            n.accept(&mut lowered);
        });

        let instruction_table_and_io =
            lowered.build_instruction_table_and_io(actual_inputs, actual_outputs);
        let pcu_config = get_generic_pcu_config(
            lowered
                .pcu_instructions
                .iter()
                .map(|i| &i.hw_pcu)
                .collect::<Vec<_>>(),
            tile_size,
        );

        (
            pcu_config,
            instruction_table_and_io.0,
            instruction_table_and_io.1,
            instruction_table_and_io.2,
        )
    }

    fn build_instruction_table_and_io(
        &self,
        actual_inputs: Vec<EdgeID>,
        actual_outputs: Vec<EdgeID>,
    ) -> (
        InstructionTable,
        HashMap<EdgeID, (InstructionIdx, PortIdx)>,
        HashMap<PortIdx, EdgeID>,
    ) {
        let mut instruction_table =
            InstructionTable::new(self.pcu_instructions.len(), self.pmu_instructions.len());

        let mut input_to_instruction = HashMap::new();
        let mut output_to_instruction = HashMap::new();

        let _instruction_idx_to_instruction_pcu = self
            .pcu_instructions
            .iter()
            .map(|inst| {
                println!("Adding instruction {:?}", inst);

                let instruction_idx = instruction_table.add_pcu_instruction(inst.rt_pcu.clone());
                inst.input_channels
                    .iter()
                    .enumerate()
                    .for_each(|(idx, channel)| {
                        println!(
                            "Adding input_to_instruction {:?} -> {:?}",
                            channel,
                            (instruction_idx, idx)
                        );
                        input_to_instruction.insert(channel, (instruction_idx, idx));
                    });
                inst.output_channels
                    .iter()
                    .enumerate()
                    .for_each(|(idx, channel)| {
                        output_to_instruction.insert(channel, (instruction_idx, idx));
                    });
                (instruction_idx, inst)
            })
            .collect::<HashMap<_, _>>();

        let _instruction_idx_to_instruction_pmu = self
            .pmu_instructions
            .iter()
            .map(|inst| {
                let num_data_inputs = 1; // todo! This should be num_pmu_data_outputs
                let num_data_outputs = 1; // todo! This should be num_pmu_data_inputs

                let instruction_idx = instruction_table.add_pmu_instruction(inst.rt_pmu.clone());
                inst.data_input_channels
                    .iter()
                    .enumerate()
                    .for_each(|(idx, channel)| {
                        println!(
                            "Adding data_input_to_instruction {:?} -> {:?}",
                            channel,
                            (instruction_idx, idx)
                        );
                        input_to_instruction.insert(channel, (instruction_idx, idx));
                    });
                inst.token_input_channels
                    .iter()
                    .enumerate()
                    .for_each(|(idx, channel)| {
                        println!(
                            "Adding token_input_to_instruction {:?} -> {:?}",
                            channel,
                            (instruction_idx, idx + num_data_inputs)
                        );
                        input_to_instruction
                            .insert(channel, (instruction_idx, idx + num_data_inputs));
                    });
                inst.data_output_channels
                    .iter()
                    .enumerate()
                    .for_each(|(idx, channel)| {
                        output_to_instruction.insert(channel, (instruction_idx, idx));
                    });
                inst.token_output_channels
                    .iter()
                    .enumerate()
                    .for_each(|(idx, channel)| {
                        output_to_instruction
                            .insert(channel, (instruction_idx, idx + num_data_outputs));
                    });
                (instruction_idx, inst)
            })
            .collect::<HashMap<_, _>>();

        let mut output_port_ctr = 0;
        let mut output_to_port = HashMap::new();
        output_to_instruction.iter().for_each(
            |(channel, (source_instruction_idx, out_port_idx))| {
                let (next_instruction, next_port) = input_to_instruction
                    .get(channel)
                    .cloned()
                    .unwrap_or_else(|| {
                        let ret = (0, output_port_ctr);
                        output_to_port.insert((source_instruction_idx, out_port_idx), ret.1);
                        output_port_ctr += 1;
                        ret
                    });

                println!(
                    "Adding instruction {:?}'s output: {:?} -> {:?}, (this was channel {:?})",
                    source_instruction_idx,
                    out_port_idx,
                    (next_instruction, next_port),
                    channel
                );

                instruction_table.add_instruction_output(
                    *source_instruction_idx,
                    *out_port_idx as PortIdx,
                    (next_instruction, next_port as PortIdx),
                );
            },
        );

        let mut input_channel_to_input_instruction: HashMap<EdgeID, (InstructionIdx, PortIdx)> =
            HashMap::new(); // This is the new hard part. Our generators will need to be prefixed with the instruction.
        let mut output_port_to_output_channel: HashMap<PortIdx, EdgeID> = HashMap::new(); // So we can attach the checkers correctly.

        actual_inputs.iter().for_each(|i| {
            if let Some((instruction_idx, in_port_idx)) = input_to_instruction.get(i) {
                input_channel_to_input_instruction
                    .insert(*i, (*instruction_idx, *in_port_idx as PortIdx));
            } else {
                panic!("Input channel {} not found in instruction table", i);
            }
        });

        actual_outputs.iter().enumerate().for_each(|(_idx, o)| {
            if let Some((instruction_idx, out_port_idx)) = output_to_instruction.get(o) {
                let port = output_to_port[&(instruction_idx, out_port_idx)];
                let updated = output_port_to_output_channel.insert(port as PortIdx, *o);
                if updated.is_some() {
                    panic!(
                        "Output port {} already mapped to another output channel",
                        port
                    );
                }
            } else {
                panic!("Output channel {} not found in instruction table", o);
            }
        });

        (
            instruction_table,
            input_channel_to_input_instruction,
            output_port_to_output_channel,
        )
    }
}
