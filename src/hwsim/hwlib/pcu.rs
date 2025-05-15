use std::{collections::{HashMap, HashSet}, vec};

use dam::{channel::{ChannelElement, Receiver, Sender}, context::Context, dam_macros::context_macro, simulation::ProgramBuilder, structures::ContextInfo};
use itertools::Itertools;

use crate::hwsim::{scalar::Scalar, types};

use types::ScalarVec;

use super::stage::{ALUInput, ALUOp, StageHwConfig, StageRtConfig, StageRtOp};


#[derive(Clone, Debug)]
pub struct HwConfig {
    pub stage_configs: Vec<StageHwConfig>, // alu_configs[row]
    pub num_simd_lanes: usize,
    pub num_register_sets: usize,
    pub num_vector_input_ports: usize,
    pub num_vector_outputs: usize,
}

#[derive(Clone, Debug)]
pub struct RtConfig {
    pub stage_configs: Vec<StageRtConfig>, // alu_configs[row][column]
    pub dequeue_from_inputs: HashSet<usize>, // The PCU only dequeues from input [register] when dequeue_from_inputs[register] == 1
    pub enqueue_to_outputs: HashSet<usize>, // The PCU only enqueues the result from self.data[simd_height][register] to output [register] when enqueue_to_outputs[register] == 1
}

pub(crate) type PCUData = ScalarVec;

pub struct PCURuntimeData {
    pub input: Vec<Receiver<PCUData>>,
    pub output: Vec<Sender<PCUData>>,
    pub stages: Vec<StageCompute>,
}

#[context_macro]
pub struct PCU {
    pub hw_config: HwConfig,
    pub rt_config: RtConfig,
    pub rt_data: PCURuntimeData,
    pub pcu_id: usize,
}

pub fn new_pcu(
    pgm: &mut ProgramBuilder, 
    mut data_inputs: Vec<Receiver<PCUData>>,
    mut data_outputs: Vec<Sender<PCUData>>,
    hw_config: HwConfig,
    rt_config: RtConfig,
    pcu_id: usize,
) {
    let mut inputs: Vec<Vec<Receiver<PCUData>>> = (0..hw_config.num_register_sets).map(|_| Vec::new()).collect();
    let mut outputs: Vec<Vec<Sender<PCUData>>> = (0..hw_config.num_register_sets).map(|_| Vec::new()).collect();

    for i in rt_config.dequeue_from_inputs.iter() {
        inputs[*i].push(data_inputs.remove(0));
    }
    for i in rt_config.enqueue_to_outputs.iter() {
        outputs[*i].push(data_outputs.remove(0));
    }

    let mut total_inputs = vec![0; hw_config.num_register_sets];
    let mut total_outputs = vec![0; hw_config.num_register_sets];

    for rt_stage in rt_config.stage_configs.clone() {
        rt_stage.op.get_reads().iter().for_each(|i| {
            total_inputs[*i] += 1;
        });
        rt_stage.op.get_writes().iter().for_each(|i| {
            total_outputs[*i] += 1;
        });
    }

    for i in 0..hw_config.num_register_sets {
        if rt_config.dequeue_from_inputs.contains(&i) && total_inputs[i] == 0 {
            total_inputs[i] = 1;
        }
        if rt_config.enqueue_to_outputs.contains(&i) && total_outputs[i] == 0 {
            total_outputs[i] = 1;
        }

        while inputs[i].len() < total_inputs[i] {
            let (tx, rx) = pgm.unbounded();

            let len_prev = outputs[i].len();
            let len_prev = if len_prev == 0 { 0 } else { len_prev - 1};
            outputs[i].insert(len_prev, tx);
            inputs[i].push(rx);
        }
    }

    for stage in rt_config.clone().stage_configs {
        let data_in: HashMap<_, _> = stage.op.get_reads().iter().map(|&i| (i, inputs[i].remove(0))).collect();
        let data_out: HashMap<_, _> = stage.op.get_writes().iter().map(|&i| (i, outputs[i].remove(0))).collect();

        let compute = StageCompute::new(data_in, data_out, stage.clone());
        pgm.add_child(compute);
    }

    assert!(inputs.iter().flatten().count() == 0, "Not all inputs were consumed for config {:?}.", rt_config.clone());
    assert!(outputs.iter().flatten().count() == 0, "Not all outputs were consumed for config {:?}.", rt_config);
}

#[context_macro]
struct StageCompute {
    data_in: HashMap<usize, Receiver<ScalarVec>>,
    data_out: HashMap<usize, Sender<ScalarVec>>,
    rt_config: StageRtConfig,
}

impl StageCompute {
    pub fn new(
        data_in: HashMap<usize, Receiver<ScalarVec>>,
        data_out: HashMap<usize, Sender<ScalarVec>>,
        rt_config: StageRtConfig,
    ) -> Self {
        let unit = Self { data_in, data_out, rt_config, context_info: ContextInfo::default() };
        unit.data_in.iter().for_each(|(_, c)| c.attach_receiver(&unit));
        unit.data_out.iter().for_each(|(_, c)| c.attach_sender(&unit));
        unit
    }

    pub fn accumulate(&mut self, op: ALUOp, alu_input: Vec<ALUInput>, output: usize, rank: usize) {
        let inputs = alu_input.iter().map(|i| {
            match i {
                ALUInput::PREV(idx) => self.data_in.get(idx).unwrap(),
                ALUInput::CONSTANT(_) => panic!("Constant inputs not supported in accumulate."),
                _ => panic!("Unexpected input type in accumulate.")
            }
        }).collect::<Vec<_>>();
        
        assert_eq!(alu_input.len(), 1, "Accumulate currently only supports one input.");
        
        let mut acc_fp_op_counter = 0;
        let mut acc_total_cycles = 0;

        // neutral element for exponentiation is just 1 right?
        let init = match op {
            ALUOp::ADD_I32 => Scalar::I32(0),
            ALUOp::SUB_I32 => Scalar::I32(0),
            ALUOp::MUL_I32 => Scalar::I32(1),
            ALUOp::DIV_I32 => Scalar::I32(1),
            ALUOp::MAX_I32 => Scalar::I32(i32::MIN),
            ALUOp::MIN_I32 => Scalar::I32(i32::MAX),
            ALUOp::EXP_I32 => todo!("Whats the neutral element for exponentiation?"),
            ALUOp::ADD_FP32 => Scalar::FP32(0.0),
            ALUOp::SUB_FP32 => Scalar::FP32(0.0),
            ALUOp::MUL_FP32 => Scalar::FP32(1.0),
            ALUOp::DIV_FP32 => Scalar::FP32(1.0),
            ALUOp::MAX_FP32 => Scalar::FP32(f32::MIN),
            ALUOp::MIN_FP32 => Scalar::FP32(f32::MAX),
            ALUOp::EXP_FP32 => todo!("Whats the neutral element for exponentiation?"),
            ALUOp::SCALE_ADD_FP32 => Scalar::FP32(0.0),
            ALUOp::SCALE_ADD_I32 => Scalar::I32(0),
            _ => todo!("Operation {op:?} not supported in accumulate yet.")
        };

        let input = inputs[0];
        let mut acc = init;

        loop {
            let cur_in = input.dequeue(&self.time);
            if cur_in.is_err() {
                println!("Accumulate: No input.");
                println!("Accumulate: FP OPs: {}. Total Cycles: {}", acc_fp_op_counter, acc_total_cycles);
                return;
            }
            acc_total_cycles += 1;

            let cur_in = cur_in.unwrap().data;

            match cur_in.data[0] {
                Scalar::StopToken(st_rank) => {
                    if st_rank == rank {
                        let out_data = ScalarVec { data: vec![acc] };
                        self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), out_data)).unwrap();
                        acc = init;
                        
                    } else if st_rank > rank {
                        let out_data = ScalarVec { data: vec![Scalar::StopToken(st_rank - rank)] };
                        self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), out_data)).unwrap();
                    } else {
                        
                    }
                }
                Scalar::End => {
                    self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), cur_in.clone())).unwrap();
                    return;
                },
                _ => {
                    cur_in.data.iter().for_each(|x| {
                        acc = op.apply(&[&acc, x]).unwrap();
                        if op.is_floating_point_op() {
                            acc_fp_op_counter += 1;
                        }
                    });
                }
            }
            self.time.incr_cycles(1);
        }
    }

    pub fn broadcast(&mut self, input: usize, outputs: Vec<usize>) {
        loop {
            let cur_in = self.data_in.remove(&input).unwrap().dequeue(&self.time);
            if cur_in.is_err() {
                println!("Broadcast: No input.");
                return;
            }

            let cur_in = cur_in.unwrap().data;

            match cur_in.data[0] {
                Scalar::End => {
                    let data = PCUData { data: vec![Scalar::End] };
                    outputs.iter().for_each(|i| {
                        self.data_out.remove(i).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data.clone())).unwrap();
                    });
                    return;
                }
                _ => {
                    outputs.iter().for_each(|i| {
                        self.data_out.remove(i).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), cur_in.clone())).unwrap();
                    });
                }
            }
            self.time.incr_cycles(1);
        }
    }

    pub fn concat(&mut self, input_a: usize, input_b: usize, output: usize, rank: usize) {
        enum State { Left, Right }
        impl State {
            fn next(&self) -> State {
                match self {
                    State::Left => State::Right,
                    State::Right => State::Left
                }
            }
        }

        let mut state = State::Left;
        loop {
            let cur_input = if let State::Left = state {
                self.data_in.get(&input_a).unwrap()
            } else {
                self.data_in.get(&input_b).unwrap()
            };
            let cur = cur_input.dequeue(&self.time);
            if cur.is_err() {
                println!("Concat: No input.");
                return;
            }
            let cur = cur.unwrap().data;

            match cur.data[0] {
                Scalar::StopToken(st_rank) => {
                    if st_rank == rank {
                        if let State::Right = state {
                            let data = PCUData { data: vec![Scalar::StopToken(rank)] };
                            self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                        }
                        state = state.next();
                    } else {
                        let data = PCUData { data: vec![Scalar::StopToken(rank)] };
                        self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                    }
                }
                Scalar::End => {
                    let data = PCUData { data: vec![Scalar::End] };
                    self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                    
                    let other = if let State::Left = state {
                        self.data_in.get(&input_b).unwrap().dequeue(&self.time).unwrap().data
                    } else {
                        self.data_in.get(&input_a).unwrap().dequeue(&self.time).unwrap().data
                    };

                    assert!(other.data[0] == Scalar::End, "Concat: End token not found in other input.");
                    return;
                },
                _ => {
                    let data = PCUData { data: cur.data.clone() };
                    self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                }
            }
            self.time.incr_cycles(1);
        }
    }

    pub fn enumerate(&mut self, input: usize, outputs: Vec<usize>, rank: usize) {
        let mut index = 0;

        loop {
            let cur_in = self.data_in.remove(&input).unwrap().dequeue(&self.time);
            if cur_in.is_err() {
                println!("Enumerate: No input.");
                return;
            }

            let cur_in = cur_in.unwrap().data;

            match cur_in.data[0] {
                Scalar::End => {
                    let data = PCUData { data: vec![Scalar::End] };
                    self.data_out.get(&outputs[0]).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data.clone())).unwrap();
                    self.data_out.get(&outputs[1]).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                    return;
                }
                Scalar::StopToken(st_rank) => {
                    if (rank > 0) && (st_rank == rank) {
                        index += 1;
                    } else if st_rank > rank {
                        index = 0;
                    }
    
                    for o in [&self.data_out.get(&outputs[0]).unwrap(), &self.data_out.get(&outputs[1]).unwrap()] {
                        let data = PCUData {
                            data: vec![Scalar::I32(index as i32)],
                        };
                        o.enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                    }
                }
                _ => {
                    let _count_output = PCUData { data: vec![Scalar::I32(index as i32)] };
                    let _data_output = PCUData { data: cur_in.data.clone() }; // todo: This node is probably implemented incorrectly somewhere..
                    index += 1;
                }
            }
            self.time.incr_cycles(1);
        }
    }

    pub fn flatten(&mut self, input: usize, output: usize, ranks: Vec<usize>) {
        assert!(ranks.len() == 1, "Flatten currently only supports one dimension.");

        loop {
            let cur_in = self.data_in.remove(&input).unwrap().dequeue(&self.time);
            if cur_in.is_err() {
                println!("Flatten: No input.");
                return;
            }

            let cur_in_data = cur_in.as_ref().unwrap().data.data.clone();
            assert!(cur_in_data.len() == 1);

            match cur_in_data[0] {
                Scalar::End => {
                    let data = PCUData { data: vec![Scalar::End] };
                    self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                    return;
                }
                Scalar::StopToken(st_rank) => {
                    if st_rank == ranks[0] {
                        // Just don't do anything lol
                    } else {
                        let data = PCUData { data: vec![Scalar::StopToken(st_rank - 1)] };
                        self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                    }
                }
                _ => {
                    let data = PCUData { data: cur_in_data.clone() };
                    self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                }
            }
            self.time.incr_cycles(1);
        }
    }

    pub fn flatmap(&mut self, input: usize, output: usize, rank: usize) {
        loop {
            let cur_fn = self.data_in.remove(&input).unwrap().dequeue(&self.time);
            if cur_fn.is_err() {
                println!("Flatmap: No input.");
                return;
            }

            let cur_fn = cur_fn.unwrap().data;
            assert!(cur_fn.data.len() == 1);

            match cur_fn.data[0] {
                Scalar::I32(_) | Scalar::FP32(_) | Scalar::Bit(_) | Scalar::Ref(_) => {
                    self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), cur_fn)).unwrap();
                },
                Scalar::StopToken(r) => {
                    if r > rank {
                        let data = PCUData{data: vec![Scalar::StopToken(r - 1)]};
                        self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                    } else if r == rank {
                    } else {
                        self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), cur_fn)).unwrap();
                    }
                },
                Scalar::End => {
                    let data = PCUData { data: vec![Scalar::End] };
                    self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                    return;
                }
                _ => panic!("Unexpected value in Flatmap.")
            }
            self.time.incr_cycles(1);
        }
    }

    pub fn map(&mut self, op: ALUOp, input_select: Vec<ALUInput>, output: usize) {
        // PREV(3), PREV(4) would translate to cur_in[0], cur_in[1]
        let prev_to_signal_input = input_select.iter().filter_map(|x| match x {
            ALUInput::PREV(idx) => Some(*idx),
            _ => None
        }).sorted().enumerate().collect::<HashMap<_, _>>();

        let input = input_select.iter().map(|x| match x {
            ALUInput::PREV(idx) => self.data_in.get(idx).unwrap(),
            _ => panic!("Unexpected map config.")
        }).collect::<Vec<_>>();

        loop {
            let mut cur_in = Vec::new();
            for i in input.iter() {
                let el_in = i.dequeue(&self.time);
                if el_in.is_err() {
                    println!("Map: No input.");
                    return;
                }
                cur_in.push(el_in.unwrap().data.data);
            }

            match cur_in[0][0] {
                Scalar::End => {
                    let data = PCUData { data: vec![Scalar::End] };
                    self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                    return;
                }
                Scalar::StopToken(r) => {
                    let all_stop_tokens = cur_in.iter().all(|x| x.iter().all(|y| matches!(y, Scalar::StopToken(_rank))));
                    if all_stop_tokens {
                        let data = PCUData { data: vec![Scalar::StopToken(r)] };
                        self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                    }
                }
                _ => {
                    let input_simd = cur_in[0].len();

                    let alu_input = input_select.iter().map(|x| match x {
                        ALUInput::PREV(x) => cur_in[prev_to_signal_input[x]].clone(),
                        ALUInput::CONSTANT(scalar) => (0..input_simd).map(|_| scalar.clone()).collect::<Vec<_>>(),
                        _ => panic!("Unexpected map config.")
                    }).collect::<Vec<_>>();
    
                    let debug_info = format!("{:#?}", cur_in);
                    let return_val = op.apply_simd(alu_input).unwrap_or_else(|()| panic!("MAP: Failed to apply {:#?} on {}", op, debug_info));
                    let data = ScalarVec { data: return_val };
                    self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                }
            }
            self.time.incr_cycles(1);
        }
    }

    pub fn repeat_n(&mut self, input: usize, count: usize, output: usize) {
        loop {
            let cur_in = self.data_in.remove(&input).unwrap().dequeue(&self.time);
            let cur_count = self.data_in.remove(&count).unwrap().dequeue(&self.time);

            if cur_in.is_err() || cur_count.is_err() {
                println!("Repeat: No input");
                return;
            }
            
            let in_data = cur_in.unwrap().data.data.clone();
            let count_data = cur_count.unwrap().data.data.clone();

            assert! (in_data.len() == 1);
            assert! (count_data.len() == 1);

            let in_data = in_data[0];
            let count_data = count_data[0];
            
            match (in_data, count_data) {
                (Scalar::I32(_) | Scalar::FP32(_) | Scalar::Bit(_) | Scalar::Ref(_), Scalar::I32(cnt)) => {
                    for _ in 0..cnt {
                        let data = PCUData{data: vec![in_data.clone()]};
                        self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                    }
                    self.time.incr_cycles(1);                    
                },
                (Scalar::StopToken(r1), Scalar::StopToken(r2)) => {
                    if r1 == r2 {
                        let data = PCUData{data: vec![Scalar::StopToken(r1 + 1)]};
                        self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                        self.time.incr_cycles(1);
                    } else {
                        panic!("Stop tokens do not match.")
                    }
                },
                (Scalar::End, Scalar::End) => {
                    let data = PCUData{data: vec![Scalar::End]};
                    self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                    return;
                },
                (a, b) => panic!("Unexpected value in repeat {:?}, {:?}", a, b)
            }
            self.time.incr_cycles(1);
        }
    }

    pub fn repeat_ref(&mut self, input: usize, ref_input: usize, output: usize) {
        loop {
            let cur_in = self.data_in.remove(&input).unwrap().dequeue(&self.time);
            let cur_ref = self.data_in.get(&ref_input).unwrap().dequeue(&self.time);

            if cur_in.is_err() || cur_ref.is_err() {
                println!("Repeat_ref: No input. In: {:?}, ref_in: {:?}", cur_in, cur_ref);
                return;
            }

            let in_data = cur_in.as_ref().unwrap().data.data.clone();
            let ref_data = cur_ref.as_ref().unwrap().data.data.clone();

            assert!(in_data.len() == 1);

            match in_data[0] {
                Scalar::I32(_) | Scalar::FP32(_) | Scalar::Bit(_) | Scalar::Ref(_) => {
                    loop {
                        let ref_data = self.data_in.get(&ref_input).unwrap().dequeue(&self.time);
                        if ref_data.is_err() {
                            println!("Repeat_ref: Ref Input drained for PCU.");
                            return;
                        }
                        let ref_data = &ref_data.unwrap().data;

                        match ref_data.data[0] {
                            Scalar::StopToken(st_rank) => {
                                let data = PCUData{data: vec![Scalar::StopToken(st_rank)]};
                                self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                                break;
                            }
                            Scalar::End => {
                                todo!()
                            },
                            _ => {
                                let d_end = self.data_in.remove(&input).unwrap().dequeue(&self.time).unwrap();
                                assert!(d_end.data.data[0] == Scalar::End, "RepeatRef: End token not found in input.");
                                self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), cur_in.as_ref().unwrap().data.clone())).unwrap();
                                return;
                            }
                        }
                        self.time.incr_cycles(1);
                    }
                },
                Scalar::StopToken(st_in) => {
                    let all_stop_tokens = ref_data.iter().map(|x| matches!(x, Scalar::StopToken(_))).all(|x| x);

                    match (all_stop_tokens, ref_data[0]) {
                        (true, Scalar::StopToken(st_ref)) => {
                            if st_in + 1 == st_ref {
                                let data = PCUData{data: vec![Scalar::StopToken(st_ref)]};
                                self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                            } else {
                                panic!("Incorrect combination of StopTokens in RepeatRef.")
                            }
                        },
                        _ => panic!("Unexpected value in repeat_ref: Input ST: {} Ref: {:?}.", st_in, ref_data)
                    }
                },
                Scalar::End => {
                    let ref_end = self.data_in.get(&ref_input).unwrap().dequeue(&self.time).unwrap();
                    assert!(ref_end.data.data[0] == Scalar::End, "RepeatRef: End token not found in ref input.");

                    let data = PCUData{data: vec![Scalar::End]};
                    self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                    return;
                },
                _ => panic!("Unexpected value in repeat_ref.")
            }
            self.time.incr_cycles(1);
        }
    }

    pub fn repeat_static(&mut self, input: usize, output: usize, count: usize) {
        loop {
            let cur_in = self.data_in.remove(&input).unwrap().dequeue(&self.time);

            if cur_in.is_err() {
                println!("Repeat: No input.");
                return;
            }
            
            let in_data = cur_in.unwrap().data.clone();
            assert! (in_data.data.len() == 1);
            
            match in_data.data[0] {
                Scalar::I32(_) | Scalar::FP32(_) | Scalar::Bit(_) | Scalar::Ref(_) => {
                    for _ in 0..count {
                        self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), in_data.clone())).unwrap();
                        self.time.incr_cycles(1);
                    }
                },
                Scalar::StopToken(r1) => {
                    let data = PCUData{data: vec![Scalar::StopToken(r1 + 1)]};
                    self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                },
                Scalar::End => {
                    let data = PCUData{data: vec![Scalar::End]};
                    self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                    return;
                },
                a => panic!("Unexpected value in repeat {:?}", a)
            }
            self.time.incr_cycles(1);
        }
    }

    pub fn reshape(&mut self, input: usize, output: usize, split_dims: Vec<usize>, chunk_sizes: Vec<usize>, pad_val: Option<ScalarVec>) {
        let mut counters = vec![0; split_dims.len()];

        loop {
            let cur_in = self.data_in.remove(&input).unwrap().dequeue(&self.time);
            if cur_in.is_err() {
                println!("Reshape: No input.");
                return;
            }

            let cur_in = cur_in.unwrap().data;

            for elem in cur_in.data {
                match elem {
                    Scalar::I32(_) | Scalar::FP32(_) | Scalar::Bit(_) | Scalar::Ref(_) => {
                        counters[0] += 1;

                        if counters[0] == chunk_sizes[0] {
                            counters[0] = 0;
                            let stop_token = Scalar::StopToken(1);
                            self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ScalarVec { data: vec![stop_token] })).unwrap();
                        }
                    }
                    Scalar::StopToken(level) => {
                        let level_idx = split_dims.iter().position(|&dim| dim == level);

                        if let Some(idx) = level_idx {
                            counters[idx] += 1;

                            let stop_token = Scalar::StopToken(level + idx);
                            self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ScalarVec { data: vec![stop_token] })).unwrap();

                            if counters[idx] == chunk_sizes[idx] {
                                counters[idx] = 0;
                                let next_stop_token = Scalar::StopToken(level + idx + 1);
                                self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ScalarVec { data: vec![next_stop_token] })).unwrap();
                            }
                        } else {
                            let offset = split_dims.iter().filter(|&&dim| dim < level).count();

                            if let Some(pad_val) = &pad_val {
                                if offset > 0 && counters[offset - 1] != 0 {
                                    let pad_count = chunk_sizes[offset - 1] - counters[offset - 1];
                                    for _ in 0..pad_count {
                                        self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), pad_val.clone())).unwrap();
                                    }
                                    counters[offset - 1] = 0;
                                    let padded_stop_token = vec![Scalar::StopToken(level + offset - 1)];
                                    self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ScalarVec::new(padded_stop_token))).unwrap();
                                }
                            }

                            let adjusted_stop_token = vec![Scalar::StopToken(level + offset)];
                            self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ScalarVec::new(adjusted_stop_token))).unwrap();
                        }
                    }
                    Scalar::End => {
                        let data = PCUData { data: vec![Scalar::End] };
                        self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                        return;
                    }
                    _ => panic!("Unexpected value in reshape."),
                }
            }
            self.time.incr_cycles(1);
        }
    }
    pub fn reassemble(&mut self, _input: Vec<usize>, _output: usize, _rank: usize) {
        todo! ("How would be properly reassemble a vector? (Node )");

    }
    pub fn parallelize(&mut self, input: usize, outputs: Vec<usize>, rank: usize) {
        loop {
            let cur_input = self.data_in.remove(&input).unwrap().dequeue(&self.time);
            
            if cur_input.is_err() {
                println!("Partition: No input.");
                return;
            }

            let cur_input = cur_input.unwrap().data.data.clone();

            assert!(cur_input.len() == 1);
            let mut cur_input = cur_input[0];
            let mut idx = 0;

            loop {
                match cur_input {
                    Scalar::I32(_) | Scalar::FP32(_) | Scalar::Ref(_) | Scalar::Bit(_) => {
                        let data = PCUData { data: vec![cur_input.clone()] };
                        self.data_out.get(&idx).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                        cur_input = self.data_in.remove(&input).unwrap().dequeue(&self.time).unwrap().data.data[0].clone();  
                    },
                    Scalar::StopToken(r) => {
                        if r < rank {
                            self.data_out.get(&idx).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ScalarVec { data: vec![cur_input.clone()] })).unwrap();
                        } else if r == rank {
                            self.data_out.get(&idx).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ScalarVec { data: vec![cur_input.clone()] })).unwrap();
                            idx = (idx + 1) % self.data_out.len();
                        } else {
                            self.data_out.get(&idx).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ScalarVec { data: vec![cur_input.clone()] })).unwrap();
                            idx = 0;
                        }
                    },
                    Scalar::End => {
                        let data = PCUData { data: vec![Scalar::End] };
                        outputs.iter().for_each(|i| {
                            self.data_out.get(&idx).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data.clone())).unwrap();
                        });
                        return;
                    }
                    _ => panic!("Unexpected value partition.")
                }
                self.time.incr_cycles(1);
            }
        }
    }

    pub fn partition(&mut self, input: usize, sel: usize, outputs: Vec<usize>) {
        loop {
            let cur_input = self.data_in.remove(&input).unwrap().dequeue(&self.time);
            let cur_select = self.data_in.get(&sel).unwrap().dequeue(&self.time);

            if cur_input.is_err() || cur_select.is_err() {
                println!("Partition: No input.");
                return;
            }

            let cur_input = cur_input.unwrap().data.data.clone();
            let cur_select = cur_select.unwrap().data.data.clone();

            assert!(cur_input.len() == 1);
            assert!(cur_select.len() == 1);

            let mut cur_input = cur_input[0];
            let cur_select = cur_select[0];

            match cur_select {
                Scalar::I32(o_idx) => {
                    loop {
                        match cur_input {
                            Scalar::I32(_) | Scalar::FP32(_) | Scalar::Ref(_) | Scalar::Bit(_) => {
                                self.data_out.get(&(o_idx as usize)).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ScalarVec { data: vec![cur_input.clone()] })).unwrap();
                                if sel == 0 {
                                    break;
                                }
                                cur_input = self.data_in.remove(&input).unwrap().dequeue(&self.time).unwrap().data.data[0].clone();
                            },
                            Scalar::StopToken(r) => {
                                if r == sel {
                                    break;
                                } else {
                                    self.data_out.get(&(o_idx as usize)).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ScalarVec { data: vec![cur_input.clone()] })).unwrap();
                                    cur_input = self.data_in.remove(&input).unwrap().dequeue(&self.time).unwrap().data.data[0].clone();
                                }
                            },
                            Scalar::End => {
                                let data = PCUData { data: vec![Scalar::End] };
                                outputs.iter().for_each(|i| {
                                    self.data_out.get(i).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data.clone())).unwrap();
                                });
                                return;
                            },
                            _ => panic!("Unexpected value partition.")
                        }
                        self.time.incr_cycles(1);
                    }
                },
                Scalar::StopToken(_) => {
                    if let Scalar::StopToken(_) = cur_input {
                    }
                    panic!("Stop tokens do not match.")
                },
                Scalar::End => {
                    let end_input = self.data_in.remove(&input).unwrap().dequeue(&self.time).unwrap();
                    assert!(end_input.data.data[0] == Scalar::End, "Partition: End token not found in input.");

                    let data = PCUData { data: vec![Scalar::End] };
                    outputs.iter().for_each(|i| {
                        self.data_out.get(i).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data.clone())).unwrap();
                    });
                    return;
                },
                _ => panic!("Unexpected value in partition.")
            }
            self.time.incr_cycles(1);
        }
    }

    pub fn promote(&mut self, input: usize, output: usize, rank: usize) {
        loop {
            let cur_in = self.data_in.remove(&input).unwrap().dequeue(&self.time);
            
            if cur_in.is_err() {
                println!("Promote: End");
                return;
            }
            let cur_in = cur_in.unwrap().data.data;
            assert!(cur_in.len() == 1);

            match cur_in[0] {
                Scalar::I32(_) | Scalar::FP32(_) | Scalar::Bit (_) | Scalar::Ref(_) => {
                    if rank == 0 {
                        self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ScalarVec::new(cur_in.clone()))).unwrap();
                        self.time.incr_cycles(1);
                        self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ScalarVec::new(vec![Scalar::StopToken(1)]))).unwrap();
                    } else {
                        self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ScalarVec::new(cur_in.clone()))).unwrap();
                    }
                },
                Scalar::StopToken(s) => {
                    if s == rank {
                        self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ScalarVec::new(vec![Scalar::StopToken(s)]))).unwrap();
                        self.time.incr_cycles(1);
                        self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ScalarVec::new(vec![Scalar::StopToken(s + 1)]))).unwrap();
                    } else {
                        self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ScalarVec::new(vec![Scalar::StopToken(s + 1)]))).unwrap();
                    }
                },
                Scalar::End => {
                    let data = PCUData { data: vec![Scalar::End] };
                    self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                    return;
                },
                _ => panic!("Unexpected value in promote.")
            }
            self.time.incr_cycles(1);
        }
    }

    pub fn scan(&mut self, op: ALUOp, input: Vec<ALUInput>, output: usize, init: Option<Scalar>, rank: usize) {
        assert_eq!(input.len(), 1, "Scan currently only supports one input.");
        let input = match input[0] {
            ALUInput::PREV(idx) => idx,
            _ => panic!("Unexpected input type in scan.")
        };

        let input = &self.data_in.remove(&input).unwrap();
        
        let mut acc = init.clone();

        loop {
            let cur_in = input.dequeue(&self.time);
            if cur_in.is_err() {
                println!("Scan: No input.");
                return;
            }
            if let Scalar::End = cur_in.as_ref().unwrap().data.data[0] {
                let data = PCUData { data: vec![Scalar::End] };
                self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                return;
            }

            let cur_in = cur_in.unwrap().data.data;

            let input_is_number = cur_in.iter().map(|x| matches!(x, Scalar::I32(_) | Scalar::FP32(_))).all(|x| x);
            let input_is_st = cur_in.iter().map(|x| matches!(x, Scalar::StopToken(_))).all(|x| x);
            let input_is_end = cur_in.iter().map(|x| matches!(x, Scalar::End)).all(|x| x);

            if input_is_number {
                cur_in.iter().for_each(|x| {
                    if acc.is_none() {
                        acc = Some(x.clone());
                        todo!("This implementation still seems wrong to me.")
                    } else {
                        acc = Some(op.apply(&[&acc.unwrap(), x]).unwrap());
                    }
                });
            } else if input_is_st {
                let st_rank = if let Scalar::StopToken(r) = cur_in[0] {
                    r
                } else { panic!("Internal error."); };
                
                self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ScalarVec { data: vec![Scalar::StopToken(st_rank)] })).unwrap();
                if st_rank >= rank {
                    acc = init;
                }
            } else if input_is_end {
                let data = PCUData { data: vec![Scalar::End] };
                self.data_out.remove(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                return;
            } else {
                panic!("Invalid input!");
            }
            self.time.incr_cycles(1);
        }
    }
}

impl Context for StageCompute {
    fn run(&mut self) {
        match self.rt_config.op.clone() {
            StageRtOp::ACCUMULATE(aluop, select, output, rank) => self.accumulate(aluop, select, output, rank),
            StageRtOp::BROADCAST(input, outputs) => self.broadcast(input, outputs),
            StageRtOp::CONCAT(in_a, in_b, sel, out) => self.concat(in_a, in_b, sel, out),
            StageRtOp::ENUMERATE(input, outputs, rank) => self.enumerate(input, outputs, rank),
            StageRtOp::FLATTEN(inputs, outputs, ranks) => self.flatten(inputs, outputs, ranks),
            StageRtOp::FLATMAP(inputs, outputs, ranks) => self.flatmap(inputs, outputs, ranks),
            StageRtOp::MAP(op, inputs, output) => self.map(op, inputs, output),
            StageRtOp::REPEAT_N(input, count_input, output) => self.repeat_n(input, count_input, output),
            StageRtOp::REPEAT_REF(input, ref_input, output) => self.repeat_ref(input, ref_input, output),
            StageRtOp::REPEAT_STATIC(input, output, static_count) => self.repeat_static(input, output, static_count),
            StageRtOp::RESHAPE(input, output, split_dims, chunk_sizes, elem) => self.reshape(input, output, split_dims, chunk_sizes, elem),
            StageRtOp::REASSEMBLE(inputs, sel, output) => self.reassemble(inputs, sel, output),
            StageRtOp::PARALLELIZE(input, outputs, rank) => self.parallelize(input, outputs, rank),
            StageRtOp::PARTITION(input, sel, outputs) => self.partition(input, sel, outputs),
            StageRtOp::PROMOTE(_input, _output, _rank) => todo!(),
            StageRtOp::SCAN(_aluop, _aluinputs, _, _scalar_vec, _) => todo!(),
        }
    }
}

#[cfg(test)]
mod tests {
    use std::collections::HashSet;

    use dam::{simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions}, utility_contexts::{CheckerContext, GeneratorContext, PrinterContext}};

    use crate::hwsim::{hwlib::{pcu::{new_pcu, PCUData}, stage::{ALUInput, ALUOp, StageHwConfig, StageHwOp, StageRtConfig, StageRtOp}}, scalar::Scalar};

    use super::{HwConfig, RtConfig};

    #[test]
    fn simple_pcu_test() {
        let mut parent = ProgramBuilder::default();
        const CHAN_SIZE: usize = 3;
        
        let hw_config = HwConfig {
            stage_configs: vec![StageHwConfig {
                supported_ops: HashSet::from([StageHwOp::REPEAT_N, StageHwOp::MAP(ALUOp::ADD_I32)])
            };1],
            num_simd_lanes: 1,
            num_vector_input_ports: 2,
            num_register_sets: 2,
            num_vector_outputs: 1,
        };

        let rt_config = RtConfig {
            stage_configs: vec![
                StageRtConfig{
                    op: StageRtOp::MAP(ALUOp::ADD_I32, vec![ALUInput::PREV(0), ALUInput::PREV(1)], 0)
                };1],
            dequeue_from_inputs: vec![0, 1].into_iter().collect(),
            enqueue_to_outputs: vec![0].into_iter().collect()
        };

        let (snd0, i0) = parent.bounded(CHAN_SIZE);
        let (snd1, i1) = parent.bounded(CHAN_SIZE);
        let (o0, rcv) = parent.bounded(CHAN_SIZE);

        new_pcu(&mut parent, vec![i0, i1], vec![o0], hw_config, rt_config, 0);

        let snd0_gen = (0..10).map(|x| {
            PCUData{data: vec![Scalar::I32(x)]}
        }).chain(std::iter::once(PCUData{data: vec![Scalar::StopToken(0)]}));

        let snd1_gen = (0..10).map(|x| {
            PCUData{data: vec![Scalar::I32(2*x)]}
        }).chain(std::iter::once(PCUData{data: vec![Scalar::StopToken(0)]}));

        let rcv_gen = (0..10).map(|x| {
            PCUData{data: vec![
                Scalar::I32(3*x)
            ]}
        }).chain(std::iter::once(PCUData{data: vec![Scalar::StopToken(0)]}));

        let gen0 = GeneratorContext::new(|| {snd0_gen}, snd0);
        let gen1 = GeneratorContext::new(|| {snd1_gen}, snd1);
        let rcv = CheckerContext::new(|| {rcv_gen}, rcv);

        parent.add_child(gen0);
        parent.add_child(gen1);
        parent.add_child(rcv);
        let executed = parent
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap()
            .run(RunOptions::default());

        const NUM_ELEMENTS: u64 = 10;
        
        assert_eq!(executed.elapsed_cycles().unwrap(), NUM_ELEMENTS + 1 /* Stop token */ + ALUOp::ADD_I32.delay() as u64);
    }

    #[test]
    fn pcu_acc_test() {
        let mut parent = ProgramBuilder::default();
        const CHAN_SIZE: usize = 3;
        
        let hw_config = HwConfig {
            stage_configs: vec![StageHwConfig {
                supported_ops: HashSet::from([StageHwOp::ACCUMULATE(ALUOp::ADD_I32)])
            };1],
            num_simd_lanes: 1,
            num_vector_input_ports: 1,
            num_register_sets: 1,
            num_vector_outputs: 1,
        };

        let rt_config = RtConfig {
            stage_configs: vec![
                StageRtConfig{ op: StageRtOp::ACCUMULATE(ALUOp::ADD_I32, vec![ALUInput::PREV(0)], 0, 1) }
                ;1],
            dequeue_from_inputs: vec![0].into_iter().collect(),
            enqueue_to_outputs: vec![0].into_iter().collect()
        };

        let (snd0, i0) = parent.bounded(CHAN_SIZE);
        let (o0, rcv) = parent.bounded(CHAN_SIZE);

        new_pcu(&mut parent, vec![i0], vec![o0], hw_config, rt_config, 0);

        let snd0_gen = (0..10).map(|x| {
            PCUData{data: vec![Scalar::I32(x)]}
        })
        .chain(std::iter::once(PCUData{data: vec![Scalar::StopToken(1)]})
        .chain(std::iter::once(PCUData{data: vec![Scalar::StopToken(2)]})));

        let rcv_gen = (45..46).map(|x| {
            PCUData{data: vec![
                Scalar::I32(x)
            ]}
        }).chain(std::iter::once(PCUData{data: vec![Scalar::StopToken(1)]}));

        let gen0 = GeneratorContext::new(|| {snd0_gen}, snd0);
        let rcv = CheckerContext::new(|| {rcv_gen}, rcv);

        parent.add_child(gen0);
        parent.add_child(rcv);
        let executed = parent
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap()
            .run(RunOptions::default());

        const NUM_ELEMENTS: u64 = 10;
        assert_eq!(executed.elapsed_cycles().unwrap(), NUM_ELEMENTS + 2 /* Delay from Stop Tokens */+ ALUOp::ADD_I32.delay() as u64);
    }

    #[test]
    fn pcu_dot_product_test() {
        let mut parent = ProgramBuilder::default();
        const CHAN_SIZE: usize = 3;

        let hw_config = HwConfig {
            stage_configs: vec![
                StageHwConfig {supported_ops: HashSet::from([StageHwOp::MAP(ALUOp::MUL_I32)])}, 
                StageHwConfig {supported_ops: HashSet::from([StageHwOp::ACCUMULATE(ALUOp::ADD_I32)])}],
            num_simd_lanes: 1,
            num_vector_input_ports: 2,
            num_register_sets: 4,
            num_vector_outputs: 1,
        };

        let rt_config = RtConfig {
            stage_configs: vec![
                StageRtConfig {
                    op: StageRtOp::MAP(ALUOp::MUL_I32, vec![ALUInput::PREV(0), ALUInput::PREV(1)], 0)
                },
                StageRtConfig {
                    op: StageRtOp::ACCUMULATE(ALUOp::ADD_I32, vec![ALUInput::PREV(0)], 0, 1)
                }
            ],
            dequeue_from_inputs: vec![0, 1].into_iter().collect(),
            enqueue_to_outputs: vec![0].into_iter().collect()
        };

        let (snd0, i0) = parent.bounded(CHAN_SIZE);
        let (snd1, i1) = parent.bounded(CHAN_SIZE);
        let (o0, rcv) = parent.bounded(CHAN_SIZE);

        new_pcu(&mut parent, vec![i0, i1], vec![o0], hw_config, rt_config, 0);

        let snd0_gen = (1..4).map(|x| {
            PCUData { data: vec![Scalar::I32(x)] }
        }).chain(std::iter::once(PCUData { data: vec![Scalar::StopToken(1)] }))
        .chain((1..4).map(|x| {
            PCUData { data: vec![Scalar::I32(x)] }
        })).chain(std::iter::once(PCUData { data: vec![Scalar::StopToken(1)] }));

        let snd1_gen = (4..7).into_iter().map(|x| {
            PCUData { data: vec![Scalar::I32(x)] }
        }).chain(std::iter::once(PCUData { data: vec![Scalar::StopToken(1)] }))
        .chain((4..7).into_iter().map(|x| {
            PCUData { data: vec![Scalar::I32(x)] }
        })).chain(std::iter::once(PCUData { data: vec![Scalar::StopToken(1)] }));


        let _rcv_gen = (32..33).into_iter().map(|x| {
            PCUData { data: vec![Scalar::I32(x)] }
        })
        .chain((32..33).into_iter().map(|x| {
            PCUData { data: vec![Scalar::I32(x)] }
        }));

        let gen0 = GeneratorContext::new(|| {snd0_gen}, snd0);
        let gen1 = GeneratorContext::new(|| {snd1_gen}, snd1);

        parent.add_child(gen0);
        parent.add_child(gen1);
        parent.add_child(PrinterContext::new(rcv));
        // let rcv_gen = (32..33).into_iter().map(|x| {
        //     PCUData { data: vec![Scalar::I32(x)] }
        // }).chain(std::iter::once(PCUData { data: vec![Scalar::StopToken(1)] }))
        // .chain((32..33).into_iter().map(|x| {
        //     PCUData { data: vec![Scalar::I32(x)] }
        // })).chain(std::iter::once(PCUData { data: vec![Scalar::StopToken(1)] }));
        // let rcv = CheckerContext::new(|| {rcv_gen}, rcv);
        // parent.add_child(rcv);

        let executed = parent
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap()
            .run(RunOptions::default());

        const NUM_ELEMENTS: u64 = 6;
        assert_eq!(executed.elapsed_cycles().unwrap(), NUM_ELEMENTS + 3 /* Delay from Stop Tokens */+ ALUOp::ADD_I32.delay() as u64 + ALUOp::MUL_I32.delay() as u64);
    }
}