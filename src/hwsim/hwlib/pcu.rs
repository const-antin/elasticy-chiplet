use std::{collections::{HashMap, HashSet}, vec};

use dam::{channel::{ChannelElement, Receiver, Sender}, context::Context, dam_macros::context_macro, simulation::ProgramBuilder, structures::ContextInfo};
use itertools::Itertools;
use petgraph::data;

use crate::hwsim::{scalar::Scalar, types};

use types::ChannelMessage;

use super::stage::{ALUInput, ALUOp, StageHwConfig, StageRtConfig, StageRtOp};


#[derive(Clone, Debug)]
pub struct HwConfig {
    pub stage_configs: Vec<StageHwConfig>, // alu_configs[row]
    pub tile_size: usize,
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

pub(crate) type PCUChannelMessage = ChannelMessage;

#[context_macro]
pub struct PCU {
    pub hw_config: HwConfig,
    pub rt_config: RtConfig,
    pub pcu_id: usize,
}

pub fn new_pcu(
    pgm: &mut ProgramBuilder, 
    mut data_inputs: Vec<Receiver<PCUChannelMessage>>,
    mut data_outputs: Vec<Sender<PCUChannelMessage>>,
    hw_config: HwConfig,
    rt_config: RtConfig,
    pcu_id: usize,
) {
    data_inputs.iter().for_each(|i| println!("PCU input: {}", i.id()));

    assert_eq!(data_inputs.len(), rt_config.dequeue_from_inputs.len());
    assert_eq!(data_outputs.len(), rt_config.enqueue_to_outputs.len());

    let mut inputs: Vec<Vec<Receiver<PCUChannelMessage>>> = (0..hw_config.num_register_sets).map(|_| Vec::new()).collect();
    let mut outputs: Vec<Vec<Sender<PCUChannelMessage>>> = (0..hw_config.num_register_sets).map(|_| Vec::new()).collect();

    for i in rt_config.dequeue_from_inputs.iter().sorted() {
        inputs[*i].push(data_inputs.remove(0));
    }
    for i in rt_config.enqueue_to_outputs.iter().sorted() {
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

        let compute = StageCompute::new(pcu_id, data_in, data_out, stage.clone());
        pgm.add_child(compute);
    }

    assert!(inputs.iter().flatten().count() == 0, "Not all inputs were consumed for config {:?}.", rt_config.clone());
    assert!(outputs.iter().flatten().count() == 0, "Not all outputs were consumed for config {:?}.", rt_config);
}

#[context_macro]
struct StageCompute {
    pcu_id: usize,
    data_in: HashMap<usize, Receiver<ChannelMessage>>,
    data_out: HashMap<usize, Sender<ChannelMessage>>,
    tile_size: usize,
    rt_config: StageRtConfig,
}

impl StageCompute {
    pub fn new(
        pcu_id: usize,
        data_in: HashMap<usize, Receiver<ChannelMessage>>,
        data_out: HashMap<usize, Sender<ChannelMessage>>,
        rt_config: StageRtConfig,
    ) -> Self {
        let unit = Self { pcu_id, data_in, data_out, rt_config, context_info: ContextInfo::default() };
        unit.data_in.iter().for_each(|(_, c)| c.attach_receiver(&unit));
        unit.data_out.iter().for_each(|(_, c)| c.attach_sender(&unit));
        unit.data_in.iter().for_each(|(_, c)| 
            println!("StageCompute Receivers: {}", c.id())
        );
        
        unit
    }

    pub fn accumulate(&mut self, id: usize, op: ALUOp, alu_input: Vec<ALUInput>, output: usize, rank: usize) {
        panic!("Accumulate is not implemented yet.");
    }

    pub fn broadcast(&mut self, id: usize, input: usize, outputs: Vec<usize>) {
        let input = self.data_in.remove(&input).unwrap_or_else(|| panic!("Broadcast failed on getting input {}", input));
        let outputs = outputs.iter().map(|i| self.data_out.remove(i).unwrap()).collect::<Vec<_>>();

        loop {
            let cur_in = input.dequeue(&self.time);
            if cur_in.is_err() {
                println!("Broadcast {id}: No input.");
                return;
            }

            println!("Broadcast {id}: cur_in: {:?}", cur_in);

            let cur_in = cur_in.unwrap().data;

            match cur_in {
                ChannelMessage::End => {
                    let data = ChannelMessage::End;
                    outputs.iter().for_each(|i| {
                        i.enqueue(&self.time, ChannelElement::new(self.time.tick(), data.clone())).unwrap();
                    });
                    return;
                }
                _ => {
                    outputs.iter().for_each(|i| {
                        i.enqueue(&self.time, ChannelElement::new(self.time.tick(), cur_in.clone())).unwrap_or_else(|e| panic!("Broadcast {id}: Failed to enqueue on output {:?} because {e}.", i.id()));
                    });
                }
            }
            self.time.incr_cycles(1);
        }
    }

    pub fn concat(&mut self, id: usize, input_a: usize, input_b: usize, output: usize, rank: usize) {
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
                println!("Concat {id}: No input.");
                return;
            }
            let cur = cur.unwrap().data;

            match cur {
                ChannelMessage::Data(data, st_rank) => {
                    let st;
                    if st_rank == rank {
                        if let State::Right = state {
                        }
                        state = state.next();
                    } else {
                    }
                    self.data_out.get(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), cur)).unwrap();
                }
                ChannelMessage::End => {
                    self.data_out.get(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ChannelMessage::End)).unwrap();
        
                    let other = if let State::Left = state {
                        self.data_in.get(&input_b).unwrap().dequeue(&self.time).unwrap().data
                    } else {
                        self.data_in.get(&input_a).unwrap().dequeue(&self.time).unwrap().data
                    };

                    assert!(other == ChannelMessage::End, "Concat: End token not found in other input.");
                    return;
                },
                ChannelMessage::Empty => panic!("Concat: Empty input received, but expected data."),
                
            }
            self.time.incr_cycles(1);
        }
    }

    pub fn enumerate(&mut self, id: usize, input: usize, outputs: Vec<usize>, rank: usize) {
        let mut index = 0;

        loop {
            let cur_in = self.data_in.get(&input).unwrap().dequeue(&self.time);
            if cur_in.is_err() {
                println!("Enumerate {id}: No input.");
                return;
            }

            let cur_in = cur_in.unwrap().data;

            match cur_in.data[0] {
                Scalar::End => {
                    let data = PCUChannelMessage { data: vec![Scalar::End] };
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
                        let data = PCUChannelMessage {
                            data: vec![Scalar::I32(index as i32)],
                        };
                        o.enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                    }
                }
                _ => {
                    let _count_output = PCUChannelMessage { data: vec![Scalar::I32(index as i32)] };
                    let _data_output = PCUChannelMessage { data: cur_in.data.clone() }; // todo: This node is probably implemented incorrectly somewhere..
                    index += 1;
                }
            }
            self.time.incr_cycles(1);
        }
    }

    pub fn flatten(&mut self, id: usize, input: usize, output: usize, ranks: Vec<usize>) {
        assert!(ranks.len() == 1, "Flatten currently only supports one dimension.");
        let flatten_rank = ranks[0];

        loop {
            // 1) grab next element
            let cur = self.data_in.get(&input).unwrap().dequeue(&self.time);
            if cur.is_err() {
                println!("Flatten {id}: No input.");
                return;
            }

            // 2) we only ever have one scalar per PCUChannelMessage here
            let elem = &cur.as_ref().unwrap().data.data[0];

            match *elem {
                Scalar::End => {
                    // end‐of‐stream → propagate and return
                    let d = PCUChannelMessage { data: vec![Scalar::End] };
                    self.data_out
                        .get(&output).unwrap()
                        .enqueue(&self.time, ChannelElement::new(self.time.tick(), d))
                        .unwrap();
                    return;
                }

                Scalar::StopToken(st) if st == flatten_rank => {
                    // exactly the flattened dimension → drop
                }

                Scalar::StopToken(st) if st > flatten_rank => {
                    // above the flattened dimension → decrement by one
                    let d = PCUChannelMessage { data: vec![Scalar::StopToken(st - 1)] };
                    self.data_out
                        .get(&output).unwrap()
                        .enqueue(&self.time, ChannelElement::new(self.time.tick(), d))
                        .unwrap();
                }

                Scalar::StopToken(st) /* st < flatten_rank */ => {
                    // below the flattened dimension → leave unchanged
                    let d = PCUChannelMessage { data: vec![Scalar::StopToken(st)] };
                    self.data_out
                        .get(&output).unwrap()
                        .enqueue(&self.time, ChannelElement::new(self.time.tick(), d))
                        .unwrap();
                }

                // any “real” data → pass through
                _ => {
                    let d = PCUChannelMessage { data: cur.as_ref().unwrap().data.data.clone() };
                    self.data_out
                        .get(&output).unwrap()
                        .enqueue(&self.time, ChannelElement::new(self.time.tick(), d))
                        .unwrap();
                }
            }

            self.time.incr_cycles(1);
        }
    }


    pub fn flatmap(&mut self, id: usize, input: usize, output: usize, rank: usize) {
        loop {
            let cur_fn = self.data_in.get(&input).unwrap().dequeue(&self.time);
            if cur_fn.is_err() {
                println!("Flatmap {id}: No input.");
                return;
            }

            let cur_fn = cur_fn.unwrap().data;
            match &cur_fn {
                ChannelMessage::Data(data, r) => {
                    let data = if *r > rank {
                        cur_fn.with_updated_rank(r-1)
                    } else if *r == rank {
                        // drop the stop token
                        cur_fn.with_updated_rank(0)
                    } else /* r < rank */{
                        // we just pass through the data
                        cur_fn
                    };
                    self.data_out.get(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap_or_else(|e| panic!("Flatmap {id}: Failed to enqueue on output {output} because {e}."));
                },
                ChannelMessage::Empty => {
                    panic!("Flatmap {id}: Empty input received, but expected data.");
                },
                ChannelMessage::End => {
                    self.data_out.get(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ChannelMessage::End)).unwrap_or_else(|e| panic!("Flatmap {id}: Failed to enqueue on output {output} because {e}."));
                    return;
                }
            }
            self.time.incr_cycles(1);
        }
    }

    pub fn map(&mut self, id: usize, op: ALUOp, input_select: Vec<ALUInput>, output: usize) {
        // PREV(3), PREV(4) would translate to cur_in[0], cur_in[1]
        let prev_to_signal_input = input_select.iter().filter_map(|x| match x {
            ALUInput::PREV(idx) => Some(*idx),
            _ => None
        }).sorted().enumerate().collect::<HashMap<_, _>>();

        let input = input_select.iter().flat_map(|x| match x {
            ALUInput::PREV(idx) => Some(self.data_in.get(idx).unwrap()),
            ALUInput::CONSTANT(_) => None,
            _ => panic!("Unexpected map config, op: {:?}, input_select: {:?}.", op, input_select)
        }).collect::<Vec<_>>();

        loop {
            let mut cur_in = Vec::new();

            for i in input.iter() {
                let el_in = i.dequeue(&self.time);
                if el_in.is_err() {
                    println!("Map {id}: No input.");
                    return;
                }
                cur_in.push(el_in.unwrap().data);
            }

            // Assert that all elements in cur_in have the same enum variant
            let first_variant = std::mem::discriminant(&cur_in[0]);
            cur_in.iter().for_each(|x| {
                assert_eq!(std::mem::discriminant(x), first_variant, "Map {id}: ChannelMessage types in Map {id} are not the same {cur_in:?}");
            });

            println!("Map {id}: cur_in: {:?}", cur_in);

            match &cur_in[0] {
                ChannelMessage::Data(_data_0, st) => {
                    // Assert all stop tokens are the same
                    cur_in.iter().for_each(|x| {
                        if let ChannelMessage::Data(_, stop_token) = x {
                            assert_eq!(stop_token, st, "Map {id}: Stop tokens in Map {id} are not the same: {:?} != {:?}", st, stop_token);
                        }
                    });

                    let alu_input = input_select.iter().map(|x| match x {
                        ALUInput::PREV(x) => {
                            let t = cur_in[prev_to_signal_input[x]].to_tile().unwrap_or_else(|e| panic!("Map {id}: Expected tile: {cur_in:?}")).data;
                            t
                        },
                        ALUInput::CONSTANT(scalar) => vec![vec![scalar.clone(); self.tile_size]; self.tile_size],
                        _ => panic!("Unexpected map config.")
                    }).collect::<Vec<_>>();
    
                    let debug_info = format!("{:#?}", cur_in);
                    let return_val = op.apply_tiled(alu_input).unwrap_or_else(|()| panic!("Map {id}: Failed to apply {:#?} on {}, config is {input_select:?}", op, debug_info));
                    let data = ChannelMessage::new_tile(return_val, *st);
                    self.data_out.get(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap_or_else(|e| panic!("Map {id}: Failed to enqueue on output {output} because {e}."));
                },
                ChannelMessage::Empty => {
                    panic!("Map {id}: Empty input received, but expected data.");
                },
                ChannelMessage::End => {
                    self.data_out.get(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ChannelMessage::End)).unwrap();
                    return;
                },
            }
            self.time.incr_cycles(1);
        }
    }

    pub fn repeat_n(&mut self, id: usize, input: usize, count: usize, output: usize) {
        panic!("This is a little harder since count is a scalar. How do we encode it?");
    }

    pub fn repeat_ref(
        &mut self,
        id: usize,
        input: usize,
        ref_input: usize,
        output: usize,
        rank: usize,
    ) {
        loop {
            // 1) Dequeue one element from the data stream
            let cur_in = self.data_in.get(&input).unwrap().dequeue(&self.time);
            if cur_in.is_err() {
                println!("Repeat_ref {id}: No input. In: {:?}", cur_in);
                return;
            }
            let in_elem = cur_in.as_ref().unwrap().data.data.clone();
            println!("Repeat_ref {id}: In data: {:?}", in_elem);

            // We expect exactly one payload element at a time
            assert!(in_elem.len() == 1);

            match in_elem[0] {
                // --- Normal payload -----------------------------------------
                Scalar::I32(_) | Scalar::FP32(_) | Scalar::Bit(_) | Scalar::Ref(_) => {
                    // Read from ref_input until we hit its stop token
                    loop {
                        let ref_deq = self.data_in.get(&ref_input).unwrap().dequeue(&self.time);
                        println!("Repeat_ref {id}: Ref data: {:?}", ref_deq);
                        if ref_deq.is_err() {
                            println!("Repeat_ref {id}: Ref Input drained for PCU.");
                            return;
                        }
                        let ref_elem = ref_deq.unwrap().data.data[0].clone();

                        match ref_elem {
                            // ref is still payload ⇒ re‐enqueue the original payload
                            e @ Scalar::I32(_) | e @ Scalar::FP32(_) | e @ Scalar::Bit(_) | e @ Scalar::Ref(_) => {
                                // you probably never have this, but just in case:
                                let data = PCUChannelMessage { data: vec![in_elem[0].clone()] };
                                self.data_out.get(&output).unwrap()
                                    .enqueue(&self.time, ChannelElement::new(self.time.tick(), data))
                                    .unwrap();
                                println!("RepeatRef {id}: Enqueued data {:?}", in_elem[0]);
                                self.time.incr_cycles(1);
                            }
                            // ref stop token ⇒ forward it and check rank
                            Scalar::StopToken(st_rank) => {
                                // enqueue the ref’s stop token so downstream sees it
                                let data = PCUChannelMessage { data: vec![Scalar::StopToken(st_rank)] };
                                self.data_out.get(&output).unwrap()
                                    .enqueue(&self.time, ChannelElement::new(self.time.tick(), data))
                                    .unwrap();
                                println!("RepeatRef {id}: Enqueued StopToken {st_rank}.");
                                self.time.incr_cycles(1);

                                // once we’ve repeated rank times (i.e. seen ref stop ≥ rank),
                                // break back to pulling the next input element
                                if (st_rank as usize) >= rank {
                                    break;
                                }
                            }
                            // ref End ⇒ terminate everything
                            Scalar::End => {
                                // consume the matching End on the input side
                                let _ = self.data_in.get(&input).unwrap().dequeue(&self.time).unwrap();
                                let data = PCUChannelMessage { data: vec![Scalar::End] };
                                self.data_out.get(&output).unwrap()
                                    .enqueue(&self.time, ChannelElement::new(self.time.tick(), data))
                                    .unwrap();
                                println!("RepeatRef {id}: Enqueued End.");
                                return;
                            }
                            _ => {
                                panic!(
                                    "RepeatRef {id}: Expected payload or StopToken on ref stream but got {:?}",
                                    ref_elem
                                );
                            }
                        }
                    }
                }

                // --- Input stop token --------------------------------------
                Scalar::StopToken(st_in) => {
                    // Grab the matching stop from the ref stream:
                    let ref_deq = self.data_in.get(&ref_input).unwrap().dequeue(&self.time);
                    if ref_deq.is_err() {
                        println!("RepeatRef {id}: Ref Input drained for PCU.");
                        return;
                    }
                    let ref_elem = ref_deq.unwrap().data.data[0].clone();

                    if let Scalar::StopToken(st_ref) = ref_elem {
                        // only forward the stop when st_in + rank == st_ref
                        if (st_in as usize) + rank == (st_ref as usize) {
                            let data = PCUChannelMessage { data: vec![Scalar::StopToken(st_ref)] };
                            println!("RepeatRef {id}: Enqueuing StopToken {st_ref}.");
                            self.data_out.get(&output).unwrap()
                                .enqueue(&self.time, ChannelElement::new(self.time.tick(), data))
                                .unwrap();
                        } else {
                            panic!(
                                "RepeatRef {id}: Stop-token rank mismatch (in={} ref={} rank={})",
                                st_in, st_ref, rank
                            );
                        }
                    } else {
                        panic!(
                            "RepeatRef {id}: Expected StopToken on ref stream but got {:?}",
                            ref_elem
                        );
                    }
                }
                Scalar::End => {
                    let ref_end = self.data_in.get(&ref_input).unwrap().dequeue(&self.time).unwrap();
                    assert!(
                        ref_end.data.data[0] == Scalar::End,
                        "RepeatRef {id}: Expected End on ref_input"
                    );
                    let data = PCUChannelMessage { data: vec![Scalar::End] };
                    println!("RepeatRef {id}: Enqueued End.");
                    self.data_out.get(&output).unwrap()
                        .enqueue(&self.time, ChannelElement::new(self.time.tick(), data))
                        .unwrap();
                    return;
                }

                _ => panic!("RepeatRef {id}: Unexpected scalar {:?}", in_elem[0]),
            }

            // advance time before looping to next input
            self.time.incr_cycles(1);
        }
    }

    pub fn repeat_static(&mut self, id: usize, input: usize, output: usize, count: usize) {
        loop {
            let cur_in = self.data_in.get(&input).unwrap().dequeue(&self.time);

            if cur_in.is_err() {
                println!("Repeat {id}: No input.");
                return;
            }
            
            let in_data = cur_in.unwrap().data.clone();
            
            match in_data {
                ChannelMessage::End => {
                    self.data_out.get(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ChannelMessage::End)).unwrap();
                    return;
                },
                ChannelMessage::Data(d, st) => {
                    for _ in 0..count-1 {
                        self.data_out.get(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ChannelMessage::Data(d.clone(), 0))).unwrap();
                        self.time.incr_cycles(1);
                    }
                    if count > 0 {
                        let new_stop = st.max(1); // It's at least one, but if we had a higher dimension end anyways, use the even higher one.
                        self.data_out.get(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ChannelMessage::Data(d, new_stop))).unwrap();
                        self.time.incr_cycles(1);
                    }
                }
                ChannelMessage::Empty => {
                    panic!("Repeat {id}: Empty input received, but expected data.");
                }
            }
            self.time.incr_cycles(1);
        }
    }

    pub fn reshape(&mut self, id: usize, input: usize, output: usize, split_dims: Vec<usize>, chunk_sizes: Vec<usize>, pad_val: Option<ChannelMessage>) {
        let mut counters = vec![0; split_dims.len()];

        loop {
            let cur_in = self.data_in.get(&input).unwrap().dequeue(&self.time);
            if cur_in.is_err() {
                println!("Reshape {id}: No input.");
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
                            self.data_out.get(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ChannelMessage { data: vec![stop_token] })).unwrap();
                        }
                    }
                    Scalar::StopToken(level) => {
                        let level_idx = split_dims.iter().position(|&dim| dim == level);

                        if let Some(idx) = level_idx {
                            counters[idx] += 1;

                            let stop_token = Scalar::StopToken(level + idx);
                            self.data_out.get(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ChannelMessage { data: vec![stop_token] })).unwrap();

                            if counters[idx] == chunk_sizes[idx] {
                                counters[idx] = 0;
                                let next_stop_token = Scalar::StopToken(level + idx + 1);
                                self.data_out.get(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ChannelMessage { data: vec![next_stop_token] })).unwrap();
                            }
                        } else {
                            let offset = split_dims.iter().filter(|&&dim| dim < level).count();

                            if let Some(pad_val) = &pad_val {
                                if offset > 0 && counters[offset - 1] != 0 {
                                    let pad_count = chunk_sizes[offset - 1] - counters[offset - 1];
                                    for _ in 0..pad_count {
                                        self.data_out.get(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), pad_val.clone())).unwrap();
                                    }
                                    counters[offset - 1] = 0;
                                    let padded_stop_token = vec![Scalar::StopToken(level + offset - 1)];
                                    self.data_out.get(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ChannelMessage::new(padded_stop_token))).unwrap();
                                }
                            }

                            let adjusted_stop_token = vec![Scalar::StopToken(level + offset)];
                            self.data_out.get(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ChannelMessage::new(adjusted_stop_token))).unwrap();
                        }
                    }
                    Scalar::End => {
                        let data = PCUChannelMessage { data: vec![Scalar::End] };
                        self.data_out.get(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                        return;
                    }
                    _ => panic!("Unexpected value in reshape."),
                }
            }
            self.time.incr_cycles(1);
        }
    }
    pub fn reassemble(&mut self, id: usize, _input: Vec<usize>, _output: usize, _rank: usize) {
        todo! ("How would be properly reassemble a vector? (Node )");

    }
    pub fn parallelize(&mut self, id: usize, input: usize, outputs: Vec<usize>, rank: usize) {
        loop {
            let cur_input = self.data_in.get(&input).unwrap().dequeue(&self.time);
            
            if cur_input.is_err() {
                println!("Partition {id}: No input.");
                return;
            }
            let cur_input = cur_input.unwrap().data;

            println!("Partition {id}: cur_input: {:?}", cur_input);

            let mut idx = 0;

            match &cur_input {
                ChannelMessage::Data(_, r) => {
                    self.data_out.get(&idx).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), cur_input.clone())).unwrap();
                    if *r < rank {
                        // Nothing
                    } else if *r == rank {
                        idx = (idx + 1) % self.data_out.len();
                    } else /* r > rank */ {
                        idx = 0;
                    }
                },
                ChannelMessage::Empty => panic!("Partition {id}: Empty input received, but expected data."),
                ChannelMessage::End => {
                    let data = ChannelMessage::End;
                    outputs.iter().for_each(|i| {
                        self.data_out.get(&idx).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data.clone())).unwrap();
                    });
                    return;
                },
            }
            self.time.incr_cycles(1);
        }
    }

    pub fn partition(&mut self, id: usize, input: usize, sel: usize, outputs: Vec<usize>) {
        loop {
            let cur_input = self.data_in.get(&input).unwrap().dequeue(&self.time);
            let cur_select = self.data_in.get(&sel).unwrap().dequeue(&self.time);

            if cur_input.is_err() || cur_select.is_err() {
                println!("Partition {id}: No input.");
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
                                self.data_out.get(&(o_idx as usize)).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ChannelMessage { data: vec![cur_input.clone()] })).unwrap();
                                if sel == 0 {
                                    break;
                                }
                                cur_input = self.data_in.get(&input).unwrap().dequeue(&self.time).unwrap().data.data[0].clone();
                            },
                            Scalar::StopToken(r) => {
                                if r == sel {
                                    break;
                                } else {
                                    self.data_out.get(&(o_idx as usize)).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ChannelMessage { data: vec![cur_input.clone()] })).unwrap();
                                    cur_input = self.data_in.get(&input).unwrap().dequeue(&self.time).unwrap().data.data[0].clone();
                                }
                            },
                            Scalar::End => {
                                let data = PCUChannelMessage { data: vec![Scalar::End] };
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
                    let end_input = self.data_in.get(&input).unwrap().dequeue(&self.time).unwrap();
                    assert!(end_input.data.data[0] == Scalar::End, "Partition: End token not found in input.");

                    let data = PCUChannelMessage { data: vec![Scalar::End] };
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

    pub fn promote(&mut self, id: usize, input: usize, output: usize, rank: usize) {
        loop {
            let cur_in = self.data_in.get(&input).unwrap().dequeue(&self.time);
            
            if cur_in.is_err() {
                println!("Promote: End");
                return;
            }
            let cur_in = cur_in.unwrap().data;

            match &cur_in {
                ChannelMessage::Data(data, st_rank) => {
                    // TODO: This might actually be worth double-checking with GINAs implementation that has concatinated stop tokens.
                    let send = cur_in.with_updated_rank(st_rank + 1);

                    self.data_out.get(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), send)).unwrap_or_else(|e| panic!("Promote {id}: Failed to enqueue on output {output} because {e}."));    
                }
                ChannelMessage::Empty => panic!("Promote: Empty input received, but expected data."),
                ChannelMessage::End => {
                    let data = ChannelMessage::End;
                    self.data_out.get(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                    return;
                },
            }
            self.time.incr_cycles(1);
        }
    }

    pub fn scan(&mut self, id: usize, op: ALUOp, input: Vec<ALUInput>, output: usize, init: Option<ChannelMessage>, rank: usize) {
        assert_eq!(input.len(), 1, "Scan currently only supports one input.");
        let input = match input[0] {
            ALUInput::PREV(idx) => idx,
            _ => panic!("Unexpected input type in scan.")
        };

        let input = &self.data_in.remove(&input).unwrap();
        
        let mut acc = init.clone().and_then(|x| Some(x.data[0]));

        loop {
            let cur_in = input.dequeue(&self.time);
            if cur_in.is_err() {
                println!("Scan {id}: No input.");
                return;
            }
            if let Scalar::End = cur_in.as_ref().unwrap().data.data[0] {
                let data = PCUChannelMessage { data: vec![Scalar::End] };
                self.data_out.get(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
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
                
                self.data_out.get(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), ChannelMessage { data: vec![Scalar::StopToken(st_rank)] })).unwrap();
                if st_rank >= rank {
                    acc = init.clone().and_then(|x| Some(x.data[0]));
                }
            } else if input_is_end {
                let data = PCUChannelMessage { data: vec![Scalar::End] };
                self.data_out.get(&output).unwrap().enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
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
            StageRtOp::ACCUMULATE { op, inputs: select, output, rank } => self.accumulate(self.pcu_id, op, select, output, rank),
            StageRtOp::BROADCAST { input, outputs } => self.broadcast(self.pcu_id, input, outputs),
            StageRtOp::CONCAT { input1, input2, output, rank } => self.concat(self.pcu_id, input1, input2, output, rank),
            StageRtOp::ENUMERATE { input, outputs, rank } => self.enumerate(self.pcu_id, input, outputs, rank),
            StageRtOp::FLATTEN { input, output, ranks} => self.flatten(self.pcu_id, input, output, ranks),
            StageRtOp::FLATMAP { input, output, rank } => self.flatmap(self.pcu_id, input, output, rank),
            StageRtOp::MAP { op, inputs, output } => self.map(self.pcu_id, op, inputs, output),
            StageRtOp::REPEAT_N { input, count, output} => self.repeat_n(self.pcu_id, input, count, output),
            StageRtOp::REPEAT_REF { input, reference, output, rank } => self.repeat_ref(self.pcu_id, input, reference, output, rank),
            StageRtOp::REPEAT_STATIC { input, output, count } => self.repeat_static(self.pcu_id, input, output, count),
            StageRtOp::RESHAPE { input, output, split_dims, chunk_sizes, elem } => self.reshape(self.pcu_id, input, output, split_dims, chunk_sizes, elem),
            StageRtOp::REASSEMBLE { inputs, output, rank } => self.reassemble(self.pcu_id, inputs, output, rank),
            StageRtOp::PARALLELIZE { input, outputs, rank } => self.parallelize(self.pcu_id, input, outputs, rank),
            StageRtOp::PARTITION { input, sel, outputs } => self.partition(self.pcu_id, input, sel, outputs),
            StageRtOp::PROMOTE { input, output, rank } => self.promote(self.pcu_id, input, output, rank),
            StageRtOp::SCAN { op, inputs, output, init, rank } => self.scan(self.pcu_id, op, inputs, output, init, rank),
        }
    }
}

#[cfg(test)]
mod tests {
    use std::collections::HashSet;

    use dam::{simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions}, utility_contexts::{CheckerContext, GeneratorContext, PrinterContext}};

    use crate::hwsim::{hwlib::{pcu::{new_pcu, PCUChannelMessage}, stage::{ALUInput, ALUOp, StageHwConfig, StageHwOp, StageRtConfig, StageRtOp}}, scalar::Scalar};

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
                StageRtConfig {
                    op: StageRtOp::MAP {
                        op: ALUOp::ADD_I32,
                        inputs: vec![ALUInput::PREV(0), ALUInput::PREV(1)],
                        output: 0,
                    }
                };1],
            dequeue_from_inputs: vec![0, 1].into_iter().collect(),
            enqueue_to_outputs: vec![0].into_iter().collect()
        };

        let (snd0, i0) = parent.bounded(CHAN_SIZE);
        let (snd1, i1) = parent.bounded(CHAN_SIZE);
        let (o0, rcv) = parent.bounded(CHAN_SIZE);

        new_pcu(&mut parent, vec![i0, i1], vec![o0], hw_config, rt_config, 0);

        let snd0_gen = (0..10).map(|x| {
            PCUChannelMessage{data: vec![Scalar::I32(x)]}
        }).chain(std::iter::once(PCUChannelMessage{data: vec![Scalar::StopToken(0)]}));

        let snd1_gen = (0..10).map(|x| {
            PCUChannelMessage{data: vec![Scalar::I32(2*x)]}
        }).chain(std::iter::once(PCUChannelMessage{data: vec![Scalar::StopToken(0)]}));

        let rcv_gen = (0..10).map(|x| {
            PCUChannelMessage{data: vec![
                Scalar::I32(3*x)
            ]}
        }).chain(std::iter::once(PCUChannelMessage{data: vec![Scalar::StopToken(0)]}));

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
                StageRtConfig { 
                    op: StageRtOp::ACCUMULATE { 
                        op: ALUOp::ADD_I32, 
                        inputs: vec![ALUInput::PREV(0)], 
                        output: 0, 
                        rank: 1 
                    } 
                }
                ;1],
            dequeue_from_inputs: vec![0].into_iter().collect(),
            enqueue_to_outputs: vec![0].into_iter().collect()
        };

        let (snd0, i0) = parent.bounded(CHAN_SIZE);
        let (o0, rcv) = parent.bounded(CHAN_SIZE);

        new_pcu(&mut parent, vec![i0], vec![o0], hw_config, rt_config, 0);

        let snd0_gen = (0..10).map(|x| {
            PCUChannelMessage{data: vec![Scalar::I32(x)]}
        })
        .chain(std::iter::once(PCUChannelMessage{data: vec![Scalar::StopToken(1)]})
        .chain(std::iter::once(PCUChannelMessage{data: vec![Scalar::StopToken(2)]})));

        let rcv_gen = (45..46).map(|x| {
            PCUChannelMessage{data: vec![
                Scalar::I32(x)
            ]}
        }).chain(std::iter::once(PCUChannelMessage{data: vec![Scalar::StopToken(1)]}));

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
                    op: StageRtOp::MAP {
                        op: ALUOp::MUL_I32,
                        inputs: vec![ALUInput::PREV(0), ALUInput::PREV(1)],
                        output: 0,
                    }
                },
                StageRtConfig {
                    op: StageRtOp::ACCUMULATE { 
                        op: ALUOp::ADD_I32, 
                        inputs: vec![ALUInput::PREV(0)], 
                        output: 0, 
                        rank: 1 
                    }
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
            PCUChannelMessage { data: vec![Scalar::I32(x)] }
        }).chain(std::iter::once(PCUChannelMessage { data: vec![Scalar::StopToken(1)] }))
        .chain((1..4).map(|x| {
            PCUChannelMessage { data: vec![Scalar::I32(x)] }
        })).chain(std::iter::once(PCUChannelMessage { data: vec![Scalar::StopToken(1)] }));

        let snd1_gen = (4..7).into_iter().map(|x| {
            PCUChannelMessage { data: vec![Scalar::I32(x)] }
        }).chain(std::iter::once(PCUChannelMessage { data: vec![Scalar::StopToken(1)] }))
        .chain((4..7).into_iter().map(|x| {
            PCUChannelMessage { data: vec![Scalar::I32(x)] }
        })).chain(std::iter::once(PCUChannelMessage { data: vec![Scalar::StopToken(1)] }));


        let _rcv_gen = (32..33).into_iter().map(|x| {
            PCUChannelMessage { data: vec![Scalar::I32(x)] }
        })
        .chain((32..33).into_iter().map(|x| {
            PCUChannelMessage { data: vec![Scalar::I32(x)] }
        }));

        let gen0 = GeneratorContext::new(|| {snd0_gen}, snd0);
        let gen1 = GeneratorContext::new(|| {snd1_gen}, snd1);

        parent.add_child(gen0);
        parent.add_child(gen1);
        parent.add_child(PrinterContext::new(rcv));
        // let rcv_gen = (32..33).into_iter().map(|x| {
        //     PCUChannelMessage { data: vec![Scalar::I32(x)] }
        // }).chain(std::iter::once(PCUChannelMessage { data: vec![Scalar::StopToken(1)] }))
        // .chain((32..33).into_iter().map(|x| {
        //     PCUChannelMessage { data: vec![Scalar::I32(x)] }
        // })).chain(std::iter::once(PCUChannelMessage { data: vec![Scalar::StopToken(1)] }));
        // let rcv = CheckerContext::new(|| {rcv_gen}, rcv);
        // parent.add_child(rcv);

        let executed = parent
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap()
            .run(RunOptions::default());

        const NUM_ELEMENTS: u64 = 6;
        assert_eq!(executed.elapsed_cycles().unwrap(), NUM_ELEMENTS + 3 /* Delay from Stop Tokens */+ ALUOp::ADD_I32.delay() as u64 + ALUOp::MUL_I32.delay() as u64);
    }


    #[test]
    fn pcu_repeat_ref_test() {
        let mut parent = ProgramBuilder::default();
        const CHAN_SIZE: usize = 3;
        
        let hw_config = HwConfig {
            stage_configs: vec![StageHwConfig {
                supported_ops: HashSet::from([StageHwOp::REPEAT_REF])
            };1],
            num_simd_lanes: 1,
            num_vector_input_ports: 2,
            num_register_sets: 2,
            num_vector_outputs: 1,
        };

        let rt_config = RtConfig {
            stage_configs: vec![
                StageRtConfig{
                    op: StageRtOp::REPEAT_REF { input: 0, reference: 1, output: 0, rank: 1 }
                };1],
            dequeue_from_inputs: vec![0, 1].into_iter().collect(),
            enqueue_to_outputs: vec![0].into_iter().collect()
        };

        let (snd0, i0) = parent.bounded(CHAN_SIZE);
        let (snd1, i1) = parent.bounded(CHAN_SIZE);
        let (o0, rcv) = parent.bounded(CHAN_SIZE);

        new_pcu(&mut parent, vec![i0, i1], vec![o0], hw_config, rt_config, 0);

        let snd0_gen = (0..1).map(|x| {
            PCUChannelMessage{data: vec![Scalar::Ref(x)]}
        }).chain(std::iter::once(PCUChannelMessage{data: vec![Scalar::StopToken(0)]}));

        let snd1_gen = (0..10).map(|x| {
            PCUChannelMessage{data: vec![Scalar::FP32(x as f32)]}
        }).chain(std::iter::once(PCUChannelMessage{data: vec![Scalar::StopToken(0)]}));

        let rcv_gen = (0..10).map(|x| {
            PCUChannelMessage{data: vec![
                Scalar::Ref(0)
            ]}
        }).chain(std::iter::once(PCUChannelMessage{data: vec![Scalar::StopToken(0)]}));

        let gen0 = GeneratorContext::new(|| {snd0_gen}, snd0);
        let gen1 = GeneratorContext::new(|| {snd1_gen}, snd1);
        // let rcv = CheckerContext::new(|| {rcv_gen}, rcv);
        let rcv = PrinterContext::new(rcv);

        parent.add_child(gen0);
        parent.add_child(gen1);
        parent.add_child(rcv);
        let executed = parent
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap()
            .run(RunOptions::default());
    }
}