// CRITICAL TODOS: 
    // - repeat ref
    // - fifo works with repeats (just need repeat ref working)
    // - expand off chip capabilites / accuracy 
    // - include prefetching with off chip

// Expand ref instead of repeat ref??

// TODO: Off chip memory with ramulator - make off chip more realistic

// TODO: intentionally back pressure on user determined level?

// Make a simple version without dynamism but more accurate off-chip, compare results

// TODO: Tiling
//  - TODO: Store references instead of just Tiles
//  - TODO: Static vs dynamic dimension information can be given by Gina

// TODO: Prefetching from main memory: this is done in plasticine, pandas, clearly area for huge performance boost

// CONSIDERATIONS: 
// - Factor out or formal bound on size of hash maps and vectors? Hardware has to be able to store metadata
// - I think data_requested_in_flight is more restrictive than necessary but if it's relaxed we have to be careful about the order in which data arrives
// - Permute doesn't work, transpose does work, but neither with Gina's tiling. Might be that neither is ever necessary

use std::{collections::HashMap, sync::atomic::AtomicUsize, vec};
use dam::{channel::{Receiver, Sender}, context::Context, dam_macros::context_macro, types::DAMType};
use super::pmu_utils::config::{BFS_DEPTH, FRAME_SIZE};
use crate::hwsim::{hwlib::{pmu::RtConfig, pmu_utils::{config::USE_RAMULATOR, enums::{Coordinates, DataMessage, LoadStoreBuffers, MemoryManager, PMUChannels, PMURepeatConfig, Request, RequestTracker, StoreState, TransformConfig, VPMUChannels}}}, types::{ChannelMessage, Data, Storage}};
use crate::hwsim::hwlib::pmu_utils::permute::permuted_to_original_flat_index;

use crate::hwsim::hwlib::pmu_utils::enums::{MessageType, StorageLocations};
use crate::route_message;
use crate::route_message;

static PMU_REFERENCE_COUNTER: AtomicUsize = AtomicUsize::new(0);
use crate::hwsim::hwlib::pmu_utils::config::NUM_INPUTS;


pub struct PPMU {
    pub memory: MemoryManager,
    request_tracker: RequestTracker,
    pub transforms: TransformConfig,
    pub stop_token: usize, 
    pub buffers: LoadStoreBuffers,
    // Ramulator channels
    pub ramulator_store_sender: Option<Sender<Coordinates>>,
    pub ramulator_store_addr_receiver: Option<Receiver<usize>>,
    pub ramulator_load_sender: Option<Sender<usize>>,
    pub ramulator_load_time_receiver: Option<Receiver<usize>>,
    pub buffers: LoadStoreBuffers,
    // Ramulator channels
    pub ramulator_store_sender: Option<Sender<Coordinates>>,
    pub ramulator_store_addr_receiver: Option<Receiver<usize>>,
    pub ramulator_load_sender: Option<Sender<usize>>,
    pub ramulator_load_time_receiver: Option<Receiver<usize>>,
}

#[context_macro]
pub struct VPMU {
    pmu_id: Option<usize>,
    grid_width: usize, 
    grid_height: usize,
    pub coords: Coordinates,    
    p_channels: PMUChannels,
    pub v_channels: VPMUChannels,
    pub ppmu: PPMU, 
    pub data: HashMap<usize, Vec<StorageLocations>>,
    num_neighbors: usize, // Ordering of neighbors is always left, right, up, down (skipping when at edge)
    pub total_num_read_channels: usize,
    token_emitted: Option<usize>, // records whether a token has been emitted
    pub store_state: StoreState,
    pub token_input_end: bool,
}

#[macro_export]
macro_rules! route_message {
    ($s:expr, $snd_data:expr, $channel:expr, $channel_time:expr) => {
        $channel.enqueue(&$s.time, 
            dam::channel::ChannelElement {
                time: $s.time.tick() + $channel_time as u64, 
                data: $snd_data
            }
        ).unwrap();   
    };
    ($s:expr, $target_coords:expr, $snd_data:expr, $channels:expr, $channel_time:expr) => {
        if let Some(index) = $s.get_routing_index($target_coords) {
            route_message!($s, $snd_data, $channels[index], $channel_time);
        }
    };
}

impl VPMU {
    fn get_routing_index(&self, target: Coordinates) -> Option<usize> {
        self.coords.routing_index_to(target, self.grid_width, self.grid_height)
    }

    pub fn new(
        // ppmu initialization stuff
        send_data: Vec<Sender<MessageType>>,
        receive_data: Vec<Receiver<MessageType>>,
        send_data_request: Vec<Sender<MessageType>>,
        receive_data_request: Vec<Receiver<MessageType>>,
        receive_free_space_request: Vec<Receiver<MessageType>>,
        send_free_space_response: Vec<Sender<MessageType>>,
        send_free_space_request: Vec<Sender<MessageType>>,
        receive_free_space_response: Vec<Receiver<MessageType>>,
        receive_deallocation_request: Vec<Receiver<MessageType>>,
        send_deallocation_request: Vec<Sender<MessageType>>,
        
        x_id: usize, y_id: usize, n: usize, m: usize,
    
        // vpmu initialization stuff
        stop_token: usize,
        receive_config: Option<Receiver<RtConfig>>,
        repeat_input: Option<Receiver<ChannelMessage>>,
        ramulator_store_sender: Option<Sender<Coordinates>>,
        ramulator_store_addr_receiver: Option<Receiver<usize>>,
        ramulator_load_sender: Option<Sender<usize>>,
        ramulator_load_time_receiver: Option<Receiver<usize>>,
        ramulator_store_sender: Option<Sender<Coordinates>>,
        ramulator_store_addr_receiver: Option<Receiver<usize>>,
        ramulator_load_sender: Option<Sender<usize>>,
        ramulator_load_time_receiver: Option<Receiver<usize>>,
    
        ) -> VPMU {
        let coords = Coordinates::new(x_id, y_id);

        let p_channels = PMUChannels {
            send_data,
            receive_data,
            send_data_request, 
            receive_data_request, 
            send_free_space_request,
            receive_free_space_request, 
            send_free_space_response, 
            receive_free_space_response, 
            send_deallocation_request, 
            receive_deallocation_request,
        };

        let v_channels = VPMUChannels {
            data_input_from_pcu: None,
            token_output: None,
            token_input: None,
            data_output_to_pcu: None,
            receive_config, 
            repeat_input,
        };

        let ppmu = PPMU {
            memory: MemoryManager::new(),
            request_tracker: RequestTracker::new(n, m),
            transforms: TransformConfig::new(),
            stop_token,
            buffers: LoadStoreBuffers::new(),
            ramulator_store_sender,
            ramulator_store_addr_receiver,
            ramulator_load_sender,
            ramulator_load_time_receiver,
            ramulator_store_sender,
            ramulator_store_addr_receiver,
            ramulator_load_sender,
            ramulator_load_time_receiver,
        };
        let mut num_neighbors = 4;
        if coords.x == 0 { num_neighbors -= 1; }
        if coords.y == 0 { num_neighbors -= 1; }
        if coords.x == n - 1 { num_neighbors -= 1; }
        if coords.y == m - 1 { num_neighbors -= 1; }

        let vpmu = VPMU {
            context_info: Default::default(),
            pmu_id: None,
            ppmu,
            coords: coords,
            grid_width: n,
            grid_height: m,
            p_channels,
            v_channels,
            data: HashMap::new(),
            num_neighbors,  
            total_num_read_channels: 27,
            store_state: StoreState::new(coords),
            token_input_end: false,
            token_emitted: None,
        };

        // attach senders and receivers of PPMU
        vpmu.p_channels.receive_data.iter().for_each(|r| r.attach_receiver(&vpmu)); 
        vpmu.p_channels.receive_data_request.iter().for_each(|r| r.attach_receiver(&vpmu));
        vpmu.p_channels.send_data.iter().for_each(|s| s.attach_sender(&vpmu)); 
        vpmu.p_channels.send_data_request.iter().for_each(|s| s.attach_sender(&vpmu));
        vpmu.p_channels.receive_free_space_request.iter().for_each(|r| r.attach_receiver(&vpmu));
        vpmu.p_channels.send_free_space_response.iter().for_each(|s| s.attach_sender(&vpmu));
        vpmu.p_channels.send_free_space_request.iter().for_each(|r| r.attach_sender(&vpmu));
        vpmu.p_channels.receive_free_space_response.iter().for_each(|s| s.attach_receiver(&vpmu));
        vpmu.p_channels.receive_deallocation_request.iter().for_each(|r| r.attach_receiver(&vpmu)); 
        vpmu.p_channels.send_deallocation_request.iter().for_each(|s| s.attach_sender(&vpmu));

        // attach senders and receivers of VPMU
        vpmu.v_channels.receive_config.as_ref().map(|r| r.attach_receiver(&vpmu));
        vpmu.v_channels.repeat_input.as_ref().map(|r| r.attach_receiver(&vpmu));

        // Attach Ramulator channels if present
        if let Some(r) = &vpmu.ppmu.ramulator_store_addr_receiver {
            r.attach_receiver(&vpmu);
        }
        if let Some(r) = &vpmu.ppmu.ramulator_load_time_receiver {
            r.attach_receiver(&vpmu);
        }
        if let Some(s) = &vpmu.ppmu.ramulator_store_sender {
            s.attach_sender(&vpmu);
        }
        if let Some(s) = &vpmu.ppmu.ramulator_load_sender {
            s.attach_sender(&vpmu);
        }


        // Attach Ramulator channels if present
        if let Some(r) = &vpmu.ppmu.ramulator_store_addr_receiver {
            r.attach_receiver(&vpmu);
        }
        if let Some(r) = &vpmu.ppmu.ramulator_load_time_receiver {
            r.attach_receiver(&vpmu);
        }
        if let Some(s) = &vpmu.ppmu.ramulator_store_sender {
            s.attach_sender(&vpmu);
        }
        if let Some(s) = &vpmu.ppmu.ramulator_load_sender {
            s.attach_sender(&vpmu);
        }


        vpmu
    }

    // VPMU outputs appropriate tokens when stops of large enough rank are seen
    // it also stores the locations of data to it's own memory
    fn stop_encountered(&mut self, rank: usize) {
        if rank < self.ppmu.stop_token {return}

        self.ensure_token_exists(); 

        if !self.ppmu.transforms.fifo { 
            route_message!(self, ChannelMessage::Data(Data::Ref(self.token_emitted.unwrap()), rank - self.ppmu.stop_token), self.v_channels.token_output.as_ref().unwrap(), 1);
        }

        if self.ppmu.transforms.fifo {
            let storage_list = self.data.get_mut(&self.token_emitted.unwrap()).unwrap();
            storage_list.push(StorageLocations::End);
        }

        self.token_emitted = None;       
    }

    // non-blocking check of DAM channels for data
    pub fn data_available<T: DAMType>(&self, r: &Receiver<T>) -> Result<bool, ()> {
        match r.peek() {
            dam::channel::PeekResult::Something(channel_element) => return Ok(channel_element.time <= self.time.tick()),
            dam::channel::PeekResult::Nothing(_) => return Ok(false),
            dam::channel::PeekResult::Closed => Err(()),
        } 
    }

    fn ensure_token_exists(&mut self) {
        if self.token_emitted.is_none() {
            self.token_emitted = Some(PMU_REFERENCE_COUNTER.fetch_add(1, std::sync::atomic::Ordering::SeqCst));
            self.data.insert(self.token_emitted.unwrap(), Vec::new());
        }
    }

    pub fn deallocate_all(&mut self) {
        // clear VPMU
        self.ppmu.memory.off_chip_data.clear();
        for (_channel, vector) in self.data.iter() {
            for storage_location in vector.iter() {
                match storage_location {
                    StorageLocations::OnChip(coords, frame, _loc_in_frame) => {
                        if *coords == self.coords { // deallocate from on chip at this pmu
                            let _ = self.ppmu.memory.frame_storage.deallocate(*frame as usize);
                        } else { // send deallocate message
                            route_message!(self, *coords, MessageType::Deallocate(*coords, *frame as usize), self.p_channels.send_deallocation_request, 1);
                        }
                    }
                    _ => {}
                }
            }
        }
    }

    fn request_free_space(&mut self) {
        self.store_state.prev_frames.reset(self.coords);

        let t = self.time.tick().time() as usize;
        self.ppmu.request_tracker.already_seen.insert(self.coords, t);

        for sender in &self.p_channels.send_free_space_request {
            route_message!(self, MessageType::FreeSpaceRequest(self.coords, t, 1), sender, 1);
        }

        self.ppmu.buffers.space_request_in_flight = true;
    }

    fn store_tile_off_chip(&mut self, vals: Storage) {
        if USE_RAMULATOR {
            if let Some(sender) = &self.ppmu.ramulator_store_sender {
                // Send store request to Ramulator
                route_message!(self, self.coords, sender, 1);
                
                // Wait for address from Ramulator -> this is blocking, eventually needs to be non-blocking
                if let Some(receiver) = &self.ppmu.ramulator_store_addr_receiver {
                    if self.data_available(receiver).is_ok_and(|x| x) {
                        if let Ok(addr) = receiver.dequeue(&self.time) {
                            // Store mapping of address to data
                            self.ppmu.memory.store_off_chip(vals, addr.data as usize);
                        }
                    }
                }
            }
        } else {
            // Use the length of off_chip_data as the next address
            let addr = self.ppmu.memory.off_chip_data.len();
            self.ppmu.memory.store_off_chip(vals, addr);
        }
        self.store_state.data_idling_to_store = false;
    }

    fn store_to_current_frame(&mut self, val: Storage) {
        self.store_state.prev_frames.num_stores += 1;

        if self.coords == self.store_state.prev_frames.coords {
            if let Ok(frame) = self.ppmu.memory.frame_storage.get_frame_mut(self.store_state.prev_frames.frame_id) {
                if frame.num_stored < FRAME_SIZE {
                    let _ = frame.store(val);
                }
            }
        } else {
            self.send_to_remote(val);
        }

        self.store_state.data_idling_to_store = false;
    }

    fn send_to_remote(&mut self, val: Storage) {
        let coords = self.store_state.prev_frames.coords;
        let frame = self.store_state.prev_frames.frame_id;
        route_message!(self, coords, MessageType::Store(coords, frame, val), self.p_channels.send_data, 1);
    }

    fn try_receive_data(&mut self) -> bool {
        // INCOMING DATA BEING LOADED
        let mut ret = false;
        for r in self.p_channels.receive_data.iter() {
            if self.data_available(r).is_ok_and(|x| x) {
                if let Ok(d_in) = r.dequeue(&self.time) {
                    ret = true;
                    match d_in.data {
                        MessageType::SendData(tar_coords, data) => {
                            match data {
                                DataMessage::Storage(data) => {
                                    if tar_coords == self.coords {
                                        if self.ppmu.transforms.permute.len() == 0 && !self.ppmu.transforms.transpose {
                                            self.ppmu.buffers.data_out.push(data);
                                        } else {
                                            self.ppmu.buffers.data_out.push(data);
                                            self.ppmu.transforms.current_permute_index += 1;
                                        }   
                                    } else {
                                        // Pass on the message to the appropriate pmu
                                        route_message!(self, tar_coords, MessageType::SendData(tar_coords, DataMessage::Storage(data)), self.p_channels.send_data, 1);
                                        continue;
                                    }
                                },
                                DataMessage::End => {
                                    self.ppmu.buffers.data_requested_in_flight = false;
                                }
                            }
                        },
                        MessageType::Store(tar_coords, f, data) => {
                            // if the store request is for this pmu
                            if tar_coords == self.coords {
                                let _ = self.ppmu.memory.frame_storage.store_data(f,  data);
                            } else { // pass the store request onwards
                                route_message!(self, tar_coords, MessageType::Store(tar_coords, f, data), self.p_channels.send_data, 1);
                            }
                        }
                        _ => {
                            panic!("Received invalid message type in try_receive_data at PPMU: {:?}", self.pmu_id);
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
        
        if !self.ppmu.buffers.data_requested_in_flight && 
           !self.ppmu.buffers.data_out.is_empty() {
            ret = true;
            
            // Send only the front element of data_out and remove it
            if !self.ppmu.buffers.data_out.is_empty() {
                let mut stored_data = self.ppmu.buffers.data_out.remove(0);
                if stored_data.stop_token >= self.ppmu.stop_token && self.ppmu.transforms.repeat_config != PMURepeatConfig::NoRepeat { //  && self.ppmu.transforms.repeat_config != PMURepeatConfig::RepeatRef(_)
                    if self.store_state.repeat_count == None {
                        stored_data.stop_token += 1;
                    } else {
                        stored_data.stop_token = self.ppmu.stop_token
                    }
                }
                route_message!(self, ChannelMessage::Data(stored_data.data, stored_data.stop_token), self.v_channels.data_output_to_pcu.as_ref().unwrap(), 1);
            }                
        }
        ret
    }

    fn try_accumulate_data(&mut self) -> bool {
        // ACCUMULATE DATA TO SEND TO PCU
        let mut ret = false;
        while !self.ppmu.buffers.data_requested_in_flight && 
          !self.ppmu.buffers.load_queue.is_empty() && self.ppmu.buffers.data_out.is_empty() {
            if self.ppmu.transforms.permute.len() == 0 && !self.ppmu.transforms.transpose {
                let (storage_locations, stop_token, deallocate) = self.ppmu.buffers.load_queue.pop_front().unwrap();
                match storage_locations {
                    StorageLocations::OnChip(tar_coords, frame, loc_in_frame) => {
                        if tar_coords == self.coords { // data is stored in this ppmu
                            ret = true;
                            if let Ok(frame_ref) = self.ppmu.memory.frame_storage.get_frame(frame as usize) {
                                if self.ppmu.transforms.fifo {
                                    self.ppmu.buffers.data_out.push(frame_ref.retrieve(loc_in_frame).clone());
                                    // Less than perfect deallocation, but it works for now
                                    if loc_in_frame == frame_ref.num_stored - 1 && deallocate {
                                        self.ppmu.memory.frame_storage.deallocate(frame as usize).unwrap();
                                    }
                                } else {
                                    for s in frame_ref.retrieve_all() {
                                        self.ppmu.buffers.data_out.push(s.clone());
                                    }
                                }
                                
                                if self.ppmu.buffers.data_out.last_mut().unwrap().stop_token >= self.ppmu.stop_token && !self.ppmu.transforms.fifo {
                                    let diff = self.ppmu.buffers.data_out.last_mut().unwrap().stop_token - self.ppmu.stop_token;
                                    if stop_token != diff {
                                        self.ppmu.buffers.data_out.last_mut().unwrap().stop_token = stop_token + self.ppmu.stop_token; // update the stop token of the last element
                                    }
                                }
                            }
                        } else { // data needs to be retreived from elsewhere
                            self.ppmu.buffers.data_requested_in_flight = true;
                            route_message!(self, tar_coords, MessageType::RequestData(tar_coords, frame, self.coords, stop_token, loc_in_frame, deallocate), self.p_channels.send_data_request, 1);
                        }
                    },
                    StorageLocations::OffChip(offset) => {
                        if USE_RAMULATOR {
                            if let Some(sender) = &self.ppmu.ramulator_load_sender {
                                // Send load request to Ramulator
                                route_message!(self, self.ppmu.memory.off_chip_addresses[offset], sender, 1);
                                
                                // Wait for timing response from Ramulator -> this is currently blocking, eventually needs to be non-blocking
                                if let Some(receiver) = &self.ppmu.ramulator_load_time_receiver {
                                    if self.data_available(receiver).is_ok_and(|x| x) {
                                        if let Ok(_timing) = receiver.dequeue(&self.time) {
                                            // Get data and adjust timing
                                            // self.time.incr_cycles(timing.data as u64);
                                            // Don't actually need to do anything here, the time is already incremented by the ramulator
                                        }
                                    }
                                }
                            } 
                        } 
                        // Existing non-Ramulator path
                        self.ppmu.buffers.data_out.push(self.ppmu.memory.off_chip_data[offset].clone());
                        if self.ppmu.transforms.fifo {
                            // No way to deallocate off chip because it's just an incrementing vector - todo someday
                        } 
                        
                        if self.ppmu.buffers.data_out.last_mut().unwrap().stop_token >= self.ppmu.stop_token {
                            let diff = self.ppmu.buffers.data_out.last_mut().unwrap().stop_token - self.ppmu.stop_token;
                            if stop_token != diff {
                                self.ppmu.buffers.data_out.last_mut().unwrap().stop_token = stop_token + self.ppmu.stop_token;
                            if let Some(sender) = &self.ppmu.ramulator_load_sender {
                                // Send load request to Ramulator
                                route_message!(self, self.ppmu.memory.off_chip_addresses[offset], sender, 1);
                                
                                // Wait for timing response from Ramulator -> this is currently blocking, eventually needs to be non-blocking
                                if let Some(receiver) = &self.ppmu.ramulator_load_time_receiver {
                                    if self.data_available(receiver).is_ok_and(|x| x) {
                                        if let Ok(_timing) = receiver.dequeue(&self.time) {
                                            // Get data and adjust timing
                                            // self.time.incr_cycles(timing.data as u64);
                                            // Don't actually need to do anything here, the time is already incremented by the ramulator
                                        }
                                    }
                                }
                            } 
                        } 
                        // Existing non-Ramulator path
                        self.ppmu.buffers.data_out.push(self.ppmu.memory.off_chip_data[offset].clone());
                        if self.ppmu.transforms.fifo {
                            // No way to deallocate off chip because it's just an incrementing vector - todo someday
                        } 
                        
                        if self.ppmu.buffers.data_out.last_mut().unwrap().stop_token >= self.ppmu.stop_token {
                            let diff = self.ppmu.buffers.data_out.last_mut().unwrap().stop_token - self.ppmu.stop_token;
                            if stop_token != diff {
                                self.ppmu.buffers.data_out.last_mut().unwrap().stop_token = stop_token + self.ppmu.stop_token;
                            }
                        }
                    },
                    StorageLocations::End => {
                        // We have reached the end of the load queue, so we can stop
                        self.ppmu.buffers.load_queue.pop_front();
                        break;
                    }
                }
            } else { // When we have to permute the data, the order it's loaded matters
                if self.ppmu.transforms.current_permute_index >= self.ppmu.transforms.total_elems {
                    // If we have already permuted all the data, we can stop
                    self.ppmu.buffers.load_queue.pop_front();
                    self.ppmu.transforms.orig_dims = Vec::new();
                    self.ppmu.transforms.total_elems = 0;
                    self.ppmu.transforms.reversed_dims = Vec::new();
                    break;
                }                
                let perm = &self.ppmu.transforms.permute;
                
                let perm_dims: Vec<usize> = perm.iter().map(|&d| self.ppmu.transforms.reversed_dims[d]).collect();

                // fetch the next value
                let out_flat = self.ppmu.transforms.current_permute_index;
                let orig_flat = permuted_to_original_flat_index(out_flat, &self.ppmu.transforms.reversed_dims, perm);
                self.ppmu.transforms.loc_in_frame = orig_flat % FRAME_SIZE;

                let (storage_locations, stop_token, deallocate) = &self.ppmu.buffers.load_queue[orig_flat / FRAME_SIZE]; // todo: The StopToken behavior here is still broken.
                let mut value = match storage_locations {
                    StorageLocations::OnChip(tar_coords, frame, _loc_in_frame) => {
                        if *tar_coords == self.coords { // data is stored in this ppmu
                            ret = true;
                            let frame_ref = self.ppmu.memory.frame_storage.get_frame(*frame as usize).unwrap();
                            let mut loaded = frame_ref.retrieve(self.ppmu.transforms.loc_in_frame).clone();
                            loaded.stop_token = loaded.stop_token + stop_token;
                            loaded
                        } else { // data needs to be retreived from elsewhere
                            self.ppmu.buffers.data_requested_in_flight = true;
                            route_message!(self, *tar_coords, MessageType::RequestData(*tar_coords, *frame, self.coords, *stop_token, 0, *deallocate), self.p_channels.send_data_request, 1);
                            break;
                        }
                    },
                    StorageLocations::OffChip(offset) => {
                        if USE_RAMULATOR {
                            panic!("Load ramulator");
                        } else { // simulating loading from off chip   
                            let loaded = self.ppmu.memory.off_chip_data.get(offset + self.ppmu.transforms.loc_in_frame).unwrap().clone();
                            loaded // loading from off chip
                        }
                    },
                    StorageLocations::End => {
                        // We have reached the end of the load queue, so we can stop
                        self.ppmu.buffers.load_queue.pop_front();
                        break;
                    }
                };

                // Update the stop token of value to match the permutted or tranposed dimensions
                let mut stop_token = self.ppmu.transforms.highest_stoptoken;
                let curr_idx = self.ppmu.transforms.current_permute_index + 1;
                for i in 0..self.ppmu.transforms.reversed_dims.len() {
                    let prod: usize = perm_dims[i..perm_dims.len()].iter().product();
                    if curr_idx % prod != 0 {
                        stop_token -= 1; // stop tokens are 1-indexed
                    } else {
                        break;
                    }
                }

                value.stop_token = stop_token;

                // emit the real data
                self.ppmu.buffers.data_out.push(value);

                // advance to the next element
                self.ppmu.transforms.current_permute_index += 1;
            }
            
        }
        if ret == false {
            ret = self.try_accumulate_for_neighbor();
        }
        ret
    }

    // This is so that we don't send entire pages at once, but we instead abide by bandwidth limits
    fn try_accumulate_for_neighbor(&mut self) -> bool {
        if !self.ppmu.buffers.requested_data.is_empty() {
            let req = self.ppmu.buffers.requested_data.remove(0);
            match req {
                MessageType::RequestData(_in_coords, f, orig_coords, stop_token, location_in_frame, deallocate) => {
                    if let Ok(frame_ref) = self.ppmu.memory.frame_storage.get_frame(f as usize) {
                        let mut data_send;
                        if self.ppmu.transforms.fifo {
                            data_send = DataMessage::Storage(frame_ref.retrieve(location_in_frame).clone());
                            if location_in_frame == frame_ref.num_stored - 1 && deallocate {
                                // Less than perfect deallocation, but it works for now
                                self.ppmu.memory.frame_storage.deallocate(f as usize).unwrap();
                            }
                            route_message!(self, orig_coords, MessageType::SendData(orig_coords, data_send), self.p_channels.send_data, 1);
                            data_send = DataMessage::End;
                            route_message!(self, orig_coords, MessageType::SendData(orig_coords, data_send), self.p_channels.send_data, 1);
                        } else {
                            let num_in_frame = self.ppmu.memory.frame_storage.get_store_count(f);
                            let mut data = frame_ref.retrieve(self.ppmu.buffers.data_collected_count).clone();
                            // data_send.extend(frame_ref.retrieve_all().iter().cloned());
                            if data.stop_token >= self.ppmu.stop_token {
                                let diff = data.stop_token - self.ppmu.stop_token;
                                if stop_token != diff {
                                    data.stop_token = stop_token + self.ppmu.stop_token; // update the stop token of the last element
                                }
                            }
                            self.ppmu.buffers.data_collected_count += 1;
                            data_send = DataMessage::Storage(data.clone());
                            route_message!(self, orig_coords, MessageType::SendData(orig_coords, data_send), self.p_channels.send_data, 1);
                            if self.ppmu.buffers.data_collected_count == num_in_frame {
                                data_send = DataMessage::End;
                                self.ppmu.buffers.data_collected_count = 0;
                                route_message!(self, orig_coords, MessageType::SendData(orig_coords, data_send), self.p_channels.send_data, 1);
                            }
                        }
                        return true;
                    } else { // frame not loaded yet
                        panic!("Frame failed to load from pmu: {:?}", self.pmu_id);
                    }
                }, 
                _ => panic!("Invalid request data message type"),
            }
        }
        false
    }

    fn try_load_request_from_pmu(&mut self) -> bool {
        // INCOMING LOAD REQUEST FROM PMU
        let mut ret = false;
        for r in self.p_channels.receive_data_request.iter() {                
            if self.data_available(r).is_ok_and(|x| x) {
                ret = true;
                if let Ok(d_in) = r.dequeue(&self.time) {
                    let d_in_data = d_in.data;
                    match d_in_data {
                        MessageType::RequestData(in_coords, _f, _orig_coords, _stop_token, _location_in_frame, _deallocate) => {
                            // if the request is for this pmu
                            if in_coords == self.coords {
                                self.ppmu.buffers.requested_data.push(d_in_data);                                
                            } else { // pass the request onwards
                                route_message!(self, in_coords, d_in_data, self.p_channels.send_data_request, 1);
                            }
                        }
                        _ => panic!("Invalid load request message type"),
                    }                    
                }
            }
        }
        ret
    }

    fn try_deallocate(&mut self) -> bool {
        // INCOMING DEALLOCATE REQUEST
        let mut ret = false;
        for r in self.p_channels.receive_deallocation_request.iter() {
            if self.data_available(r).is_ok_and(|x| x) {
                ret = true;
                if let Ok(d_in) = r.dequeue(&self.time) {
                    let d_in_data = d_in.data;
                    match d_in_data {
                        MessageType::Deallocate(coords_in, f) => {
                            // deallocate frame in this pmu
                            if coords_in == self.coords {
                                let _ = self.ppmu.memory.frame_storage.deallocate(f as usize);
                            } else { // pass the deallocate request onwards
                                route_message!(self, coords_in, MessageType::Deallocate(coords_in, f as usize), self.p_channels.send_deallocation_request, 1);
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
        for i in 0..self.p_channels.receive_free_space_response.len() {
            if self.data_available(&self.p_channels.receive_free_space_response[i]).is_ok_and(|x| x) {
                ret = true;
                let r1 = self.p_channels.receive_free_space_response[i].dequeue(&self.time).unwrap().data;

                match r1 {
                    MessageType::FreeSpaceResponseNo(orig_coords, time) => {

                        let req = Request::new(orig_coords, time as usize);
                        self.ppmu.request_tracker.most_recent_count_seen.entry(req).and_modify(|e| *e += 1).or_insert(1);
                        let count = *self.ppmu.request_tracker.most_recent_count_seen.get(&req).unwrap();

                        if orig_coords == self.coords && count >= self.num_neighbors - 1 &&
                            !self.ppmu.request_tracker.most_recent_time_seen.contains(&req) {
                            println!("************* OUT OF ON-CHIP MEMORY WITHIN DEPTH {BFS_DEPTH} AT PMU {} **************", self.coords);
                            self.ppmu.memory.store_to_dram = true;     
                            self.ppmu.buffers.space_request_in_flight = false;  
                        } else if count == self.num_neighbors - 1 && !self.ppmu.request_tracker.most_recent_time_seen.contains(&req) {
                            route_message!(self, orig_coords, MessageType::FreeSpaceResponseNo(orig_coords, time), self.p_channels.send_free_space_response, 1);
                        }
                    }
                    MessageType::FreeSpaceResponseYes(orig_coords, time, free_coords, free_frame) => {
                        let req = Request::new(orig_coords, time as usize);
                        self.ppmu.request_tracker.most_recent_count_seen.entry(req).and_modify(|e| *e += 1).or_insert(1);

                        // No free space has been found yet
                        if !self.ppmu.request_tracker.most_recent_time_seen.contains(&req) {
                            self.ppmu.request_tracker.most_recent_time_seen.insert(req);
                            // At the origin of the request? Update prev x, y, frame
                            if orig_coords == self.coords {
                                self.store_state.prev_frames.set(free_coords, true, free_frame, 0);
                                self.ppmu.buffers.space_request_in_flight = false;
                            } else { // Otherwise pass on the free values in correct direction
                                route_message!(self, orig_coords, r1, self.p_channels.send_free_space_response, 1);
                            }
                        } else { // free space has already been found
                            route_message!(self, MessageType::Deallocate(free_coords, free_frame), self.p_channels.send_deallocation_request[i], 1);
                        }
    
                        // check if we've recevied all the responses we should receive
                        if *self.ppmu.request_tracker.most_recent_count_seen.get(&req).unwrap() == self.num_neighbors {
                            self.ppmu.request_tracker.most_recent_time_seen.remove(&req);
                            self.ppmu.request_tracker.most_recent_count_seen.remove(&req);
                            self.ppmu.buffers.space_request_in_flight = false;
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
        for (i, r) in self.p_channels.receive_free_space_request.iter().enumerate() {
            if self.data_available(r).is_ok_and(|x| x) {                
                if let Ok(d_in) = r.dequeue(&self.time) {
                    ret = true;
                    let d_in = d_in.data;

                    match d_in {
                        MessageType::FreeSpaceRequest(orig_coords, time, bfs_depth) => {
                            let req = Request::new(orig_coords, time as usize);
                            self.ppmu.request_tracker.request_source_channel.insert(req, i);

                            // If the request has already been seen here
                            // Check each condition that could cause a "No" response
                            if orig_coords == self.coords || self.ppmu.request_tracker.already_seen.get(&orig_coords).copied().unwrap_or(0) == time || bfs_depth > BFS_DEPTH {
                                route_message!(self, MessageType::FreeSpaceResponseNo(orig_coords, time), self.p_channels.send_free_space_response[i], 1);
                                continue;
                            }                

                            self.ppmu.request_tracker.already_seen.insert(orig_coords, time);

                            // Check for free space
                            let prev_frame_wrapped = self.ppmu.memory.allocate_frame();
                            if let Some(f) = prev_frame_wrapped {
                                route_message!(self, MessageType::FreeSpaceResponseYes(orig_coords, time, self.coords, f), self.p_channels.send_free_space_response[i], 1);
                            } else {
                                // Out of space and at depth limit
                                if bfs_depth >= BFS_DEPTH {
                                    route_message!(self, MessageType::FreeSpaceResponseNo(orig_coords, time), self.p_channels.send_free_space_response[i], 1);
                                    continue;
                                }
                                // Send out other free space requests
                                let mut forwarded_count = 0;
                                for (j, r2) in self.p_channels.send_free_space_request.iter().enumerate() {
                                    if j != i {  // 🚫 Skip the channel that sent us this request
                                        route_message!(self, MessageType::FreeSpaceRequest(orig_coords, time, bfs_depth + 1), r2, 1);
                                        forwarded_count += 1;
                                    } 
                                }
                            
                                // store how many forwarded requests we made to know how many to expect responses from
                                if forwarded_count > 0 {
                                    let req = Request::new(orig_coords, time);
                                    self.ppmu.request_tracker.forwarded_request_count.insert(req, forwarded_count);
                                } else {
                                    // Couldn't forward to anyone - send NO response
                                    route_message!(self, MessageType::FreeSpaceResponseNo(orig_coords, time), self.p_channels.send_free_space_response[i], 1);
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
        let r = self.v_channels.data_input_from_pcu.as_ref().unwrap(); 
        if !self.ppmu.buffers.space_request_in_flight && !self.store_state.data_idling_to_store && self.data_available(r).is_ok_and(|x| x) {
            ret = true;
            if let Ok(d_in) = r.dequeue(&self.time) {

                self.store_state.input_element_counter += 1;
                if self.store_state.input_element_counter % 1000 == 0 {
                    println!("Received word {} from PCU at pmu {:?} at cycle {}", self.store_state.input_element_counter, self.coords, self.time.tick().time());
                }
                

                let d_in = d_in.data;
                match d_in {
                    ChannelMessage::Data(d, stop) => {
                                            self.store_state.read_in_data = Storage { data: d, stop_token: stop };
                                            self.store_state.data_idling_to_store = true;
                                        },
                    ChannelMessage::End => {
                                            route_message!(self, ChannelMessage::End, self.v_channels.token_output.as_ref().unwrap(), 1);
                                            self.store_state.data_idling_to_store = false;
                                        },
                    ChannelMessage::Instruction(_) => {},
                    ChannelMessage::StopSim => {return Err(())},
                }
            }
        }
        Ok(ret)
    }

    fn record_stop_dimension(&mut self, rank: usize) {
        let mut reset_highest_stoptoken = false;
        let prev_highest_stoptoken = self.ppmu.transforms.highest_stoptoken;
        if rank > self.ppmu.transforms.highest_stoptoken {
            self.ppmu.transforms.highest_stoptoken = rank;
            reset_highest_stoptoken = true;
        }
        let dim_len = &mut self.ppmu.transforms.orig_dims;
        if dim_len.len() < rank + 1 {
            dim_len.resize(rank + 1, 0);
        }
        if rank == self.ppmu.transforms.highest_stoptoken {
            // If this is the highest stop token, increment the dimension length
            dim_len[rank] += 1;
        }
        if reset_highest_stoptoken {
            for i in prev_highest_stoptoken..rank {
                dim_len[i] += 1;
            }
        }
    }

    fn complete_frame(&mut self, rank: usize) {
        if rank >= self.ppmu.stop_token && self.ppmu.transforms.permute.is_empty() && !self.ppmu.transforms.transpose {
            self.store_state.prev_frames.valid = false;
        }
        if rank >= self.ppmu.stop_token && (self.ppmu.transforms.permute.len() > 0 || self.ppmu.transforms.transpose) {
            if self.ppmu.transforms.permute.len() > 0 || self.ppmu.transforms.transpose {
                if self.ppmu.transforms.transpose {
                    self.ppmu.transforms.permute = vec![1, 0];
                }
                let channel_dims = &self.ppmu.transforms.orig_dims[0..self.ppmu.transforms.orig_dims.len() - 1];
                self.ppmu.transforms.reversed_dims = channel_dims.iter().rev().cloned().collect();
                self.ppmu.transforms.total_elems = self.ppmu.transforms.reversed_dims.iter().product::<usize>();
            }
        }
    }

    fn store_tile(&mut self, val: Storage) -> bool {
        let mut store: Storage = val.clone();
        if self.ppmu.transforms.transpose {
            match store.data {
                Data::Tile(tile) => {
                    store.data = Data::Tile(tile.transpose());
                }
                _ => panic!("Tried to transpose non-tile data in VPMU::store_tile"),
            }
        }
        if self.ppmu.memory.store_to_dram {
            self.store_tile_off_chip(store);
            true
        } else if self.store_state.prev_frames.valid && self.store_state.prev_frames.num_stores < FRAME_SIZE { 
            self.store_to_current_frame(store);
            true
        } else {
            self.try_allocate_and_store(store)
        }
    }

    fn try_allocate_and_store(&mut self, val: Storage) -> bool {
        if let Some(f) = self.ppmu.memory.allocate_frame() {
            self.store_state.prev_frames.set(self.coords, true, f, 0);

            if let Ok(frame) = self.ppmu.memory.frame_storage.get_frame_mut(f) {
                let _ = frame.store(val);
            }

            self.store_state.prev_frames.num_stores = 1;
            self.store_state.data_idling_to_store = false;
            true
        } else {
            self.request_free_space();
            false
        }
    }

    fn try_store_queued(&mut self) -> bool {
        // HAVE DATA WAITING TO BE STORED
        let mut ret = false;
        if !self.ppmu.buffers.space_request_in_flight && self.store_state.data_idling_to_store {
            ret = true;
            let data = self.store_state.read_in_data.data.clone();
            let stop = self.store_state.read_in_data.stop_token;
            match data.clone() {
                Data::Tile(_tile) => {
                    let mut new_location = false;
                    if self.token_emitted.is_none() {
                        new_location = true;
                    }
                    if self.store_tile(self.store_state.read_in_data.clone()) {
                        // If in FIFO mode, emit the token immediately
                        if new_location && self.ppmu.transforms.fifo {
                            self.ensure_token_exists();
                            route_message!(self, ChannelMessage::Data(Data::Ref(self.token_emitted.unwrap()), 0), self.v_channels.token_output.as_ref().unwrap(), 1);
                        } 
                        // record the location the tile was stored to, if necessary
                        let actual_storage_location = if self.ppmu.memory.store_to_dram {
                            StorageLocations::OffChip(self.ppmu.memory.off_chip_data.len() - 1)
                        } else {
                            StorageLocations::OnChip(self.store_state.prev_frames.coords, self.store_state.prev_frames.frame_id as i32, self.store_state.prev_frames.num_stores - 1)
                        };
                        self.ensure_token_exists();
                        let storage_list = self.data.get_mut(&self.token_emitted.unwrap()).unwrap();
                        
                        let already_exists = if self.ppmu.transforms.fifo { // In FIFO mode: exact match including frame_num_stores
                            storage_list.contains(&actual_storage_location)
                        } else { // Not in FIFO mode: ignore frame_num_stores, only check x, y, frame
                            storage_list.iter().any(|existing| {
                                match (&actual_storage_location, existing) {
                                    (StorageLocations::OnChip(coords1, f1, _), StorageLocations::OnChip(coords2, f2, _)) => {
                                        coords1 == coords2 && f1 == f2
                                    }
                                    _ => existing == &actual_storage_location  // For OffChip and other cases
                                }
                            })
                        };
                        
                        if !already_exists {
                            storage_list.push(actual_storage_location);
                        }
                        
                        self.record_stop_dimension(stop);
                        self.stop_encountered(stop);
                        self.complete_frame(stop);
                        self.store_state.data_idling_to_store = false;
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

    fn try_manage_token(&mut self) -> bool {
        return self.token_helper();
    }

    fn try_receive_config(&mut self) -> bool {
        // CONFIGURATION
        let mut ret = false;
        if let Some(ref recv) = self.v_channels.receive_config {
            if self.data_available(recv).is_ok_and(|x| x) {
                ret = true;
                if let Ok(d_in) = recv.dequeue(&self.time) {
                    let d_in_data = d_in.data;
                    self.deallocate_all();

                    self.ppmu.stop_token = d_in_data.rank;
                    self.ppmu.transforms.permute = d_in_data.permute.clone();
                    self.ppmu.transforms.transpose = d_in_data.transpose;
                    self.ppmu.transforms.fifo = d_in_data.fifo;
                    self.ppmu.transforms.repeat_config = d_in_data.repeat;
                    if let PMURepeatConfig::Repeat(x) = self.ppmu.transforms.repeat_config {
                        self.store_state.repeat_target = x;
                    } else if let PMURepeatConfig::RepeatRef(x) = self.ppmu.transforms.repeat_config {
                        self.ppmu.transforms.repeatref_rank = x;
                    }
                }
            }
        }
        ret
    }

}

impl Context for VPMU {
    fn init(&mut self) {}

    fn run(&mut self) {
        assert!(!(self.ppmu.transforms.permute.len() > 0 && self.ppmu.transforms.transpose));
        // setup variables

        self.token_input_end = false;

        let mut clean_up_loops: i64 = 1000000000000000;

        while clean_up_loops > 0 {

            clean_up_loops -= 1;

            let mut _did_work = false;

            _did_work |= self.try_receive_config();

            _did_work |= self.try_send_to_pcu();
            _did_work |= self.try_load_request_from_pmu();
            _did_work |= self.try_accumulate_data();
            _did_work |= self.try_receive_data();
            _did_work |= self.try_deallocate();
            _did_work |= self.try_free_space_response();
            _did_work |= self.try_free_space_request();
            _did_work |= match self.try_store_from_pcu() {
                Ok(did_work) => did_work,
                Err(_) => {
                    println!("Received StopSim in VPMU at pmu {}, exiting.", self.coords);
                    return;
                }
            };
            _did_work |= self.try_store_queued();
            _did_work |= self.try_manage_token();
            
            self.time.incr_cycles(1);

            if NUM_INPUTS.load(std::sync::atomic::Ordering::SeqCst) >= self.total_num_read_channels && clean_up_loops > 200 {
                clean_up_loops = 200;
            }

        }
        println!("Frames in use in pmu {} at cycle {} are: {}", self.coords, self.time.tick().time(), self.ppmu.memory.frame_storage.debug_bitmap());
    }
}