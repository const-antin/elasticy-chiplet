use std::{collections::{HashMap, HashSet}, sync::{atomic::{AtomicUsize, Ordering}, Arc, Mutex}, vec};

use dam::{channel::{ChannelElement, ChannelID, Receiver, Sender}, context::Context, dam_macros::context_macro, structures::TimeManager};
use futures::future::join_all;
use itertools::Itertools;
use tokio::runtime::Builder;

use crate::hwsim::{scalar::Scalar, types};

use types::ScalarVec;

use super::{pipeline_fifo, stage::{ALUInput, ALUOp, StageHwConfig, StageRtConfig}};

use std::sync::LazyLock;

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

static PCU_ID_COUNTER: AtomicUsize = AtomicUsize::new(0);

pub(crate) static PCU_FP_OP_COUNTER: AtomicUsize = AtomicUsize::new(0);
pub(crate) static PCU_META_OP_COUNTER: AtomicUsize = AtomicUsize::new(0);

pub(crate) type PCUData = ScalarVec;

pub struct PCURuntimeData {
    pub input: Vec<Receiver<PCUData>>,
    pub output: Vec<Sender<PCUData>>
}

#[context_macro]
pub struct PCU {
    pub hw_config: HwConfig,
    pub rt_config: RtConfig,
    pub rt_data: PCURuntimeData,
    pub pcu_id: usize,
}

pub(crate) static CHANNEL_MAP: LazyLock<Arc<Mutex<HashMap<ChannelID, usize>>>> = LazyLock::new(|| Arc::new(Mutex::new(HashMap::new())));

macro_rules! sendall_id(
    ($outputs:ident, $data:ident, $mngr: ident, $id:ident) => { 
        {
            let awaits = $outputs.iter_mut().map(|output| output.send($data.clone(), &$mngr, 0)).collect::<Vec<_>>();
            join_all(awaits).await;
        }
    }
);

macro_rules! sendall(
    ($outputs:expr, $data:expr, $mngr: ident) => { 
        {
            let awaits = $outputs.iter_mut().map(|output| output.send($data.clone(), &$mngr, 0)).collect::<Vec<_>>();
            join_all(awaits).await;
        }
    }
);

impl PCU {
    pub fn new(hw_cfg: HwConfig, rt_cfg: RtConfig, input: Vec<Receiver<PCUData>>, output: Vec<Sender<PCUData>>) -> PCU {
        // PCU::verify_config(&hw_cfg, &rt_cfg); // TODO!

        let rt_data = PCURuntimeData {
            input,
            output
        };

        let pcu = PCU {
            hw_config: hw_cfg,
            rt_config: rt_cfg,
            rt_data,
            context_info: Default::default(),
            pcu_id: PCU_ID_COUNTER.fetch_add(1, Ordering::SeqCst),
        };
        pcu.rt_data.input .iter().for_each(|i| i.attach_receiver(&pcu));
        pcu.rt_data.output.iter().for_each(|i| i.attach_sender(&pcu));

        pcu.assert_valid();

        pcu
    }

    pub fn assert_valid(&self) {
        assert!(self.hw_config.num_vector_input_ports <= self.hw_config.num_register_sets, "PCU {}: Number of input ports must be less/equal than number of register sets. HwCfg: {:#?}, RtCfg: {:#?}", self.pcu_id, self.hw_config, self.rt_config);
        assert!(self.hw_config.num_vector_outputs <= self.hw_config.num_register_sets, "PCU {}: Number of output ports must be less/equal than number of register sets. HwCfg: {:#?}, RtCfg: {:#?}", self.pcu_id, self.hw_config, self.rt_config);
        assert!(*self.rt_config.dequeue_from_inputs.iter().max().unwrap() <= self.hw_config.num_vector_input_ports, "PCU {}: Dequeue issued from nonexistant input. HwCfg: {:#?}, RtCfg: {:#?}", self.pcu_id, self.hw_config, self.rt_config);
        assert!(*self.rt_config.enqueue_to_outputs.iter().max().unwrap() <= self.hw_config.num_vector_outputs, "PCU {}: Enqueue to nonexistant input. HwCfg: {:#?}, RtCfg: {:#?}", self.pcu_id, self.hw_config, self.rt_config);
    }

    async fn input_to_tokio(id: usize, tm: TimeManager, input: dam::channel::Receiver<PCUData>, mut outputs: Vec<pipeline_fifo::Sender<PCUData>>) {
        let tokio_mngr = TimeManager::default();
        let mut inputs_processed = 0;

        while let Ok(ChannelElement { time: t, data }) = input.dequeue(&tm) {
            if inputs_processed == 0 {
                // PCU_START_END_MAP.insert(id, (t.time(), 0));
                // PCU_START_END_MAP.lock().unwrap().insert(id, (t.time(), 0));
            }
            inputs_processed += 1;
            tokio_mngr.advance(t);
            
            sendall_id!(outputs, data, tokio_mngr, id);
        }

        println!("PCU {} Input {} ended at time {}.", id, input.id(), tokio_mngr.tick().time());
        CHANNEL_MAP.lock().unwrap().insert(input.id(), inputs_processed);
    }

    // start here, collect output time per pcu
    // If you don't output anything to dam, does that mean that the pcu wasn't used? Or is that a sign that its finished because it no longer has
    // anything to do?
    // Just checking that the location of my end time is correct - I think it is but it might also execute too many times
    
    // other issue - this isn't specific to a pcu instance and thus im not sure how to update a specific PCU's self
    async fn output_to_dam(id: usize, tm: TimeManager, mut input: pipeline_fifo::Receiver<PCUData>, output: dam::channel::Sender<PCUData>) {
        let tokio_mngr = TimeManager::default();

        loop {
            let pk_input = input.peek_once(&tokio_mngr).await;
            match pk_input {
                Some(v) => {
                    output.enqueue(&tm, ChannelElement::new(tokio_mngr.tick(), v)).unwrap();
                    input.advance(&tokio_mngr).await;
                },
                None => {
                    // println!("PCU {} ended at time {}.", id, tokio_mngr.tick().time());
                    // PCU_START_END_MAP.entry(id)
                    //                  .and_modify(|entry| entry.1 = tokio_mngr.tick().time())
                    //                  .or_insert((0, tokio_mngr.tick().time()));    
                    // let mut map = PCU_START_END_MAP.lock().unwrap();
                    // let old_value = map.entry(id).or_insert((0, 0));
                    // PCU_START_END_MAP.lock().unwrap().insert(id, (old_value.0, tokio_mngr.tick().time()));
                    println!("PCU {} output {} ended at time {}.", id, output.id(), tokio_mngr.tick().time());
                    return
                },
            }
        }
    }

    async fn accumulate(id: usize, mut input: Vec<pipeline_fifo::Receiver<PCUData>>, mut outputs: Vec<pipeline_fifo::Sender<PCUData>>, op: ALUOp, rank: usize) {
        let mngr = TimeManager::default();
        assert_eq!(input.len(), 1, "Accumulate currently only supports one input.");
        let mut input = input.remove(0);
        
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

        let mut acc = init;

        loop {
            let cur_in = input.peek_once(&mngr).await;
            if cur_in.is_none() {
                println!("Accumulate {}: No input at {}", id, mngr.tick().time());
                println!("Accumulate {}: FP OPs: {}. Total Cycles: {}", id, acc_fp_op_counter, acc_total_cycles);
                return;
            }

            // println!("Accumulate {}: Cur_in: {:?}", id, cur_in);

            acc_total_cycles += 1;

            let cur_in = cur_in.unwrap().data;

            let input_is_number = cur_in.iter().map(|x| matches!(x, Scalar::I32(_) | Scalar::FP32(_))).all(|x| x);
            let input_is_st = cur_in.iter().map(|x| matches!(x, Scalar::StopToken(_))).all(|x| x);

            if input_is_number {
                cur_in.iter().for_each(|x| {
                    acc = op.apply(&[&acc, x]).unwrap();
                    if op.is_floating_point_op() {
                        acc_fp_op_counter += 1;
                        PCU_FP_OP_COUNTER.fetch_add(1, Ordering::SeqCst);
                    }
                });
                input.advance(&mngr).await;
            } else if input_is_st {
                let st_rank = if let Scalar::StopToken(r) = cur_in[0] {
                    r
                } else { panic!(); };
                
                if st_rank == rank {
                    let out_data = ScalarVec { data: vec![acc] };
                    sendall_id!(outputs, out_data, mngr, id);
                    acc = init;
                    input.advance(&mngr).await;
                } else if st_rank > rank {
                    let out_data = ScalarVec { data: vec![Scalar::StopToken(st_rank - rank)] };
                    sendall_id!(outputs, out_data, mngr, id);
                    input.advance(&mngr).await;
                } else {
                    input.advance(&mngr).await;
                }
            } else {
                panic!("Invalid input!");
            }
        }
    }

    async fn concat(id: usize, mut input_a: pipeline_fifo::Receiver<PCUData>, mut input_b: pipeline_fifo::Receiver<PCUData>, mut outputs: Vec<pipeline_fifo::Sender<PCUData>>, rank: usize) {
        enum State { Left, Right }
        impl State {
            fn next(&self) -> State {
                match self {
                    State::Left => State::Right,
                    State::Right => State::Left
                }
            }
        }

        let mngr = TimeManager::default();

        let mut state = State::Left;
        loop {
            let cur_input = if let State::Left = state {
                &mut input_a
            } else {
                &mut input_b
            };
            let cur = cur_input.peek_once(&mngr).await;

            match cur {
                Some(tk) => {
                    let all_scalars = tk.data.iter().all(|x| matches!(x, Scalar::I32(_) | Scalar::FP32(_) | Scalar::Bit(_) | Scalar::Ref(_)));
                    let all_stop_tokens = tk.data.iter().all(|x| matches!(x, Scalar::StopToken(_)));

                    if all_scalars {
                        sendall![outputs, tk, mngr];
                        // output.send(tk, &mngr, 1).await.unwrap();
                    } 
                    
                    else if all_stop_tokens {
                        let st_rank = if let Scalar::StopToken(r) = tk.data[0] {
                            r
                        } else { panic!(); };

                        if st_rank == rank {
                            if let State::Right = state {
                                let data = PCUData { data: vec![Scalar::StopToken(rank)] };
                                sendall![outputs, data, mngr];
                            }
                            state = state.next();
                        } else {
                            let data = PCUData { data: vec![Scalar::StopToken(rank)] };
                            sendall![outputs, data, mngr];
                        }
                    }

                    cur_input.advance(&mngr).await;
                    PCU_META_OP_COUNTER.fetch_add(1, Ordering::SeqCst);
                    mngr.incr_cycles(1);
                },
                None => {
                    println!("Concat {}: No input at {}.", id, mngr.tick().time());
                    return;
                }
            }            
        }
    }

    async fn enumerate(
        id: usize, 
        mut input: pipeline_fifo::Receiver<PCUData>, 
        mut count_outputs: Vec<pipeline_fifo::Sender<PCUData>>, 
        mut data_outputs: Vec<pipeline_fifo::Sender<PCUData>>, rank: usize) {

        let mngr = TimeManager::default();
        let mut index = 0;

        loop {
            let cur_in = input.peek_once(&mngr).await;
            if cur_in.is_none() {
                println!("Enumerate {}: No input at {}", id, mngr.tick().time());
                return;
            }

            let cur_in = cur_in.unwrap().data;

            let all_scalars = cur_in.iter().all(|x| matches!(x, Scalar::I32(_) | Scalar::FP32(_) | Scalar::Bit(_) | Scalar::Ref(_)));
            let all_stop_tokens = cur_in.iter().all(|x| matches!(x, Scalar::StopToken(_)));

            if all_scalars {
                let count_output = PCUData { data: vec![Scalar::I32(index as i32)] };
                let data_output = PCUData { data: cur_in };
                sendall!(count_outputs, count_output, mngr);
                sendall!(data_outputs, data_output, mngr);
                index += 1;
            } else if all_stop_tokens {
                let st_rank = if let Scalar::StopToken(r) = cur_in[0] {
                    r
                } else { panic!(); };

                if (rank > 0) && (st_rank == rank) {
                    index += 1;
                } else if st_rank > rank {
                    index = 0;
                }

                for o in [&mut count_outputs, &mut data_outputs] {
                    let data = PCUData {
                        data: vec![Scalar::I32(index as i32)],
                    };
                    sendall!(o, data, mngr);
                }
            } else {
                panic!("Invalid input!");
            }
            input.advance(&mngr).await;
        }
    }

    async fn map(id: usize, mut input: Vec<pipeline_fifo::Receiver<PCUData>>, mut outputs: Vec<pipeline_fifo::Sender<PCUData>>, op: ALUOp, input_select: Vec<ALUInput>) {
        let mngr = TimeManager::default();

        // PREV(3), PREV(4) would translate to cur_in[0], cur_in[1]
        let prev_to_signal_input = input_select.iter().filter_map(|x| match x {
            ALUInput::PREV(idx) => Some(*idx),
            _ => None
        }).sorted().enumerate().collect::<HashMap<_, _>>();

        loop {
            let mut cur_in = Vec::new();
            for i in input.iter_mut() {
                let el_in = i.peek_once(&mngr).await;
                if el_in.is_none() {
                    println!("Map {}: No input at {}", id, mngr.tick().time());
                    return;
                }
                cur_in.push(el_in.unwrap().data);
            }
            
            // If all elements in cur_in are Scalars, run the computation 
            let all_scalars = cur_in.iter().all(|x| x.iter().all(|y| matches!(y, Scalar::I32(_) | Scalar::FP32(_) | Scalar::Bit(_) | Scalar::Ref(_))));
            let all_stop_tokens = cur_in.iter().all(|x| x.iter().all(|y| matches!(y, Scalar::StopToken(_))));
            
            if all_scalars {
                let input_simd = cur_in[0].len();

                let alu_input = input_select.iter().map(|x| match x {
                    ALUInput::PREV(x) => cur_in[prev_to_signal_input[x]].clone(),
                    ALUInput::CONSTANT(scalar) => (0..input_simd).map(|_| scalar.clone()).collect::<Vec<_>>(),
                    _ => panic!("Unexpected map config.")
                }).collect::<Vec<_>>();

                let debug_info = format!("{:#?}", cur_in);
                let return_val = op.apply_simd(alu_input).unwrap_or_else(|()| panic!("MAP: Failed to apply {:#?} on {}", op, debug_info));
                if op.is_floating_point_op() {
                    PCU_FP_OP_COUNTER.fetch_add(return_val.len(), Ordering::SeqCst);
                }
                let data = ScalarVec { data: return_val };
                sendall![outputs, data, mngr];
            
            } else if all_stop_tokens {
                let rank = if let Scalar::StopToken(r) = cur_in[0][0] {
                    r
                } else { panic!(); };

                let same_rank = cur_in.iter().all(|x| x.iter().all(|y| matches!(y, Scalar::StopToken(_rank))));

                if same_rank {
                    let data = PCUData { data: vec![Scalar::StopToken(rank)] };
                    sendall![outputs, data, mngr];
                }
            } else {
                panic!("Invalid input {:#?} at PCU {} at cycle {}!", cur_in, id, mngr.tick().time());
            }
            for i in input.iter_mut() {
                i.advance(&mngr).await;
            }
        }
    }

    // As the header of flatmap in hop does absolutely nothing, 
    // We only need to map the tail to the PCU.
    async fn flatmap_tail(
        id: usize, 
        mut fn_rcv: pipeline_fifo::Receiver<PCUData>,
        mut out_streams: Vec<pipeline_fifo::Sender<PCUData>>,
        rank: usize
    ) {
        let mngr = TimeManager::default();

        loop {
            let cur_fn = fn_rcv.peek_once(&mngr).await;
            if cur_fn.is_none() {
                println!("Flatmap {}: No input at {}", id, mngr.tick().time());
                return;
            }

            PCU_META_OP_COUNTER.fetch_add(1, Ordering::SeqCst);

            let cur_fn = cur_fn.unwrap().data;
            assert!(cur_fn.len() == 1);

            match cur_fn[0] {
                Scalar::I32(_) | Scalar::FP32(_) | Scalar::Bit(_) | Scalar::Ref(_) => {
                    let data = PCUData{data: cur_fn};
                    sendall![out_streams, data, mngr];
                },
                Scalar::StopToken(r) => {
                    if r > rank {
                        let data = PCUData{data: vec![Scalar::StopToken(r - 1)]};
                        sendall![out_streams, data, mngr];
                    } else if r == rank {
                    } else {
                        let data = PCUData{data: cur_fn};
                        sendall![out_streams, data, mngr];
                    }
                },
                _ => panic!("Unexpected value in Flatmap.")
            }
            fn_rcv.advance(&mngr).await;
        }
    }

    async fn repeat(id: usize, mut input: pipeline_fifo::Receiver<PCUData>, mut count: pipeline_fifo::Receiver<PCUData>, mut outputs: Vec<pipeline_fifo::Sender<PCUData>>) {
        let mngr = TimeManager::default();

        loop {
            let cur_in = input.peek(&mngr).await;
            let cur_count = count.peek(&mngr).await;

            if cur_in.is_none() || cur_count.is_none() {
                println!("Repeat {}: No input at {}", id, mngr.tick().time());
                return;
            }
            
            let in_data = cur_in.unwrap().data.clone();
            let count_data = cur_count.unwrap().data.clone();

            assert! (in_data.len() == 1);
            assert! (count_data.len() == 1);

            let in_data = in_data[0];
            let count_data = count_data[0];
            
            match (in_data, count_data) {
                (Scalar::I32(_) | Scalar::FP32(_) | Scalar::Bit(_) | Scalar::Ref(_), Scalar::I32(cnt)) => {
                    for _ in 0..cnt {
                        let data = PCUData{data: vec![in_data.clone()]};
                        sendall![outputs, data, mngr];
                    }
                    PCU_META_OP_COUNTER.fetch_add(cnt as usize, Ordering::SeqCst);
                    input.advance(&mngr).await;
                    count.advance(&mngr).await;                    
                },
                (Scalar::StopToken(r1), Scalar::StopToken(r2)) => {
                    if r1 == r2 {
                        PCU_META_OP_COUNTER.fetch_add(1 as usize, Ordering::SeqCst);
                        let data = PCUData{data: vec![Scalar::StopToken(r1 + 1)]};
                        sendall![outputs, data, mngr];
                        input.advance(&mngr).await;
                        count.advance(&mngr).await;
                    } else {
                        panic!("Stop tokens do not match.")
                    }
                },
                (a, b) => panic!("Unexpected value in repeat {:?}, {:?}", a, b)
            }
        }
    }

    async fn repeat_ref(id: usize, mut input: pipeline_fifo::Receiver<PCUData>, mut ref_input: pipeline_fifo::Receiver<PCUData>, mut outputs: Vec<pipeline_fifo::Sender<PCUData>>) {
        // Current assumption: Input is SIMD1, ref_input and output have same SIMD width
        let mngr = TimeManager::default();
        println!("Started up Repeat_ref {}.", id);

        loop {
            let cur_in = input.peek(&mngr).await;
            println!("Repeat_ref {}: Cur_in: {:?}", id, cur_in);
            let cur_ref = ref_input.peek(&mngr).await;
            println!("Repeat_ref {}: Cur_ref: {:?}", id, cur_ref);

            if cur_in.is_none() || cur_ref.is_none() {
                println!("Repeat_ref {}: No input at {} In: {:?}, ref_in: {:?}", id, mngr.tick().time(), cur_in, cur_ref);
                return;
            }

            let in_data = cur_in.unwrap().data.clone();
            let ref_data = cur_ref.unwrap().data.clone();

            assert!( in_data.len() == 1);

            let in_data = in_data[0];

            match in_data {
                Scalar::I32(_) | Scalar::FP32(_) | Scalar::Bit(_) | Scalar::Ref(_) => {
                    loop {
                        let ref_data = ref_input.peek(&mngr).await;
                        if ref_data.is_none() {
                            println!("Repeat_ref: Ref Input drained for PCU {}.", id);
                            return;
                        }
                        let ref_data = &ref_data.unwrap().data;

                        match ref_data.as_slice() {
                            [Scalar::I32(_), ..] |
                            [Scalar::FP32(_), ..] |
                            [Scalar::Bit(_), ..] |
                            [Scalar::Ref(_), ..] => {
                                let data = PCUData{data: vec![in_data.clone(); ref_data.len()]};
                                sendall![outputs, data, mngr];
                                PCU_META_OP_COUNTER.fetch_add(ref_data.len(), Ordering::SeqCst);
                                ref_input.advance(&mngr).await;
                            },
                            [Scalar::StopToken(st_ref), ..] => {
                                let data = PCUData{data: vec![Scalar::StopToken(*st_ref)]};
                                sendall![outputs, data, mngr];
                                input.advance(&mngr).await;
                                ref_input.advance(&mngr).await;
                                PCU_META_OP_COUNTER.fetch_add(1, Ordering::SeqCst);
                                break;
                            },
                            _ => panic!("Unexpected value in repeat_ref.")
                        }
                    }
                },
                Scalar::StopToken(st_in) => {
                    let all_stop_tokens = ref_data.iter().map(|x| matches!(x, Scalar::StopToken(_))).all(|x| x);

                    match (all_stop_tokens, ref_data[0]) {
                        (true, Scalar::StopToken(st_ref)) => {
                            if st_in + 1 == st_ref {
                                PCU_META_OP_COUNTER.fetch_add(1, Ordering::SeqCst);
                                let data = PCUData{data: vec![Scalar::StopToken(st_ref)]};
                                sendall![outputs, data, mngr];
                                input.advance(&mngr).await;
                                ref_input.advance(&mngr).await;
                            } else {
                                panic!("Incorrect combination of StopTokens in RepeatRef.")
                            }
                        },
                        _ => panic!("Unexpected value in repeat_ref {}: Input ST: {} Ref: {:?}.", id, st_in, ref_data)
                    }
                },
                _ => panic!("Unexpected value in repeat_ref.")
            }
        }
    }

    async fn repeat_static(id: usize, mut input: pipeline_fifo::Receiver<PCUData>, mut output: Vec<pipeline_fifo::Sender<PCUData>>, count: usize) {
        println!("Repeat_static {}: Count: {}", id, count);
        let mngr = TimeManager::default();

        loop {
            let cur_in = input.peek(&mngr).await;
            println!("Repeat_static {}: Cur_in: {:?}", id, cur_in);

            if cur_in.is_none() {
                println!("Repeat_static {}: No input at {}", id, mngr.tick().time());
                return;
            }
            
            let in_data = cur_in.unwrap().data.clone();
            assert! (in_data.len() == 1);
            let in_data = in_data[0];
            
            match in_data {
                Scalar::I32(_) | Scalar::FP32(_) | Scalar::Bit(_) | Scalar::Ref(_) => {
                    for _ in 0..count {
                        let data = PCUData{data: vec![in_data.clone()]};
                        sendall![output, data, mngr];
                    }
                    PCU_META_OP_COUNTER.fetch_add(count as usize, Ordering::SeqCst);
                    input.advance(&mngr).await;
                    let stop = Scalar::StopToken(1);
                    sendall![output, PCUData{ data: vec![stop] }, mngr];
                    PCU_META_OP_COUNTER.fetch_add(1, Ordering::SeqCst);
                },
                Scalar::StopToken(r1) => {
                    PCU_META_OP_COUNTER.fetch_add(1 as usize, Ordering::SeqCst);
                    let data = PCUData{data: vec![Scalar::StopToken(r1 + 1)]};
                    sendall![output, data, mngr];
                    input.advance(&mngr).await;
                },
                a => panic!("Unexpected value in repeat {:?}", a)
            }
        }
    }

    async fn parallelize(
        id: usize, 
        mut input: pipeline_fifo::Receiver<PCUData>,
        mut outputs: Vec<Vec<pipeline_fifo::Sender<PCUData>>>, // Outer: Different parallel channels. Inner: Different simulator outputs
        rank: usize
    ) {
        let mngr = TimeManager::default();

        loop {
            let cur_input = input.peek(&mngr).await;
            
            if cur_input.is_none() {
                println!("Partition {}: No input at {}", id, mngr.tick().time());
                return;
            }

            let cur_input = cur_input.unwrap().data.clone();

            assert!(cur_input.len() == 1);
            let mut cur_input = cur_input[0];
            let mut idx = 0;

            loop {
                match cur_input {
                    Scalar::I32(_) | Scalar::FP32(_) | Scalar::Ref(_) | Scalar::Bit(_) => {
                        let data = PCUData { data: vec![cur_input.clone()] };
                        sendall![outputs[idx], data, mngr];
                        input.advance(&mngr).await;
                        PCU_META_OP_COUNTER.fetch_add(1, Ordering::SeqCst);
                        cur_input = input.peek(&mngr).await.unwrap().data[0].clone();
                    },
                    Scalar::StopToken(r) => {
                        if r < rank {
                            sendall![outputs[idx], ScalarVec { data: vec![cur_input.clone()] }, mngr];
                            input.advance(&mngr).await;
                            PCU_META_OP_COUNTER.fetch_add(1, Ordering::SeqCst);
                        } else if r == rank {
                            sendall![outputs[idx], ScalarVec { data: vec![cur_input.clone()] }, mngr];
                            input.advance(&mngr).await;
                            PCU_META_OP_COUNTER.fetch_add(1, Ordering::SeqCst);
                            idx = (idx + 1) % outputs.len();
                        } else {
                            sendall![outputs[idx], ScalarVec { data: vec![cur_input.clone()] }, mngr];
                            input.advance(&mngr).await;
                            PCU_META_OP_COUNTER.fetch_add(1, Ordering::SeqCst);
                            idx = 0;
                        }
                    },
                    _ => panic!("Unexpected value partition.")
                }
            }
        }
    }
    
    async fn partition(
        id: usize, 
        mut input: pipeline_fifo::Receiver<PCUData>, 
        mut select: pipeline_fifo::Receiver<PCUData>, 
        mut outputs: Vec<Vec<pipeline_fifo::Sender<PCUData>>>,
        rank: usize
    ) {
        let mngr = TimeManager::default();

        loop {
            let cur_input = input.peek(&mngr).await;
            let cur_select = select.peek(&mngr).await;

            if cur_input.is_none() || cur_select.is_none() {
                println!("Partition {}: No input at {}", id, mngr.tick().time());
                return;
            }

            let cur_input = cur_input.unwrap().data.clone();
            let cur_select = cur_select.unwrap().data.clone();

            assert!(cur_input.len() == 1);
            assert!(cur_select.len() == 1);

            let mut cur_input = cur_input[0];
            let cur_select = cur_select[0];

            match cur_select {
                Scalar::I32(o_idx) => {
                    loop {
                        match cur_input {
                            Scalar::I32(_) | Scalar::FP32(_) | Scalar::Ref(_) | Scalar::Bit(_) => {
                                sendall![outputs[o_idx as usize], ScalarVec { data: vec![cur_input.clone()] }, mngr];
                                input.advance(&mngr).await;
                                if rank == 0 {
                                    break;
                                }
                                PCU_META_OP_COUNTER.fetch_add(1, Ordering::SeqCst);
                                cur_input = input.peek(&mngr).await.unwrap().data[0].clone();
                            },
                            Scalar::StopToken(r) => {
                                if r == rank {
                                    input.advance(&mngr).await;
                                    PCU_META_OP_COUNTER.fetch_add(1, Ordering::SeqCst);
                                    break;
                                } else {
                                    PCU_META_OP_COUNTER.fetch_add(1, Ordering::SeqCst);
                                    sendall![outputs[o_idx as usize], ScalarVec { data: vec![cur_input.clone()] }, mngr];
                                    input.advance(&mngr).await;
                                    cur_input = input.peek(&mngr).await.unwrap().data[0].clone();
                                }
                            },
                            _ => panic!("Unexpected value partition.")
                        }
                    }
                },
                Scalar::StopToken(_) => {
                    if let Scalar::StopToken(_) = cur_input {
                        PCU_META_OP_COUNTER.fetch_add(1, Ordering::SeqCst);
                        input.advance(&mngr).await;
                        select.advance(&mngr).await;
                    }
                    panic!("Stop tokens do not match.")
                },
                _ => panic!("Unexpected value in partition.")
            }
            
        }
    }

    async fn reassemble(
        id: usize, 
        _input: Vec<pipeline_fifo::Receiver<PCUData>>,
        _select: pipeline_fifo::Receiver<PCUData>,
        _output: Vec<pipeline_fifo::Sender<PCUData>>) {

        todo! ("How would be properly reassemble a vector? (Node {})", id);
    }

    async fn broadcast(
        id: usize,
        mut input: pipeline_fifo::Receiver<PCUData>,
        mut outputs: Vec<Vec<pipeline_fifo::Sender<PCUData>>>,
    ) {
        let mngr = TimeManager::default();

        loop {
            let cur_in = input.peek_once(&mngr).await;

            if cur_in.is_none() {
                println!("Broadcast {}: No input at {}.", id, mngr.tick().time());
                return;
            }
            
            for output in outputs.iter_mut() {
                sendall![output, cur_in.as_ref().unwrap(), mngr];
            }
            input.advance(&mngr).await;
        }
    }

    async fn reshape(
        id: usize, 
        mut input: pipeline_fifo::Receiver<PCUData>,
        mut output: Vec<pipeline_fifo::Sender<PCUData>>, 
        split_dims: Vec<usize>,
        chunk_sizes: Vec<usize>,
        pad_val: Option<PCUData> // If the splitted dimension is not a multiple of the chunk size,
    )   {
        let mngr = TimeManager::default();
        let mut counters = vec![0; split_dims.len()];

        loop {
            let cur_in = input.peek_once(&mngr).await;
            if cur_in.is_none() {
            println!("Reshape {}: No input at {}", id, mngr.tick().time());
            return;
            }

            let cur_in = cur_in.unwrap().data;

            for elem in cur_in {
            match elem {
                Scalar::I32(_) | Scalar::FP32(_) | Scalar::Bit(_) | Scalar::Ref(_) => {
                counters[0] += 1;

                if counters[0] == chunk_sizes[0] {
                    counters[0] = 0;
                    let stop_token = Scalar::StopToken(1);
                    sendall![output, ScalarVec { data: vec![stop_token] }, mngr];
                }
                }
                Scalar::StopToken(level) => {
                let level_idx = split_dims.iter().position(|&dim| dim == level);

                if let Some(idx) = level_idx {
                    counters[idx] += 1;

                    let stop_token = Scalar::StopToken(level + idx);
                    sendall![output, ScalarVec { data: vec![stop_token] }, mngr];

                    if counters[idx] == chunk_sizes[idx] {
                    counters[idx] = 0;
                    let next_stop_token = Scalar::StopToken(level + idx + 1);
                    sendall![output, ScalarVec { data: vec![next_stop_token] }, mngr];
                    }
                } else {
                    let offset = split_dims.iter().filter(|&&dim| dim < level).count();

                    if let Some(pad_val) = &pad_val {
                    if offset > 0 && counters[offset - 1] != 0 {
                        let pad_count = chunk_sizes[offset - 1] - counters[offset - 1];
                        for _ in 0..pad_count {
                        sendall![output, pad_val.clone(), mngr];
                        }
                        counters[offset - 1] = 0;
                        let padded_stop_token = Scalar::StopToken(level + offset - 1);
                        sendall![output, ScalarVec { data: vec![padded_stop_token] }, mngr];
                    }
                    }

                    let adjusted_stop_token = Scalar::StopToken(level + offset);
                    sendall![output, ScalarVec { data: vec![adjusted_stop_token] }, mngr];
                }
                }
                _ => panic!("Unexpected value in reshape."),
            }
            }

            input.advance(&mngr).await;
        }
    }

    async fn promote(
        id: usize,
        mut input: pipeline_fifo::Receiver<PCUData>,
        mut output: Vec<pipeline_fifo::Sender<PCUData>>,
        rank: usize
    ) {
        let mngr = TimeManager::default();

        loop {
            let cur_in = input.peek_once(&mngr).await;
            
            if cur_in.is_none() {
                println!("Promote {id}: No input at {}", mngr.tick().time());
                return;
            }

            PCU_META_OP_COUNTER.fetch_add(1, Ordering::SeqCst);
            let cur_in = cur_in.unwrap().data;
            assert!(cur_in.len() == 1);

            match cur_in[0] {
                Scalar::I32(_) | Scalar::FP32(_) | Scalar::Bit (_) | Scalar::Ref(_) => {
                    if rank == 0 {
                        sendall![output, PCUData {data: cur_in.clone()}, mngr];
                        sendall![output, ScalarVec { data: vec![Scalar::StopToken(1)] }, mngr];
                    } else {
                        sendall![output, PCUData{data: cur_in.clone()}, mngr];
                    }
                },
                Scalar::StopToken(s) => {
                    if s == rank {
                        sendall![output, PCUData{data: vec![Scalar::StopToken(s)]}, mngr];
                        sendall![output, PCUData{data: vec![Scalar::StopToken(s + 1)]}, mngr];
                    } else {
                        sendall![output, PCUData{data: vec![Scalar::StopToken(s + 1)]}, mngr];
                    }
                },
                _ => panic!("Unexpected value in promote.")
            }
            input.advance(&mngr).await;
        }
    }
    
    async fn flatten(
        id: usize, 
        mut input: pipeline_fifo::Receiver<PCUData>,
        mut outputs: Vec<pipeline_fifo::Sender<PCUData>>, 
        dims: Vec<usize>) {
        assert!(dims.len() == 1, "Flatten currently only supports one dimension.");
        let mngr = TimeManager::default();

        loop {
            let cur_in = input.peek_once(&mngr).await;
            if cur_in.is_none() {
                println!("Flatten {id}: No input at {}", mngr.tick().time());
                return;
            }

            let cur_in_data = cur_in.as_ref().unwrap().data.clone();
            assert!(cur_in_data.len() == 1);

            let all_scalar = cur_in_data.iter().all(|x| matches!(x, Scalar::I32(_) | Scalar::FP32(_) | Scalar::Bit(_) | Scalar::Ref(_)));
            let all_stop_token = cur_in_data.iter().all(|x| matches!(x, Scalar::StopToken(_)));
            
            if all_scalar {
                sendall![outputs, PCUData{ data: cur_in_data.clone() }, mngr];
            } else {
                assert!(all_stop_token);
                assert!(cur_in_data.len() == 1);
                let st_rank = if let Scalar::StopToken(r) = cur_in_data[0] {
                    r
                } else { panic!("Internal error."); };

                if st_rank == dims[0] {
                    // Just don't do anything lol
                } else {
                    sendall![outputs, PCUData{data: vec![Scalar::StopToken(st_rank - 1)]}, mngr];
                }
            }

            input.advance(&mngr).await;
            PCU_META_OP_COUNTER.fetch_add(1, Ordering::SeqCst);
            mngr.incr_cycles(1);
        }
    }

    async fn passthrough(
        id: usize, 
        mut input: pipeline_fifo::Receiver<PCUData>,
        mut output: Vec<pipeline_fifo::Sender<PCUData>>
    ) {
        let mngr = TimeManager::default();

        loop {
            let cur_in = input.peek_once(&mngr).await;
            if cur_in.is_none() {
                println!("Passthrough {id}: No input at {}", mngr.tick().time());
                return;
            }

            let cur_in = cur_in.unwrap().data;
            sendall![output, PCUData { data: cur_in.clone() }, mngr];
            input.advance(&mngr).await;
        }
    }

    async fn scan(
        id: usize, 
        mut input: Vec<pipeline_fifo::Receiver<PCUData>>, 
        mut output: Vec<pipeline_fifo::Sender<PCUData>>, 
        op: ALUOp, 
        init: Option<Scalar>, 
        rank: usize
    ) {
        let mngr = TimeManager::default();
        assert_eq!(input.len(), 1, "Scan currently only supports one input.");
        let mut input = input.remove(0);
        
        let mut scan_fp_op_counter = 0;
        let mut scan_total_cycles = 0;

        let mut acc = init.clone();

        loop {
            let cur_in = input.peek_once(&mngr).await;
            if cur_in.is_none() {
                println!("Scan {}: No input at {}", id, mngr.tick().time());
                println!("Scan {}: FP OPs: {}. Total Cycles: {}", id, scan_fp_op_counter, scan_total_cycles);
                return;
            }
            scan_total_cycles += 1;

            let cur_in = cur_in.unwrap().data;

            let input_is_number = cur_in.iter().map(|x| matches!(x, Scalar::I32(_) | Scalar::FP32(_))).all(|x| x);
            let input_is_st = cur_in.iter().map(|x| matches!(x, Scalar::StopToken(_))).all(|x| x);

            if input_is_number {
                cur_in.iter().for_each(|x| {
                    if acc.is_none() {
                        acc = Some(x.clone());
                        todo!("This implementation still seems wrong to me.")
                    } else {
                        acc = Some(op.apply(&[&acc.unwrap(), x]).unwrap());
                    }
                    if op.is_floating_point_op() {
                        scan_fp_op_counter += 1;
                        PCU_FP_OP_COUNTER.fetch_add(1, Ordering::SeqCst);
                    }
                });
                input.advance(&mngr).await;
            } else if input_is_st {
                let st_rank = if let Scalar::StopToken(r) = cur_in[0] {
                    r
                } else { panic!("Internal error."); };
                
                sendall![output, PCUData { data: vec![Scalar::StopToken(st_rank)] }, mngr];
                if st_rank >= rank {
                    acc = init;
                }

                input.advance(&mngr).await;
            } else {
                panic!("Invalid input!");
            }
        }
    }

    async fn run_tokio(&mut self) {
        // Inputs_per_stage[stage][port] = number of reads from this stage of specific port
        // Outputs_per_stage[stage][port] = number of writes from this stage to specific port (0 or one)

        let inputs_per_stage: Vec<HashMap<usize, usize>> = self.rt_config.stage_configs.iter().map(|s| 
            s.op.get_reads().into_iter()
            .fold(HashMap::new(), |mut counts, port| {
                *counts.entry(port).or_insert(0) += 1;
                counts
            })
        ).collect::<Vec<_>>();

        let outputs_per_stage: Vec<HashMap<usize, usize>> = self.rt_config.stage_configs.iter().map(|s|
            s.op.get_writes().into_iter()
            .fold(HashMap::new(), |mut counts, port| {
                *counts.entry(port).or_insert(0) += 1;
                counts
            })
        ).collect::<Vec<_>>();

        type StageId = usize;
        type PortId = usize;
        
        let mut upcoming_uses: HashMap<(StageId, PortId), usize> = HashMap::new();
        let mut number_of_senders :HashMap<(StageId, PortId), usize> = HashMap::new();

        // 1. Find required fan-out. We walk backwards and collect reads for each
        // channel. Writes to the channel kill the number of reads. 
        (0..self.hw_config.num_register_sets).for_each(|port| {
            if self.rt_config.enqueue_to_outputs.contains(&port) {
                upcoming_uses.insert((self.rt_config.stage_configs.len(), port), 1);
                number_of_senders.insert((self.rt_config.stage_configs.len(), port), 1);
            }
        });

        self
            .rt_config
            .stage_configs
            .iter()
            .zip(inputs_per_stage.iter())
            .zip(outputs_per_stage.iter())
            .enumerate()
            .rev()
            .for_each(|(stage_idx, ((_stage, inputs), outputs))| {
            (0..self.hw_config.num_register_sets).rev().for_each(|port| {
                let reads_this_stage = *inputs.get(&port).unwrap_or(&0);
                let reads_next_stages = *upcoming_uses.get(&(stage_idx + 1, port)).unwrap_or(&0);
                let write_this_stage = outputs.get(&port).unwrap_or(&0) > &0;

                let (upcoming_uses_here, number_of_senders_here) = if write_this_stage { // If we're writing in this stage, just use uses ot this stage
                    (reads_this_stage, reads_this_stage)
                } else {
                    (reads_next_stages + reads_this_stage, reads_this_stage + (if reads_next_stages > 0 {1} else {0})) // Otherwise, sum uses over this and later stages
                };
                upcoming_uses.insert((stage_idx, port), upcoming_uses_here);
                number_of_senders.insert((stage_idx, port), number_of_senders_here);
            })
        });
        // Now we know, for each port, how many senders we need to create
        // We have to create a passthrough if writes_this_stage == 0. 
        // Otherwise, we create the node with number_of_senders outputs.
        
        // 1. Convert all channels to Tokio channels 
        let mut dam_to_tokio_threads = Vec::new();
        let mut dam_to_tokio_channels: HashMap<usize, Vec<_>> = HashMap::new();
        
        self.rt_config.dequeue_from_inputs.clone().iter().sorted().for_each(|i| {
            let mut snds = Vec::new();
            let mut rcvs = Vec::new();
            for _ in 0..*number_of_senders.get(&(0, *i)).unwrap() {
                let (snd, rcv) = pipeline_fifo::channel();
                snds.push(snd);
                rcvs.push(rcv);
            }

            dam_to_tokio_channels.insert(*i, rcvs);
            dam_to_tokio_threads.push(
                tokio::spawn(
                    PCU::input_to_tokio(
                        self.pcu_id,
                        self.time.clone(),
                        self.rt_data.input.remove(0),
                        snds)
                    )
                );
        });

        // Construct stage_senders and stage_receivers for all stages. 
        let mut receivers: Vec<HashMap<usize, Vec<pipeline_fifo::Receiver<ScalarVec>>>> = Vec::new(); // Receivers into stage i
        let mut senders = Vec::new(); // Senders from stage i to stage i+1

        receivers.push(dam_to_tokio_channels);


        let mut new_receivers = Vec::new();
        number_of_senders
            .iter()
            .filter(|((stage_idx, _), _)| stage_idx > &0) // The input senders/receivers are already created.
            .for_each(|((stage_idx, port), num_senders)| {
            while new_receivers.len() <= *stage_idx-1 {
                new_receivers.push(HashMap::new());
            }

            while senders.len() <= *stage_idx-1 {
                senders.push(HashMap::new());
            }

            if new_receivers[*stage_idx-1].get(port).is_none() {
                new_receivers[*stage_idx-1].insert(*port, Vec::new());
            }

            if senders[*stage_idx-1].get(port).is_none() {
                senders[*stage_idx-1].insert(*port, Vec::new());
            }

            (0..*num_senders).for_each(|_| {
                // Create a new channel for each sender
                // and receiver. 
                let (snd, rcv) = pipeline_fifo::channel();
                senders[*stage_idx-1].get_mut(port).unwrap().push(snd);
                new_receivers[*stage_idx-1].get_mut(port).unwrap().push(rcv);
            });
        });
        receivers.append(&mut new_receivers);

        /*
        let mut string = format!("HwCfg {:#?}, RtCfg {:#?}", self.hw_config, self.rt_config);

        receivers.iter().enumerate().for_each(|(stage_id, stage)| {
            stage.iter().for_each(|(k, v)| {
            string += format!("\nStage {}: Port {}: Receivers: {}\n", stage_id, k, v.len()).as_str();
            });
        });
        senders.iter().enumerate().for_each(|(stage_id, stage)| {
            stage.iter().for_each(|(k, v)| {
            string += format!("\nStage {}: Port {}: Senders: {}\n", stage_id, k, v.len()).as_str();
            });
        });

        println!("{}", string);
         */

        let mut stages = Vec::new();
        // Construct the stages.
        for (stage_id, stage_config) in self.rt_config.stage_configs.iter().enumerate() {
            let inputs = &mut receivers[stage_id];
            let outputs = &mut senders[stage_id];

            macro_rules! get_input {
                ($i:expr) => {
                    if let Some(el) = inputs.get_mut(&$i) {
                        if el.is_empty() {
                            panic!("Jesus christ, this input does not exist! Stage {}: idx {} for PCU {:#?}, {:#?}", stage_id, $i, self.hw_config, self.rt_config);
                        }
                        el.remove(0)
                    } else {
                        panic!("No input for stage {}: idx {}", stage_id, $i);
                    }
                };
            }

            macro_rules! get_outputs {
                ($i:expr) => {
                    if let Some(o) = outputs.remove(&$i) {
                        o
                    } else {
                        panic!("No output for stage {}: idx {}", stage_id, $i);
                    }
                };
            }

            let stage = match stage_config.op.clone() {
                super::stage::StageRtOp::ACCUMULATE(aluop, aluinput, output, rank) => {
                                tokio::spawn(PCU::accumulate(
                                    self.pcu_id,
                                    aluinput.into_iter()
                                    .flat_map(|i| match i {
                                        super::stage::ALUInput::PREV(i) => Some(i),
                                        super::stage::ALUInput::CONSTANT(_) => None,
                                        _ => todo!()
                                    })
                                    .map(|i| get_input!(i.clone())).collect(),
                                    get_outputs!(output),
                                    aluop,
                                    rank
                                ))
                            },
                super::stage::StageRtOp::BROADCAST(input, outputs) => {
                                tokio::spawn(PCU::broadcast(
                                    self.pcu_id,
                                    get_input!(input),
                                    outputs.iter().map(|o| {get_outputs!(*o)}).collect::<Vec<_>>()
                                ))
                            }
                super::stage::StageRtOp::CONCAT(input_a, input_b, output, rank) => {
                                tokio::spawn(PCU::concat(
                                    self.pcu_id,
                                    get_input!(input_a),
                                    get_input!(input_b),
                                    get_outputs!(output),
                                    rank
                                ))
                            }
                super::stage::StageRtOp::ENUMERATE(input_a, outputs, rank) => {
                                tokio::spawn(PCU::enumerate(
                                    self.pcu_id,
                                    get_input!(input_a),
                                    get_outputs!(outputs[0]),
                                    get_outputs!(outputs[1]),
                                    rank
                                ))
                }
                super::stage::StageRtOp::FLATTEN(in_a, out, rank) => {
                                tokio::spawn(PCU::flatten(
                                    self.pcu_id,
                                    get_input!(in_a),
                                    get_outputs!(out),
                                    rank
                                ))
                            }
                super::stage::StageRtOp::FLATMAP(fn_out, flatmap_out, rank) => {
                                tokio::spawn(PCU::flatmap_tail(
                                    self.pcu_id,
                                    get_input!(fn_out),
                                    get_outputs!(flatmap_out),
                                    rank
                                ))
                            }
                super::stage::StageRtOp::MAP(aluop, vec, output) => {
                                let required_inputs = vec.iter().flat_map(|i| match i {
                                    super::stage::ALUInput::PREV(i) => Some(*i),
                                    super::stage::ALUInput::CONSTANT(_c) => None,
                                    _ => todo!()
                                }).sorted().collect::<Vec<_>>();
                                tokio::spawn(
                                    PCU::map(
                                        self.pcu_id,
                                        required_inputs.iter().map(|i| get_input!(*i)).collect::<Vec<_>>(),
                                        get_outputs!(output),
                                        aluop,
                                        vec
                                    )
                                )
                            },
                super::stage::StageRtOp::REPEAT_N(in_a_idx, in_b_idx, out_idx) => {
                                tokio::spawn(PCU::repeat(
                                    self.pcu_id,
                                    get_input!(in_a_idx),
                                    get_input!(in_b_idx),
                                    get_outputs!(out_idx)
                                ))
                            },
                super::stage::StageRtOp::REPEAT_REF(in_a_idx, in_b_idx, out_idx) => {
                    println!("Repeat_ref {}: in_a_idx: {}, in_b_idx: {}, out_idx: {}", self.pcu_id, in_a_idx, in_b_idx, out_idx);
                                tokio::spawn(PCU::repeat_ref(
                                    self.pcu_id,
                                    get_input!(in_a_idx),
                                    get_input!(in_b_idx),
                                    get_outputs!(out_idx)
                                ))
                            },
                super::stage::StageRtOp::PARALLELIZE(in_a, outs, par_dim) => {
                                tokio::spawn(PCU::parallelize(
                                    self.pcu_id,
                                    get_input!(in_a),
                                    outs.iter().map(|o| get_outputs!(*o)).collect(),
                                    par_dim
                                ))
                            },
                super::stage::StageRtOp::PARTITION(in_a, sel, out) => {
                                tokio::spawn(PCU::partition(
                                    self.pcu_id,
                                    get_input!(in_a),
                                    get_input!(sel),
                                    out.iter().map(|o| get_outputs!(o)).collect(),
                                    0
                                ))
                            },
                super::stage::StageRtOp::PROMOTE(in_a, out, rank) => {
                                tokio::spawn(PCU::promote(
                                    self.pcu_id,
                                    get_input!(in_a),
                                    get_outputs!(out),
                                    rank
                                ))
                            },
                super::stage::StageRtOp::REPEAT_STATIC(input, out, count) => {
                            let ret = tokio::spawn(PCU::repeat_static(
                                    self.pcu_id,
                                    get_input!(input),
                                    get_outputs!(out),
                                    count
                                ));
                            ret
                            },
                super::stage::StageRtOp::RESHAPE(in_a_idx, out_idx, vec, vec1, scalar_vec) => {
                                tokio::spawn(PCU::reshape(
                                    self.pcu_id,
                                    get_input!(in_a_idx),
                                    get_outputs!(out_idx),
                                    vec,
                                    vec1,
                                    scalar_vec
                                ))
                            },
                super::stage::StageRtOp::REASSEMBLE(in_a, sel, out) => {
                                tokio::spawn(PCU::reassemble(
                                    self.pcu_id,
                                    in_a.iter().map(|i| get_input!(*i)).collect(),
                                    get_input!(sel),
                                    get_outputs!(out)
                                ))
                            },
                super::stage::StageRtOp::SCAN(aluop, aluinputs, output, scalar_vec, rank) => {
                    tokio::spawn(PCU::scan(
                        self.pcu_id,
                        aluinputs.iter()
                        .map(|i| match i {
                            super::stage::ALUInput::PREV(i) => i,
                            _ => todo!()
                        })
                        .map(|i| get_input!(*i)).collect(),
                        get_outputs!(output),
                        aluop, 
                        scalar_vec.iter().map(|el| *el.data.first().unwrap()).next(),
                        rank
                    ))
                },
            };
            stages.push(stage);
        }

        let receivers_len = receivers.len();
        // Wherever a passthrough is left, construct it
        for (i, receivers_of_stage) in receivers.iter_mut().take(receivers_len - 2).enumerate() {
            for (j, receivers_of_port) in receivers_of_stage.into_iter() {
                assert!(receivers_of_port.len() <= 1, "More than one leftover receiver for stage {i} port {j}");
                if receivers_of_port.len() == 1 {
                    let senders = senders[i].remove(&j).unwrap_or_else(|| 
                        panic!("No senders, but receivers ({} pieces) left for stage {i} port {j} in pcu {} (hwcfg) {:#?}, (swcfg) {:#?}", 1, self.pcu_id, self.hw_config, self.rt_config)
                    );
                    let rcv = receivers_of_port.remove(0);

                    stages.push(tokio::spawn(PCU::passthrough(self.pcu_id,rcv, senders)))
                }
            }
        }

        // The leftover receivers have to match the number of enqueue ports.
        self.rt_config.enqueue_to_outputs.iter().for_each(|o_idx| {
            let receivers_last_stage = receivers.last_mut().unwrap();

            let total_receivers: usize = receivers_last_stage.values().map(|v| v.len()).sum();
            let mut debug_info = String::new();
            debug_info.push_str(&format!("Total number of receivers: {}\n", total_receivers));
            for (port, receivers) in receivers_last_stage.iter() {
                debug_info.push_str(&format!("Port: {}, Receivers: {}\n", port, receivers.len()));
            }
            assert!(total_receivers == self.rt_config.enqueue_to_outputs.len(), "Wrong number of receivers left for stage {} in pcu {} (hwcfg) {:#?}, (swcfg) {:#?}", receivers_len - 1, self.pcu_id, self.hw_config, self.rt_config);

            assert!(receivers_last_stage.get(o_idx).unwrap().len() == 1, "Wrong number of receivers left for stage {} port {} in pcu {} (hwcfg) {:#?}, (swcfg) {:#?}", receivers_len - 1, o_idx, self.pcu_id, self.hw_config, self.rt_config);
        });

        for i in self.rt_config.enqueue_to_outputs.iter() {
            let this_receivers = receivers.last_mut().unwrap_or_else(|| 
                panic!("Couldnt attach output {:?} for PCU with config {:?}.", i, self.rt_config)
            );

            let thread = tokio::spawn(
                PCU::output_to_dam(
                    self.pcu_id,
                    self.time.clone(), 
                    this_receivers.get_mut(&i).unwrap().remove(0), 
                    self.rt_data.output.remove(0)
                )
            );

            stages.push(thread);
        }
        let _ = join_all(stages).await;
    }
}

impl Context for PCU {
    fn run(&mut self) {
        let rt = Builder::new_multi_thread()
            .worker_threads(1)
            .thread_stack_size(3 * 1024 * 1024)
            .build()
            .expect("Failed to create Tokio runtime in PCU");

        rt.block_on(self.run_tokio());
    }
}

#[cfg(test)]
mod tests {
    use std::collections::HashSet;

    use dam::{simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions}, utility_contexts::{CheckerContext, GeneratorContext, PrinterContext}};

    use crate::hwsim::{hwlib::{stage::{ALUInput, ALUOp, StageHwConfig, StageHwOp, StageRtConfig, StageRtOp}, pcu::PCUData}, scalar::Scalar};

    use super::{HwConfig, RtConfig, PCU};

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

        let pcu = PCU::new(hw_config, rt_config, vec![i0, i1], vec![o0]);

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
        parent.add_child(pcu);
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

        let pcu = PCU::new(hw_config, rt_config, vec![i0], vec![o0]);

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
        parent.add_child(pcu);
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

        let pcu = PCU::new(hw_config, rt_config, vec![i0, i1], vec![o0]);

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
        parent.add_child(pcu);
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