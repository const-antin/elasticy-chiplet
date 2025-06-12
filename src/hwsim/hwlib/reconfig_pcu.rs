use std::{collections::HashMap, sync::{atomic::{AtomicUsize, Ordering}, OnceLock}};

use dam::{channel::{ChannelElement, Receiver, Sender}, context::Context, dam_macros::context_macro, simulation::ProgramBuilder, structures::ContextInfo, types::DAMType, utility_contexts::{ConsumerContext, GeneratorContext}};
use itertools::Itertools;

use crate::hwsim::{scalar::Scalar, types::{self, ChannelMessage, Data, Tile}};

use super::{instruction_table::{InstructionIdx, PCUAndTargetConfig, PortIdx}, pcu::{HwConfig, RtConfig}, stage::{ALUInput, ALUOp, StageRtOp}};

pub type ConfigStageInputType = bool; // 1: Enqueue to compute unit, 0: just pass it through
pub type ConfigComputeType = StageRtOp;
pub type ConfigStageOutputType = bool; // 1: Dequeue from compute unit, 0: dequeue from passthrough
pub type ConfigPCUOutputType = PCUAndTargetConfig;
pub type DoneType = ();


static REPEAT_REF_ID: OnceLock<AtomicUsize> = OnceLock::new();

fn get_repeat_ref_id() -> usize {
    let counter = REPEAT_REF_ID.get_or_init(|| AtomicUsize::new(0));
    counter.fetch_add(1, Ordering::Relaxed)
}

#[context_macro]
struct HeadConfigUnit {
    data_in: Receiver<ChannelMessage>,
    data_out: Sender<ChannelMessage>,
    config_request: Sender<u16>,
    config_response: Receiver<PCUAndTargetConfig>,
    config_to_stage_inputs: Vec<Vec<Sender<ConfigStageInputType>>>,
    config_to_compute: Vec<Sender<ConfigComputeType>>,
    config_to_stage_outputs: Vec<Vec<Sender<ConfigStageOutputType>>>,
    config_to_pcu_outputs: Vec<Sender<(InstructionIdx, PortIdx)>>,
    config_done_snd: Sender<DoneConfig>,
    num_register_sets: usize
}

impl HeadConfigUnit {
    pub fn new(
        data_in: Receiver<ChannelMessage>,
        data_out: Sender<ChannelMessage>,
        config_request: Sender<u16>,
        config_response: Receiver<PCUAndTargetConfig>,
        config_to_stage_inputs: Vec<Vec<Sender<ConfigStageInputType>>>,
        config_to_compute: Vec<Sender<ConfigComputeType>>,
        config_to_stage_outputs: Vec<Vec<Sender<ConfigStageOutputType>>>,
        config_to_pcu_outputs: Vec<Sender<(InstructionIdx, PortIdx)>>,
        config_done_snd: Sender<DoneConfig>,
        num_register_sets: usize
    ) -> Self {
        let unit = Self {
            data_in,
            data_out,
            config_request,
            config_response,
            config_to_stage_inputs,
            config_to_compute,
            config_to_stage_outputs,
            config_to_pcu_outputs,
            config_done_snd,
            num_register_sets,
            context_info: ContextInfo::default(),
        };
        unit.data_in.attach_receiver(&unit);
        unit.data_out.attach_sender(&unit);
        unit.config_request.attach_sender(&unit);
        unit.config_response.attach_receiver(&unit);
        unit.config_done_snd.attach_sender(&unit);
        unit.config_to_stage_inputs.iter().flatten().for_each(|c| {
            c.attach_sender(&unit);
        });
        unit.config_to_compute.iter().for_each(|c| {
            c.attach_sender(&unit);
        });
        unit.config_to_stage_outputs.iter().flatten().for_each(|c| {
            c.attach_sender(&unit);
        });
        unit.config_to_pcu_outputs.iter().for_each(|c| {
            c.attach_sender(&unit);
        });
        unit
    }

    pub fn get_multiplexer_configurations(&self, config: &RtConfig) -> (Vec<Vec<Option<bool>>>, Vec<Vec<Option<bool>>>) {
        /* Each PCU has a multiplexer before and a multiplexer after the compute unit.
         * They either direct the data into the compute unit or pass it by. */

        let mut passthrough_grid = vec![vec![false; self.num_register_sets]; self.config_to_compute.len()];
        let mut read_grid = vec![vec![false; self.num_register_sets]; self.config_to_compute.len()];
        let mut write_grid = vec![vec![false; self.num_register_sets]; self.config_to_compute.len()];

        let mut runner;
        for i in 0..self.num_register_sets {
            runner = config.enqueue_to_outputs.contains(&i);

            for j in (0..self.config_to_compute.len()).rev() {
                if runner {
                    passthrough_grid[j][i] = true;
                }

                if config.stage_configs[j].0.get_writes().contains(&i) {
                    passthrough_grid[j][i] = false;
                    write_grid[j][i] = true;
                    runner = false;
                }

                if config.stage_configs[j].0.get_reads().contains(&i) {
                    if runner {
                        panic!("Invalid configuration! Double-read from a channel with backpressure!");
                    }
                    passthrough_grid[j][i] = false;
                    read_grid[j][i] = true;
                    runner = true;
                }
            }
        }

        let mut input_multiplexer: Vec<Vec<Option<bool>>> = (0..self.config_to_compute.len()).map(|_| vec![None; self.num_register_sets]).collect();
        let mut output_multiplexer: Vec<Vec<Option<bool>>> = (0..self.config_to_compute.len()).map(|_| vec![None; self.num_register_sets]).collect();

        for i in 0..self.config_to_compute.len() {
            for j in 0..self.num_register_sets {
                if passthrough_grid[i][j] {
                    input_multiplexer[i][j] = Some(false);
                    output_multiplexer[i][j] = Some(false);
                }
                if read_grid[i][j] {
                    input_multiplexer[i][j] = Some(true);
                }
                if write_grid[i][j] {
                    output_multiplexer[i][j] = Some(true);
                }
            }
        }
        return (input_multiplexer, output_multiplexer);
    }
}

impl Context for HeadConfigUnit {
    fn run(&mut self) {
        loop {
            match self.data_in.dequeue(&self.time) {
                Ok(data) => {
                    match data.data {
                        ChannelMessage::Instruction(i) => {
                            /* OBTAIN CONFIGURATION FROM INSTRUCTION */
                            println!("PCU HeadConfigUnit: Getting instruction for instruction_id {:?}", i.0);
                            self.config_request.enqueue(&self.time, ChannelElement::new(self.time.tick(), i.0)).unwrap();
                            let response = self.config_response.dequeue(&self.time).unwrap();
                            let config = response.data;
                            let rt_config = config.0.clone();

                            /* PCU INPUT AND OUTPUT CONFIGURATION */
                            let output_map = config.1.0;
                            output_map.iter().for_each(|(o, d)| {
                                self.config_to_pcu_outputs[*o as usize].enqueue(&self.time, ChannelElement::new(self.time.tick(), *d)).unwrap();
                            });
                            
                            /* PCU CONFIGURATION FOR EACH STAGE */
                            rt_config.stage_configs.iter().enumerate().for_each(|(i, stage_config)| {
                                self.config_to_compute[i].enqueue(&self.time, ChannelElement::new(self.time.tick(), stage_config.0.clone())).unwrap();
                            });
                            let (input_multiplexer_config, output_multiplexer_config) = self.get_multiplexer_configurations(&rt_config);
                            input_multiplexer_config.iter().enumerate().for_each(|(i, stage_config)| {
                                stage_config.iter().enumerate().for_each(|(j, config)| {
                                    if let Some(config) = config {
                                        self.config_to_stage_inputs[i][j].enqueue(&self.time, ChannelElement::new(self.time.tick(), *config)).unwrap();
                                    }
                                });
                            });
                            output_multiplexer_config.iter().enumerate().for_each(|(i, stage_config)| {
                                stage_config.iter().enumerate().for_each(|(j, config)| {
                                    if let Some(config) = config {
                                        self.config_to_stage_outputs[i][j].enqueue(&self.time, ChannelElement::new(self.time.tick(), *config)).unwrap();
                                    }
                                });
                            });

                            /* CONFIGURATION OF DONE SIGNAL COLLECTOR */
                            let done_config = DoneConfig { 
                                config: (0..self.config_to_stage_outputs.len()).map(|i| rt_config.enqueue_to_outputs.contains(&i)).collect()
                            };
                            self.config_done_snd.enqueue(&self.time, ChannelElement::new(self.time.tick(), done_config)).unwrap();
                        },
                        _ => {
                            self.data_out.enqueue(&self.time, ChannelElement::new(self.time.tick(), data.data.clone())).unwrap();
                        }
                    }
                },
                Err(_) => {
                    return;
                },
            }
            self.time.incr_cycles(1);
        }
    }
}

#[context_macro]
struct ConfigUnit {
    data_in: Receiver<ChannelMessage>,
    data_out: Sender<ChannelMessage>
}

impl Context for ConfigUnit {
    fn run(&mut self) {
        loop {
            match self.data_in.dequeue(&self.time) {
                Ok(data) => {
                    match data.data {
                        ChannelMessage::Instruction(_) => {
                            // just swallow this token
                        },
                        _ => {
                            self.data_out.enqueue(&self.time, ChannelElement::new(self.time.tick(), data.data.clone())).unwrap();
                        }
                    }
                },
                Err(_) => {
                    return;
                },
            }
            self.time.incr_cycles(1);
        }
    }
}

impl ConfigUnit {
    pub fn new(data_in: Receiver<ChannelMessage>, data_out: Sender<ChannelMessage>) -> Self {
        let unit = Self { data_in, data_out, context_info: ContextInfo::default() };
        unit.data_in.attach_receiver(&unit);
        unit.data_out.attach_sender(&unit);
        unit
    }
}

#[context_macro]
struct StageInput {
    data_in: Receiver<ChannelMessage>,
    compute_out: Sender<ChannelMessage>,
    passthrough_out: Sender<ChannelMessage>,
    config_in: Receiver<ConfigStageInputType>,
}

impl Context for StageInput {
    fn run(&mut self) {
        loop {
            match self.config_in.dequeue(&self.time) {
                Ok(config) => {
                    match config.data {
                        true => {
                            loop {
                                match self.data_in.dequeue(&self.time) {
                                    Ok(data) => {
                                        match data.data {
                                            ChannelMessage::End => {
                                                self.compute_out.enqueue(&self.time, ChannelElement::new(self.time.tick(), data.data.clone())).unwrap();
                                                break;
                                            },
                                            _ => {
                                                self.compute_out.enqueue(&self.time, ChannelElement::new(self.time.tick(), data.data.clone())).unwrap();
                                            }
                                        }
                                    },
                                    Err(_) => {
                                        return;
                                    },
                                }
                                self.time.incr_cycles(1);
                            }
                        },
                        false => {
                            loop {
                                match self.data_in.dequeue(&self.time) {
                                    Ok(data) => {
                                        match data.data {
                                            ChannelMessage::End => {
                                                self.passthrough_out.enqueue(&self.time, ChannelElement::new(self.time.tick(), data.data.clone())).unwrap();
                                                break;
                                            },
                                            _ => {
                                                self.passthrough_out.enqueue(&self.time, ChannelElement::new(self.time.tick(), data.data.clone())).unwrap();
                                            }
                                        }
                                    },
                                    Err(_) => {
                                        return;
                                    },
                                }
                                self.time.incr_cycles(1);
                            }
                        }
                    }
                },
                Err(_) => {
                    return;
                },
            }
            self.time.incr_cycles(1);
        }
    }
}

impl StageInput {
    pub fn new(
        data_in: Receiver<ChannelMessage>,
        compute_out: Sender<ChannelMessage>,
        passthrough_out: Sender<ChannelMessage>,
        config_in: Receiver<ConfigStageInputType>,
    ) -> Self {
        let unit = Self { data_in, compute_out, passthrough_out, config_in, context_info: ContextInfo::default() };
        unit.data_in.attach_receiver(&unit);
        unit.compute_out.attach_sender(&unit);
        unit.passthrough_out.attach_sender(&unit);
        unit.config_in.attach_receiver(&unit);
        unit
    }
}

#[context_macro]
struct StageCompute {
    data_in: Vec<Receiver<ChannelMessage>>,
    data_out: Vec<Sender<ChannelMessage>>,
    config_in: Receiver<ConfigComputeType>,
}

impl StageCompute {
    pub fn new(
        data_in: Vec<Receiver<ChannelMessage>>,
        data_out: Vec<Sender<ChannelMessage>>,
        config_in: Receiver<ConfigComputeType>,
    ) -> Self {
        let unit = Self { data_in, data_out, config_in, context_info: ContextInfo::default() };
        unit.data_in.iter().for_each(|c| c.attach_receiver(&unit));
        unit.data_out.iter().for_each(|c| c.attach_sender(&unit));
        unit.config_in.attach_receiver(&unit);
        unit
    }

    fn accumulate(&mut self, op: ALUOp, alu_input: Vec<ALUInput>, output: usize, rank: usize) {
        let inputs = alu_input.iter().map(|i| {
            match i {
                ALUInput::PREV(idx) => &self.data_in[*idx],
                ALUInput::CONSTANT(_) => panic!("Constant inputs not supported in accumulate."),
                _ => panic!("Unexpected input type in accumulate.")
            }
        }).collect::<Vec<_>>();
        
        let mut acc = None;

        loop {
            let cur_in = inputs.iter().map(|i| i.dequeue(&self.time)).collect::<Vec<_>>();
            if cur_in.iter().any(|x| x.is_err()) {
                println!("Accumulate: No input.");
                return;
            }

            let cur_in = cur_in.into_iter().map(|i| i.unwrap().data).collect::<Vec<_>>();

            match &cur_in[0] {
                ChannelMessage::Data(increment, st_rank) => {
                    if let Some(aggregate) = acc {
                        let increments = cur_in.iter().filter_map(|x| match x {
                            ChannelMessage::Data(data, _) => Some(data),
                            _ => None
                        }).collect::<Vec<_>>();
                        let mut increments = increments.iter().map(|x| match x {
                            Data::Tile(tile) => tile.data.clone(),
                            _ => panic!("Accumulate: Expected Tile data type, found {:?}", x)
                        }).collect::<Vec<_>>();

                        match aggregate {
                            Data::Tile(tile) => {
                                increments.push(tile.data);
                                let new_tile = op.apply_tiled(increments).unwrap_or_else(|()| panic!("Accumulate: Failed to apply {op:?} on Tile data."));
                                acc = Some(Data::Tile(Tile::new(new_tile)));
                            },
                            _ => {panic!("Accumulate: Expected Tile data type, found {:?}", aggregate);}
                        }
                    } else {
                        assert!(cur_in.len() == 1, "Accumulate: Expected exactly one increment, found {:?}. You should provide a default value.", cur_in.len());
                        acc = Some(increment.clone());
                    }

                    if *st_rank >= rank {
                        if let Some(acc_val) = &acc {
                            self.data_out[output].enqueue(&self.time, ChannelElement::new(self.time.tick(), ChannelMessage::Data(acc_val.clone(), st_rank - rank))).unwrap();
                            acc = None;
                        }
                    }
                }
                ChannelMessage::End => {
                    self.data_out[output].enqueue(&self.time, ChannelElement::new(self.time.tick(), cur_in[0].clone())).unwrap();
                    return;
                },
                ChannelMessage::Instruction(_) => {
                    panic!("Accumulate: Unexpected instruction in input channel.");
                },
                ChannelMessage::StopSim => {
                    return
                }
            }
            self.time.incr_cycles(1);
        }
    }


    fn broadcast(&mut self, input: usize, outputs: Vec<usize>) {
        let input = &self.data_in[input];
        let outputs = outputs.iter().map(|i| &self.data_out[*i]).collect::<Vec<_>>();

        loop {
            let cur_in = input.dequeue(&self.time);
            if cur_in.is_err() {
                println!("Broadcast: No input.");
                return;
            }

            println!("Broadcast: cur_in: {:?}", cur_in);

            let cur_in = cur_in.unwrap().data;

            outputs.iter().for_each(|i| {
                i.enqueue(&self.time, ChannelElement::new(self.time.tick(), cur_in.clone())).unwrap_or_else(|e| panic!("Broadcast: Failed to enqueue on output {:?} because {e}.", i.id()));
            });

            if cur_in == ChannelMessage::End { return }
            self.time.incr_cycles(1);
        }
    }

    fn concat(&mut self, input_a: usize, input_b: usize, output: usize, rank: usize) {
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
                self.data_in.get(input_a).unwrap()
            } else {
                self.data_in.get(input_b).unwrap()
            };
            let cur = cur_input.dequeue(&self.time);
            if cur.is_err() {
                println!("Concat: No input.");
                return;
            }
            let cur = cur.unwrap().data;

            match &cur {
                ChannelMessage::Data(_, st_rank) => {
                    if *st_rank == rank {
                        if let State::Right = state {
                        }
                        state = state.next();
                    } else {
                    }
                    self.data_out.get(output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), cur)).unwrap();
                }
                ChannelMessage::End => {
                    self.data_out.get(output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ChannelMessage::End)).unwrap();
        
                    let other = if let State::Left = state {
                        self.data_in.get(input_b).unwrap().dequeue(&self.time).unwrap().data
                    } else {
                        self.data_in.get(input_a).unwrap().dequeue(&self.time).unwrap().data
                    };

                    assert!(other == ChannelMessage::End, "Concat: End token not found in other input.");
                    return;
                }
                _ => {
                    panic!("Concat: Unexpected data type in input. Expected Data or End, found {:?}", cur);
                }
            }
            self.time.incr_cycles(1);
        }
    }

    fn enumerate(&mut self, _input: usize, _outputs: Vec<usize>, _rank: usize) {
        todo!("Enumerate does not work in purely tiled architecture. We'd need a scalar output");
    }

    fn flatten(&mut self, input: usize, output: usize, ranks: Vec<usize>) {
        assert!(ranks.len() == 1, "Flatten currently only supports one dimension.");
        let flatten_rank = ranks[0];
        loop {
            let cur = self.data_in.get(input).unwrap().dequeue(&self.time);
            if cur.is_err() {
                println!("Flatten: No input.");
                return;
            }

            let cur = &cur.as_ref().unwrap().data;

            match *cur {
                ChannelMessage::Data(_, st_rank) => {
                    let st_rank = if st_rank == flatten_rank {
                        0
                    } else if st_rank > flatten_rank {
                        st_rank - 1
                    } else /* st_rank < flatten_rank */ {
                        st_rank
                    };
                    
                    self.data_out
                        .get(output).unwrap()
                        .enqueue(&self.time, ChannelElement::new(self.time.tick(), 
                        cur.with_updated_rank(st_rank)
                    )).unwrap();
                },
                ChannelMessage::End => {
                    self.data_out
                        .get(output).unwrap()
                        .enqueue(&self.time, ChannelElement::new(self.time.tick(), ChannelMessage::End))
                        .unwrap();
                    return;
                },
                ChannelMessage::Instruction(_) => {
                    panic!("Flatten: Unexpected instruction in input channel.");
                }, 
                ChannelMessage::StopSim => {
                    return;
                }
            }
            self.time.incr_cycles(1);
        }
    }

    fn flatmap(&mut self, input: usize, output: usize, rank: usize) {
        loop {
            let cur_fn = self.data_in.get(input).unwrap().dequeue(&self.time);
            if cur_fn.is_err() {
                println!("Flatmap: No input.");
                return;
            }

            let cur_fn = cur_fn.unwrap().data;
            match cur_fn {
                ChannelMessage::Data(_, r) => {
                    let data = if r > rank {
                        cur_fn.with_updated_rank(r-1)
                    } else if r == rank {
                        // drop the stop token
                        cur_fn.with_updated_rank(0)
                    } else /* r < rank */{
                        // we just pass through the data
                        cur_fn
                    };
                    self.data_out.get(output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap_or_else(|e| panic!("Flatmap: Failed to enqueue on output {output} because {e}."));
                },
                ChannelMessage::End => {
                    self.data_out.get(output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ChannelMessage::End)).unwrap_or_else(|e| panic!("Flatmap: Failed to enqueue on output {output} because {e}."));
                    return;
                }
                ChannelMessage::Instruction(_) => {
                    panic!("Flatmap: Unexpected instruction in input channel.");
                }
                ChannelMessage::StopSim => {
                    return;
                }
            }
            self.time.incr_cycles(1);
        }
    }

    fn map(&mut self,  op: ALUOp, input_select: Vec<ALUInput>, output: usize) {

        println!("Map with op: {:?}, input_select: {:?}, output: {}", op, input_select, output);

        // PREV(3), PREV(4) would translate to cur_in[0], cur_in[1]
        let prev_to_signal_input = input_select.iter().filter_map(|x| match x {
            ALUInput::PREV(idx) => Some(*idx),
            _ => None
        }).sorted().enumerate().collect::<HashMap<_, _>>();

        let input = input_select.iter().flat_map(|x| match x {
            ALUInput::PREV(idx) => Some(&self.data_in[*idx]),
            ALUInput::CONSTANT(_) => None,
            _ => panic!("Unexpected map config, op: {:?}, input_select: {:?}.", op, input_select)
        }).collect::<Vec<_>>();

        loop {
            let mut cur_in = Vec::new();

            for i in input.iter() {
                let el_in = i.dequeue(&self.time);
                if el_in.is_err() {
                    println!("Map: No input.");
                    return;
                }
                cur_in.push(el_in.unwrap().data);
            }

            //println!("Map: cur_in: {:?}", cur_in);

            // Assert that all elements in cur_in have the same enum variant
            let first_variant = std::mem::discriminant(&cur_in[0]);
            cur_in.iter().for_each(|x| {
                assert_eq!(std::mem::discriminant(x), first_variant, "Map: ChannelMessage types in Map are not the same {cur_in:?}");
            });

            println!("Map {op:?}: cur_in: {cur_in:?}");

            match &cur_in[0] {
                ChannelMessage::Data(data_0, st) => {
                    // Assert all stop tokens are the same
                    cur_in.iter().for_each(|x| {
                        if let ChannelMessage::Data(_, stop_token) = x {
                            assert_eq!(stop_token, st, "Map with op {op:?}: Stop tokens in Map are not the same: {:?} != {:?}", st, stop_token);
                        }
                    });

                    let tile_size = match data_0 {
                        Data::Tile(tile) => tile.data.len(),
                        _ => panic!("Map: Expected Tile data type, found {:?}", data_0)
                    };

                    let alu_input = input_select.iter().map(|x| match x {
                        ALUInput::PREV(x) => {
                            let t = cur_in[prev_to_signal_input[x]].to_tile().unwrap_or_else(|_| panic!("Map: Expected tile: {cur_in:?}")).data;
                            t
                        },
                        ALUInput::CONSTANT(scalar) => vec![vec![scalar.clone(); tile_size]; tile_size],
                        _ => panic!("Unexpected map config.")
                    }).collect::<Vec<_>>();
    
                    let debug_info = format!("{:#?}", cur_in);
                    let return_val = op.apply_tiled(alu_input).unwrap_or_else(|()| panic!("Map: Failed to apply {:#?} on {}, config is {input_select:?}", op, debug_info));
                    let data = ChannelMessage::new_tile(return_val, *st);
                    self.data_out.get(output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap_or_else(|e| panic!("Map: Failed to enqueue on output {output} because {e}."));
                },
                ChannelMessage::End => {
                    self.data_out.get(output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ChannelMessage::End)).unwrap();
                    return;
                },
                ChannelMessage::Instruction(_) => {
                    panic!("Map: Unexpected instruction in input channel.");
                }, 
                ChannelMessage::StopSim => {
                    return;
                }
            }
            self.time.incr_cycles(1);
        }
    }

    fn repeat_n(&mut self,  _input: usize, _count: usize, _output: usize) {
        panic!("This is a little harder since count is a scalar. How do we encode it?");
    }
    
    fn repeat_ref(&mut self, input: usize, ref_input: usize, output: usize, rank: usize) {
        let id = get_repeat_ref_id();

        loop {
            // 1) Dequeue one element from the data stream
            let cur_in = self.data_in.get(input).unwrap().dequeue(&self.time);
            if cur_in.is_err() {
                println!("Repeat_ref {id}: No input. In: {:?}", cur_in);
                return;
            }
            let in_elem = &cur_in.as_ref().unwrap().data;
            println!("Repeat_ref {id}: In data: {:?}", in_elem);

            loop {
                let ref_deq = self.data_in.get(ref_input).unwrap().dequeue(&self.time);
                let ref_elem = if ref_deq.is_err() {
                    println!("Repeat_ref {id}: Ref Input drained for PCU.");
                    return;
                } else {
                    ref_deq.unwrap().data
                };
                println!("Repeat_Ref {id}: Ref data: {:?}", ref_elem);

                match ref_elem {
                    ChannelMessage::Data(_ref_data, ref_rank) => {
                        // If the ref stream has data, we need to repeat the input
                        let in_rank = match in_elem {
                            ChannelMessage::Data(_, in_rank) => in_rank,
                            _ => panic!("RepeatRef {id}: Expected StopToken on input stream but got {:?}", in_elem),
                        };

                        if *in_rank > 0 {
                            assert!(in_rank + rank == ref_rank, "RepeatRef {id}: Expected in_rank + rank == ref_rank but got in_rank: {in_rank}, rank: {rank}, ref_rank: {ref_rank}");
                            println!("RepeatRef {id}: Enqueuing {in_elem:?}");
                            
                            self.data_out.get(output).unwrap()
                                .enqueue(&self.time, ChannelElement::new(self.time.tick(), in_elem.clone()))
                                .unwrap();
                            break;
                        }

                        println!("RepeatRef {id}: Enqueuing {:?}", in_elem.with_updated_rank(ref_rank));
                        self.data_out.get(output).unwrap()
                            .enqueue(&self.time, ChannelElement::new(self.time.tick(), in_elem.with_updated_rank(ref_rank)))
                            .unwrap();

                        if ref_rank >= rank {
                            break;
                        }

                        self.time.incr_cycles(1);
                        break; // break out of the ref loop to continue with the next input element
                    },
                    ChannelMessage::End => {
                        assert!(
                            *in_elem == ChannelMessage::End,
                            "RepeatRef {id}: Expected End on input stream but got {:?}",
                            in_elem
                        );
                        self.data_out.get(output).unwrap()
                            .enqueue(&self.time, ChannelElement::new(self.time.tick(), ChannelMessage::End))
                            .unwrap();
                        println!("RepeatRef {id}: Enqueued End.");
                        self.time.incr_cycles(1);
                        return;
                    },
                    ChannelMessage::Instruction(_) => {
                        panic!("RepeatRef {id}: Unexpected instruction in ref stream.");
                    }, 
                    ChannelMessage::StopSim => {
                        return;
                    }
                }
            }
        }
    }

    fn repeat_static(&mut self, input: usize, output: usize, count: usize) {
        loop {
            let cur_in = self.data_in.get(input).unwrap().dequeue(&self.time);

            if cur_in.is_err() {
                println!("Repeat: No input.");
                return;
            }
            
            let in_data = cur_in.unwrap().data.clone();

            match in_data {
                ChannelMessage::End => {
                    self.data_out.get(output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ChannelMessage::End)).unwrap();
                    return;
                },
                ChannelMessage::Data(_, st) => {
                    for _ in 0..count-1 {
                        let out = in_data.with_updated_rank(0);
                        self.data_out.get(output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), out)).unwrap();
                        self.time.incr_cycles(1);
                    }
                    if count > 0 {
                        let out = in_data.with_updated_rank(st+1);
                        self.data_out.get(output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), out)).unwrap();
                        self.time.incr_cycles(1);
                    }
                }
                ChannelMessage::Instruction(_) => {
                    panic!("Repeat: Unexpected instruction in input channel.");
                }, 
                ChannelMessage::StopSim => {
                    return;
                }
            }
            self.time.incr_cycles(1);
        }
    }

    fn reshape(&mut self, input: usize, output: usize, _split_dims: Vec<usize>, _chunk_sizes: Vec<usize>, _pad_val: Option<Tile>) {
        loop {
            let cur_in = self.data_in.get(input).unwrap().dequeue(&self.time);
            if cur_in.is_err() {
                println!("Reshape: No input.");
                return;
            }

            let cur_in = cur_in.unwrap().data;

            match cur_in {
                ChannelMessage::Data(_, _) => {
                    todo!()
                },
                ChannelMessage::End => {
                    self.data_out.get(output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ChannelMessage::End)).unwrap();
                    return;
                },
                ChannelMessage::Instruction(_) => {
                    panic!("Reshape: Unexpected instruction in input channel.");
                }, 
                ChannelMessage::StopSim => {
                    return;
                }
            }
            self.time.incr_cycles(1);
        }
    }

    fn reassemble(&mut self, _input: Vec<usize>, _output: usize, _rank: usize) {
        todo! ("How would be properly reassemble a vector? (Node )");

    }
    fn parallelize(&mut self, input: usize, outputs: Vec<usize>, rank: usize) {
        let mut idx = 0;
        loop {
            let cur_input = self.data_in.get(input).unwrap().dequeue(&self.time);
            
            if cur_input.is_err() {
                println!("Partition: No input.");
                return;
            }
            let cur_input = cur_input.unwrap().data;

            println!("Partition: cur_input: {:?}", cur_input);

            match &cur_input {
                ChannelMessage::Data(_, r) => {
                    self.data_out.get(idx).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), cur_input.clone())).unwrap();
                    if *r < rank {
                        // Nothing
                    } else if *r == rank {
                        idx = (idx + 1) % self.data_out.len();
                    } else /* r > rank */ {
                        idx = 0;
                    }
                },
                ChannelMessage::End => {
                    let data = ChannelMessage::End;
                    outputs.iter().for_each(|_| {
                        self.data_out.get(idx).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data.clone())).unwrap();
                    });
                    return;
                },
                ChannelMessage::Instruction(_) => {
                    panic!("Parallelize: Unexpected instruction in input channel.");
                }, 
                ChannelMessage::StopSim => {
                    return;
                }
            }
            self.time.incr_cycles(1);
        }
    }

    fn partition(&mut self, input: usize, sel: usize, outputs: Vec<usize>, _rank: usize) {
        loop {
            let cur_input = self.data_in.get(input).unwrap().dequeue(&self.time);
            let cur_select = self.data_in.get(sel).unwrap().dequeue(&self.time);

            if cur_input.is_err() || cur_select.is_err() {
                println!("Partition: No input.");
                return;
            }

            let cur_input = cur_input.unwrap().data.clone();
            let cur_select = cur_select.unwrap().data.clone();

            match cur_select {
                ChannelMessage::Data(_, _) => {
                    todo!()
                },
                ChannelMessage::End => {
                    assert!(cur_input == ChannelMessage::End, "Partition: End token not found in input.");
                    outputs.iter().for_each(|i| {
                        self.data_out.get(*i).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ChannelMessage::End)).unwrap();
                    });
                },
                ChannelMessage::Instruction(_) => {
                    panic!("Partition: Unexpected instruction in select channel.");
                }, 
                ChannelMessage::StopSim => {
                    return;
                }
            }
            self.time.incr_cycles(1);
        }
    }

    fn promote(&mut self, input: usize, output: usize, _rank: usize) {
        loop {
            let cur_in = self.data_in.get(input).unwrap().dequeue(&self.time);
            
            if cur_in.is_err() {
                println!("Promote: End");
                return;
            }
            let cur_in = cur_in.unwrap().data;

            match &cur_in {
                ChannelMessage::Data(_, st_rank) => {
                    // TODO: This might actually be worth double-checking with GINAs implementation that has concatinated stop tokens.
                    let send = cur_in.with_updated_rank(st_rank + 1);
                    self.data_out.get(output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), send)).unwrap_or_else(|e| panic!("Promote: Failed to enqueue on output {output} because {e}."));    
                }
                ChannelMessage::End => {
                    let data = ChannelMessage::End;
                    self.data_out.get(output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                    return;
                },
                ChannelMessage::Instruction(_) => {
                    panic!("Promote: Unexpected instruction in input channel.");
                }, 
                ChannelMessage::StopSim => {
                    return;
                }
            }
            self.time.incr_cycles(1);
        }
    }

    fn scan(&mut self, op: ALUOp, input: Vec<ALUInput>, output: usize, init: Option<Tile>, rank: usize) {
        assert_eq!(input.len(), 1, "Scan currently only supports one input.");
        let input = match input[0] {
            ALUInput::PREV(idx) => idx,
            _ => panic!("Unexpected input type in scan.")
        };

        let input = &self.data_in[input];
        
        let mut acc: Option<Vec<Vec<Scalar>>> = None;

        loop {
            let cur_in = input.dequeue(&self.time);
            let cur_in = match cur_in {
                Ok(el) => el.data,
                Err(_e) => {
                    println!("Scan: No input.");
                    return;
                },
            };

            match cur_in {
                ChannelMessage::Data(data, st_rank) => {
                    let data = match data {
                        types::Data::Tile(tile) => tile,
                        types::Data::Ref(_) | types::Data::Scalar(_) => panic!("Scan: Ref data is not supported in scan."),
                    };

                    if init.is_some() { // scan_exclusive
                        if acc.is_none() {
                            acc = Some(init.as_ref().unwrap().data.clone());
                        }
                        self.data_out.get(output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ChannelMessage::Data(Data::Tile(Tile::new(acc.as_ref().unwrap().clone())), st_rank))).unwrap_or_else(|e| panic!("Scan: Failed to enqueue on output {output} because {e}."));
                        acc = Some(op.apply_tiled(
                            vec![data.data, acc.unwrap()]
                        ).unwrap());
                    } else { // scan_inclusive
                        if acc.is_none(){
                            acc = Some(data.data);
                        } else {
                            acc = Some(op.apply_tiled(
                            vec![data.data, acc.unwrap()]
                        ).unwrap());
                        }
                        self.data_out.get(output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ChannelMessage::Data(Data::Tile(Tile::new(acc.as_ref().unwrap().clone())), st_rank))).unwrap_or_else(|e| panic!("Scan: Failed to enqueue on output {output} because {e}."));
                    }

                    if st_rank > rank {
                        acc = None;
                    }
                },
                ChannelMessage::End => {
                    self.data_out.get(output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ChannelMessage::End)).unwrap();
                },
                ChannelMessage::Instruction(_) => {
                    panic!("Scan: Unexpected instruction in input channel.");
                }, 
                ChannelMessage::StopSim => {
                    return;
                }
            }
            self.time.incr_cycles(1);
        }
    }
}

impl Context for StageCompute {
    fn run(&mut self) {
        loop {
            match self.config_in.dequeue(&self.time) {
                Ok(ChannelElement { time: _, data }) => {
                    match data {
                        StageRtOp::ACCUMULATE { op, inputs: select, output, rank } => self.accumulate(op, select, output, rank),
                        StageRtOp::BROADCAST { input, outputs } => self.broadcast(input, outputs),
                        StageRtOp::CONCAT { input1, input2, output, rank } => self.concat(input1, input2, output, rank),
                        StageRtOp::ENUMERATE { input, outputs, rank } => self.enumerate(input, outputs, rank),
                        StageRtOp::FLATTEN { input, output, ranks} => self.flatten(input, output, ranks),
                        StageRtOp::FLATMAP { input, output, rank } => self.flatmap(input, output, rank),
                        StageRtOp::MAP { op, inputs, output } => self.map(op, inputs, output),
                        StageRtOp::REPEAT_N { input, count, output} => self.repeat_n(input, count, output),
                        StageRtOp::REPEAT_REF { input, reference, output, rank } => self.repeat_ref(input, reference, output, rank),
                        StageRtOp::REPEAT_STATIC { input, output, count } => self.repeat_static(input, output, count),
                        StageRtOp::RESHAPE { input, output, split_dims, chunk_sizes, elem } => self.reshape(input, output, split_dims, chunk_sizes, elem),
                        StageRtOp::REASSEMBLE { inputs, output, rank } => self.reassemble(inputs, output, rank),
                        StageRtOp::PARALLELIZE { input, outputs, rank } => self.parallelize(input, outputs, rank),
                        StageRtOp::PARTITION { input, sel, rank, outputs } => self.partition(input, sel, outputs, rank),
                        StageRtOp::PROMOTE { input, output, rank } => self.promote(input, output, rank),
                        StageRtOp::SCAN { op, inputs, output, init, rank } => self.scan(op, inputs, output, init, rank),
                    }
                },
                Err(_) => {
                    return;
                },
            }
        }    
    }
}

#[context_macro]
pub struct StageOutput {
    data_in: Receiver<ChannelMessage>,
    passthrough_in: Receiver<ChannelMessage>,
    data_out: Sender<ChannelMessage>,
    config_in: Receiver<ConfigStageOutputType>,
}

impl StageOutput {
    pub fn new(
        data_in: Receiver<ChannelMessage>,
        passthrough_in: Receiver<ChannelMessage>,
        data_out: Sender<ChannelMessage>,
        config_in: Receiver<ConfigStageOutputType>,
    ) -> Self {
        let unit = Self {
            data_in,
            passthrough_in,
            data_out,
            config_in,
            context_info: ContextInfo::default()
        };
        unit.data_in.attach_receiver(&unit);
        unit.passthrough_in.attach_receiver(&unit);
        unit.data_out.attach_sender(&unit);
        unit.config_in.attach_receiver(&unit);
        unit
    }
}

impl Context for StageOutput {
    fn run(&mut self) {
        loop {
            match self.config_in.dequeue(&self.time) {
                Ok(config) => {
                    match config.data {
                        true => {
                            loop {
                                match self.data_in.dequeue(&self.time) {
                                    Ok(data) => {
                                        match data.data {
                                            ChannelMessage::End => {
                                                self.data_out.enqueue(&self.time, ChannelElement::new(self.time.tick(), data.data.clone())).unwrap();
                                                break;
                                            },
                                            _ => {
                                                self.data_out.enqueue(&self.time, ChannelElement::new(self.time.tick(), data.data.clone())).unwrap();
                                            }
                                        }
                                    },
                                    Err(_) => {
                                        return;
                                    },
                                }
                                self.time.incr_cycles(1);
                            }
                        },
                        false => {
                            loop {
                                match self.passthrough_in.dequeue(&self.time) {
                                    Ok(data) => {
                                        match data.data {
                                            ChannelMessage::End => {
                                                self.data_out.enqueue(&self.time, ChannelElement::new(self.time.tick(), data.data.clone())).unwrap();
                                                break;
                                            },
                                            _ => {
                                                self.data_out.enqueue(&self.time, ChannelElement::new(self.time.tick(), data.data.clone())).unwrap();
                                            }
                                        }
                                    },
                                    Err(_) => {
                                        return;
                                    },
                                }
                                self.time.incr_cycles(1);
                            }
                        }
                    }
                },
                Err(_) => {
                    return;
                },
            }
            self.time.incr_cycles(1);
        }
    }
}

#[context_macro]
struct OutputUnit {
    data_in: Receiver<ChannelMessage>,
    data_out: Sender<ChannelMessage>,
    config_in: Receiver<(InstructionIdx, PortIdx)>,
    done_out: Sender<DoneType>,
}

impl OutputUnit {
    pub fn new(
        data_in: Receiver<ChannelMessage>,
        data_out: Sender<ChannelMessage>,
        config_in: Receiver<(InstructionIdx, PortIdx)>,
        done_out: Sender<DoneType>,
    ) -> Self {
        let unit = Self {
            data_in,
            data_out,
            config_in,
            done_out,
            context_info: ContextInfo::default()
        };
        unit.data_in.attach_receiver(&unit);
        unit.data_out.attach_sender(&unit);
        unit.config_in.attach_receiver(&unit);
        unit.done_out.attach_sender(&unit);
        unit
    }
}

// Idea: Enqueue something into config_in, if and only if this specific output unit is actually used.
impl Context for OutputUnit {
    fn run(&mut self) {
        loop {
            match self.config_in.dequeue(&self.time) {
                Ok(ChannelElement { time: _time, data }) => {
                    let prefix = ChannelMessage::Instruction(data);
                    self.data_out.enqueue(&self.time, ChannelElement::new(self.time.tick(), prefix)).unwrap();
                    self.time.incr_cycles(1);
                    loop {
                        let data =  self.data_in.dequeue(&self.time).unwrap().data;
                        match data {
                            ChannelMessage::End => {
                                self.done_out.enqueue(&self.time, ChannelElement::new(self.time.tick(), ())).unwrap();
                                self.data_out.enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                                break;
                            },
                            _ => {
                                self.data_out.enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                            }
                        }
                    }
                }
                Err(_) => {
                    break;
                }
            }
            self.time.incr_cycles(1);
        }       
    }
}

#[derive(Debug, Clone, Default)]
struct DoneConfig {
    config: Vec<bool>,
}

impl DAMType for DoneConfig {
    fn dam_size(&self) -> usize {
        self.config.len()
    }
}

#[context_macro]
struct DoneCollector {
    config_rcv: Receiver<DoneConfig>,
    done_snd: Sender<()>,
    done_rcv: Vec<Receiver<()>>,
}

impl DoneCollector {
    pub fn new(
        config_rcv: Receiver<DoneConfig>,
        done_snd: Sender<()>,
        done_rcv: Vec<Receiver<()>>,
    ) -> Self {
        let unit = Self {
            config_rcv,
            done_snd,
            done_rcv,
            context_info: ContextInfo::default()
        };
        unit.config_rcv.attach_receiver(&unit);
        unit.done_snd.attach_sender(&unit);
        unit.done_rcv.iter().for_each(|x| x.attach_receiver(&unit));
        unit
    }
}

impl Context for DoneCollector {
    fn run(&mut self) {
        loop {
            match self.config_rcv.dequeue(&self.time) {
                Ok(ChannelElement { time: _time, data }) => {
                    data.config.iter().enumerate().for_each(|(i, x)| {
                        if *x {
                            self.done_rcv[i].dequeue(&self.time).unwrap();
                        }
                    });
                    self.done_snd.enqueue(&self.time, ChannelElement::new(self.time.tick(), ())).unwrap();
                }
                Err(_) => {
                    break;
                }
            }
            self.time.incr_cycles(1);
        }       
    }
}

macro_rules! build_channel_1D {
    ($pgm:expr, $senders:expr, $receivers:expr, $dim:expr) => {
        for _ in 0..$dim {
            let (snd, rcv) = $pgm.unbounded();
            $senders.push(snd);
            $receivers.push(rcv);
        }
    }
}

macro_rules! build_channel_2D {
    ($pgm:expr, $senders:expr, $receivers:expr, $dim1:expr, $dim2:expr) => {
        for _ in 0..$dim1 {
            let mut senders = vec![];
            let mut receivers = vec![];
            for _ in 0..$dim2 {
                let (snd, rcv) = $pgm.unbounded();
                senders.push(snd);
                receivers.push(rcv);
            }
            $senders.push(senders);
            $receivers.push(receivers);
        }
    }
}

pub fn build_reconfig_pcu<'a>(
    pgm: &mut ProgramBuilder<'a>,
    hw_config: &HwConfig,
    mut data_inputs: Vec<Receiver<ChannelMessage>>,
    mut data_outputs: Vec<Sender<ChannelMessage>>,
    config_request_snd: Sender<u16>,
    config_response_rcv: Receiver<PCUAndTargetConfig>,
    done_snd: Sender<()>
    // address_request: Sender<InstructionIdx>,
    // address_response: Receiver<ComponentIdx>,
) -> () {
    println!(
        "hw_config: {:?}, data_inputs.len(): {}, data_outputs.len(): {}",
        hw_config,
        data_inputs.len(),
        data_outputs.len()
    );

    assert_eq!(data_inputs.len(), hw_config.num_vector_input_ports);
    assert_eq!(data_outputs.len(), hw_config.num_vector_outputs);
    
    // let mut config_dequeue_from_head_snd: Vec<Sender<ChannelMessage>> = vec![];
    // let mut config_dequeue_from_head_rcv: Vec<Receiver<ChannelMessage>> = vec![];
    // build_channel_1D!(pgm, config_dequeue_from_head_snd, config_dequeue_from_head_rcv, hw_config.stage_configs.len()-1);

    let mut config_to_stage_inputs_snd: Vec<Vec<Sender<ConfigStageInputType>>> = vec![];
    let mut config_to_stage_inputs_rcv: Vec<Vec<Receiver<ConfigStageInputType>>> = vec![];
    build_channel_2D!(pgm, config_to_stage_inputs_snd, config_to_stage_inputs_rcv, hw_config.stage_configs.len(), hw_config.num_register_sets);
    
    let mut config_to_compute_snd: Vec<Sender<ConfigComputeType>> = vec![];
    let mut config_to_compute_rcv: Vec<Receiver<ConfigComputeType>> = vec![];
    build_channel_1D!(pgm, config_to_compute_snd, config_to_compute_rcv, hw_config.stage_configs.len());

    let mut config_to_stage_outputs_snd: Vec<Vec<Sender<ConfigStageOutputType>>> = vec![];
    let mut config_to_stage_outputs_rcv: Vec<Vec<Receiver<ConfigStageOutputType>>> = vec![];
    build_channel_2D!(pgm, config_to_stage_outputs_snd, config_to_stage_outputs_rcv, hw_config.stage_configs.len(), hw_config.num_register_sets);

    let mut config_to_pcu_outputs_snd: Vec<Sender<(InstructionIdx, PortIdx)>> = vec![];
    let mut config_to_pcu_outputs_rcv: Vec<Receiver<(InstructionIdx, PortIdx)>> = vec![];
    build_channel_1D!(pgm, config_to_pcu_outputs_snd, config_to_pcu_outputs_rcv, hw_config.num_vector_outputs);

    let (config_done_snd, config_done_rcv) = pgm.unbounded();

    let mut stage_to_stage_snd: Vec<Vec<Sender<ChannelMessage>>> = vec![];
    let mut stage_to_stage_rcv: Vec<Vec<Receiver<ChannelMessage>>> = vec![];
    build_channel_2D!(pgm, stage_to_stage_snd, stage_to_stage_rcv, hw_config.stage_configs.len()+1, hw_config.num_register_sets);

    let mut stage_head_to_compute_snd: Vec<Vec<Sender<ChannelMessage>>> = vec![];
    let mut stage_head_to_compute_rcv: Vec<Vec<Receiver<ChannelMessage>>> = vec![];
    build_channel_2D!(pgm, stage_head_to_compute_snd, stage_head_to_compute_rcv, hw_config.stage_configs.len(), hw_config.num_register_sets);

    let mut stage_compute_to_tail_snd: Vec<Vec<Sender<ChannelMessage>>> = vec![];
    let mut stage_compute_to_tail_rcv: Vec<Vec<Receiver<ChannelMessage>>> = vec![];
    build_channel_2D!(pgm, stage_compute_to_tail_snd, stage_compute_to_tail_rcv, hw_config.stage_configs.len(), hw_config.num_register_sets);

    let mut stage_head_to_stage_tail_snd: Vec<Vec<Sender<ChannelMessage>>> = vec![];
    let mut stage_head_to_stage_tail_rcv: Vec<Vec<Receiver<ChannelMessage>>> = vec![];
    build_channel_2D!(pgm, stage_head_to_stage_tail_snd, stage_head_to_stage_tail_rcv, hw_config.stage_configs.len(), hw_config.num_register_sets);

    let mut individual_done_snd: Vec<Sender<()>> = vec![];
    let mut individual_done_rcv: Vec<Receiver<()>> = vec![];
    build_channel_1D!(pgm, individual_done_snd, individual_done_rcv, hw_config.num_vector_outputs);

    let head_unit = HeadConfigUnit::new(
        data_inputs.remove(0),
        stage_to_stage_snd[0].remove(0),
        config_request_snd,
        config_response_rcv,
        config_to_stage_inputs_snd,
        config_to_compute_snd,
        config_to_stage_outputs_snd,
        config_to_pcu_outputs_snd,
        config_done_snd,
        hw_config.num_register_sets
    );

    pgm.add_child(head_unit);

    while data_inputs.len() > 0 {
        let config_unit = ConfigUnit::new(
            data_inputs.remove(0),
            stage_to_stage_snd[0].remove(0),
        );
        pgm.add_child(config_unit);
    }
    while !stage_to_stage_snd[0].is_empty() {
        pgm.add_child(GeneratorContext::new(std::iter::empty, stage_to_stage_snd[0].remove(0)));
    }

    for i in 0..hw_config.stage_configs.len() {
        for _ in 0..hw_config.num_register_sets {
            let stage_input = StageInput::new(
                stage_to_stage_rcv[i].remove(0),
                stage_head_to_compute_snd[i].remove(0),
                stage_head_to_stage_tail_snd[i].remove(0),
                config_to_stage_inputs_rcv[i].remove(0),
            );
            pgm.add_child(stage_input);

            let stage_output = StageOutput::new(
                stage_compute_to_tail_rcv[i].remove(0),
                stage_head_to_stage_tail_rcv[i].remove(0),
                stage_to_stage_snd[i+1].remove(0),
                config_to_stage_outputs_rcv[i].remove(0),
            );
            pgm.add_child(stage_output);
        }
    
        let stage_compute = StageCompute::new(
            stage_head_to_compute_rcv.remove(0),
            stage_compute_to_tail_snd.remove(0),
            config_to_compute_rcv.remove(0),
        );
        pgm.add_child(stage_compute);
    }

    while data_outputs.len() > 0 {
        let last = stage_to_stage_snd.len()-1;

        let output_unit = OutputUnit::new(
            stage_to_stage_rcv[last].remove(0),
            data_outputs.remove(0),
            config_to_pcu_outputs_rcv.remove(0),
            individual_done_snd.remove(0),
        );
        pgm.add_child(output_unit);
    }

    let done_collector = DoneCollector::new(
        config_done_rcv,
        done_snd,
        individual_done_rcv,
    );
    pgm.add_child(done_collector);

    // Since we can have more registers than outputs: 
    stage_to_stage_rcv.into_iter().flatten().for_each(|rcv| {
        pgm.add_child(ConsumerContext::new(rcv));
    });
    
    assert!(config_to_compute_rcv.is_empty());
    assert!(config_to_stage_inputs_rcv.iter().all(|v| v.is_empty()));
    assert!(config_to_stage_outputs_rcv.iter().all(|v| v.is_empty()));
    assert!(config_to_pcu_outputs_rcv.is_empty());
    assert!(
        stage_to_stage_snd.iter().all(|v| v.is_empty()),
        "Stage to stage senders should be empty, but found shapes: {:?}",
        stage_to_stage_snd.iter().map(|v| v.len()).collect::<Vec<_>>()
    );
    assert!(stage_head_to_compute_snd.iter().all(|v| v.is_empty()));
    assert!(stage_head_to_compute_rcv.iter().all(|v| v.is_empty()));
    assert!(stage_compute_to_tail_snd.iter().all(|v| v.is_empty()));
    assert!(stage_compute_to_tail_rcv.iter().all(|v| v.is_empty()));
    assert!(stage_head_to_stage_tail_snd.iter().all(|v| v.is_empty()));
    assert!(stage_head_to_stage_tail_rcv.iter().all(|v| v.is_empty()));
    assert!(individual_done_snd.is_empty());
}

#[cfg(test)]
mod tests {
    use std::collections::{HashMap, HashSet};

    use dam::{simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions}, utility_contexts::{CheckerContext, GeneratorContext, PrinterContext}};

    use crate::hwsim::{hwlib::{instruction_table::{ComponentTarget, PCUAndTargetConfig}, pcu::{HwConfig, RtConfig}, stage::{ALUInput, ALUOp, StageHwConfig, StageHwOp, StageRtConfig, StageRtOp}}, scalar::Scalar, types::ChannelMessage};

    use super::build_reconfig_pcu;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::OnceLock;


    #[test]
    fn simple_reconfig_pcu_test() {
        let mut pgm = ProgramBuilder::default();
        let (data_in_send_a, data_in_recv_a) = pgm.unbounded();
        let (data_in_send_b, data_in_recv_b) = pgm.unbounded();
        
        let (data_out_send, data_out_recv) = pgm.unbounded();
        let (data_out_send_2, data_out_recv_2) = pgm.unbounded();

        let hw_cfg = HwConfig {
            stage_configs: vec![StageHwConfig{supported_ops: HashSet::from([StageHwOp::MAP(ALUOp::ADD_I32)])}],
            num_register_sets: 2,
            tile_size: 1,
            num_vector_input_ports: 2,
            num_vector_outputs: 2,
        };

        let rt_cfg = RtConfig {
            stage_configs: vec![StageRtConfig(StageRtOp::MAP {
                op: ALUOp::ADD_I32,
                inputs: vec![ALUInput::PREV(0), ALUInput::PREV(1)],
                output: 0,
            })],
            dequeue_from_inputs: HashSet::from([0, 1]),
            enqueue_to_outputs: HashSet::from([0]),
            debug_id: 0
        };

        let (config_request_snd, config_request_rcv) = pgm.unbounded();
        let (config_response_snd, config_response_rcv) = pgm.unbounded();
        let (done_snd, done_rcv) = pgm.unbounded();

        build_reconfig_pcu(
            &mut pgm,
            &hw_cfg,
            vec![data_in_recv_a, data_in_recv_b],
            vec![data_out_send, data_out_send_2],
            config_request_snd,
            config_response_rcv,
            done_snd
        );

        pgm.add_child(GeneratorContext::new(|| {
            [
                ChannelMessage::Instruction((0, 0)),
                ChannelMessage::from_scalar(Scalar::I32(1), 0),
                ChannelMessage::from_scalar(Scalar::I32(2), 0),
                ChannelMessage::from_scalar(Scalar::I32(3), 0),
                ChannelMessage::from_scalar(Scalar::I32(4), 0),
                ChannelMessage::End,
                ChannelMessage::Instruction((0, 0)),
                ChannelMessage::from_scalar(Scalar::I32(1), 0),
                ChannelMessage::from_scalar(Scalar::I32(2), 0),
                ChannelMessage::from_scalar(Scalar::I32(3), 0),
                ChannelMessage::from_scalar(Scalar::I32(4), 0),
                ChannelMessage::End
            ].into_iter()
        }, data_in_send_a));

        pgm.add_child(GeneratorContext::new(|| {
            [
                ChannelMessage::Instruction((0, 0)),
                ChannelMessage::from_scalar(Scalar::I32(2), 0),
                ChannelMessage::from_scalar(Scalar::I32(3), 0),
                ChannelMessage::from_scalar(Scalar::I32(4), 0),
                ChannelMessage::from_scalar(Scalar::I32(5), 0),
                ChannelMessage::End,
                ChannelMessage::Instruction((0, 0)),
                ChannelMessage::from_scalar(Scalar::I32(2), 0),
                ChannelMessage::from_scalar(Scalar::I32(3), 0),
                ChannelMessage::from_scalar(Scalar::I32(4), 0),
                ChannelMessage::from_scalar(Scalar::I32(5), 0),
                ChannelMessage::End
            ].into_iter()
        }, data_in_send_b));

        let cfg = PCUAndTargetConfig (
            rt_cfg,
            ComponentTarget([(0, (0, 0))].into_iter().collect::<HashMap<_, _>>()),
        );

        pgm.add_child(GeneratorContext::new(|| {
            [
                cfg.clone(),
                cfg                
            ].into_iter()
        }, config_response_snd));

        pgm.add_child(PrinterContext::new(data_out_recv));

        pgm.add_child(CheckerContext::new(|| {
            [0, 0].into_iter()
        }, config_request_rcv));

        pgm.add_child(CheckerContext::new(|| {
            [(), ()].into_iter()
        }, done_rcv));

        pgm.add_child(CheckerContext::new(std::iter::empty, data_out_recv_2));

        let executed = pgm
            .initialize(InitializationOptionsBuilder::default().build().unwrap()).unwrap()
            .run(RunOptions::default());
        print!("Failures: "); executed.dump_failures();        

    }
}