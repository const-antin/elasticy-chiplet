// TODO: Timing and pipelining of timing

// TODO: Something about finding neighboring free space isn't working

// TODO: Off chip memory with ramulator

// TODO: Message types could be an enum

// CONSIDERATIONS: 
// - number of messages that can be sent to different channels at once. Currently if I send a message on a channel, I always increment the time
// - route through message passing always prioritizes up over sideways
// - tiling will naturally chunk input data, which is the only remaining thing to be chunked
// - switching current chunking to tiling should be easy
// - formal bound on size of most recent hash maps? 
// - formal bound on size of vpmu data mapping
    // - above two are only unbounded size things, but the way they're implemented neither should get too large
// - is there a difference between expand and repeat?
// permute might want to work on a per input basis rather than per pmu
// repeat static not just expand

use std::{collections::{HashMap, HashSet, VecDeque}, sync::atomic::{AtomicUsize, Ordering}};
use dam::{channel::{ChannelElement, Receiver, Sender}, context::Context, dam_macros::context_macro, types::DAMType};
use itertools::Itertools;
use super::pmu_utils::config::{BFS_DEPTH, FRAME_SIZE, PMU_DATA_INPUT_PORTS, PMU_DATA_OUTPUT_PORTS, PMU_N, PMU_TOKEN_INPUT_PORTS, PMU_TO_DRAM_BW, PMU_TO_PCU_BW};
use crate::hwsim::{hwlib::pmu_utils::config::USE_RAMULATOR, scalar::Scalar, types::ScalarVec};
use crate::hwsim::hwlib::pmu_utils::frame::FrameStorage;
use crate::hwsim::hwlib::pmu_utils::permute::permuted_to_original_flat_index;

static PMU_REFERENCE_COUNTER: AtomicUsize = AtomicUsize::new(0);
static NUM_INPUTS: AtomicUsize = AtomicUsize::new(0);

// static INPUT_ELEMENT_COUNTER: AtomicUsize = AtomicUsize::new(0);

// Ordering of neighbors

// send_free_space_request (to): <(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)>

// receive_free_space_request (from): <(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)>
// send_free_space_response (to): <(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)>

// receive_free_space_response (from): <(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)>
pub struct PPMURtData {
    pub frame_storage: FrameStorage,

    pub send_data_to_pmu_to_store: Vec<Sender<ScalarVec>>,
    pub receive_data_from_pmu_to_store: Vec<Receiver<ScalarVec>>,

    pub send_data_to_pmu_to_load: Vec<Sender<ScalarVec>>,
    pub receive_data_from_pmu_to_load: Vec<Receiver<ScalarVec>>,

    pub send_data_request_to_pmu: Vec<Sender<ScalarVec>>,
    pub receive_data_request_from_pmu: Vec<Receiver<ScalarVec>>,

    pub receive_free_space_request: Vec<Receiver<ScalarVec>>,  
    pub send_free_space_request: Vec<Sender<ScalarVec>>,  
    pub receive_free_space_response: Vec<Receiver<ScalarVec>>,
    pub send_free_space_response: Vec<Sender<ScalarVec>>, 
    
    // storing what requests have already been seen
    // (request x, request y) -> time stamp
    pub already_seen: [[usize; PMU_N]; PMU_N],

    pub send_deallocation_request: Vec<Sender<ScalarVec>>,
    pub receive_deallocation_request: Vec<Receiver<ScalarVec>>,

    // queue of data to be loaded for asynch handling
    pub load_queue: VecDeque<(usize, usize, i32)>, // (x, y, frame)
    pub data_out: Vec<Scalar>, // data to be sent out while loading
    pub output_channel: usize, // index of the channel to send data out on
    pub data_requested_in_flight: bool, // if data is currently requested

    // This is to prevent stores from blocking
    pub space_request_in_flight: bool, 
    pub most_recent_time_seen: HashSet<(usize, usize, usize)>, // <(x, y, time)> // To know if we've seen a valid response, so deallocates still work
    pub most_recent_count_seen: HashMap<(usize, usize, usize), usize>, // <(x, y, time) -> count> to know if we've gotten responses from all neighbors
    pub read_in_data: VecDeque<Scalar>, // data that was dequeued from a pcu -> this will change to be chunked with tiles
    pub read_in_data_from_pcu_index: usize, // which input was the pcu data read in from

    pub off_chip_data: Vec<Scalar>, 
    pub data_to_off_chip: [Scalar; PMU_TO_DRAM_BW],
    data_to_off_chip_filled: usize, // how much of data_to_off_chip is filled

    input_element_counter: usize, // number of elements seen

}

pub struct VPMURtConfig {
    pub stop_token: usize,
}

pub struct PPMUHwConfig {
    pub repeat_count: usize, 
}

pub struct PPMU {
    pub x_id: usize, // x and y coordinates of the PPMU
    pub y_id: usize,

    pub rt_data: PPMURtData, 
    pub hw_config: PPMUHwConfig,

    pub ppmu_id: Option<usize>
}

pub struct VPMURtData {
    pub data: HashMap<usize, Vec<(usize, usize, i32)>>, // index of input/output channel, Vec<(x, y, frame)>
    pub data_input_from_pcu: Vec<Receiver<ScalarVec>>,
    pub token_output: Vec<Option<Sender<ScalarVec>>>, 
    pub token_input: Vec<Receiver<ScalarVec>>, 
    pub data_output_to_pcu: Vec<Sender<ScalarVec>>,
    pub storage_locations: Vec<Vec<(usize, usize, i32)>>, // live as they are being loaded in, not necessary but convenient
    pub loc_in_frame: usize,
    pub current_permute_index: usize, 
}

#[context_macro]
pub struct VPMU {
    pub n: usize, 
    pub m: usize,
    pub x: usize, 
    pub y: usize, 
    pub ppmu: PPMU, 
    pub rt_data: VPMURtData,
    pub rt_config: VPMURtConfig, 
    num_neighbors: usize,
    pub orig_dims: Vec<Vec<usize>>,
    pub permute: Vec<usize>,
    highest_stoptoken: Vec<usize>,
    pub total_num_read_channels: usize,

    prev_frame_valid: Vec<bool>,
    prev_frame: Vec<usize>,
    prev_x: Vec<usize>,
    prev_y: Vec<usize>,
    prev_frame_num_stores: Vec<usize>,
    store_to_dram: bool,
    num_repeats_for_repeat_static: Vec<usize>,
    expand_rank: usize,
    prev_token: Vec<Scalar>,
    token_input_end: Vec<bool>,
}

macro_rules! route_message {
    ($s:expr, $snd_data:expr, $channel:expr, $channel_time:expr, $incr_cycles:expr) => {
        $channel.enqueue(&$s.time, 
            ChannelElement {
                time: $s.time.tick() + $channel_time as u64, 
                data: $snd_data
            }
        ).unwrap(); 
        if $incr_cycles {
            $s.time.incr_cycles(1);
        }           
    };
    ($s:expr, $target_x:expr, $target_y:expr, $snd_data:expr, $channel:expr, $channel_time:expr, $incr_cycles:expr) => {
        let index = $s.find_next_index_when_targetting_x_y($target_x, $target_y);
        route_message!($s, $snd_data, $channel[index], $channel_time, $incr_cycles);
    };
}

impl VPMU {
    pub fn new(
        // ppmu initialization stuff
        hw_config: PPMUHwConfig, 

        send_data_to_pmu_to_store: Vec<Sender<ScalarVec>>,
        receive_data_from_pmu_to_store: Vec<Receiver<ScalarVec>>,

        send_data_to_pmu_to_load: Vec<Sender<ScalarVec>>,
        receive_data_from_pmu_to_load: Vec<Receiver<ScalarVec>>,

        send_data_request_to_pmu: Vec<Sender<ScalarVec>>,
        receive_data_request_from_pmu: Vec<Receiver<ScalarVec>>,

        receive_free_space_request: Vec<Receiver<ScalarVec>>,
        send_free_space_response: Vec<Sender<ScalarVec>>,
        send_free_space_request: Vec<Sender<ScalarVec>>,
        receive_free_space_response: Vec<Receiver<ScalarVec>>,

        receive_deallocation_request: Vec<Receiver<ScalarVec>>,
        send_deallocation_request: Vec<Sender<ScalarVec>>,
        
        x_id: usize, y_id: usize, n: usize, m: usize,
    
        // vpmu initialization stuff
        data_input_from_pcu: Vec<Receiver<ScalarVec>>, 
        token_output: Vec<Sender<ScalarVec>>, 
        token_input: Vec<Receiver<ScalarVec>>, 
        data_output_to_pcu: Vec<Sender<ScalarVec>>,
        rt_config: VPMURtConfig
    
        ) -> VPMU {
        assert!(data_output_to_pcu.len() <= PMU_DATA_OUTPUT_PORTS);
        assert!(data_input_from_pcu.len() <= PMU_DATA_INPUT_PORTS);

        let vpmu_rt_data = VPMURtData {
            data: HashMap::new(),
            storage_locations: vec![Vec::new(); PMU_DATA_INPUT_PORTS],
            data_input_from_pcu,
            token_output: token_output.into_iter().map(Some).collect(),
            token_input,
            data_output_to_pcu,
            loc_in_frame: 0,
            current_permute_index: 0,
        };

        let ppmu = PPMU {
            ppmu_id: None,
            rt_data: PPMURtData {
                frame_storage: FrameStorage::new(),

                send_data_to_pmu_to_load,
                receive_data_from_pmu_to_load,

                send_data_to_pmu_to_store,
                receive_data_from_pmu_to_store,

                send_data_request_to_pmu,
                receive_data_request_from_pmu,

                send_free_space_request,
                receive_free_space_request,

                send_free_space_response,
                receive_free_space_response,

                receive_deallocation_request, 
                send_deallocation_request,

                already_seen: [[0; PMU_N]; PMU_N], // <(x, y) -> time stamp>

                load_queue: VecDeque::new(),
                data_out: Vec::new(),
                output_channel: 0,
                data_requested_in_flight: false,

                space_request_in_flight: false,
                most_recent_time_seen: HashSet::new(),
                most_recent_count_seen: HashMap::new(),
                read_in_data: VecDeque::new(),
                read_in_data_from_pcu_index: 0,

                off_chip_data: Vec::new(),
                data_to_off_chip: [Scalar::I32(0); PMU_TO_DRAM_BW],
                data_to_off_chip_filled: 0,
                input_element_counter: 0,
                
            },
            x_id, 
            y_id,
            hw_config,
        };
        let mut num_neighbors = 4;
        if x_id == 0 {
            num_neighbors -= 1;
        }
        if y_id == 0 {
            num_neighbors -= 1;
        }
        if x_id == n - 1 {
            num_neighbors -= 1;
        }
        if y_id == m - 1 {
            num_neighbors -= 1;
        }

        let vpmu = VPMU {
            ppmu,
            context_info: Default::default(),
            x: x_id, 
            y: y_id,
            n, 
            m,
            rt_data: vpmu_rt_data,
            rt_config,
            num_neighbors,
            orig_dims: vec![vec![0]; PMU_DATA_INPUT_PORTS],
            permute: Vec::new(),
            highest_stoptoken: vec![0; PMU_DATA_INPUT_PORTS],
            total_num_read_channels: 27,

            prev_frame_valid: vec![false; PMU_DATA_INPUT_PORTS],
            prev_frame: vec![0; PMU_DATA_INPUT_PORTS],
            prev_x: vec![x_id; PMU_DATA_INPUT_PORTS],
            prev_y: vec![y_id; PMU_DATA_INPUT_PORTS],
            prev_frame_num_stores: vec![0; PMU_DATA_INPUT_PORTS],

            store_to_dram: false,

            num_repeats_for_repeat_static: vec![0; PMU_TOKEN_INPUT_PORTS],
            prev_token: vec![Scalar::Empty; PMU_TOKEN_INPUT_PORTS],
            token_input_end: vec![false; 0],
            expand_rank: 0,
        };

        // attach senders and receivers of PPMU

        vpmu.ppmu.rt_data.receive_data_from_pmu_to_load.iter().for_each(|r| r.attach_receiver(&vpmu)); 
        vpmu.ppmu.rt_data.receive_data_request_from_pmu.iter().for_each(|r| r.attach_receiver(&vpmu));
        vpmu.ppmu.rt_data.send_data_to_pmu_to_load.iter().for_each(|s| s.attach_sender(&vpmu)); 
        vpmu.ppmu.rt_data.send_data_request_to_pmu.iter().for_each(|s| s.attach_sender(&vpmu));

        vpmu.ppmu.rt_data.receive_data_from_pmu_to_store.iter().for_each(|r| r.attach_receiver(&vpmu)); 
        vpmu.ppmu.rt_data.send_data_to_pmu_to_store.iter().for_each(|s| s.attach_sender(&vpmu)); 
        
        vpmu.ppmu.rt_data.receive_free_space_request.iter().for_each(|r| r.attach_receiver(&vpmu));
        vpmu.ppmu.rt_data.send_free_space_response.iter().for_each(|s| s.attach_sender(&vpmu));
        vpmu.ppmu.rt_data.send_free_space_request.iter().for_each(|r| r.attach_sender(&vpmu));
        vpmu.ppmu.rt_data.receive_free_space_response.iter().for_each(|s| s.attach_receiver(&vpmu));

        vpmu.ppmu.rt_data.receive_deallocation_request.iter().for_each(|r| r.attach_receiver(&vpmu)); 
        vpmu.ppmu.rt_data.send_deallocation_request.iter().for_each(|s| s.attach_sender(&vpmu));

        // attach senders and receivers of VPMU
        vpmu.rt_data.data_input_from_pcu.iter().for_each(|r| r.attach_receiver(&vpmu));
        vpmu.rt_data.token_output.iter().for_each(|r| r.as_ref().unwrap().attach_sender(&vpmu));
        vpmu.rt_data.token_input.iter().for_each(|r| r.attach_receiver(&vpmu));
        vpmu.rt_data.data_output_to_pcu.iter().for_each(|s| s.attach_sender(&vpmu));

        vpmu
    }

    // VPMU outputs appropriate tokens when stops of large enough rank are seen
    // it also stores the locations of data to it's own memory
    fn stop_encountered(&mut self, rank: usize, index: usize) {
        if rank < self.rt_config.stop_token {return}

        if rank > self.rt_config.stop_token {
            route_message!(self, ScalarVec { data: vec![Scalar::StopToken(rank - self.rt_config.stop_token)]}, self.rt_data.token_output[index].as_ref().unwrap(), 1, true);
            return;
        }

        println!("Emitting reference token at pmu {} {}", self.x, self.y);
        let storage_id: usize = PMU_REFERENCE_COUNTER.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
        // send out a token in the stop token = pmu rank
        route_message!(self, ScalarVec { data: vec![Scalar::Ref(storage_id)]}, self.rt_data.token_output[index].as_ref().unwrap(), 1, true);
        self.rt_data.data.insert(storage_id, self.rt_data.storage_locations[index].clone()); 
        self.rt_data.storage_locations[index] = Vec::new();
    }

    // non-blocking check of DAM channels for data
    fn data_available<T: DAMType>(&self, r: &Receiver<T>) -> Result<bool, ()> {
        match r.peek() {
            dam::channel::PeekResult::Something(channel_element) => return Ok(channel_element.time <= self.time.tick()),
            dam::channel::PeekResult::Nothing(_) => return Ok(false),
            dam::channel::PeekResult::Closed => Err(()),
        } 
    }

    fn get_x_y_z_from_request(&self, r: ScalarVec) -> (usize, usize, i32) {
        let d_in = r.data;
        let x = d_in[0];
        let y = d_in[1];
        let z = d_in[2];
        if let (Scalar::Ref(x), Scalar::Ref(y), Scalar::Ref(z)) = (x, y, z) {
            return (x, y, z as i32);
        } else if let (Scalar::Ref(x), Scalar::Ref(y), Scalar::I32(z)) = (x, y, z) {
            return (x, y, z);
        } else {
            panic!("get_x_y_z values weren't Refs");
        }
    }

    fn get_x_y_from_request(&self, r: ScalarVec) -> (usize, usize) {
        let d_in = r.data;
        let x = d_in[0];
        let y = d_in[1];
        if let (Scalar::Ref(x), Scalar::Ref(y)) = (x, y) {
            return (x, y);
        } else {
            panic!("get_x_y values weren't Refs");
        }
    }

    // find next index of ppmu given the x and y coordinates of the target
    fn find_next_index_when_targetting_x_y(&self, x_tar: usize, y_tar: usize) -> usize {
        let mut sub_factor = 0;
        if self.x == 0 {
            // missing index 0
            sub_factor += 1;
        }
        if self.x == self.n - 1 {
            // missing index 1
            sub_factor += 1;
        }

        if self.x > x_tar {
            return 0;
        }
        if self.x < x_tar && self.x == 0 {
            return 0;
        } else if self.x < x_tar && self.x > 0 {
            return 1;
        }

        // if x is already on target
        if self.y > y_tar {
            return 2 - sub_factor;
        }
        if self.y < y_tar && self.y == 0 { // index 2 doesn't exist
            return 2 - sub_factor;
        } else if self.y < y_tar && self.y > 0 { // index 2 exists
            return 3 - sub_factor;
        }

        return 0; // if I hit this the entire grid is 1x1 (i should never hit this)
    }

    fn queue_token_for_output(&mut self, token: Scalar, i: usize) {
        println!("Saw token {:?} at pmu {} {}", token, self.x, self.y);
        self.ppmu.rt_data.output_channel = i;
        match token {
            Scalar::Ref(idx) => {
                self.ppmu.rt_data.load_queue = self.rt_data.data.get(&idx).unwrap().clone().into(); 
                self.ppmu.rt_data.data_requested_in_flight = false;
            }
            Scalar::StopToken(val) => {
                self.ppmu.rt_data.load_queue = VecDeque::from(vec![(self.n + 1, 0, (val + self.rt_config.stop_token) as i32)]);
            }
            Scalar::End => {
                self.token_input_end[i] = true;
                if self.token_input_end.iter().all(|x| *x) {
                    self.deallocate_all();   
                    println!("All tokens sent by pmu x: {}, y: {} at cycle: {}", self.x, self.y, self.time.tick().time());                 
                    NUM_INPUTS.fetch_add(self.token_input_end.len(), Ordering::SeqCst);
                    self.store_to_dram = false;
                }
                route_message!(self, ScalarVec { data: vec![Scalar::End]}, self.rt_data.data_output_to_pcu[i], 1, true);
            }
            _ => panic!("Invalid token type {:?}", token),
        }
    }

    fn deallocate_all(&mut self) {
        // clear VPMU
        for (_channel, vector) in self.rt_data.data.iter() {
            for (x, y, frame) in vector.iter() {
                if *frame == -1 { // deallocate from off chip
                    if USE_RAMULATOR {
                        // Add RAMULATOR-specific deallocation logic here
                        panic!("Deallocate ramulator");
                    } else { // simulating loading from off chip   
                        self.ppmu.rt_data.off_chip_data = Vec::new();
                    }
                } else if *x == self.n + 1 {
                    // nothing to deallocate here
                } else if *x == self.x && *y == self.y { // deallocate from on chip at this pmu
                    let _ = self.ppmu.rt_data.frame_storage.deallocate(*frame as usize);
                } else { // send deallocate message
                    route_message!(self, *x, *y, ScalarVec { data: vec![Scalar::Ref(*x), Scalar::Ref(*y), Scalar::Ref(*frame as usize)] }, self.ppmu.rt_data.send_deallocation_request, 1, true);
                }
            }
        }
    }

    fn forward_end_token(&mut self, idx: usize) {
        route_message!(self, ScalarVec { data: vec![Scalar::End] }, self.rt_data.token_output[idx].as_ref().unwrap(), 1, true);
        self.ppmu.rt_data.read_in_data.pop_front();
    }

    fn update_highest_stoptoken(&mut self, rank: usize, idx: usize) {
        if rank > self.highest_stoptoken[idx] {
            self.highest_stoptoken[idx] = rank;
        }
    }

    fn record_stop_dimension(&mut self, rank: usize, idx: usize) {
        if rank == self.highest_stoptoken[idx] {
            let dim_len = &mut self.orig_dims[idx];
            if dim_len.len() <= rank {
                dim_len.resize(rank + 1, 0);
            }
            dim_len[rank] += 1;
        }
    }

    fn track_shape(&mut self, idx: usize) {
        if self.highest_stoptoken[idx] == 0 {
            self.orig_dims[idx][0] += 1;
        }
    }

    fn should_store_stop(&self, rank: usize) -> bool {
        self.permute.is_empty() && (rank <= self.rt_config.stop_token)
    }

    fn complete_frame(&mut self, rank: usize, idx: usize) {
        if rank >= self.rt_config.stop_token && self.permute.is_empty() {
            self.prev_frame_valid[idx] = false;
        }
    }

    fn store_scalar(&mut self, val: Scalar, idx: usize) -> bool {
        if self.store_to_dram {
            self.store_scalar_off_chip(val, idx);
            true
        } else if self.prev_frame_valid[idx] && self.prev_frame_num_stores[idx] < FRAME_SIZE {
            self.store_to_current_frame(val, idx);
            true
        } else {
            self.try_allocate_and_store(val, idx)
        }
    }

    fn try_allocate_and_store(&mut self, val: Scalar, idx: usize) -> bool {
        if let Some(f) = self.ppmu.rt_data.frame_storage.allocate() {
            self.prev_frame[idx] = f;
            self.prev_x[idx] = self.x;
            self.prev_y[idx] = self.y;
            self.prev_frame_valid[idx] = true;

            if let Ok(frame) = self.ppmu.rt_data.frame_storage.get_frame_mut(f) {
                frame.data[frame.bits_in_frame] = val;
                frame.bits_in_frame += 1;
            }

            self.rt_data.storage_locations[idx].push((self.x, self.y, f as i32));
            self.prev_frame_num_stores[idx] = 1;
            self.ppmu.rt_data.read_in_data.pop_front();
            true
        } else {
            self.request_free_space(idx);
            false
        }
    }

    fn request_free_space(&mut self, idx: usize) {
        self.prev_frame_valid[idx] = false;
        self.prev_frame_num_stores[idx] = 0;

        let t = self.time.tick().time() as usize;
        self.ppmu.rt_data.already_seen[self.x][self.y] = t;

        for sender in &self.ppmu.rt_data.send_free_space_request {
            let msg = ScalarVec {data: vec![Scalar::Ref(self.x), Scalar::Ref(self.y), Scalar::Ref(t), Scalar::StopToken(1),],
            };
            route_message!(self, msg, sender, 1, false);
        }

        self.ppmu.rt_data.space_request_in_flight = true;
        // self.time.incr_cycles(1);
    }

    fn store_scalar_off_chip(&mut self, val: Scalar, idx: usize) {
        if USE_RAMULATOR {
            panic!("RAMULATOR path for off-chip store not implemented");
        }

        // Store into intermediate buffer first (keeping your original buffering approach)
        self.ppmu.rt_data.data_to_off_chip[self.ppmu.rt_data.data_to_off_chip_filled] = val;
        self.ppmu.rt_data.data_to_off_chip_filled += 1;
        self.ppmu.rt_data.read_in_data.pop_front();
        
        // When buffer is full or no more input data, transfer to the main storage
        if self.ppmu.rt_data.data_to_off_chip_filled == PMU_TO_DRAM_BW || 
        self.ppmu.rt_data.read_in_data.is_empty() {
            
            // Initialize vector with large capacity if empty
            if self.ppmu.rt_data.off_chip_data.capacity() == 0 {
                self.ppmu.rt_data.off_chip_data = Vec::with_capacity(1_000_000);
            }
            
            // Record the current length as the batch start position
            let batch_start = self.ppmu.rt_data.off_chip_data.len();
            
            // Record this batch's location
            self.rt_data.storage_locations[idx].push((batch_start, 0, -1));
            
            // Instead of extend, reserve and push each element individually
            let filled = self.ppmu.rt_data.data_to_off_chip_filled;
            self.ppmu.rt_data.off_chip_data.reserve(filled);
            
            for i in 0..filled {
                self.ppmu.rt_data.off_chip_data.push(self.ppmu.rt_data.data_to_off_chip[i]);
            }
            
            // Reset buffer
            self.ppmu.rt_data.data_to_off_chip_filled = 0;
            
            // Simulate latency once per batch
            // self.time.incr_cycles(1);
        }

        // self.ppmu.rt_data.data_to_off_chip[self.ppmu.rt_data.data_to_off_chip_filled] = val;
        // self.ppmu.rt_data.data_to_off_chip_filled += 1;
        // self.ppmu.rt_data.read_in_data.pop_front();

        // if self.ppmu.rt_data.data_to_off_chip_filled == PMU_TO_DRAM_BW || self.ppmu.rt_data.read_in_data.is_empty() {
        //     let offset = self.ppmu.rt_data.off_chip_data.len();
        //     self.rt_data.storage_locations[idx].push((offset, 0, -1));
        //     self.ppmu.rt_data.off_chip_data.extend(self.ppmu.rt_data.data_to_off_chip);
        //     self.ppmu.rt_data.data_to_off_chip_filled = 0;
        //     self.ppmu.rt_data.data_to_off_chip = [Scalar::I32(0); PMU_TO_DRAM_BW];
        //     self.time.incr_cycles(1); // simulate latency todo: this is cap
        // }
    }

    fn store_to_current_frame(&mut self, val: Scalar, idx: usize) {
        self.prev_frame_num_stores[idx] += 1;

        if self.prev_x[idx] == self.x && self.prev_y[idx] == self.y {
            if let Ok(frame) = self.ppmu.rt_data.frame_storage.get_frame_mut(self.prev_frame[idx]) {
                if frame.bits_in_frame < FRAME_SIZE {
                    frame.data[frame.bits_in_frame] = val;
                    frame.bits_in_frame += 1;
                }
            }
        } else {
            self.send_scalar_to_remote(val, idx);
        }

        self.ppmu.rt_data.read_in_data.pop_front();
    }

    fn send_scalar_to_remote(&mut self, val: Scalar, idx: usize) {
        let x = self.prev_x[idx];
        let y = self.prev_y[idx];
        let frame = self.prev_frame[idx];

        let msg = ScalarVec {data: vec![Scalar::Ref(x), Scalar::Ref(y), Scalar::Ref(frame), val,],};

        route_message!(self, x, y, msg, self.ppmu.rt_data.send_data_to_pmu_to_store, 1, true);
    }

    fn try_receive_data_to_load_from_pmu(&mut self) -> bool {
        // INCOMING DATA BEING LOADED
        let mut ret = false;
        for r in self.ppmu.rt_data.receive_data_from_pmu_to_load.iter() {
            if self.data_available(r).is_ok_and(|x| x) {
                if let Ok(d_in) = r.dequeue(&self.time) {
                    ret = true;
                    let d_in_data = d_in.data;
                    let (x_in, y_in) = self.get_x_y_from_request(d_in_data.clone()); // target
                    if x_in == self.x && y_in == self.y {
                        self.ppmu.rt_data.data_requested_in_flight = false;
                        if self.permute.len() == 0 {
                            for scalar in &d_in_data.data[2..] {
                                self.ppmu.rt_data.data_out.push(*scalar);
                            }
                        } else {
                            self.ppmu.rt_data.data_out.push(d_in_data.data[self.rt_data.loc_in_frame + 2]);
                            let loaded = d_in_data.data[self.rt_data.loc_in_frame + 2];
                            println!("Loading {:?} from off chip", loaded);
                            self.rt_data.current_permute_index += 1;
                        }   
                    } else {
                        // Pass on the message to the appropriate pmu
                        route_message!(self, x_in, y_in, d_in_data, self.ppmu.rt_data.send_data_to_pmu_to_load, 1, false);
                        continue;
                    }
                }
            }
        }
        ret
    }

    fn try_send_to_pcu(&mut self) -> bool {
        // ACTUALLY SEND DATA TO PCU
        let mut ret = false;
        
        // Modified condition to handle when PMU_TO_PCU_BW < FRAME_SIZE
        if !self.ppmu.rt_data.data_requested_in_flight && 
           !self.ppmu.rt_data.data_out.is_empty() && 
           (self.ppmu.rt_data.data_out.len() >= PMU_TO_PCU_BW || self.ppmu.rt_data.load_queue.is_empty()) {
            // if self.ppmu.ppmu_id == Some(9) {
            //     println!("Sending data to pcu from pmu {:?} {:?}", self.ppmu.ppmu_id, self.ppmu.rt_data.data_out);
            // }
            ret = true;
            
            // Send data in chunks of PMU_TO_PCU_BW
            self.ppmu.rt_data.data_out.iter()
                .chunks(PMU_TO_PCU_BW).into_iter().enumerate().for_each(|(j, d)| {
                    let collected = d.cloned().collect::<Vec<_>>();
                    // if self.ppmu.ppmu_id == Some(0) {
                    println!("Sending data {:?} pmu {:?}", collected, self.ppmu.ppmu_id);
                    // }
                    route_message!(self, ScalarVec {data: collected}, 
                                   self.rt_data.data_output_to_pcu[self.ppmu.rt_data.output_channel], 
                                   j + 1, false);
                });
                
            // self.time.incr_cycles(1);
            self.ppmu.rt_data.data_out.clear();
        }
        ret
    }

    fn try_accumulate_data(&mut self) -> bool {
        // ACCUMULATE DATA TO SEND TO PCU
        let mut ret = false;
        while !self.ppmu.rt_data.data_requested_in_flight && 
          !self.ppmu.rt_data.load_queue.is_empty() && 
          self.ppmu.rt_data.data_out.len() < PMU_TO_PCU_BW {
            ret = true;
            if self.permute.len() == 0 {
                let (tar_x, tar_y, frame) = self.ppmu.rt_data.load_queue.pop_front().unwrap();
                if frame == -1 {    
                    // let batch_start = tar_x; // This should be the batch_start value you stored
                    // let offset_in_batch = self.rt_data.loc_in_frame % PMU_TO_DRAM_BW;
                    // let actual_index = batch_start + offset_in_batch;
                    
                    // self.ppmu.rt_data.data_out[self.ppmu.rt_data.data_out_filled] = 
                    //     self.ppmu.rt_data.off_chip_data[actual_index];
                    
                    // // Apply latency once per batch rather than per value
                    // if offset_in_batch == 0 {
                    //     self.time.incr_cycles(1); // TODO: This is cap
                    // }
                    if USE_RAMULATOR {
                        panic!("Load ramulator");
                    } else { // simulating loading from off chip   
                        self.ppmu.rt_data.data_out.push(self.ppmu.rt_data.off_chip_data[tar_x]); // loading from off chip
                        // Might be a problem to figure out because of different bandwidths
                        self.time.incr_cycles(1);
                    }
                } else if tar_x == self.n + 1 {
                    self.ppmu.rt_data.data_out.push(Scalar::StopToken(frame as usize)); // this is just outputting a stop token that wasn't being stored (> pmu rank)
                } else if tar_x == self.x && tar_y == self.y { // data is stored in this ppmu
                    if let Ok(frame_ref) = self.ppmu.rt_data.frame_storage.get_frame(frame as usize) {
                        for scalar in frame_ref.retrieve_all() {
                            self.ppmu.rt_data.data_out.push(*scalar);
                        }                            
                    }
                } else { // data needs to be retreived from elsewhere
                    self.ppmu.rt_data.data_requested_in_flight = true;
                    route_message!(self, tar_x, tar_y, ScalarVec {data: vec![Scalar::Ref(tar_x), Scalar::Ref(tar_y), Scalar::Ref(frame as usize), Scalar::Ref(self.x), Scalar::Ref(self.y)]}, self.ppmu.rt_data.send_data_request_to_pmu, 1, false);
                }
            } else { // When we have to permute the data, the order it's loaded matters
                // 0) the *true* tensor shape
                let channel_dims = &self.orig_dims[self.ppmu.rt_data.output_channel][0..self.orig_dims[self.ppmu.rt_data.output_channel].len() - 1];
                let total_elems  = channel_dims.iter().product::<usize>();
                println!("Channel dims: {:?}, total_elems: {}, current_permute_index: {}", channel_dims, total_elems, self.rt_data.current_permute_index);
                if self.rt_data.current_permute_index >= total_elems {
                    // done → reset
                    for dim in 0..channel_dims.len() {
                        self.ppmu.rt_data.data_out.push(Scalar::StopToken(dim + 1));
                    }
                    self.rt_data.current_permute_index = 0;
                    self.ppmu.rt_data.load_queue.clear();
                    break;
                }

                let perm = &self.permute;
                
                let reversed_dims: Vec<usize> = channel_dims.iter().rev().cloned().collect();

                let perm_dims: Vec<usize> = perm.iter().map(|&d| reversed_dims[d]).collect();

                let mut stride = total_elems;
                for (e, dim) in perm_dims.iter().enumerate() {
                    if e == perm_dims.len() - 1 || self.rt_data.current_permute_index == 0 {
                        break;
                    }
                    stride /= dim;
                    if self.rt_data.current_permute_index % stride == 0 {
                        for stop in 1..perm_dims.len() - e {
                            self.ppmu.rt_data.data_out.push(Scalar::StopToken(stop));
                        }                            
                        break;
                    }
                }

                // fetch the next value
                let out_flat = self.rt_data.current_permute_index;
                let orig_flat = permuted_to_original_flat_index(out_flat, &reversed_dims, perm);
                println!("out_flat: {}, reversed_dims: {:?}, perm: {:?}", out_flat, reversed_dims, perm);
                self.rt_data.loc_in_frame = orig_flat % FRAME_SIZE;

                println!("Before load queue access: {} {} {}", orig_flat, self.ppmu.rt_data.load_queue.len(), FRAME_SIZE);
                let (tx, ty, frame_id) = self.ppmu.rt_data.load_queue[orig_flat / FRAME_SIZE];
                let value = if frame_id == -1 {
                    if USE_RAMULATOR {
                        panic!("Hit using ramulator in permute");
                    } else { // simulating off chip very simply
                        // TODO: Not sure if this is correct
                        let loaded = *self.ppmu.rt_data.off_chip_data.get(tx + self.rt_data.loc_in_frame).unwrap();
                        println!("Loading {:?} from off chip at index: {}", loaded, tx + self.rt_data.loc_in_frame);
                        loaded // loading from off chip
                        // *self.ppmu.rt_data.off_chip_data.get(tx + self.rt_data.loc_in_frame).unwrap()
                    }       
                } else if tx == self.x && ty == self.y {
                    let frame_ref = self.ppmu.rt_data.frame_storage.get_frame(frame_id as usize).unwrap();
                    let loaded = *frame_ref.retrieve(self.rt_data.loc_in_frame);
                    println!("Loading {:?} from off chip at index: {}", loaded, tx + self.rt_data.loc_in_frame);
                    loaded
                } else {
                    // remote: fire off the request and return early
                    self.ppmu.rt_data.data_requested_in_flight = true;
                    route_message!(self, tx, ty, ScalarVec { data: vec![Scalar::Ref(tx), Scalar::Ref(ty), Scalar::Ref(frame_id as usize), Scalar::Ref(self.x), Scalar::Ref(self.y)]}, self.ppmu.rt_data.send_data_request_to_pmu, 1, false);
                    break;
                };

                // emit the real data
                self.ppmu.rt_data.data_out.push(value);

                // advance to the next element
                self.rt_data.current_permute_index += 1;
            }
            
        }
        ret
    }

    fn try_load_request_from_pmu(&mut self) -> bool {
        // INCOMING LOAD REQUEST FROM PMU
        let mut ret = false;
        for r in self.ppmu.rt_data.receive_data_request_from_pmu.iter() {                
            if self.data_available(r).is_ok_and(|x| x) {
                ret = true;
                if let Ok(d_in) = r.dequeue(&self.time) {
                    let d_in_data = d_in.data;
                    let (x_in, y_in, f) = self.get_x_y_z_from_request(d_in_data.clone()); // target
                    // data is stored in this PMU
                    if x_in == self.x && y_in == self.y {
                        let x_orig = d_in_data.data[3];
                        let y_orig = d_in_data.data[4];

                        let mut data_send = Vec::new();
                        data_send.push(x_orig);
                        data_send.push(y_orig);
                        if let Ok(frame_ref) = self.ppmu.rt_data.frame_storage.get_frame(f as usize) {
                            data_send.extend(frame_ref.retrieve_all());
                        }

                        if let (Scalar::Ref(x_orig), Scalar::Ref(y_orig)) = (x_orig, y_orig) {
                            route_message!(self, x_orig, y_orig, ScalarVec { data: data_send}, self.ppmu.rt_data.send_data_to_pmu_to_load, 1, false);
                        }
                    } else { // need to pass the load request onwards
                        route_message!(self, x_in, y_in, d_in_data, self.ppmu.rt_data.send_data_request_to_pmu, 1, false);
                    }
                }
            }
        }
        ret
    }

    fn try_receive_data_from_pmu_to_store(&mut self) -> bool {
        // INCOMING STORE REQUEST
        let mut ret = false;
        for r in self.ppmu.rt_data.receive_data_from_pmu_to_store.iter() {
            if self.data_available(r).is_ok_and(|x| x) {
                ret = true;
                if let Ok(d_in) = r.dequeue(&self.time) {
                    let d_in_data = d_in.data;
                    let (x_in, y_in, f) = self.get_x_y_z_from_request(d_in_data.clone());
                    // store in this pmu
                    if x_in == self.x && y_in == self.y {
                        let _ = self.ppmu.rt_data.frame_storage.store_data(f as usize,  d_in_data.data[3]);
                    } else { // pass the store request onwards
                        // TODO: This is one spot where pipelining really matters
                        route_message!(self, x_in, y_in, d_in_data, self.ppmu.rt_data.send_data_to_pmu_to_store, 1, true);
                        continue;
                    }
                }
            }
        }
        ret
    }

    fn try_deallocate(&mut self) -> bool {
        // INCOMING DEALLOCATE REQUEST
        let mut ret = false;
        for r in self.ppmu.rt_data.receive_deallocation_request.iter() {
            if self.data_available(r).is_ok_and(|x| x) {
                ret = true;
                if let Ok(d_in) = r.dequeue(&self.time) {
                    let d_in_data = d_in.data;
                    let (x_in, y_in, f) = self.get_x_y_z_from_request(d_in_data.clone());
                    // deallocate frame in this pmu
                    if x_in == self.x && y_in == self.y {
                        let _ = self.ppmu.rt_data.frame_storage.deallocate(f as usize);
                    } else { // pass the deallocate request onwards
                        // TODO: This is one spot where pipelining really matters
                        route_message!(self, x_in, y_in, d_in_data, self.ppmu.rt_data.send_deallocation_request, 1, true);
                        continue;
                    }
                }
            }
        }
        ret
    }

    fn try_free_space_response(&mut self) -> bool {
        // FREE SPACE RESPONSE
        let mut ret = false;
        for (i, r) in self.ppmu.rt_data.receive_free_space_response.iter().enumerate() {
            if self.data_available(r).is_ok_and(|x| x) {
                ret = true;
                let r1 = r.dequeue(&self.time).unwrap().data;
                let (x_orig, y_orig, time_orig) = self.get_x_y_z_from_request(r1.clone());

                // update how many responses we've received
                self.ppmu.rt_data.most_recent_count_seen.entry((x_orig, y_orig, time_orig as usize)).and_modify(|e| *e += 1).or_insert(1);

                if let Scalar::Ref(_first_index) = r1.data[3] { // If this is a ref there is space, otherwise it would be an Empty
                    let mut x_free: usize = 0;
                    let mut y_free: usize = 0;
                    let mut f_free: usize = 0;
                    if let (Scalar::Ref(x_t), Scalar::Ref(y_t), Scalar::Ref(z_t)) = (r1.data[3], r1.data[4], r1.data[5]) {
                        x_free = x_t;
                        y_free = y_t;
                        f_free = z_t;
                    }

                    // No free space has been found yet
                    if !self.ppmu.rt_data.most_recent_time_seen.contains(&(x_orig, y_orig, time_orig as usize)) {
                        self.ppmu.rt_data.most_recent_time_seen.insert((x_orig, y_orig, time_orig as usize));
                        // At the origin of the request? Update prev x, y, frame
                        if x_orig == self.x && y_orig == self.y {
                            self.prev_x[self.ppmu.rt_data.read_in_data_from_pcu_index] = x_free;
                            self.prev_y[self.ppmu.rt_data.read_in_data_from_pcu_index] = y_free;
                            self.prev_frame_valid[self.ppmu.rt_data.read_in_data_from_pcu_index] = true;
                            self.prev_frame[self.ppmu.rt_data.read_in_data_from_pcu_index] = f_free;
                            self.prev_frame_num_stores[self.ppmu.rt_data.read_in_data_from_pcu_index] = 0;
                            self.rt_data.storage_locations[self.ppmu.rt_data.read_in_data_from_pcu_index].push((self.prev_x[self.ppmu.rt_data.read_in_data_from_pcu_index], self.prev_y[self.ppmu.rt_data.read_in_data_from_pcu_index], self.prev_frame[self.ppmu.rt_data.read_in_data_from_pcu_index] as i32));
                        } else { // Otherwise pass on the free values in correct direction
                            route_message!(self, x_orig, y_orig, r1, self.ppmu.rt_data.send_free_space_response, 1, false);
                        }
                    } else { // free space has already been found
                        route_message!(self, ScalarVec {data: vec![Scalar::Ref(x_free), Scalar::Ref(y_free), Scalar::Ref(f_free)]}, self.ppmu.rt_data.send_deallocation_request[i], 1, false);
                    }

                    // check if we've recevied all the responses we should receive
                    if *self.ppmu.rt_data.most_recent_count_seen.get(&(x_orig, y_orig, time_orig as usize)).unwrap() == self.num_neighbors {
                        self.ppmu.rt_data.most_recent_time_seen.remove(&(x_orig, y_orig, time_orig as usize));
                        self.ppmu.rt_data.most_recent_count_seen.remove(&(x_orig, y_orig, time_orig as usize));
                        self.ppmu.rt_data.space_request_in_flight = false;
                    }

                } else {
                    // If we've seen every request and haven't sent a response, then we are out of memory
                    if *self.ppmu.rt_data.most_recent_count_seen.get(&(x_orig, y_orig, time_orig as usize)).unwrap() == self.num_neighbors &&
                        !self.ppmu.rt_data.most_recent_time_seen.contains(&(x_orig, y_orig, time_orig as usize)) {
                        
                        // At origin of request?
                        if x_orig == self.x && y_orig == self.y {
                            println!("************* OUT OF ON-CHIP MEMORY WITHIN DEPTH {BFS_DEPTH} AT PMU {}, {} **************", self.x, self.y);
                            self.store_to_dram = true;     
                            self.ppmu.rt_data.space_request_in_flight = false;                           
                        } else { // otherwise pass on the message
                            route_message!(self, x_orig, y_orig, ScalarVec {data: vec![Scalar::Ref(x_orig), Scalar::Ref(y_orig), Scalar::Ref(time_orig as usize), Scalar::Empty]}, self.ppmu.rt_data.send_free_space_response, 1, false);
                        }
                    } 
                    if *self.ppmu.rt_data.most_recent_count_seen.get(&(x_orig, y_orig, time_orig as usize)).unwrap() == self.num_neighbors {
                        self.ppmu.rt_data.most_recent_time_seen.remove(&(x_orig, y_orig, time_orig as usize));
                        self.ppmu.rt_data.most_recent_count_seen.remove(&(x_orig, y_orig, time_orig as usize));
                        self.ppmu.rt_data.space_request_in_flight = false;
                    }
                    
                }
            }
        }
        ret
    }

    fn try_free_space_request(&mut self) -> bool {
        // INCOMING REQUEST FOR SPACE
        let mut ret = false;
        for (i, r) in self.ppmu.rt_data.receive_free_space_request.iter().enumerate() {
            if self.data_available(r).is_ok_and(|x| x) {                
                if let Ok(d_in) = r.dequeue(&self.time) {
                    ret = true;
                    let d_in = d_in.data;
                    let (x_in, y_in, time) = self.get_x_y_z_from_request(d_in.clone());
                    let time = time as usize;

                    let mut bfs_depth = 0;
                    if let Scalar::StopToken(depth) = d_in.data[3] {
                        bfs_depth = depth;
                    }

                    // Check if the request returned to some place it that the request had already been
                    if (x_in == self.x && y_in == self.y) || self.ppmu.rt_data.already_seen[x_in][y_in] == time {
                        route_message!(self, ScalarVec { data: vec![Scalar::Ref(x_in), Scalar::Ref(y_in), Scalar::Ref(time), Scalar::Empty] }, self.ppmu.rt_data.send_free_space_response[i], 1, false);
                        continue;
                    }
                    self.ppmu.rt_data.already_seen[x_in][y_in] = time;
                    
                    // Check for free space
                    let prev_frame_wrapped = self.ppmu.rt_data.frame_storage.allocate();
                    if let Some(f) = prev_frame_wrapped {
                        // return that there is free space
                        route_message!(self, ScalarVec { data: vec![Scalar::Ref(x_in), Scalar::Ref(y_in), Scalar::Ref(time), Scalar::Ref(self.x), Scalar::Ref(self.y), Scalar::Ref(f)] }, self.ppmu.rt_data.send_free_space_response[i], 1, false);
                        continue;
                    } else {
                        // Out of space and at depth limit
                        if bfs_depth >= BFS_DEPTH {
                            route_message!(self, ScalarVec { data: vec![Scalar::Ref(x_in), Scalar::Ref(y_in), Scalar::Ref(time), Scalar::Empty] }, self.ppmu.rt_data.send_free_space_response[i], 1, false);
                            continue;
                        }

                        // Send out other free space requests
                        for r2 in self.ppmu.rt_data.send_free_space_request.iter() {
                            route_message!(self, ScalarVec { data: vec![Scalar::Ref(x_in), Scalar::Ref(y_in), Scalar::Ref(time), Scalar::StopToken(bfs_depth + 1)] }, r2, 1, false);
                        }
                        self.ppmu.rt_data.space_request_in_flight = true;
                    }
                }
            }
        }
        ret
    }

    fn try_store_from_pcu(&mut self) -> bool {
        // INCOMING DATA FROM PCU
        let mut ret = false;
        for (i, r) in self.rt_data.data_input_from_pcu.iter().enumerate() { 
            if !self.ppmu.rt_data.space_request_in_flight && self.ppmu.rt_data.read_in_data.is_empty() && self.data_available(r).is_ok_and(|x| x) {
                ret = true;
                if let Ok(d_in) = r.dequeue(&self.time) {

                    if self.ppmu.ppmu_id == Some(9) || self.ppmu.ppmu_id == Some(26) {
                        println!("Received word {:?} from PCU at pmu {:?} at cycle {}", d_in, self.ppmu.ppmu_id, self.time.tick().time());
                    }

                    self.ppmu.rt_data.input_element_counter += 1;
                    // INPUT_ELEMENT_COUNTER.fetch_add(1, Ordering::SeqCst);
                    if self.ppmu.rt_data.input_element_counter % 1000 == 0 {
                        println!("Received word {} from PCU at pmu {:?} at cycle {}", self.ppmu.rt_data.input_element_counter, self.ppmu.ppmu_id, self.time.tick().time());
                    }
                    let d_in = d_in.data;
                    self.ppmu.rt_data.read_in_data = d_in.data.into();
                    self.ppmu.rt_data.read_in_data_from_pcu_index = i;
                }
            }
        }
        ret
    }

    fn try_store_queued(&mut self) -> bool {
        // HAVE DATA WAITING TO BE STORED
        let mut ret = false;
        if !self.ppmu.rt_data.space_request_in_flight && !self.ppmu.rt_data.read_in_data.is_empty() {
            ret = true;
            let idx = self.ppmu.rt_data.read_in_data_from_pcu_index;
            let val = *self.ppmu.rt_data.read_in_data.front().unwrap();

            match val {
                Scalar::End => {
                    self.forward_end_token(idx);
                }

                Scalar::StopToken(rank) => {
                    self.update_highest_stoptoken(rank, idx);

                    if self.should_store_stop(rank) {
                        if self.store_scalar(val.clone(), idx) {
                            // self.ppmu.rt_data.read_in_data.pop_front();
                            self.record_stop_dimension(rank, idx);
                            self.complete_frame(rank, idx);                        
                            self.stop_encountered(rank, idx);
                        }
                    } else {
                        self.ppmu.rt_data.read_in_data.pop_front();
                        self.record_stop_dimension(rank, idx);
                        self.complete_frame(rank, idx);                        
                        self.stop_encountered(rank, idx);
                    }
                }

                Scalar::I32(_) | Scalar::FP32(_) | Scalar::Bit(_) => {
                    if self.store_scalar(val.clone(), idx) {
                        self.track_shape(idx); // ← only track if stored
                    }
                }

                _ => unimplemented!(),
            }
        }
        ret
    }

    fn try_load(&mut self) -> bool {
        // LOADS
        let mut r = false;
        for i in 0..self.rt_data.token_input.len() {
            if self.ppmu.rt_data.load_queue.is_empty() && self.ppmu.rt_data.data_out.len() == 0 && self.ppmu.rt_data.data_requested_in_flight == false {
                if self.num_repeats_for_repeat_static[i] < self.ppmu.hw_config.repeat_count && self.prev_token[i] != Scalar::Empty && self.prev_token[i] != Scalar::End {
                    self.queue_token_for_output(self.prev_token[i].clone(), i);
                    self.num_repeats_for_repeat_static[i] += 1;
                } else if self.data_available(&self.rt_data.token_input[i]).is_ok_and(|x| x) {
                    let request = self.rt_data.token_input[i].dequeue(&self.time).unwrap().data;
                    assert!(request.data.len() == 1); // one reference at a time
                    let request0 = request.data[0];
                    self.queue_token_for_output(request0.clone(), i);
                    self.prev_token[i] = request0;
                    self.num_repeats_for_repeat_static[i] = 1;
                } 

                if self.num_repeats_for_repeat_static[i] == self.ppmu.hw_config.repeat_count || self.prev_token[i] == Scalar::End {
                    self.prev_token[i] = Scalar::Empty;
                    self.num_repeats_for_repeat_static[i] = 0;
                }
                r = true;
            }
        }
        r
    }

}

impl Context for VPMU {
    fn init(&mut self) {}

    fn run(&mut self) {
        // setup variables

        self.token_input_end = vec![false; self.rt_data.token_input.len()];

        let mut clean_up_loops: i64 = 1000000000000000;

        while clean_up_loops > 0 {
            clean_up_loops -= 1;

            let mut _did_work = false;

            _did_work |= self.try_receive_data_to_load_from_pmu();
            _did_work |= self.try_send_to_pcu();
            _did_work |= self.try_accumulate_data();
            _did_work |= self.try_load_request_from_pmu();
            _did_work |= self.try_receive_data_from_pmu_to_store();
            _did_work |= self.try_deallocate();
            _did_work |= self.try_free_space_response();
            _did_work |= self.try_free_space_request();
            _did_work |= self.try_store_from_pcu();
            _did_work |= self.try_store_queued();
            _did_work |= self.try_load();
            
            self.time.incr_cycles(1);

            if NUM_INPUTS.load(std::sync::atomic::Ordering::SeqCst) >= self.total_num_read_channels && clean_up_loops > 200 {
                clean_up_loops = 200;
            }

        }
        println!("Frames in use in pmu x: {}, y: {} at cycle {} are: {}", self.x, self.y, self.time.tick().time(), self.ppmu.rt_data.frame_storage.debug_bitmap());
    }
}