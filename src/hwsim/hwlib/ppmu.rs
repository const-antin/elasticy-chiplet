// CRITICAL TODOS: 
    // - get fifo to work, true fifo not paged, read once
    // - permute and transpose to work with off chip

// TODO: Timing and pipelining of timing -> Double check when I increment self.time

// TODO: Off chip memory with ramulator

// TODO: Fifo memory - true fifo not paged fifo, read once (deallocate after read?)

// TODO: Tiling
// TODO: Store references instead of just Tiles
// TODO: Permute and transpose functional?
// TODO: Static vs dynamic dimension information can be given by Gina
// TODO: move computations of dimensions and stuff out of the permute so it's not repeated every time

// TODO: Prefetching from main memory: this is done in plasticine

// CONSIDERATIONS: 
// - formal bound on size of most recent hash maps? 
// - formal bound on size of vpmu data mapping
    // - above two are only unbounded size things, but the way they're implemented neither should get too large

use std::{collections::{HashMap, HashSet, VecDeque}, sync::atomic::{AtomicUsize, Ordering}, vec};
use dam::{channel::{ChannelElement, Receiver, Sender}, context::Context, dam_macros::context_macro, types::DAMType};
use super::pmu_utils::config::{BFS_DEPTH, FRAME_SIZE, PMU_DATA_INPUT_PORTS, PMU_DATA_OUTPUT_PORTS, PMU_N};
use crate::hwsim::{hwlib::{pmu::RtConfig, pmu_utils::{config::USE_RAMULATOR, direction_utils::{direction_to_index, direction_to_target}}}, types::{ChannelMessage, Data, Storage}};
use crate::hwsim::hwlib::pmu_utils::frame::FrameStorage;
use crate::hwsim::hwlib::pmu_utils::permute::permuted_to_original_flat_index;

use crate::hwsim::hwlib::pmu_utils::enums::{MessageType, StorageLocations};

static PMU_REFERENCE_COUNTER: AtomicUsize = AtomicUsize::new(0);
static NUM_INPUTS: AtomicUsize = AtomicUsize::new(0);

// Ordering of neighbors is always left, right, up, down (skipping when at edge)
pub struct PPMURtData {
    pub frame_storage: FrameStorage,

    // TODO: Combine the two send data channels into one, use an enum. 
    // This will make it less efficient probably, but saves area and is probably realistically required
    pub send_data_to_pmu_to_store: Vec<Sender<MessageType>>,
    pub receive_data_from_pmu_to_store: Vec<Receiver<MessageType>>,

    pub send_data_to_pmu_to_load: Vec<Sender<MessageType>>,
    pub receive_data_from_pmu_to_load: Vec<Receiver<MessageType>>,

    pub send_data_request_to_pmu: Vec<Sender<MessageType>>,
    pub receive_data_request_from_pmu: Vec<Receiver<MessageType>>,

    pub receive_free_space_request: Vec<Receiver<MessageType>>,  
    pub send_free_space_request: Vec<Sender<MessageType>>,  
    pub receive_free_space_response: Vec<Receiver<MessageType>>,
    pub send_free_space_response: Vec<Sender<MessageType>>, 
    
    // (request x, request y) -> time stamp
    pub already_seen: [[usize; PMU_N]; PMU_N],

    pub send_deallocation_request: Vec<Sender<MessageType>>,
    pub receive_deallocation_request: Vec<Receiver<MessageType>>,

    // queue of data to be loaded for asynch handling
    pub load_queue: VecDeque<(StorageLocations, usize)>, // (StorageLocation, stoptoken)
    pub data_out: Vec<Storage>, // data to be sent out while loading
    pub output_channel: usize, // index of the channel to send data out on
    pub data_requested_in_flight: bool, // if data is currently requested

    // This is to prevent stores from blocking
    pub space_request_in_flight: bool, 
    pub most_recent_time_seen: HashSet<(usize, usize, usize)>, // <(x, y, time)> // To know if we've seen a valid response, so deallocates still work
    pub most_recent_count_seen: HashMap<(usize, usize, usize), usize>, // <(x, y, time) -> count> to know if we've gotten responses from all neighbors
    pub read_in_data: Storage, // data that was dequeued from a pcu and associated stop token
    pub read_in_data_from_pcu_index: usize, // which input was the pcu data read in from
    pub data_idling_to_store: bool,

    pub off_chip_data: Vec<Storage>, 

    input_element_counter: usize, // number of elements seen

    pub request_source_channel: HashMap<(usize, usize, usize), usize>, // (orig_x, orig_y, time) -> source_channel
    
    pub forwarded_request_count: HashMap<(usize, usize, usize), usize>, // (orig_x, orig_y, time) -> count of forwarded requests

}

#[derive(Default)]
pub struct VPMURtConfig {
    pub stop_token: usize,
}

pub struct PPMU {
    pub x_id: usize, // x and y coordinates of the PPMU
    pub y_id: usize,
    pub rt_data: PPMURtData, 
    pub ppmu_id: Option<usize>
}

pub struct VPMURtData {
    pub data: HashMap<usize, Vec<StorageLocations>>, // index of input/output channel, Vec<Storage Location>
    pub data_input_from_pcu: Vec<Receiver<ChannelMessage>>,
    pub token_output: Vec<Option<Sender<ChannelMessage>>>, 
    pub token_input: Vec<Receiver<ChannelMessage>>, 
    pub data_output_to_pcu: Vec<Sender<ChannelMessage>>,
    pub loc_in_frame: usize,
    pub current_permute_index: usize, 
    pub receive_config: Option<Receiver<RtConfig>>,
}

#[context_macro]
pub struct VPMU {
    n: usize, 
    pub m: usize,
    x: usize, 
    y: usize, 
    ppmu: PPMU, 
    pub rt_data: VPMURtData,
    pub rt_config: VPMURtConfig, 
    num_neighbors: usize,
    pub orig_dims: Vec<Vec<usize>>,
    pub permute: Vec<usize>,
    pub transpose: bool,
    pub fifo: bool,
    pub fifo_load_token: Option<(Data, usize)>,
    highest_stoptoken: Vec<usize>,
    pub total_num_read_channels: usize,

    token_emitted: Vec<Option<usize>>, // allows Fifo mode

    prev_frame_valid: Vec<bool>,
    prev_frame: Vec<usize>,
    prev_x: Vec<usize>,
    prev_y: Vec<usize>,
    prev_frame_num_stores: Vec<usize>,
    store_to_dram: bool,
    token_input_end: Vec<bool>,

    // permute stuff
    total_elems: usize, 
    reversed_dims: Vec<usize>,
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
    ($s:expr, $target_x:expr, $target_y:expr, $snd_data:expr, $channels:expr, $channel_time:expr, $incr_cycles:expr) => {
        if let Some(index) = $s.get_routing_index($target_x, $target_y) {
            route_message!($s, $snd_data, $channels[index], $channel_time, $incr_cycles);
        }
    };
}

impl VPMU {
    pub fn new(
        // ppmu initialization stuff
        send_data_to_pmu_to_store: Vec<Sender<MessageType>>,
        receive_data_from_pmu_to_store: Vec<Receiver<MessageType>>,

        send_data_to_pmu_to_load: Vec<Sender<MessageType>>,
        receive_data_from_pmu_to_load: Vec<Receiver<MessageType>>,

        send_data_request_to_pmu: Vec<Sender<MessageType>>,
        receive_data_request_from_pmu: Vec<Receiver<MessageType>>,

        receive_free_space_request: Vec<Receiver<MessageType>>,
        send_free_space_response: Vec<Sender<MessageType>>,
        send_free_space_request: Vec<Sender<MessageType>>,
        receive_free_space_response: Vec<Receiver<MessageType>>,

        receive_deallocation_request: Vec<Receiver<MessageType>>,
        send_deallocation_request: Vec<Sender<MessageType>>,
        
        x_id: usize, y_id: usize, n: usize, m: usize,
    
        // vpmu initialization stuff
        data_input_from_pcu: Vec<Receiver<ChannelMessage>>, 
        token_output: Vec<Sender<ChannelMessage>>, 
        token_input: Vec<Receiver<ChannelMessage>>, 
        data_output_to_pcu: Vec<Sender<ChannelMessage>>,
        rt_config: VPMURtConfig,
        receive_config: Option<Receiver<RtConfig>>,
    
        ) -> VPMU {
        assert!(data_output_to_pcu.len() <= PMU_DATA_OUTPUT_PORTS);
        assert!(data_input_from_pcu.len() <= PMU_DATA_INPUT_PORTS);

        let vpmu_rt_data = VPMURtData {
            data: HashMap::new(),
            data_input_from_pcu,
            token_output: token_output.into_iter().map(Some).collect(),
            token_input,
            data_output_to_pcu,
            loc_in_frame: 0,
            current_permute_index: 0,
            receive_config,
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
                read_in_data: Storage::default(),
                read_in_data_from_pcu_index: 0,
                data_idling_to_store: false,

                off_chip_data: Vec::new(),
                input_element_counter: 0,

                request_source_channel: HashMap::new(),
                forwarded_request_count: HashMap::new(),
                
            },
            x_id, 
            y_id,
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
            orig_dims: vec![Vec::new(); PMU_DATA_INPUT_PORTS],
            permute: Vec::new(),
            transpose: false,
            fifo: false,
            fifo_load_token: None,
            highest_stoptoken: vec![0; PMU_DATA_INPUT_PORTS],
            total_num_read_channels: 27,
            prev_frame_valid: vec![false; PMU_DATA_INPUT_PORTS],
            prev_frame: vec![0; PMU_DATA_INPUT_PORTS],
            prev_x: vec![x_id; PMU_DATA_INPUT_PORTS],
            prev_y: vec![y_id; PMU_DATA_INPUT_PORTS],
            prev_frame_num_stores: vec![0; PMU_DATA_INPUT_PORTS],
            store_to_dram: false,
            token_input_end: vec![false; 0],
            token_emitted: vec![None; PMU_DATA_INPUT_PORTS],
            total_elems: 0,
            reversed_dims: Vec::new(),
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

    fn get_routing_index(&self, target_x: usize, target_y: usize) -> Option<usize> {
        if let Some(direction) = direction_to_target(self.x, self.y, self.n, self.m, target_x, target_y) {
            direction_to_index(self.x, self.y, self.n, self.m, direction)
        } else {
            None
        }
    }

    // VPMU outputs appropriate tokens when stops of large enough rank are seen
    // it also stores the locations of data to it's own memory
    fn stop_encountered(&mut self, rank: usize, index: usize, new_location: bool) {
        if rank < self.rt_config.stop_token {return}

        self.ensure_token_exists(index); 

        if self.x == 0 && self.y == 0 {
            println!("new loc {}, prev frame valid {}, fifo {}, store to dram {}", new_location, self.prev_frame_valid[index], self.fifo, self.store_to_dram);
        }
        // If we have a stop token and it is a new location, we will append the new location elsewhere, not here.
        // if !new_location && self.prev_frame_valid[index] && !self.store_to_dram {
        //     self.append_storage_location(index, StorageLocations::OnChip(self.prev_x[index], self.prev_y[index], self.prev_frame[index] as i32));
        // } 

        if !self.fifo {
            route_message!(self, ChannelMessage::Data(Data::Ref(self.token_emitted[index].unwrap()), rank - self.rt_config.stop_token), self.rt_data.token_output[index].as_ref().unwrap(), 1, true);
        }

        let token = self.token_emitted[index].unwrap();
        if self.fifo {
            self.rt_data.data.entry(token).or_insert_with(Vec::new).push(StorageLocations::End);
        }

        if !self.fifo {
            self.token_emitted[index] = None;       
        }

        if self.x == 0 && self.y == 0 {
            println!("Put an END storage location into rt_data.data");
        }
    }

    // non-blocking check of DAM channels for data
    fn data_available<T: DAMType>(&self, r: &Receiver<T>) -> Result<bool, ()> {
        match r.peek() {
            dam::channel::PeekResult::Something(channel_element) => return Ok(channel_element.time <= self.time.tick()),
            dam::channel::PeekResult::Nothing(_) => return Ok(false),
            dam::channel::PeekResult::Closed => Err(()),
        } 
    }

    fn ensure_token_exists(&mut self, index: usize) {
        if self.token_emitted[index].is_none() {
            self.token_emitted[index] = Some(PMU_REFERENCE_COUNTER.fetch_add(1, std::sync::atomic::Ordering::SeqCst));
            self.rt_data.data.insert(self.token_emitted[index].unwrap(), Vec::new());
        }
    }

    fn append_storage_location(&mut self, index: usize, location: StorageLocations) {
        self.ensure_token_exists(index);
        self.rt_data.data.get_mut(&self.token_emitted[index].unwrap()).unwrap().push(location);
    }

    fn queue_token_for_output(&mut self, token: ChannelMessage, i: usize) {
        self.ppmu.rt_data.output_channel = i;
        match token {
            ChannelMessage::Data(ref data, stop_token) => {
                match data {
                    Data::Tile(_tile) => {
                        panic!("Received tile in VPMU::try_load, this should not happen, tiles should be sent to store");                                 
                    }
                    Data::Ref(reference) => {
                        self.ppmu.rt_data.load_queue = self.rt_data.data.get(reference)
                            .unwrap()
                            .clone()
                            .into_iter()
                            .map(|entry| (entry, stop_token))
                            .collect::<VecDeque<_>>();
                        self.ppmu.rt_data.data_requested_in_flight = false;
                        if self.x == 0 && self.y == 0 {
                            println!("Load queue now contains: {:?}", self.ppmu.rt_data.load_queue);
                        }
                    }
                    Data::Scalar(_) => panic!("Received scalar in VPMU::try_load, VPMU does not support scalars."),
                }
            }
            ChannelMessage::End => {
                self.token_input_end[i] = true;
                if self.token_input_end.iter().all(|x| *x) {
                    // self.deallocate_all();   
                    // println!("All tokens sent by pmu x: {}, y: {} at cycle: {}", self.x, self.y, self.time.tick().time());                 
                    NUM_INPUTS.fetch_add(self.token_input_end.len(), Ordering::SeqCst);
                    self.store_to_dram = false;
                }
                route_message!(self, ChannelMessage::End, self.rt_data.data_output_to_pcu[i], 1, true);
            }
            ChannelMessage::Instruction(_) => {},
            ChannelMessage::StopSim => {},
        }
    }

    fn deallocate_all(&mut self) {
        // clear VPMU
        self.ppmu.rt_data.off_chip_data.clear();
        for (_channel, vector) in self.rt_data.data.iter() {
            for storage_location in vector.iter() {
                match storage_location {
                    StorageLocations::OnChip(x, y, frame) => {
                        if *x == self.x && *y == self.y { // deallocate from on chip at this pmu
                            let _ = self.ppmu.rt_data.frame_storage.deallocate(*frame as usize);
                        } else { // send deallocate message
                            route_message!(self, *x, *y, MessageType::Deallocate(*x, *y, *frame as usize), self.ppmu.rt_data.send_deallocation_request, 1, true);
                        }
                    }
                    _ => {}
                }
            }
        }
    }

    fn request_free_space(&mut self, idx: usize) {
        self.prev_frame_valid[idx] = false;
        self.prev_frame_num_stores[idx] = 0;

        let t = self.time.tick().time() as usize;
        self.ppmu.rt_data.already_seen[self.x][self.y] = t;

        for sender in &self.ppmu.rt_data.send_free_space_request {
            route_message!(self, MessageType::FreeSpaceRequest(self.x, self.y, t, 1), sender, 1, false);
        }

        self.ppmu.rt_data.space_request_in_flight = true;
    }

    fn store_tile_off_chip(&mut self, vals: Storage, idx: usize, new_location: bool) {
        if USE_RAMULATOR {
            panic!("RAMULATOR path for off-chip store not implemented");
        }

        // Initialize vector with large capacity if empty
        if self.ppmu.rt_data.off_chip_data.capacity() == 0 {
            self.ppmu.rt_data.off_chip_data = Vec::with_capacity(1_000_000);
        }
        
        // Record the current length as the batch start position
        let batch_start = self.ppmu.rt_data.off_chip_data.len();
        
        if self.x == 0 && self.y == 0 {
            println!("Offset is: {}", batch_start);
        }
        // self.append_storage_location(idx, StorageLocations::OffChip(batch_start));
        if new_location && self.fifo {
            self.ensure_token_exists(idx);
            route_message!(self, ChannelMessage::Data(Data::Ref(self.token_emitted[idx].unwrap()), 0), self.rt_data.token_output[idx].as_ref().unwrap(), 1, true);
        } 
        
        self.ppmu.rt_data.off_chip_data.push(vals);
        
        self.ppmu.rt_data.data_idling_to_store = false;
    }

    fn store_to_current_frame(&mut self, val: Storage, idx: usize) {
        self.prev_frame_num_stores[idx] += 1;

        if self.prev_x[idx] == self.x && self.prev_y[idx] == self.y {
            if let Ok(frame) = self.ppmu.rt_data.frame_storage.get_frame_mut(self.prev_frame[idx]) {
                if frame.num_stored < FRAME_SIZE {
                    let _ = frame.store(val);
                }
            }
        } else {
            self.send_to_remote(val, idx);
        }

        self.ppmu.rt_data.data_idling_to_store = false;
    }

    fn send_to_remote(&mut self, val: Storage, idx: usize) {
        let x = self.prev_x[idx];
        let y = self.prev_y[idx];
        let frame = self.prev_frame[idx];
        route_message!(self, x, y, MessageType::Store(x, y, frame, val), self.ppmu.rt_data.send_data_to_pmu_to_store, 1, true);
    }

    fn try_receive_data_to_load_from_pmu(&mut self) -> bool {
        // INCOMING DATA BEING LOADED
        let mut ret = false;
        for r in self.ppmu.rt_data.receive_data_from_pmu_to_load.iter() {
            if self.data_available(r).is_ok_and(|x| x) {
                if let Ok(d_in) = r.dequeue(&self.time) {
                    ret = true;
                    match d_in.data {
                        MessageType::SendData(tar_x, tar_y, data) => {
                            if tar_x == self.x && tar_y == self.y {
                                self.ppmu.rt_data.data_requested_in_flight = false;
                                if self.permute.len() == 0 && !self.transpose {
                                    for d in data {
                                        self.ppmu.rt_data.data_out.push(d);
                                    }
                                } else {
                                    self.ppmu.rt_data.data_out.push(data[self.rt_data.loc_in_frame].clone());
                                    self.rt_data.current_permute_index += 1;
                                }   
                            } else {
                                // Pass on the message to the appropriate pmu
                                route_message!(self, tar_x, tar_y, MessageType::SendData(tar_x, tar_y, data), self.ppmu.rt_data.send_data_to_pmu_to_load, 1, false);
                                continue;
                            }
                        }
                        _ => {
                            panic!("Received invalid message type in try_receive_data_to_load_from_pmu at PPMU: {:?}", self.ppmu.ppmu_id);
                        }
                    }
                }
            }
        }
        ret
    }

    fn try_send_to_pcu(&mut self) -> bool {
        // ACTUALLY SEND DATA TO PCU
        let mut ret = false;
        
        if !self.ppmu.rt_data.data_requested_in_flight && 
           !self.ppmu.rt_data.data_out.is_empty() {
            ret = true;
            
            // Send data in chunks of PMU_TO_PCU_BW
            for stored_data in self.ppmu.rt_data.data_out.iter() {
                    route_message!(self, ChannelMessage::Data(stored_data.data.clone(), stored_data.stop_token), 
                                   self.rt_data.data_output_to_pcu[self.ppmu.rt_data.output_channel], 1, false);
                }
                
            self.ppmu.rt_data.data_out.clear();
        }
        ret
    }

    fn try_accumulate_data(&mut self) -> bool {
        // ACCUMULATE DATA TO SEND TO PCU
        let mut ret = false;
        while !self.ppmu.rt_data.data_requested_in_flight && 
          !self.ppmu.rt_data.load_queue.is_empty() { // && self.ppmu.rt_data.data_out.is_empty() // Not sure if this is needed, I think it was wrong
            ret = true;
            if self.permute.len() == 0 && !self.transpose {
                let (storage_locations, stop_token) = self.ppmu.rt_data.load_queue.pop_front().unwrap();
                match storage_locations {
                    StorageLocations::OnChip(tar_x, tar_y, frame) => {
                        if tar_x == self.x && tar_y == self.y { // data is stored in this ppmu
                            if let Ok(frame_ref) = self.ppmu.rt_data.frame_storage.get_frame(frame as usize) {
                                for s in frame_ref.retrieve_all() {
                                    self.ppmu.rt_data.data_out.push(s.clone());
                                }
                                
                                if self.ppmu.rt_data.data_out.last_mut().unwrap().stop_token >= self.rt_config.stop_token {
                                    let diff = self.ppmu.rt_data.data_out.last_mut().unwrap().stop_token - self.rt_config.stop_token;
                                    println!("In on chip diff at pmu {} {} with diff: {} and stop token: {}", self.x, self.y, diff, stop_token);
                                    if stop_token != diff {
                                        self.ppmu.rt_data.data_out.last_mut().unwrap().stop_token = stop_token + self.rt_config.stop_token; // update the stop token of the last element
                                    }
                                }
                            }
                        } else { // data needs to be retreived from elsewhere
                            self.ppmu.rt_data.data_requested_in_flight = true;
                            route_message!(self, tar_x, tar_y, MessageType::RequestData(tar_x, tar_y, frame, self.x, self.y, stop_token), self.ppmu.rt_data.send_data_request_to_pmu, 1, false);
                        }
                    },
                    StorageLocations::OffChip(offset) => {
                        if USE_RAMULATOR {
                            panic!("Load ramulator");
                        } else { // simulating loading from off chip   
                            self.ppmu.rt_data.data_out.push(self.ppmu.rt_data.off_chip_data[offset].clone()); // loading from off chip
                            if self.ppmu.rt_data.data_out.last_mut().unwrap().stop_token >= self.rt_config.stop_token {
                                let diff = self.ppmu.rt_data.data_out.last_mut().unwrap().stop_token - self.rt_config.stop_token;
                                println!("In off chip diff at pmu {} {} with diff: {} and stop token: {}", self.x, self.y, diff, stop_token);
                                if stop_token != diff {
                                    self.ppmu.rt_data.data_out.last_mut().unwrap().stop_token = stop_token + self.rt_config.stop_token; // update the stop token of the last element
                                }
                            }
                            // Might be a problem to figure out because of different bandwidths
                            self.time.incr_cycles(1);
                        }
                    },
                    StorageLocations::End => {
                        // We have reached the end of the load queue, so we can stop
                        self.ppmu.rt_data.load_queue.pop_front();
                        break;
                    }
                }
            } else { // When we have to permute the data, the order it's loaded matters
                if self.rt_data.current_permute_index >= self.total_elems {
                    // If we have already permuted all the data, we can stop
                    self.ppmu.rt_data.load_queue.pop_front();
                    self.orig_dims = vec![Vec::new(); PMU_DATA_INPUT_PORTS];
                    self.total_elems = 0;
                    self.reversed_dims = Vec::new();
                    break;
                }                
                let perm = &self.permute;
                
                let perm_dims: Vec<usize> = perm.iter().map(|&d| self.reversed_dims[d]).collect();
                // println!("Perm dims: {:?}", perm_dims);

                // fetch the next value
                let out_flat = self.rt_data.current_permute_index;
                let orig_flat = permuted_to_original_flat_index(out_flat, &self.reversed_dims, perm);
                // println!("out_flat: {}, reversed_dims: {:?}, perm: {:?}", out_flat, reversed_dims, perm);
                self.rt_data.loc_in_frame = orig_flat % FRAME_SIZE;

                // println!("Before load queue access: {} {} {}", orig_flat, self.ppmu.rt_data.load_queue.len(), FRAME_SIZE);
                let (storage_locations, stop_token) = &self.ppmu.rt_data.load_queue[orig_flat / FRAME_SIZE]; // todo: The StopToken behavior here is still broken.
                let mut value = match storage_locations {
                    StorageLocations::OnChip(tar_x, tar_y, frame) => {
                        if *tar_x == self.x && *tar_y == self.y { // data is stored in this ppmu
                            let frame_ref = self.ppmu.rt_data.frame_storage.get_frame(*frame as usize).unwrap();
                            let mut loaded = frame_ref.retrieve(self.rt_data.loc_in_frame).clone();
                            loaded.stop_token = loaded.stop_token + stop_token;
                            loaded
                        } else { // data needs to be retreived from elsewhere
                            self.ppmu.rt_data.data_requested_in_flight = true;
                            route_message!(self, *tar_x, *tar_y, MessageType::RequestData(*tar_x, *tar_y, *frame, self.x, self.y, *stop_token), self.ppmu.rt_data.send_data_request_to_pmu, 1, false);
                            break;
                        }
                    },
                    StorageLocations::OffChip(offset) => {
                        if USE_RAMULATOR {
                            panic!("Load ramulator");
                        } else { // simulating loading from off chip   
                            let loaded = self.ppmu.rt_data.off_chip_data.get(offset + self.rt_data.loc_in_frame).unwrap().clone();
                            loaded // loading from off chip
                        }
                    },
                    StorageLocations::End => {
                        // We have reached the end of the load queue, so we can stop
                        self.ppmu.rt_data.load_queue.pop_front();
                        break;
                    }
                };

                // Update the stop token of value to match the permutted or tranposed dimensions
                let mut stop_token = self.highest_stoptoken[self.ppmu.rt_data.output_channel];
                let curr_idx = self.rt_data.current_permute_index + 1;
                for i in 0..self.reversed_dims.len() {
                    let prod: usize = perm_dims[i..perm_dims.len()].iter().product();
                    if curr_idx % prod != 0 {
                        stop_token -= 1; // stop tokens are 1-indexed
                    } else {
                        break;
                    }
                }

                // println!("Stop token is now: {}", stop_token);
                value.stop_token = stop_token;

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
                    match d_in_data {
                        MessageType::RequestData(x_in, y_in, f, x_orig, y_orig, stop_token) => {
                            let mut data_send = Vec::new();
                            // if the request is for this pmu
                            if x_in == self.x && y_in == self.y {
                                // if the frame is already loaded
                                if let Ok(frame_ref) = self.ppmu.rt_data.frame_storage.get_frame(f as usize) {
                                    data_send.extend(frame_ref.retrieve_all().iter().cloned());

                                    if data_send.last_mut().unwrap().stop_token >= self.rt_config.stop_token {
                                        let diff = data_send.last_mut().unwrap().stop_token - self.rt_config.stop_token;
                                        println!("In memory stealing diff at pmu {} {} with diff: {} and stop token: {}", self.x, self.y, diff, stop_token);
                                        if stop_token != diff {
                                            data_send.last_mut().unwrap().stop_token = stop_token + self.rt_config.stop_token; // update the stop token of the last element
                                        }
                                    }
                                } else { // frame not loaded yet
                                    panic!("Frame failed to load from pmu: {:?}", self.ppmu.ppmu_id);
                                }
                                route_message!(self, x_orig, y_orig, MessageType::SendData(x_orig, y_orig, data_send), self.ppmu.rt_data.send_data_to_pmu_to_load, 1, false);
                            } else { // pass the request onwards
                                route_message!(self, x_in, y_in, d_in_data, self.ppmu.rt_data.send_data_request_to_pmu, 1, false);
                            }
                        }
                        _ => panic!("Invalid load request message type"),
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
                    match d_in_data {
                        MessageType::Store(tar_x, tar_y, f, data) => {
                            // if the store request is for this pmu
                            if tar_x == self.x && tar_y == self.y {
                                let _ = self.ppmu.rt_data.frame_storage.store_data(f,  data);
                            } else { // pass the store request onwards
                                route_message!(self, tar_x, tar_y, MessageType::Store(tar_x, tar_y, f, data), self.ppmu.rt_data.send_data_to_pmu_to_store, 1, true);
                            }
                        }
                        _ => panic!("Invalid store message type"),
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
                    match d_in_data {
                        MessageType::Deallocate(x_in, y_in, f) => {
                            // deallocate frame in this pmu
                            if x_in == self.x && y_in == self.y {
                                let _ = self.ppmu.rt_data.frame_storage.deallocate(f as usize);
                            } else { // pass the deallocate request onwards
                                route_message!(self, x_in, y_in, MessageType::Deallocate(x_in, y_in, f as usize), self.ppmu.rt_data.send_deallocation_request, 1, false);
                            }
                        }
                        _ => panic!("Invalid deallocation message type"),
                    }
                }
            }
        }
        ret
    }

    fn try_free_space_response(&mut self) -> bool {
        // FREE SPACE RESPONSE
        let mut ret = false;
        for i in 0..self.ppmu.rt_data.receive_free_space_response.len() {
            if self.data_available(&self.ppmu.rt_data.receive_free_space_response[i]).is_ok_and(|x| x) {
                ret = true;
                let r1 = self.ppmu.rt_data.receive_free_space_response[i].dequeue(&self.time).unwrap().data;

                match r1 {
                    MessageType::FreeSpaceResponseNo(orig_x, orig_y, time) => {

                        self.ppmu.rt_data.most_recent_count_seen.entry((orig_x, orig_y, time as usize)).and_modify(|e| *e += 1).or_insert(1);
                        let count = *self.ppmu.rt_data.most_recent_count_seen.get(&(orig_x, orig_y, time as usize)).unwrap();

                        if orig_x == self.x && orig_y == self.y && count == self.num_neighbors &&
                            !self.ppmu.rt_data.most_recent_time_seen.contains(&(orig_x, orig_y, time as usize)) {
                            println!("************* OUT OF ON-CHIP MEMORY WITHIN DEPTH {BFS_DEPTH} AT PMU {}, {} **************", self.x, self.y);
                            // let idx = self.ppmu.rt_data.read_in_data_from_pcu_index;
                            // if self.prev_frame_valid[idx] && self.prev_frame_num_stores[idx] > 0 {
                            //     self.append_storage_location(idx, StorageLocations::OnChip(self.prev_x[idx], self.prev_y[idx], self.prev_frame[idx] as i32));
                            //     self.prev_frame_valid[idx] = false; // Mark as committed
                            // }
                            self.store_to_dram = true;     
                            self.ppmu.rt_data.space_request_in_flight = false;  
                        } else if count == self.num_neighbors - 1 && !self.ppmu.rt_data.most_recent_time_seen.contains(&(orig_x, orig_y, time as usize)) {
                            route_message!(self, orig_x, orig_y, MessageType::FreeSpaceResponseNo(orig_x, orig_y, time), self.ppmu.rt_data.send_free_space_response, 1, false);
                        }
                    }
                    MessageType::FreeSpaceResponseYes(orig_x, orig_y, time, free_x, free_y, free_frame) => {
                        self.ppmu.rt_data.most_recent_count_seen.entry((orig_x, orig_y, time as usize)).and_modify(|e| *e += 1).or_insert(1);

                        // No free space has been found yet
                        if !self.ppmu.rt_data.most_recent_time_seen.contains(&(orig_x, orig_y, time as usize)) {
                            self.ppmu.rt_data.most_recent_time_seen.insert((orig_x, orig_y, time as usize));
                            // At the origin of the request? Update prev x, y, frame
                            if orig_x == self.x && orig_y == self.y {
                                let i = self.ppmu.rt_data.read_in_data_from_pcu_index;
                                // self.append_storage_location(i, StorageLocations::OnChip(self.prev_x[i], self.prev_y[i], self.prev_frame[i] as i32));
                                self.prev_x[i] = free_x;
                                self.prev_y[i] = free_y;
                                self.prev_frame_valid[i] = true;
                                self.prev_frame[i] = free_frame;
                                self.prev_frame_num_stores[i] = 0;
                                self.ppmu.rt_data.space_request_in_flight = false;
                            } else { // Otherwise pass on the free values in correct direction
                                route_message!(self, orig_x, orig_y, r1, self.ppmu.rt_data.send_free_space_response, 1, false);
                            }
                        } else { // free space has already been found
                            route_message!(self, MessageType::Deallocate(free_x, free_y, free_frame), self.ppmu.rt_data.send_deallocation_request[i], 1, false);
                        }
    
                        // check if we've recevied all the responses we should receive
                        if *self.ppmu.rt_data.most_recent_count_seen.get(&(orig_x, orig_y, time as usize)).unwrap() == self.num_neighbors {
                            self.ppmu.rt_data.most_recent_time_seen.remove(&(orig_x, orig_y, time as usize));
                            self.ppmu.rt_data.most_recent_count_seen.remove(&(orig_x, orig_y, time as usize));
                            self.ppmu.rt_data.space_request_in_flight = false;
                        }
                    }
                    _ => panic!("Invalid free space response message type"),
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

                    match d_in {
                        MessageType::FreeSpaceRequest(orig_x, orig_y, time, bfs_depth) => {
                            self.ppmu.rt_data.request_source_channel.insert((orig_x, orig_y, time), i);

                            // If the request has already been seen here
                            // Check each condition that could cause a "No" response
                            if orig_x == self.x && orig_y == self.y || self.ppmu.rt_data.already_seen[orig_x][orig_y] == time || bfs_depth > BFS_DEPTH {
                                route_message!(self, MessageType::FreeSpaceResponseNo(orig_x, orig_y, time), self.ppmu.rt_data.send_free_space_response[i], 1, false);
                                continue;
                            }                

                            self.ppmu.rt_data.already_seen[orig_x][orig_y] = time;

                            // Check for free space
                            let prev_frame_wrapped = self.ppmu.rt_data.frame_storage.allocate();
                            if let Some(f) = prev_frame_wrapped {
                                route_message!(self, MessageType::FreeSpaceResponseYes(orig_x, orig_y, time, self.x, self.y, f), self.ppmu.rt_data.send_free_space_response[i], 1, false);
                            } else {
                                // Out of space and at depth limit
                                if bfs_depth >= BFS_DEPTH {
                                    route_message!(self, MessageType::FreeSpaceResponseNo(orig_x, orig_y, time), self.ppmu.rt_data.send_free_space_response[i], 1, false);
                                    continue;
                                }

                                // Send out other free space requests
                                let mut forwarded_count = 0;
                                for (j, r2) in self.ppmu.rt_data.send_free_space_request.iter().enumerate() {
                                    if j != i {  // 🚫 Skip the channel that sent us this request
                                        route_message!(self, MessageType::FreeSpaceRequest(orig_x, orig_y, time, bfs_depth + 1), r2, 1, false);
                                        forwarded_count += 1;
                                    } 
                                }
                            
                                // store how many forwarded requests we made to know how many to expect responses from
                                if forwarded_count > 0 {
                                    self.ppmu.rt_data.forwarded_request_count.insert((orig_x, orig_y, time), forwarded_count);
                                } else {
                                    // Couldn't forward to anyone - send NO response
                                    route_message!(self, MessageType::FreeSpaceResponseNo(orig_x, orig_y, time), 
                                                self.ppmu.rt_data.send_free_space_response[i], 1, false);
                                }
                            }
                        },
                        _ => panic!("Invalid free space request message type"),
                    }
                }
            }
        }
        ret
    }

    fn try_store_from_pcu(&mut self) -> Result<bool, ()> {
        // INCOMING DATA FROM PCU
        let mut ret = false;
        for (i, r) in self.rt_data.data_input_from_pcu.iter().enumerate() { 
            if !self.ppmu.rt_data.space_request_in_flight && !self.ppmu.rt_data.data_idling_to_store && self.data_available(r).is_ok_and(|x| x) {
                ret = true;
                if let Ok(d_in) = r.dequeue(&self.time) {

                    self.ppmu.rt_data.input_element_counter += 1;
                    if self.ppmu.rt_data.input_element_counter % 1000 == 0 {
                        println!("Received word {} from PCU at pmu {:?} at cycle {}", self.ppmu.rt_data.input_element_counter, self.ppmu.ppmu_id, self.time.tick().time());
                    }
                    

                    let d_in = d_in.data;
                    match d_in {
                        ChannelMessage::Data(d, stop) => {
                                                self.ppmu.rt_data.read_in_data = Storage { data: d, stop_token: stop };
                                                self.ppmu.rt_data.read_in_data_from_pcu_index = i;
                                                self.ppmu.rt_data.data_idling_to_store = true;
                                            },
                        ChannelMessage::End => {
                                                route_message!(self, ChannelMessage::End, self.rt_data.token_output[i].as_ref().unwrap(), 1, true);
                                                self.ppmu.rt_data.data_idling_to_store = false;
                                            },
                        ChannelMessage::Instruction(_) => {},
                        ChannelMessage::StopSim => {return Err(())},
                    }
                }
            }
        }
        Ok(ret)
    }

    fn record_stop_dimension(&mut self, rank: usize, idx: usize) {
        let mut reset_highest_stoptoken = false;
        let prev_highest_stoptoken = self.highest_stoptoken[idx];
        if rank > self.highest_stoptoken[idx] {
            self.highest_stoptoken[idx] = rank;
            reset_highest_stoptoken = true;
        }
        let dim_len = &mut self.orig_dims[idx];
        if dim_len.len() < rank + 1 {
            dim_len.resize(rank + 1, 0);
        }
        if rank == self.highest_stoptoken[idx] {
            // If this is the highest stop token, increment the dimension length
            dim_len[rank] += 1;
        }
        if reset_highest_stoptoken {
            for i in prev_highest_stoptoken..rank {
                dim_len[i] += 1;
            }
        }
    }

    fn complete_frame(&mut self, rank: usize, idx: usize) {
        if rank >= self.rt_config.stop_token && self.permute.is_empty() && !self.transpose {
            self.prev_frame_valid[idx] = false;
        }
        if rank >= self.rt_config.stop_token && (self.permute.len() > 0 || self.transpose) {
            if self.permute.len() > 0 || self.transpose {
                if self.transpose {
                    self.permute = vec![1, 0];
                }
                let channel_dims = &self.orig_dims[self.ppmu.rt_data.output_channel][0..self.orig_dims[self.ppmu.rt_data.output_channel].len() - 1];
                self.reversed_dims = channel_dims.iter().rev().cloned().collect();
                self.total_elems = self.reversed_dims.iter().product::<usize>();
            }
        }
    }

    fn store_tile(&mut self, val: Storage, idx: usize, new_location: bool) -> bool {
        let mut store: Storage = val.clone();
        if self.transpose {
            match store.data {
                Data::Tile(tile) => {
                    store.data = Data::Tile(tile.transpose());
                }
                _ => panic!("Tried to transpose non-tile data in VPMU::store_tile"),
            }
        }
        if self.store_to_dram {
            self.store_tile_off_chip(store, idx, new_location);
            true
        } else if self.prev_frame_valid[idx] && self.prev_frame_num_stores[idx] < FRAME_SIZE { 
            self.store_to_current_frame(store, idx);
            true
        } else {
            self.try_allocate_and_store(store, idx, new_location)
        }
    }

    fn try_allocate_and_store(&mut self, val: Storage, idx: usize, new_location: bool) -> bool {
        if let Some(f) = self.ppmu.rt_data.frame_storage.allocate() {
            // if self.prev_frame_valid[idx] {
            //     self.append_storage_location(idx, StorageLocations::OnChip(self.prev_x[idx], self.prev_y[idx], self.prev_frame[idx] as i32));
            // }
            if new_location && self.fifo {
                if self.x == 0 && self.y == 0 {
                    println!("Emitting token {:?} for fifo channel at pmu {} {}, cycle {}", self.token_emitted[idx], self.x, self.y, self.time.tick().time());
                }
                self.ensure_token_exists(idx);
                route_message!(self, ChannelMessage::Data(Data::Ref(self.token_emitted[idx].unwrap()), 0), self.rt_data.token_output[idx].as_ref().unwrap(), 1, true);
            } 
            self.prev_frame[idx] = f;
            self.prev_x[idx] = self.x;
            self.prev_y[idx] = self.y;
            self.prev_frame_valid[idx] = true;

            if let Ok(frame) = self.ppmu.rt_data.frame_storage.get_frame_mut(f) {
                let _ = frame.store(val);
            }

            self.prev_frame_num_stores[idx] = 1;
            self.ppmu.rt_data.data_idling_to_store = false;
            true
        } else {
            self.request_free_space(idx);
            false
        }
    }

    fn try_store_queued(&mut self) -> bool {
        // HAVE DATA WAITING TO BE STORED
        let mut ret = false;
        if !self.ppmu.rt_data.space_request_in_flight && self.ppmu.rt_data.data_idling_to_store {
            ret = true;
            let idx = self.ppmu.rt_data.read_in_data_from_pcu_index;
            let data = self.ppmu.rt_data.read_in_data.data.clone();
            let stop = self.ppmu.rt_data.read_in_data.stop_token;
            match data.clone() {
                Data::Tile(_tile) => {
                    let mut new_location = false;
                    if self.token_emitted[idx].is_none() {
                        new_location = true;
                    }
                    if self.store_tile(self.ppmu.rt_data.read_in_data.clone(), idx, new_location) {
                        let actual_storage_location = if self.store_to_dram {
                            StorageLocations::OffChip(self.ppmu.rt_data.off_chip_data.len() - 1)
                        } else {
                            StorageLocations::OnChip(self.prev_x[idx], self.prev_y[idx], self.prev_frame[idx] as i32)
                        };
                        self.ensure_token_exists(idx);
                        let storage_list = self.rt_data.data.get_mut(&self.token_emitted[idx].unwrap()).unwrap();
                        
                        if !storage_list.contains(&actual_storage_location) {
                            storage_list.push(actual_storage_location);
                        }

                        self.record_stop_dimension(stop, idx);
                        self.stop_encountered(stop, idx, new_location);
                        self.complete_frame(stop, idx);
                        self.ppmu.rt_data.data_idling_to_store = false;
                    }
                }

                Data::Ref(_reference) => {
                    todo!("Storing references is not implemented, please pack references into a tile");
                }

                Data::Scalar(_) => {
                    panic!("Received scalar in VPMU::try_store_queued, VPMU does not support scalars.");
                }
            }
        }
        ret
    }

    fn try_load(&mut self) -> bool {
        // LOADS
        let mut r = false;
        for i in 0..self.rt_data.token_input.len() {
            if self.ppmu.rt_data.load_queue.is_empty() && self.ppmu.rt_data.data_out.len() == 0 && self.ppmu.rt_data.data_requested_in_flight == false && self.fifo_load_token.is_none() {
                if self.data_available(&self.rt_data.token_input[i]).is_ok_and(|x| x) {
                    let request = self.rt_data.token_input[i].dequeue(&self.time).unwrap().data;
                    if self.x == 0 && self.y == 0 {
                        println!("Request received: {:?} at pmu {} {}", request, self.x, self.y);
                    }
                    if !self.fifo {
                        self.queue_token_for_output(request, i);
                    } else {
                        match request {
                            ChannelMessage::Data(d, stop) => {
                                self.fifo_load_token = Some((d, stop));
                            }
                            ChannelMessage::End => {
                                if self.x == 0 && self.y == 0 {
                                    println!("Received end token for fifo channel at pmu {} {}, cycle {}", self.x, self.y, self.time.tick().time());
                                }
                                self.token_input_end[i] = true;
                                self.token_emitted[i] = None;
                                if self.token_input_end.iter().all(|x| *x) {
                                    self.deallocate_all();   
                                    println!("All tokens sent by pmu x: {}, y: {} at cycle: {}", self.x, self.y, self.time.tick().time());                 
                                    NUM_INPUTS.fetch_add(self.token_input_end.len(), Ordering::SeqCst);
                                    self.store_to_dram = false;
                                }
                                route_message!(self, ChannelMessage::End, self.rt_data.data_output_to_pcu[i], 1, true);
                            }
                            ChannelMessage::Instruction(_) => {},
                            ChannelMessage::StopSim => {},
                        }
                    }
                    r = true;
                } 
            }
        }
        r
    }

    fn try_fifo_load(&mut self) -> bool {
        let mut r = false;
        if self.fifo_load_token.is_some() {
            let (token, stop) = self.fifo_load_token.clone().unwrap();
            match token {
                Data::Tile(_tile) => {
                    panic!("Received tile in try_fifo_load, when it should be a reference");
                }
                Data::Ref(reference) => {
                    if self.x == 0 && self.y == 0 {
                        println!("Fifo load firing at pmu {} {}, reference: {:?}", self.x, self.y, reference);
                    }
                    r = true;
                    // Take the value out of the map to avoid double mutable borrow
                    let data = self.rt_data.data.remove(&reference);
                    self.rt_data.data.insert(reference, Vec::new()); // Clear the data to prevent double loading
                    if self.x == 0 && self.y == 0 {
                        println!("Data for reference {:?} is: {:?}", reference, data);
                    }
                    if let Some(data_vec) = data {
                        for d in data_vec {
                            match d {
                                StorageLocations::End => {
                                    if self.x == 0 && self.y == 0 {
                                        println!("Hit end of the data in the fifo stream");
                                    }
                                    self.fifo_load_token = None;
                                }, 
                                _ => {
                                    if self.x == 0 && self.y == 0 {
                                        println!("Here we are at pmu {} {}", self.x, self.y);
                                    }
                                    self.ppmu.rt_data.load_queue.push_back((d, stop));
                                }
                            }
                        }
                    } 
                }
                Data::Scalar(_) => {
                    panic!("Received scalar in VPMU::try_fifo_load, VPMU does not support scalars.");
                }
            }
        }
        r
    }

    fn try_receive_config(&mut self) -> bool {
        // CONFIGURATION
        let mut ret = false;
        if let Some(ref recv) = self.rt_data.receive_config {
            if self.data_available(recv).is_ok_and(|x| x) {
                ret = true;
                if let Ok(d_in) = recv.dequeue(&self.time) {
                    let d_in_data = d_in.data;
                    self.deallocate_all();

                    self.rt_config.stop_token = d_in_data.rank;
                    self.permute = d_in_data.permute.clone();
                    self.transpose = d_in_data.transpose;
                    self.fifo = d_in_data.fifo;
                }
            }
        }
        ret
    }

}

impl Context for VPMU {
    fn init(&mut self) {}

    fn run(&mut self) {
        assert!(!(self.permute.len() > 0 && self.transpose));
        // setup variables

        self.token_input_end = vec![false; self.rt_data.token_input.len()];

        let mut clean_up_loops: i64 = 1000000000000000;

        while clean_up_loops > 0 {

            clean_up_loops -= 1;

            let mut _did_work = false;

            _did_work |= self.try_receive_config();

            _did_work |= self.try_receive_data_to_load_from_pmu();
            _did_work |= self.try_send_to_pcu();
            _did_work |= self.try_accumulate_data();
            _did_work |= self.try_load_request_from_pmu();
            _did_work |= self.try_receive_data_from_pmu_to_store();
            _did_work |= self.try_deallocate();
            _did_work |= self.try_free_space_response();
            _did_work |= self.try_free_space_request();
            _did_work |= self.try_fifo_load();
            _did_work |= match self.try_store_from_pcu() {
                Ok(did_work) => did_work,
                Err(_) => {
                    println!("Received StopSim in VPMU at pmu {} {}, exiting.", self.x, self.y);
                    return;
                }
            };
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