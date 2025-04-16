use std::{collections::{HashMap, HashSet}, sync::{atomic::{AtomicUsize, Ordering}, Arc, Mutex}, vec};

use dam::{channel::{ChannelElement, ChannelID, Receiver, Sender}, context::Context, dam_macros::context_macro, structures::TimeManager};
use futures::future::join_all;
use tokio::{runtime::Builder, task::JoinHandle};

use crate::hwsim::{scalar::Scalar, types};

use types::ScalarVec;

use super::{pipeline_fifo, stage::{ALUOp, StageHwConfig, StageRtConfig}};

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

use std::sync::LazyLock;

pub(crate) static CHANNEL_MAP: LazyLock<Arc<Mutex<HashMap<ChannelID, usize>>>> = LazyLock::new(|| Arc::new(Mutex::new(HashMap::new())));

impl PCU {
    pub fn new(hw_cfg: HwConfig, rt_cfg: RtConfig, input: Vec<Receiver<PCUData>>, output: Vec<Sender<PCUData>>) -> PCU {
        // PCU::verify_config(&hw_cfg, &rt_cfg); // TODO!

        let rt_data = PCURuntimeData {
            input: input,
            output: output
        };

        let pcu = PCU {
            hw_config: hw_cfg,
            rt_config: rt_cfg,
            rt_data: rt_data,
            context_info: Default::default(),
            pcu_id: PCU_ID_COUNTER.fetch_add(1, Ordering::SeqCst)
        };
        pcu.rt_data.input .iter().for_each(|i| i.attach_receiver(&pcu));
        pcu.rt_data.output.iter().for_each(|i| i.attach_sender(&pcu));

        pcu
    }

    async fn input_to_tokio(id: usize, tm: TimeManager, input: dam::channel::Receiver<PCUData>, mut output: pipeline_fifo::Sender<PCUData>) {
        let tokio_mngr = TimeManager::default();

        let mut inputs_processed = 0;

        while let Ok(ChannelElement { time: t, data }) = input.dequeue(&tm) {
            inputs_processed += 1;
            tokio_mngr.advance(t);
            output.send(data, &tokio_mngr, 0).await.unwrap_or_else(
                |_| {
                    println!("Failed to send data to PCU {}.", id);
                    CHANNEL_MAP.lock().unwrap().insert(input.id(), inputs_processed);
                    return;
                }
            );
        }

        CHANNEL_MAP.lock().unwrap().insert(input.id(), inputs_processed);
    }

    async fn output_to_dam(tm: TimeManager, mut input: pipeline_fifo::Receiver<PCUData>, output: dam::channel::Sender<PCUData>) {
        let tokio_mngr = TimeManager::default();

        loop {
            let pk_input = input.peek_once(&tokio_mngr).await;
            match pk_input {
                Some(v) => {
                    output.enqueue(&tm, ChannelElement::new(tokio_mngr.tick(), v)).unwrap();
                    input.advance(&tokio_mngr).await;
                },
                None => return,
            }
        }
    }

    async fn accumulate(id: usize, mut input: Vec<pipeline_fifo::Receiver<PCUData>>, mut output: pipeline_fifo::Sender<PCUData>, op: ALUOp, rank: usize) {
        let mngr = TimeManager::default();
        assert_eq!(input.len(), 1, "Accumulate currently only supports one input.");
        let mut input = input.remove(0);
        
        let mut acc_fp_op_counter = 0;
        let mut acc_total_cycles = 0;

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
            _ => todo!(),
        };

        let mut acc = init;

        loop {
            let cur_in = input.peek_once(&mngr).await;
            if cur_in.is_none() {
                println!("Accumulate {}: No input.", id);
                println!("Accumulate {}: FP OPs: {}. Total Cycles: {}", id, acc_fp_op_counter, acc_total_cycles);
                return;
            }
            acc_total_cycles += 1;

            let cur_in = cur_in.unwrap().data;

            let input_is_number = cur_in.iter().map(|x| matches!(x, Scalar::I32(_) | Scalar::FP32(_))).all(|x| x);
            let input_is_st = cur_in.iter().map(|x| matches!(x, Scalar::StopToken(_))).all(|x| x);

            if input_is_number {
                cur_in.iter().for_each(|x| {
                    acc = op.apply(&[&acc, x]);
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
                    output.send(ScalarVec { data: vec![acc] }, &mngr, 1).await.unwrap();
                    acc = init;
                    input.advance(&mngr).await;
                } else if st_rank > rank {
                    output.send( ScalarVec { data: vec![Scalar::StopToken(st_rank - rank)]}, &mngr, 1).await.unwrap();
                    input.advance(&mngr).await;
                } else {
                    input.advance(&mngr).await;
                }
            } else {
                panic!("Invalid input!");
            }
        }
    }

    async fn concat(mut input_a: pipeline_fifo::Receiver<PCUData>, mut input_b: pipeline_fifo::Receiver<PCUData>, mut output: pipeline_fifo::Sender<PCUData>, rank: usize) {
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
                        output.send(tk, &mngr, 1).await.unwrap();
                    } 
                    
                    else if all_stop_tokens {
                        let st_rank = if let Scalar::StopToken(r) = tk.data[0] {
                            r
                        } else { panic!(); };

                        if st_rank == rank {
                            if let State::Right = state {
                                output.send(PCUData { data: vec![Scalar::StopToken(rank)] }, &mngr, 1).await.unwrap();
                            }
                            state = state.next();
                        } else {
                            output.send(PCUData { data: vec![Scalar::StopToken(rank)] }, &mngr, 1).await.unwrap();
                        }
                    }

                    cur_input.advance(&mngr).await;
                    PCU_META_OP_COUNTER.fetch_add(1, Ordering::SeqCst);
                    mngr.incr_cycles(1);
                },
                None => {
                    println!("Concat: No input.");
                    return;
                }
            }            
        }
    }

    async fn map(mut input: Vec<pipeline_fifo::Receiver<PCUData>>, mut output: pipeline_fifo::Sender<PCUData>, op: ALUOp) {
        let mngr = TimeManager::default();

        loop {
            let mut cur_in = Vec::new();
            for i in input.iter_mut() {
                let el_in = i.peek_once(&mngr).await;
                if el_in.is_none() {
                    println!("Map: No input.");
                    return;
                }
                cur_in.push(el_in.unwrap().data);
            }

            // If all elements in cur_in are Scalars, run the computation 
            let all_scalars = cur_in.iter().all(|x| x.iter().all(|y| matches!(y, Scalar::I32(_) | Scalar::FP32(_) | Scalar::Bit(_) | Scalar::Ref(_))));
            let all_stop_tokens = cur_in.iter().all(|x| x.iter().all(|y| matches!(y, Scalar::StopToken(_))));
            
            if all_scalars {
                let return_val = op.apply_simd(cur_in);
                if op.is_floating_point_op() {
                    PCU_FP_OP_COUNTER.fetch_add(return_val.len(), Ordering::SeqCst);
                }
                output.send(ScalarVec { data: return_val }, &mngr, op.delay()).await.unwrap();
            
            } else if all_stop_tokens {
                let rank = if let Scalar::StopToken(r) = cur_in[0][0] {
                    r
                } else { panic!(); };

                let same_rank = cur_in.iter().all(|x| x.iter().all(|y| matches!(y, Scalar::StopToken(_rank))));

                if same_rank {
                    output.send(PCUData { data: vec![Scalar::StopToken(rank)] }, &mngr, op.delay()).await.unwrap();                    
                }
            } else {
                panic!("Invalid input!");
            }
            for i in input.iter_mut() {
                i.advance(&mngr).await;
            }
        }
    }

    // As the header of flatmap in hop does absolutely nothing, 
    // We only need to map the tail to the PCU.
    async fn flatmap_tail(
        mut fn_rcv: pipeline_fifo::Receiver<PCUData>,
        mut out_stream: pipeline_fifo::Sender<PCUData>,
        rank: usize
    ) {
        let mngr = TimeManager::default();

        loop {
            let cur_fn = fn_rcv.peek_once(&mngr).await;
            if cur_fn.is_none() {
                println!("Flatmap: No input.");
                return;
            }

            PCU_META_OP_COUNTER.fetch_add(1, Ordering::SeqCst);

            let cur_fn = cur_fn.unwrap().data;
            assert!(cur_fn.len() == 1);

            match cur_fn[0] {
                Scalar::I32(_) | Scalar::FP32(_) | Scalar::Bit(_) | Scalar::Ref(_) => {
                    out_stream.send(PCUData{data: cur_fn}, &mngr, 1).await.unwrap();
                },
                Scalar::StopToken(r) => {
                    if r > rank {
                        out_stream.send(PCUData{data: vec![Scalar::StopToken(r - 1)]}, &mngr, 1).await.unwrap();
                    } else if r == rank {
                    } else {
                        out_stream.send(PCUData{data: cur_fn}, &mngr, 1).await.unwrap();
                    }
                },
                _ => panic!("Unexpected value in Flatmap.")
            }
            fn_rcv.advance(&mngr).await;
        }
    }

    async fn repeat(mut input: pipeline_fifo::Receiver<PCUData>, mut count: pipeline_fifo::Receiver<PCUData>, mut output: pipeline_fifo::Sender<PCUData>) {
        let mngr = TimeManager::default();

        loop {
            let cur_in = input.peek(&mngr).await;
            let cur_count = count.peek(&mngr).await;

            if cur_in.is_none() || cur_count.is_none() {
                println!("Repeat: No input.");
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
                        output.send(PCUData{data: vec![in_data.clone()]}, &mngr, 1).await.unwrap();
                    }
                    PCU_META_OP_COUNTER.fetch_add(cnt as usize, Ordering::SeqCst);
                    input.advance(&mngr).await;
                    count.advance(&mngr).await;                    
                },
                (Scalar::StopToken(r1), Scalar::StopToken(r2)) => {
                    if r1 == r2 {
                        PCU_META_OP_COUNTER.fetch_add(1 as usize, Ordering::SeqCst);
                        output.send(PCUData{data: vec![Scalar::StopToken(r1 + 1)]}, &mngr, 1).await.unwrap();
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

    async fn repeat_ref(id: usize, mut input: pipeline_fifo::Receiver<PCUData>, mut ref_input: pipeline_fifo::Receiver<PCUData>, mut output: pipeline_fifo::Sender<PCUData>) {
        // Current assumption: Input is SIMD1, ref_input and output have same SIMD width
        let mngr = TimeManager::default();

        loop {
            let cur_in = input.peek(&mngr).await;
            let cur_ref = ref_input.peek(&mngr).await;

            if cur_in.is_none() || cur_ref.is_none() {
                println!("Repeat_ref: No input on PCU {}: in: {:?}, ref_in: {:?}", id, cur_in, cur_ref);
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
                                output.send(PCUData{data: vec![in_data.clone(); ref_data.len()]}, &mngr, 1).await.unwrap();
                                PCU_META_OP_COUNTER.fetch_add(ref_data.len(), Ordering::SeqCst);
                                ref_input.advance(&mngr).await;
                            },
                            [Scalar::StopToken(st_ref), ..] => {
                                output.send(PCUData{data: vec![Scalar::StopToken(*st_ref)]}, &mngr, 1).await.unwrap();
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
                                output.send(PCUData{data: vec![Scalar::StopToken(st_ref)]}, &mngr, 1).await.unwrap();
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

    async fn repeat_static(mut input: pipeline_fifo::Receiver<PCUData>, mut output: pipeline_fifo::Sender<PCUData>, count: usize) {
        let mngr = TimeManager::default();

        loop {
            let cur_in = input.peek(&mngr).await;

            if cur_in.is_none() {
                println!("Repeat: No input.");
                return;
            }
            
            let in_data = cur_in.unwrap().data.clone();
            assert! (in_data.len() == 1);
            let in_data = in_data[0];
            
            match in_data {
                Scalar::I32(_) | Scalar::FP32(_) | Scalar::Bit(_) | Scalar::Ref(_) => {
                    for _ in 0..count {
                        output.send(PCUData{data: vec![in_data.clone()]}, &mngr, 1).await.unwrap();
                    }
                    PCU_META_OP_COUNTER.fetch_add(count as usize, Ordering::SeqCst);
                    input.advance(&mngr).await;                
                },
                Scalar::StopToken(r1) => {
                    PCU_META_OP_COUNTER.fetch_add(1 as usize, Ordering::SeqCst);
                    output.send(PCUData{data: vec![Scalar::StopToken(r1 + 1)]}, &mngr, 1).await.unwrap();
                    input.advance(&mngr).await;
                },
                a => panic!("Unexpected value in repeat {:?}", a)
            }
        }
    }

    async fn parallelize(
        mut input: pipeline_fifo::Receiver<PCUData>,
        mut outputs: Vec<pipeline_fifo::Sender<PCUData>>,
        rank: usize
    ) {
        let mngr = TimeManager::default();

        loop {
            let cur_input = input.peek(&mngr).await;
            
            if cur_input.is_none() {
                println!("Partition: No input.");
                return;
            }

            let cur_input = cur_input.unwrap().data.clone();

            assert!(cur_input.len() == 1);
            let mut cur_input = cur_input[0];
            let mut idx = 0;

            loop {
                match cur_input {
                    Scalar::I32(_) | Scalar::FP32(_) | Scalar::Ref(_) | Scalar::Bit(_) => {
                        outputs[idx].send(ScalarVec { data: vec![cur_input.clone()] }, &mngr, 1).await.unwrap();
                        input.advance(&mngr).await;
                        PCU_META_OP_COUNTER.fetch_add(1, Ordering::SeqCst);
                        cur_input = input.peek(&mngr).await.unwrap().data[0].clone();
                    },
                    Scalar::StopToken(r) => {
                        if r < rank {
                            outputs[idx].send(ScalarVec { data: vec![cur_input.clone()] }, &mngr, 1).await.unwrap();
                            input.advance(&mngr).await;
                            PCU_META_OP_COUNTER.fetch_add(1, Ordering::SeqCst);
                        } else if r == rank {
                            outputs[idx].send(ScalarVec { data: vec![cur_input.clone()] }, &mngr, 1).await.unwrap();
                            input.advance(&mngr).await;
                            PCU_META_OP_COUNTER.fetch_add(1, Ordering::SeqCst);
                            idx = (idx + 1) % outputs.len();
                        } else {
                            outputs[idx].send(ScalarVec { data: vec![cur_input.clone()] }, &mngr, 1).await.unwrap();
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
    
    async fn partition(mut input: pipeline_fifo::Receiver<PCUData>, 
        mut select: pipeline_fifo::Receiver<PCUData>, 
        mut output: Vec<pipeline_fifo::Sender<PCUData>>,
        rank: usize
    ) {
        let mngr = TimeManager::default();

        loop {
            let cur_input = input.peek(&mngr).await;
            let cur_select = select.peek(&mngr).await;

            if cur_input.is_none() || cur_select.is_none() {
                println!("Partition: No input.");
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
                                output[o_idx as usize].send(ScalarVec { data: vec![cur_input] }, &mngr, 1).await.unwrap();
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
                                    output[o_idx as usize].send(ScalarVec { data: vec![cur_input] }, &mngr, 1).await.unwrap();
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
        _input: Vec<pipeline_fifo::Receiver<PCUData>>,
        _select: pipeline_fifo::Receiver<PCUData>,
        _output: pipeline_fifo::Sender<PCUData>) {

        todo! ("How would be properly reassemble a vector?")
    }

    async fn broadcast(
        _id: usize,
        mut input: pipeline_fifo::Receiver<PCUData>,
        mut output_0: pipeline_fifo::Sender<PCUData>,
        mut output_1: pipeline_fifo::Sender<PCUData>,
    ) {
        let mngr = TimeManager::default();

        loop {
            let cur_in = input.peek_once(&mngr).await;
            if cur_in.is_none() {
                return;
            }
            
            output_0.send(cur_in.as_ref().unwrap().clone(), &mngr, 1).await.unwrap();
            output_1.send(cur_in.unwrap(), &mngr, 1).await.unwrap();
            input.advance(&mngr).await;
        }
    }

    async fn reshape(
        mut _input: pipeline_fifo::Receiver<PCUData>,
        mut _output: pipeline_fifo::Sender<PCUData>, 
        _split_dims: Vec<usize>,
        _chunk_sizes: Vec<usize>,
        _pad_val: Option<PCUData> // If the splitted dimension is not a multiple of the chunk size,
    )   {
        todo!("Implement reshape.")
    }

    async fn promote(
        id: usize,
        mut input: pipeline_fifo::Receiver<PCUData>,
        mut output: pipeline_fifo::Sender<PCUData>,
        rank: usize
    ) {
        let mngr = TimeManager::default();

        loop {
            let cur_in = input.peek_once(&mngr).await;
            
            if cur_in.is_none() {
                println!("Promote {id}: No input.");
                return;
            } else {
                // println!("Promote {id}: Got input {:?}", cur_in.as_ref().unwrap().data[0]);
            }

            PCU_META_OP_COUNTER.fetch_add(1, Ordering::SeqCst);
            let cur_in = cur_in.unwrap().data;
            assert!(cur_in.len() == 1);

            match cur_in[0] {
                Scalar::I32(_) | Scalar::FP32(_) | Scalar::Bit (_) | Scalar::Ref(_) => {
                    if rank == 0 {
                        output.send(PCUData{data: cur_in}, &mngr, 1).await.unwrap();
                        output.send(PCUData{data: vec![Scalar::StopToken(1)]}, &mngr, 1).await.unwrap();
                    } else {
                        output.send(PCUData{data: cur_in}, &mngr, 1).await.unwrap();
                    }
                },
                Scalar::StopToken(s) => {
                    if s == rank {
                        output.send(PCUData{data: vec![Scalar::StopToken(s)]}, &mngr, 1).await.unwrap();
                        output.send(PCUData{data: vec![Scalar::StopToken(s + 1)]}, &mngr, 1).await.unwrap();
                    } else {
                        output.send(PCUData{data: vec![Scalar::StopToken(s + 1)]}, &mngr, 1).await.unwrap();
                    }
                },
                _ => panic!("Unexpected value in promote.")
            }
            input.advance(&mngr).await;
        }
    }
    
    async fn flatten(
        mut _input: pipeline_fifo::Receiver<PCUData>,
        mut _output: pipeline_fifo::Sender<PCUData>, 
        _dims: Vec<usize>) {
            todo!("Implement flatten.")
    }

    async fn passthrough(
        mut input: pipeline_fifo::Receiver<PCUData>,
        mut output: pipeline_fifo::Sender<PCUData>
    ) {
        let mngr = TimeManager::default();

        loop {
            let cur_in = input.peek_once(&mngr).await;
            if cur_in.is_none() {
                println!("Passthrough: No input.");
                return;
            }

            let cur_in = cur_in.unwrap().data;
            output.send(PCUData{data: cur_in}, &mngr, 1).await.unwrap();
            input.advance(&mngr).await;
        }
    }

    async fn scan(id: usize, mut input: Vec<pipeline_fifo::Receiver<PCUData>>, mut output: pipeline_fifo::Sender<PCUData>, op: ALUOp, init: Option<Scalar>, rank: usize) {
        let mngr = TimeManager::default();
        assert_eq!(input.len(), 1, "Scan currently only supports one input.");
        let mut input = input.remove(0);
        
        let mut scan_fp_op_counter = 0;
        let mut scan_total_cycles = 0;

        let mut acc = init.clone();

        loop {
            let cur_in = input.peek_once(&mngr).await;
            if cur_in.is_none() {
                println!("Accumulate {}: No input.", id);
                println!("Accumulate {}: FP OPs: {}. Total Cycles: {}", id, scan_fp_op_counter, scan_total_cycles);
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
                    } else {
                        acc = Some(op.apply(&[&acc.unwrap(), x]));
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
                
                output.send( ScalarVec { data: vec![Scalar::StopToken(st_rank)]}, &mngr, 1).await.unwrap();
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
        // 1. Convert all channels to Tokio channels 
        let mut dam_to_tokio_threads = Vec::new();
        let mut dam_to_tokio_channels = Vec::new();
        (0..self.hw_config.num_vector_input_ports).for_each(|_| {
            let (snd, rcv) = pipeline_fifo::channel();
            dam_to_tokio_channels.push(rcv);
            dam_to_tokio_threads.push(tokio::spawn(PCU::input_to_tokio(self.pcu_id, self.time.clone(), self.rt_data.input.remove(0), snd)));
        });

        // Determine the required passthrough channels
        /*
         * Okay, this is a little tricky. 
         * Generally, we need to pass through all channels that our operators depend on 
         * or that are required for the output (part of selected_outputs)
         * For this, we do a pass from the back to the front. We look at all outputs 
         * and determine which inputs are required.
         */

        // 2. Create and connect the pipeline stages
        let mut stages: Vec<JoinHandle<()>> = Vec::new();
        let mut stage_signals: Vec<HashMap<usize, pipeline_fifo::Receiver<PCUData>>> = Vec::new();

        stage_signals.push(dam_to_tokio_channels.into_iter().enumerate().map(|(i, c)| (i, c)).collect());

        let insert_passthrough =  |channel: usize, stage_signals: &mut Vec<HashMap<usize, pipeline_fifo::Receiver<ScalarVec>>>| {
            let mut first_passthrough_stage = stage_signals.len();
            while first_passthrough_stage > 1 && !stage_signals[first_passthrough_stage-1].contains_key(&channel) {
                first_passthrough_stage -= 1;
            }

            (first_passthrough_stage..stage_signals.len()).for_each(|i| {
                let (snd, rcv) = pipeline_fifo::channel();
                let input = stage_signals[i-1].remove(&channel).unwrap();    
                tokio::spawn(PCU::passthrough(input, snd));
                stage_signals[i].insert(channel, rcv);
            });
            let idx = stage_signals.len()-1;
            let rv = stage_signals[idx].remove(&channel);
            if rv.is_none() {
                panic!("Channel {} not found in stage_signals[{}]. We were trying to build from rtConfig {:?}", channel, idx, self.rt_config);
            }

            let rv = rv.unwrap();
                
            return rv;
        };

        let get_input = |channel: usize, stage_signals: &mut Vec<HashMap<usize, pipeline_fifo::Receiver<ScalarVec>>>| {
            if stage_signals.last().unwrap().contains_key(&channel) {
                let last_idx = stage_signals.len()-1;
                return stage_signals[last_idx].remove(&channel).unwrap();
            } else {
                return insert_passthrough(channel, stage_signals);
            }
        };

        // TODO: The implementation of map() is not correct, yet 
        for stage_config in self.rt_config.stage_configs.iter() {
            let mut new_signals: HashMap<usize, pipeline_fifo::Receiver<PCUData>> = HashMap::new();

            let stage = match stage_config.op.clone() {
                super::stage::StageRtOp::ACCUMULATE(aluop, aluinput, output, rank) => {
                                let (snd, rcv) = pipeline_fifo::channel();
                                new_signals.insert(output, rcv);
                                tokio::spawn(PCU::accumulate(
                                    self.pcu_id,
                                    aluinput.iter()
                                    .map(|i| match i {
                                        super::stage::ALUInput::PREV(i) => i,
                                        _ => todo!()
                                    })
                                    .map(|i| get_input(*i, &mut stage_signals)).collect(),
                                    snd,
                                    aluop,
                                    rank
                                ))
                            },
                super::stage::StageRtOp::BROADCAST(input, output_0, output_1) => {
                                let (snd_0, rcv_0) = pipeline_fifo::channel();
                                let (snd_1, rcv_1) = pipeline_fifo::channel();

                                new_signals.insert(output_0, rcv_0);
                                new_signals.insert(output_1, rcv_1);

                                tokio::spawn(PCU::broadcast(
                                    self.pcu_id,
                                    get_input(input, &mut stage_signals),
                                    snd_0,
                                    snd_1
                                ))
                            }
                super::stage::StageRtOp::CONCAT(input_a, input_b, output, rank) => {
                                let (snd, rcv) = pipeline_fifo::channel();
                                new_signals.insert(output, rcv);
                                tokio::spawn(PCU::concat(
                                    get_input(input_a, &mut stage_signals),
                                    get_input(input_b, &mut stage_signals),
                                    snd,
                                    rank
                                ))
                            }
                super::stage::StageRtOp::FLATTEN(in_a, out, rank) => {
                                let (snd, rcv) = pipeline_fifo::channel();
                                new_signals.insert(out, rcv);
                                tokio::spawn(PCU::flatten(
                                    get_input(in_a, &mut stage_signals),
                                    snd,
                                    rank
                                ))
                            }
                super::stage::StageRtOp::FLATMAP(fn_out, flatmap_out, rank) => {
                                let (snd, rcv) = pipeline_fifo::channel();
                                new_signals.insert(flatmap_out, rcv);
                                tokio::spawn(PCU::flatmap_tail(
                                    get_input(fn_out, &mut stage_signals),
                                    snd,
                                    rank
                                ))
                            }
                            super::stage::StageRtOp::MAP(aluop, vec, output) => {
                                let (snd, rcv) = pipeline_fifo::channel();
                                new_signals.insert(output, rcv);

                                let required_inputs = vec.into_iter().map(|i| match i {
                                    super::stage::ALUInput::PREV(i) => i,
                                    _ => todo!()
                                });

                                tokio::spawn(
                                    PCU::map(
                                        required_inputs.map(|i| get_input(i, &mut stage_signals)).collect::<Vec<_>>(),
                                        snd,
                                        aluop
                                ))
                            },
                super::stage::StageRtOp::REPEAT_N(in_a_idx, in_b_idx, out_idx) => {
                                let (snd, rcv) = pipeline_fifo::channel();
                                new_signals.insert(out_idx, rcv);
                                tokio::spawn(PCU::repeat(
                                    get_input(in_a_idx, &mut stage_signals),
                                    get_input(in_b_idx, &mut stage_signals),
                                    snd
                                ))
                            },
                super::stage::StageRtOp::REPEAT_REF(in_a_idx, in_b_idx, out_idx) => {
                                let (snd, rcv) = pipeline_fifo::channel();
                                new_signals.insert(out_idx, rcv);
                                tokio::spawn(PCU::repeat_ref(
                                    self.pcu_id,
                                    get_input(in_a_idx, &mut stage_signals),
                                    get_input(in_b_idx, &mut stage_signals),
                                    snd
                                ))
                            },
                super::stage::StageRtOp::PARALLELIZE(in_a, outs, par_dim) => {
                                let mut snds = Vec::new();
                                for i in outs {
                                    let (snd, rcv) = pipeline_fifo::channel();
                                    snds.push(snd);
                                    new_signals.insert(i, rcv);
                                }
                                tokio::spawn(PCU::parallelize(
                                    get_input(in_a, &mut stage_signals),
                                    snds,
                                    par_dim
                                ))
                            },
                super::stage::StageRtOp::PARTITION(in_a, sel, out) => {
                                let mut snds = Vec::new();
                                for i in out {
                                    let (snd, rcv) = pipeline_fifo::channel();
                                    snds.push(snd);
                                    new_signals.insert(i, rcv);
                                }
                                tokio::spawn(PCU::partition(
                                    get_input(in_a, &mut stage_signals),
                                    get_input(sel, &mut stage_signals),
                                    snds,
                                    0
                                ))
                            },
                super::stage::StageRtOp::PROMOTE(in_a, out, rank) => {
                                let (snd, rcv) = pipeline_fifo::channel();
                                new_signals.insert(out, rcv);
                                tokio::spawn(PCU::promote(
                                    self.pcu_id,
                                    get_input(in_a, &mut stage_signals),
                                    snd,
                                    rank
                                ))
                            },
                            super::stage::StageRtOp::REPEAT_STATIC(input, out, count) => {
                                let (snd, rcv) = pipeline_fifo::channel();
                                new_signals.insert(out, rcv);
                                tokio::spawn(PCU::repeat_static(
                                    get_input(input, &mut stage_signals),
                                    snd,
                                    count
                                ))
                            },
                super::stage::StageRtOp::RESHAPE(in_a_idx, out_idx, vec, vec1, scalar_vec) => {
                                let (snd, rcv) = pipeline_fifo::channel();
                                new_signals.insert(out_idx, rcv);
                                tokio::spawn(PCU::reshape(
                                    get_input(in_a_idx, &mut stage_signals),
                                    snd,
                                    vec,
                                    vec1,
                                    scalar_vec
                                ))
                            },
                super::stage::StageRtOp::REASSEMBLE(in_a, sel, out) => {
                                let (snd, rcv) = pipeline_fifo::channel();
                                new_signals.insert(out, rcv);
                                tokio::spawn(PCU::reassemble(
                                    in_a.iter().map(|i| get_input(*i, &mut stage_signals)).collect(),
                                    get_input(sel, &mut stage_signals),
                                    snd
                                ))
                            },
                super::stage::StageRtOp::SCAN(aluop, aluinputs, output, scalar_vec, rank) => {
                    let (snd, rcv) = pipeline_fifo::channel();
                    new_signals.insert(output, rcv);
                    tokio::spawn(PCU::scan(
                        self.pcu_id,
                        aluinputs.iter()
                        .map(|i| match i {
                            super::stage::ALUInput::PREV(i) => i,
                            _ => todo!()
                        })
                        .map(|i| get_input(*i, &mut stage_signals)).collect(),
                        snd,
                        aluop, 
                        scalar_vec.iter().map(|el| *el.data.first().unwrap()).next(),
                        rank
                    ))
                },
            };
            stages.push(stage);
            stage_signals.push(new_signals);
        }

        for i in self.rt_config.enqueue_to_outputs.iter() {
            stages.push(tokio::spawn(PCU::output_to_dam(self.time.clone(), stage_signals.last_mut().unwrap().remove(i).unwrap_or_else(|| 
                panic!("Couldnt attach output {:?} for PCU with config {:?} because stage_signals is {:?}", i, self.rt_config, stage_signals.last().unwrap().keys())
            ), self.rt_data.output.remove(0)
        )));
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