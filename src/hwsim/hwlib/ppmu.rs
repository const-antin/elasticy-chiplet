// CRITICAL TODOS: 
    // - repeat ref
    // - fifo works with repeats (just need repeat ref working)
    // - permute and transpose to work with off chip
    // - expand off chip capabilites / accuracy 
    // - include prefetching with off chip
    // - combine data sending channels from 2 to 1 for accuracy and area

// Expand ref instead of repeat ref??
// No longer need transpose / permute ?? Just do this all off chip??

// TODO: Timing and pipelining of timing -> Double check when I increment self.time
    // - this gets really complicated with thinking about sim speed vs real speed and bandwidths: should only send one tile per cycle anywhere, but often I'm sending whole frames (8 tiles)

// TODO: Something doesn't work with non fifo mode and 16x64 tiles - hangs somewhere??

// TODO: Off chip memory with ramulator - make off chip more realistic

// TODO: intentionally back pressure on user determined level

// TODO: Combine sending data channels into one because of chip area

// TODO: Tiling
//  - TODO: Store references instead of just Tiles
//  - TODO: Permute and transpose functional?
//  - TODO: Static vs dynamic dimension information can be given by Gina

// TODO: Prefetching from main memory: this is done in plasticine, pandas, clearly area for huge performance boost

// CONSIDERATIONS: 
// - Factor out or formal bound on size of hash maps and vectors? Hardware has to be able to store metadata
// - I think data_requested_in_flight is more restrictive than necessary but if it's relaxed we have to be careful about order in which data arrives

use std::{collections::{HashMap, VecDeque}, sync::atomic::{AtomicUsize, Ordering}, vec};
use dam::{channel::{ChannelElement, Receiver, Sender}, context::Context, dam_macros::context_macro, types::DAMType};
use super::pmu_utils::config::{BFS_DEPTH, FRAME_SIZE, PMU_DATA_INPUT_PORTS, PMU_DATA_OUTPUT_PORTS};
use crate::hwsim::{hwlib::{pmu::RtConfig, pmu_utils::{config::USE_RAMULATOR, enums::{Coordinates, LoadStoreBuffers, MemoryManager, PMUChannels, PMURepeatConfig, Request, RequestTracker, StoreState, TransformConfig, VPMUChannels}}}, scalar::Scalar, types::{ChannelMessage, Data, Storage}};
use crate::hwsim::hwlib::pmu_utils::permute::permuted_to_original_flat_index;

use crate::hwsim::hwlib::pmu_utils::enums::{MessageType, StorageLocations};

static PMU_REFERENCE_COUNTER: AtomicUsize = AtomicUsize::new(0);
static NUM_INPUTS: AtomicUsize = AtomicUsize::new(0);

pub struct PPMU {
    memory: MemoryManager,
    request_tracker: RequestTracker,
    pub transforms: TransformConfig,
    pub stop_token: usize, 
    buffers: LoadStoreBuffers, 
}

#[context_macro]
pub struct VPMU {
    pmu_id: Option<usize>,
    grid_width: usize, 
    grid_height: usize,
    coords: Coordinates,
    p_channels: PMUChannels,
    pub v_channels: VPMUChannels,
    pub ppmu: PPMU, 
    data: HashMap<usize, Vec<StorageLocations>>,
    num_neighbors: usize, // Ordering of neighbors is always left, right, up, down (skipping when at edge)
    pub total_num_read_channels: usize,
    token_emitted: Vec<Option<usize>>, // records whether a token has been emitted for each input channel (and what it is)
    store_state: StoreState,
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
    ($s:expr, $target_coords:expr, $snd_data:expr, $channels:expr, $channel_time:expr, $incr_cycles:expr) => {
        if let Some(index) = $s.get_routing_index($target_coords) {
            route_message!($s, $snd_data, $channels[index], $channel_time, $incr_cycles);
        }
    };
}

impl VPMU {
    fn get_routing_index(&self, target: Coordinates) -> Option<usize> {
        self.coords.routing_index_to(target, self.grid_width, self.grid_height)
    }

    pub fn new(
        // ppmu initialization stuff
        send_data_to_store: Vec<Sender<MessageType>>,
        receive_data_to_store: Vec<Receiver<MessageType>>,
        send_data_to_load: Vec<Sender<MessageType>>,
        receive_data_to_load: Vec<Receiver<MessageType>>,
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
        data_input_from_pcu: Vec<Receiver<ChannelMessage>>, 
        token_output: Vec<Sender<ChannelMessage>>, 
        token_input: Vec<Receiver<ChannelMessage>>, 
        data_output_to_pcu: Vec<Sender<ChannelMessage>>,
        stop_token: usize,
        receive_config: Option<Receiver<RtConfig>>,
        repeat_input: Option<Receiver<ChannelMessage>>,
    
        ) -> VPMU {
        assert!(data_output_to_pcu.len() <= PMU_DATA_OUTPUT_PORTS);
        assert!(data_input_from_pcu.len() <= PMU_DATA_INPUT_PORTS);
        let coords = Coordinates::new(x_id, y_id);

        let p_channels = PMUChannels {
            send_data_to_store,
            receive_data_to_store,
            send_data_to_load,
            receive_data_to_load,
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
            data_input_from_pcu,
            token_output: token_output.into_iter().map(Some).collect(),
            token_input,
            data_output_to_pcu,
            receive_config, 
            repeat_input,
        };

        let ppmu = PPMU {
            memory: MemoryManager::new(),
            request_tracker: RequestTracker::new(n, m),
            transforms: TransformConfig::new(PMU_DATA_INPUT_PORTS),
            stop_token,
            buffers: LoadStoreBuffers::new(),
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
            store_state: StoreState::new(PMU_DATA_INPUT_PORTS, coords),
            token_input_end: vec![false; 0],
            token_emitted: vec![None; PMU_DATA_INPUT_PORTS],
        };

        // attach senders and receivers of PPMU
        vpmu.p_channels.receive_data_to_load.iter().for_each(|r| r.attach_receiver(&vpmu)); 
        vpmu.p_channels.receive_data_request.iter().for_each(|r| r.attach_receiver(&vpmu));
        vpmu.p_channels.send_data_to_load.iter().for_each(|s| s.attach_sender(&vpmu)); 
        vpmu.p_channels.send_data_request.iter().for_each(|s| s.attach_sender(&vpmu));
        vpmu.p_channels.receive_data_to_store.iter().for_each(|r| r.attach_receiver(&vpmu)); 
        vpmu.p_channels.send_data_to_store.iter().for_each(|s| s.attach_sender(&vpmu)); 
        vpmu.p_channels.receive_free_space_request.iter().for_each(|r| r.attach_receiver(&vpmu));
        vpmu.p_channels.send_free_space_response.iter().for_each(|s| s.attach_sender(&vpmu));
        vpmu.p_channels.send_free_space_request.iter().for_each(|r| r.attach_sender(&vpmu));
        vpmu.p_channels.receive_free_space_response.iter().for_each(|s| s.attach_receiver(&vpmu));
        vpmu.p_channels.receive_deallocation_request.iter().for_each(|r| r.attach_receiver(&vpmu)); 
        vpmu.p_channels.send_deallocation_request.iter().for_each(|s| s.attach_sender(&vpmu));

        // attach senders and receivers of VPMU
        vpmu.v_channels.data_input_from_pcu.iter().for_each(|r| r.attach_receiver(&vpmu));
        vpmu.v_channels.token_output.iter().for_each(|r| r.as_ref().unwrap().attach_sender(&vpmu));
        vpmu.v_channels.token_input.iter().for_each(|r| r.attach_receiver(&vpmu));
        vpmu.v_channels.data_output_to_pcu.iter().for_each(|s| s.attach_sender(&vpmu));
        vpmu.v_channels.receive_config.as_ref().map(|r| r.attach_receiver(&vpmu));
        vpmu.v_channels.repeat_input.as_ref().map(|r| r.attach_receiver(&vpmu));

        vpmu
    }

    // VPMU outputs appropriate tokens when stops of large enough rank are seen
    // it also stores the locations of data to it's own memory
    fn stop_encountered(&mut self, rank: usize, index: usize) {
        if rank < self.ppmu.stop_token {return}

        self.ensure_token_exists(index); 

        if !self.ppmu.transforms.fifo {
            route_message!(self, ChannelMessage::Data(Data::Ref(self.token_emitted[index].unwrap()), rank - self.ppmu.stop_token), self.v_channels.token_output[index].as_ref().unwrap(), 1, true);
        }

        if self.ppmu.transforms.fifo {
            let storage_list = self.data.get_mut(&self.token_emitted[index].unwrap()).unwrap();
            storage_list.push(StorageLocations::End);
            // if self.coords.x == 0 && self.coords.y == 0 {
            //     println!("PUSHED END");
            // }
        }

        self.token_emitted[index] = None;       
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
            self.data.insert(self.token_emitted[index].unwrap(), Vec::new());
        }
    }

    fn saw_end_in_token_input(&mut self, i: usize) {
        self.token_input_end[i] = true;
        if self.token_input_end.iter().all(|x| *x) {
            self.deallocate_all();   
            println!("All tokens sent by pmu {} at cycle: {}", self.coords, self.time.tick().time());                  
            NUM_INPUTS.fetch_add(self.token_input_end.len(), Ordering::SeqCst);
            self.ppmu.memory.store_to_dram = false;
        }
        self.store_state.repeat_count[i] = 0; // don't want to repeat the end tokens
        route_message!(self, ChannelMessage::End, self.v_channels.data_output_to_pcu[i], 1, true);
    }

    fn queue_token_for_output(&mut self, token: ChannelMessage, i: usize) {
        self.ppmu.buffers.output_channel = i;
        match token {
            ChannelMessage::Data(ref data, stop_token) => {
                match data {
                    Data::Tile(_tile) => {
                        panic!("Received tile in VPMU::try_load, this should not happen, tiles should be sent to store");                                 
                    }
                    Data::Ref(reference) => {
                        self.ppmu.buffers.load_queue = self.data.get(reference)
                            .unwrap()
                            .clone()
                            .into_iter()
                            .map(|entry| (entry, stop_token))
                            .collect::<VecDeque<_>>();
                        self.ppmu.buffers.data_requested_in_flight = false;
                    }
                    Data::Scalar(_) => panic!("Received scalar in VPMU::try_load, VPMU does not support scalars."),
                }
            }
            ChannelMessage::End => {self.saw_end_in_token_input(i);}
            ChannelMessage::Instruction(_) => {},
            ChannelMessage::StopSim => {},
        }
    }

    fn deallocate_all(&mut self) {
        // clear VPMU
        self.ppmu.memory.off_chip_data.clear();
        for (_channel, vector) in self.data.iter() {
            for storage_location in vector.iter() {
                match storage_location {
                    StorageLocations::OnChip(coords, frame, _loc_in_frame) => {
                        if *coords == self.coords { // deallocate from on chip at this pmu
                            let _ = self.ppmu.memory.frame_storage.deallocate(*frame as usize);
                        } else { // send deallocate message
                            route_message!(self, *coords, MessageType::Deallocate(*coords, *frame as usize), self.p_channels.send_deallocation_request, 1, true);
                        }
                    }
                    _ => {}
                }
            }
        }
    }

    fn request_free_space(&mut self, idx: usize) {
        self.store_state.prev_frames[idx].reset(self.coords);

        let t = self.time.tick().time() as usize;
        self.ppmu.request_tracker.already_seen.insert(self.coords, t);

        for sender in &self.p_channels.send_free_space_request {
            route_message!(self, MessageType::FreeSpaceRequest(self.coords, t, 1), sender, 1, false);
        }

        self.ppmu.buffers.space_request_in_flight = true;
    }

    fn store_tile_off_chip(&mut self, vals: Storage) {
        if USE_RAMULATOR {
            panic!("RAMULATOR path for off-chip store not implemented");
        }
        self.ppmu.memory.store_off_chip(vals);
        self.store_state.data_idling_to_store = false;
    }

    fn store_to_current_frame(&mut self, val: Storage, idx: usize) {
        self.store_state.prev_frames[idx].num_stores += 1;

        if self.coords == self.store_state.prev_frames[idx].coords {
            if let Ok(frame) = self.ppmu.memory.frame_storage.get_frame_mut(self.store_state.prev_frames[idx].frame_id) {
                if frame.num_stored < FRAME_SIZE {
                    let _ = frame.store(val);
                }
            }
        } else {
            self.send_to_remote(val, idx);
        }

        self.store_state.data_idling_to_store = false;
    }

    fn send_to_remote(&mut self, val: Storage, idx: usize) {
        let coords = self.store_state.prev_frames[idx].coords;
        let frame = self.store_state.prev_frames[idx].frame_id;
        route_message!(self, coords, MessageType::Store(coords, frame, val), self.p_channels.send_data_to_store, 1, true);
    }

    fn try_receive_data_to_load_from_pmu(&mut self) -> bool {
        // INCOMING DATA BEING LOADED
        let mut ret = false;
        for r in self.p_channels.receive_data_to_load.iter() {
            if self.data_available(r).is_ok_and(|x| x) {
                if let Ok(d_in) = r.dequeue(&self.time) {
                    ret = true;
                    match d_in.data {
                        MessageType::SendData(tar_coords, data) => {
                            if tar_coords == self.coords {
                                self.ppmu.buffers.data_requested_in_flight = false;
                                if self.ppmu.transforms.permute.len() == 0 && !self.ppmu.transforms.transpose {
                                    for d in data {
                                        self.ppmu.buffers.data_out.push(d);
                                    }
                                } else {
                                    self.ppmu.buffers.data_out.push(data[self.ppmu.transforms.loc_in_frame].clone());
                                    self.ppmu.transforms.current_permute_index += 1;
                                }   
                            } else {
                                // Pass on the message to the appropriate pmu
                                route_message!(self, tar_coords, MessageType::SendData(tar_coords, data), self.p_channels.send_data_to_load, 1, false);
                                continue;
                            }
                        }
                        _ => {
                            panic!("Received invalid message type in try_receive_data_to_load_from_pmu at PPMU: {:?}", self.pmu_id);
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
                    if self.store_state.repeat_count[self.ppmu.buffers.output_channel] == self.store_state.repeat_target {
                        stored_data.stop_token += 1;
                    } else {
                        stored_data.stop_token = self.ppmu.stop_token
                    }
                }
                route_message!(self, ChannelMessage::Data(stored_data.data, stored_data.stop_token), self.v_channels.data_output_to_pcu[self.ppmu.buffers.output_channel], 1, false);
            }                
        }
        ret
    }

    fn try_accumulate_data(&mut self) -> bool {
        // ACCUMULATE DATA TO SEND TO PCU
        let mut ret = false;
        while !self.ppmu.buffers.data_requested_in_flight && 
          !self.ppmu.buffers.load_queue.is_empty() && self.ppmu.buffers.data_out.is_empty() {
            ret = true;
            if self.ppmu.transforms.permute.len() == 0 && !self.ppmu.transforms.transpose {
                let (storage_locations, stop_token) = self.ppmu.buffers.load_queue.pop_front().unwrap();
                match storage_locations {
                    StorageLocations::OnChip(tar_coords, frame, loc_in_frame) => {
                        if tar_coords == self.coords { // data is stored in this ppmu
                            if let Ok(frame_ref) = self.ppmu.memory.frame_storage.get_frame(frame as usize) {
                                if self.ppmu.transforms.fifo {
                                    self.ppmu.buffers.data_out.push(frame_ref.retrieve(loc_in_frame).clone());
                                    // Less than perfect deallocation, but it works for now
                                    if loc_in_frame == frame_ref.num_stored - 1 {
                                        if self.ppmu.transforms.repeat_config == PMURepeatConfig::NoRepeat {
                                            self.ppmu.memory.frame_storage.deallocate(frame as usize).unwrap();
                                        } else if self.store_state.repeat_count[self.ppmu.buffers.output_channel] == self.store_state.repeat_target {
                                            self.ppmu.memory.frame_storage.deallocate(frame as usize).unwrap();
                                        }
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
                            route_message!(self, tar_coords, MessageType::RequestData(tar_coords, frame, self.coords, stop_token, loc_in_frame), self.p_channels.send_data_request, 1, false);
                        }
                    },
                    StorageLocations::OffChip(offset) => {
                        if USE_RAMULATOR {
                            panic!("Load ramulator");
                        } else { // simulating loading from off chip   
                            self.ppmu.buffers.data_out.push(self.ppmu.memory.off_chip_data[offset].clone());
                            if self.ppmu.transforms.fifo {
                                // No way to deallocate off chip because it's just an incrementing vector - todo someday
                            } 
                            
                            if self.ppmu.buffers.data_out.last_mut().unwrap().stop_token >= self.ppmu.stop_token {
                                let diff = self.ppmu.buffers.data_out.last_mut().unwrap().stop_token - self.ppmu.stop_token;
                                if stop_token != diff {
                                    self.ppmu.buffers.data_out.last_mut().unwrap().stop_token = stop_token + self.ppmu.stop_token; // update the stop token of the last element
                                }
                            }
                            // Might be a problem to figure out because of different bandwidths
                            self.time.incr_cycles(1);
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
                    self.ppmu.transforms.orig_dims = vec![Vec::new(); PMU_DATA_INPUT_PORTS];
                    self.ppmu.transforms.total_elems = 0;
                    self.ppmu.transforms.reversed_dims = Vec::new();
                    break;
                }                
                let perm = &self.ppmu.transforms.permute;
                
                let perm_dims: Vec<usize> = perm.iter().map(|&d| self.ppmu.transforms.reversed_dims[d]).collect();
                // println!("Perm dims: {:?}", perm_dims);

                // fetch the next value
                let out_flat = self.ppmu.transforms.current_permute_index;
                let orig_flat = permuted_to_original_flat_index(out_flat, &self.ppmu.transforms.reversed_dims, perm);
                // println!("out_flat: {}, reversed_dims: {:?}, perm: {:?}", out_flat, reversed_dims, perm);
                self.ppmu.transforms.loc_in_frame = orig_flat % FRAME_SIZE;

                // println!("Before load queue access: {} {} {}", orig_flat, self.ppmu.rt_data.load_queue.len(), FRAME_SIZE);
                let (storage_locations, stop_token) = &self.ppmu.buffers.load_queue[orig_flat / FRAME_SIZE]; // todo: The StopToken behavior here is still broken.
                let mut value = match storage_locations {
                    StorageLocations::OnChip(tar_coords, frame, _loc_in_frame) => {
                        if *tar_coords == self.coords { // data is stored in this ppmu
                            let frame_ref = self.ppmu.memory.frame_storage.get_frame(*frame as usize).unwrap();
                            let mut loaded = frame_ref.retrieve(self.ppmu.transforms.loc_in_frame).clone();
                            loaded.stop_token = loaded.stop_token + stop_token;
                            loaded
                        } else { // data needs to be retreived from elsewhere
                            self.ppmu.buffers.data_requested_in_flight = true;
                            route_message!(self, *tar_coords, MessageType::RequestData(*tar_coords, *frame, self.coords, *stop_token, 0), self.p_channels.send_data_request, 1, false);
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
                let mut stop_token = self.ppmu.transforms.highest_stoptoken[self.ppmu.buffers.output_channel];
                let curr_idx = self.ppmu.transforms.current_permute_index + 1;
                for i in 0..self.ppmu.transforms.reversed_dims.len() {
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
                self.ppmu.buffers.data_out.push(value);

                // advance to the next element
                self.ppmu.transforms.current_permute_index += 1;
            }
            
        }
        ret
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
                        MessageType::RequestData(in_coords, f, orig_coords, stop_token, location_in_frame) => {
                            let mut data_send = Vec::new();
                            // if the request is for this pmu
                            if in_coords == self.coords {
                                // if the frame is already loaded
                                if let Ok(frame_ref) = self.ppmu.memory.frame_storage.get_frame(f as usize) {
                                    if self.ppmu.transforms.fifo {
                                        data_send.push(frame_ref.retrieve(location_in_frame).clone());
                                        if location_in_frame == frame_ref.num_stored - 1 {
                                            // Less than perfect deallocation, but it works for now
                                            if self.ppmu.transforms.repeat_config == PMURepeatConfig::NoRepeat {
                                                self.ppmu.memory.frame_storage.deallocate(f as usize).unwrap();
                                            } else if self.store_state.repeat_count[self.ppmu.buffers.output_channel] == self.store_state.repeat_target {
                                                self.ppmu.memory.frame_storage.deallocate(f as usize).unwrap();
                                            }
                                        }
                                    } else {
                                        data_send.extend(frame_ref.retrieve_all().iter().cloned());
                                    }

                                    if data_send.last_mut().unwrap().stop_token >= self.ppmu.stop_token {
                                        let diff = data_send.last_mut().unwrap().stop_token - self.ppmu.stop_token;
                                        if stop_token != diff {
                                            data_send.last_mut().unwrap().stop_token = stop_token + self.ppmu.stop_token; // update the stop token of the last element
                                        }
                                    }
                                } else { // frame not loaded yet
                                    panic!("Frame failed to load from pmu: {:?}", self.pmu_id);
                                }
                                route_message!(self, orig_coords, MessageType::SendData(orig_coords, data_send), self.p_channels.send_data_to_load, 1, false);
                            } else { // pass the request onwards
                                route_message!(self, in_coords, d_in_data, self.p_channels.send_data_request, 1, false);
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
        for r in self.p_channels.receive_data_to_store.iter() {
            if self.data_available(r).is_ok_and(|x| x) {
                ret = true;
                if let Ok(d_in) = r.dequeue(&self.time) {
                    let d_in_data = d_in.data;
                    match d_in_data {
                        MessageType::Store(tar_coords, f, data) => {
                            // if the store request is for this pmu
                            if tar_coords == self.coords {
                                let _ = self.ppmu.memory.frame_storage.store_data(f,  data);
                            } else { // pass the store request onwards
                                route_message!(self, tar_coords, MessageType::Store(tar_coords, f, data), self.p_channels.send_data_to_store, 1, true);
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
                                route_message!(self, coords_in, MessageType::Deallocate(coords_in, f as usize), self.p_channels.send_deallocation_request, 1, false);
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

                        if orig_coords == self.coords && count == self.num_neighbors &&
                            !self.ppmu.request_tracker.most_recent_time_seen.contains(&req) {
                            println!("************* OUT OF ON-CHIP MEMORY WITHIN DEPTH {BFS_DEPTH} AT PMU {} **************", self.coords);
                            self.ppmu.memory.store_to_dram = true;     
                            self.ppmu.buffers.space_request_in_flight = false;  
                        } else if count == self.num_neighbors - 1 && !self.ppmu.request_tracker.most_recent_time_seen.contains(&req) {
                            route_message!(self, orig_coords, MessageType::FreeSpaceResponseNo(orig_coords, time), self.p_channels.send_free_space_response, 1, false);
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
                                let i = self.store_state.read_in_data_from_pcu_index;
                                self.store_state.prev_frames[i].set(free_coords, true, free_frame, 0);
                                self.ppmu.buffers.space_request_in_flight = false;
                            } else { // Otherwise pass on the free values in correct direction
                                route_message!(self, orig_coords, r1, self.p_channels.send_free_space_response, 1, false);
                            }
                        } else { // free space has already been found
                            route_message!(self, MessageType::Deallocate(free_coords, free_frame), self.p_channels.send_deallocation_request[i], 1, false);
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
                                route_message!(self, MessageType::FreeSpaceResponseNo(orig_coords, time), self.p_channels.send_free_space_response[i], 1, false);
                                continue;
                            }                

                            self.ppmu.request_tracker.already_seen.insert(orig_coords, time);

                            // Check for free space
                            let prev_frame_wrapped = self.ppmu.memory.allocate_frame();
                            if let Some(f) = prev_frame_wrapped {
                                route_message!(self, MessageType::FreeSpaceResponseYes(orig_coords, time, self.coords, f), self.p_channels.send_free_space_response[i], 1, false);
                            } else {
                                // Out of space and at depth limit
                                if bfs_depth >= BFS_DEPTH {
                                    route_message!(self, MessageType::FreeSpaceResponseNo(orig_coords, time), self.p_channels.send_free_space_response[i], 1, false);
                                    continue;
                                }

                                // Send out other free space requests
                                let mut forwarded_count = 0;
                                for (j, r2) in self.p_channels.send_free_space_request.iter().enumerate() {
                                    if j != i {  // 🚫 Skip the channel that sent us this request
                                        route_message!(self, MessageType::FreeSpaceRequest(orig_coords, time, bfs_depth + 1), r2, 1, false);
                                        forwarded_count += 1;
                                    } 
                                }
                            
                                // store how many forwarded requests we made to know how many to expect responses from
                                if forwarded_count > 0 {
                                    let req = Request::new(orig_coords, time);
                                    self.ppmu.request_tracker.forwarded_request_count.insert(req, forwarded_count);
                                } else {
                                    // Couldn't forward to anyone - send NO response
                                    route_message!(self, MessageType::FreeSpaceResponseNo(orig_coords, time), 
                                                self.p_channels.send_free_space_response[i], 1, false);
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
        for (i, r) in self.v_channels.data_input_from_pcu.iter().enumerate() { 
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
                                                self.store_state.read_in_data_from_pcu_index = i;
                                                self.store_state.data_idling_to_store = true;
                                            },
                        ChannelMessage::End => {
                                                route_message!(self, ChannelMessage::End, self.v_channels.token_output[i].as_ref().unwrap(), 1, true);
                                                self.store_state.data_idling_to_store = false;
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
        let prev_highest_stoptoken = self.ppmu.transforms.highest_stoptoken[idx];
        if rank > self.ppmu.transforms.highest_stoptoken[idx] {
            self.ppmu.transforms.highest_stoptoken[idx] = rank;
            reset_highest_stoptoken = true;
        }
        let dim_len = &mut self.ppmu.transforms.orig_dims[idx];
        if dim_len.len() < rank + 1 {
            dim_len.resize(rank + 1, 0);
        }
        if rank == self.ppmu.transforms.highest_stoptoken[idx] {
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
        if rank >= self.ppmu.stop_token && self.ppmu.transforms.permute.is_empty() && !self.ppmu.transforms.transpose {
            self.store_state.prev_frames[idx].valid = false;
        }
        if rank >= self.ppmu.stop_token && (self.ppmu.transforms.permute.len() > 0 || self.ppmu.transforms.transpose) {
            if self.ppmu.transforms.permute.len() > 0 || self.ppmu.transforms.transpose {
                if self.ppmu.transforms.transpose {
                    self.ppmu.transforms.permute = vec![1, 0];
                }
                let channel_dims = &self.ppmu.transforms.orig_dims[self.ppmu.buffers.output_channel][0..self.ppmu.transforms.orig_dims[self.ppmu.buffers.output_channel].len() - 1];
                self.ppmu.transforms.reversed_dims = channel_dims.iter().rev().cloned().collect();
                self.ppmu.transforms.total_elems = self.ppmu.transforms.reversed_dims.iter().product::<usize>();
            }
        }
    }

    fn store_tile(&mut self, val: Storage, idx: usize) -> bool {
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
        } else if self.store_state.prev_frames[idx].valid && self.store_state.prev_frames[idx].num_stores < FRAME_SIZE { 
            self.store_to_current_frame(store, idx);
            true
        } else {
            self.try_allocate_and_store(store, idx)
        }
    }

    fn try_allocate_and_store(&mut self, val: Storage, idx: usize) -> bool {
        if let Some(f) = self.ppmu.memory.allocate_frame() {
            self.store_state.prev_frames[idx].set(self.coords, true, f, 0);

            if let Ok(frame) = self.ppmu.memory.frame_storage.get_frame_mut(f) {
                let _ = frame.store(val);
            }

            self.store_state.prev_frames[idx].num_stores = 1;
            self.store_state.data_idling_to_store = false;
            true
        } else {
            self.request_free_space(idx);
            false
        }
    }

    fn try_store_queued(&mut self) -> bool {
        // HAVE DATA WAITING TO BE STORED
        let mut ret = false;
        if !self.ppmu.buffers.space_request_in_flight && self.store_state.data_idling_to_store {
            ret = true;
            let idx = self.store_state.read_in_data_from_pcu_index;
            let data = self.store_state.read_in_data.data.clone();
            let stop = self.store_state.read_in_data.stop_token;
            match data.clone() {
                Data::Tile(_tile) => {
                    let mut new_location = false;
                    if self.token_emitted[idx].is_none() {
                        new_location = true;
                    }
                    if self.store_tile(self.store_state.read_in_data.clone(), idx) {
                        // If in FIFO mode, emit the token immediately
                        if new_location && self.ppmu.transforms.fifo {
                            self.ensure_token_exists(idx);
                            route_message!(self, ChannelMessage::Data(Data::Ref(self.token_emitted[idx].unwrap()), 0), self.v_channels.token_output[idx].as_ref().unwrap(), 1, true);
                        } 
                        // record the location the tile was stored to, if necessary
                        let actual_storage_location = if self.ppmu.memory.store_to_dram {
                            StorageLocations::OffChip(self.ppmu.memory.off_chip_data.len() - 1)
                        } else {
                            StorageLocations::OnChip(self.store_state.prev_frames[idx].coords, self.store_state.prev_frames[idx].frame_id as i32, self.store_state.prev_frames[idx].num_stores - 1)
                        };
                        self.ensure_token_exists(idx);
                        let storage_list = self.data.get_mut(&self.token_emitted[idx].unwrap()).unwrap();
                        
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

                        self.record_stop_dimension(stop, idx);
                        self.stop_encountered(stop, idx);
                        self.complete_frame(stop, idx);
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

    fn use_token_for_load(&mut self, i: usize, request: ChannelMessage) {
        self.store_state.repeat_count[i] += 1;
        if !self.ppmu.transforms.fifo {
            self.queue_token_for_output(request, i);
        } else {
            match request {
                ChannelMessage::Data(d, stop) => {
                    self.ppmu.transforms.fifo_load_token = Some((d, stop));
                }
                ChannelMessage::End => {self.saw_end_in_token_input(i);}
                ChannelMessage::Instruction(_) => {},
                ChannelMessage::StopSim => {},
            }
        }
    }

    fn dequeue_token_for_load(&mut self, i: usize) -> bool {
        if self.data_available(&self.v_channels.token_input[i]).is_ok_and(|x| x) {
            let request = self.v_channels.token_input[i].dequeue(&self.time).unwrap().data;
            if self.ppmu.transforms.repeat_config == PMURepeatConfig::NoRepeat {
                self.use_token_for_load(i, request.clone());
            } else if self.store_state.repeat_count[i] < self.store_state.repeat_target {
                self.store_state.repeat_value[i] = request.clone();
                self.use_token_for_load(i, request.clone());
                if request == ChannelMessage::End {
                    self.store_state.repeat_count[i] = 0;
                    return false;
                }
            }

            if self.ppmu.transforms.repeat_config != PMURepeatConfig::NoRepeat && self.store_state.repeat_target == 0 && request == ChannelMessage::End {
                self.saw_end_in_token_input(i);
            }

            return true;
        } 
        false
    }

    fn try_load(&mut self) -> bool {
        // LOADS
        let mut r = false;
        for i in 0..self.v_channels.token_input.len() {
            if self.ppmu.buffers.load_queue.is_empty() && self.ppmu.buffers.data_out.len() == 0 && self.ppmu.buffers.data_requested_in_flight == false && self.ppmu.transforms.fifo_load_token.is_none() {
                match self.ppmu.transforms.repeat_config {
                    PMURepeatConfig::NoRepeat => {
                        r = self.dequeue_token_for_load(i);
                    }
                    PMURepeatConfig::Repeat(x ) => {
                        self.store_state.repeat_target = x;
                        if self.store_state.repeat_count[i] == x || self.store_state.repeat_count[i] == 0 {
                            self.store_state.repeat_count[i] = 0;
                            r = self.dequeue_token_for_load(i);
                            return r;
                        } else {
                            self.use_token_for_load(i, self.store_state.repeat_value[i].clone());
                        }
                    }
                    PMURepeatConfig::RepeatN => { 
                        if self.store_state.repeat_count[i] == self.store_state.repeat_target || self.store_state.repeat_count[i] == 0 {
                            self.store_state.repeat_count[i] = 0;
                            if self.data_available(&self.v_channels.repeat_input.as_ref().unwrap()).is_ok_and(|x| x) && self.data_available(&self.v_channels.token_input[i]).is_ok_and(|x| x) {
                                if let Ok(d_in) = self.v_channels.repeat_input.as_ref().unwrap().dequeue(&self.time) {
                                    let d_in_data = d_in.data;
                                    if let ChannelMessage::Data(repeat_count, _) = d_in_data {
                                        if let Data::Scalar(rep) = repeat_count {
                                            match rep {
                                                Scalar::U32(x) => {
                                                    self.store_state.repeat_target = x as usize;
                                                }
                                                _ => panic!("Expected unsigned scalar for repeat count, got {:?}", repeat_count),
                                            }
                                            self.store_state.repeat_count[i] = 0;
                                        } else {
                                            panic!("Expected scalar for repeat count, got {:?}", repeat_count);
                                        }
                                    } else if let ChannelMessage::End = d_in_data {
                                        self.store_state.repeat_target = 0;
                                        self.store_state.repeat_count[i] = 0;
                                    } else {
                                        panic!("Expected data or end message for repeat input, got {:?}", d_in_data);
                                    }
                                }
                                r = self.dequeue_token_for_load(i);
                            }
                        } else {
                            self.use_token_for_load(i, self.store_state.repeat_value[i].clone());
                        }
                    }
                    PMURepeatConfig::RepeatRef(_rank) => {
                        // if self.store_state.repeat_value[i] == ChannelMessage::End && self.data_available(&self.v_channels.repeat_input.as_ref().unwrap()).is_ok_and(|x| x) && self.data_available(&self.v_channels.token_input[i]).is_ok_and(|x| x) {
                        //     let ref_elem = self.v_channels.repeat_input.as_ref().unwrap().dequeue(&self.time).unwrap().data;
                        //     let in_elem = self.v_channels.token_input[i].dequeue(&self.time).unwrap().data;
                        //     match ref_elem {
                        //         ChannelMessage::Data(_ref_data, ref_rank) => {
                        //             let in_rank = match in_elem {
                        //                 ChannelMessage::Data(_, in_rank) => in_rank,
                        //                 _ => panic!("RepeatRef: Expected StopToken on input stream but got {:?}", in_elem),
                        //             };
                        //             let new_request = self.store_state.repeat_value[i].clone();
                        //             new_request.with_updated_rank(ref_rank);
                        //             self.use_token_for_load(i, new_request);
                        //         }, 
                        //         ChannelMessage::End => {
                        //             self.saw_end_in_token_input(i);
                        //             self.store_state.repeat_value[i] = ChannelMessage::End;
                        //         }, 
                        //         _ => {panic!("RepeatRef: Inavlid reference input")}
                        //     }
                        // } else if self.store_state.repeat_value[i] != ChannelMessage::End && self.data_available(&self.v_channels.repeat_input.as_ref().unwrap()).is_ok_and(|x| x) {
                        //     let ref_elem = self.v_channels.repeat_input.as_ref().unwrap().dequeue(&self.time).unwrap().data;
                        //     match ref_elem {
                        //         ChannelMessage::Data(_ref_data, ref_rank) => {
                        //             let new_request = self.store_state.repeat_value[i].clone();
                        //             new_request.with_updated_rank(???);
                        //             self.use_token_for_load(i, new_request);
                        //         }, 
                        //         ChannelMessage::End => {
                        //             self.saw_end_in_token_input(i);
                        //             self.store_state.repeat_value[i] = ChannelMessage::End;
                        //         }, 
                        //         _ => {panic!("RepeatRef: Inavlid reference input")}
                        //     }
                        // }
                    }
                }
            }
        }
        r
    }

    fn process_fifo_data(&mut self, data: Option<Vec<StorageLocations>>, stop: usize) {
        if let Some(data_vec) = data {
            for d in data_vec {
                match d {
                    StorageLocations::End => {
                        self.ppmu.transforms.fifo_load_token = None;
                        break;
                    }, 
                    _ => {
                        self.ppmu.buffers.load_queue.push_back((d, stop));
                    }
                }
            }
        }
    }

    fn try_fifo_load(&mut self) -> bool {
        let mut r = false;
        if self.ppmu.transforms.fifo && self.ppmu.transforms.fifo_load_token.is_some() && self.ppmu.buffers.data_requested_in_flight == false && self.ppmu.buffers.load_queue.is_empty() {
            let (token, stop) = self.ppmu.transforms.fifo_load_token.clone().unwrap();
            match token {
                Data::Ref(reference) => {
                    r = true;
                    match self.ppmu.transforms.repeat_config {
                        PMURepeatConfig::NoRepeat => {
                            // Normal FIFO behavior - consume data
                            let data = self.data.remove(&reference);
                            self.data.insert(reference, Vec::new());
                            self.process_fifo_data(data, stop);
                        },
                        PMURepeatConfig::Repeat(_) | PMURepeatConfig::RepeatN | PMURepeatConfig::RepeatRef(_) => {
                            let current_repeat = self.store_state.repeat_count[self.ppmu.buffers.output_channel];
                            
                            if current_repeat == 1 {
                                // First repeat - save snapshot and consume original
                                let data = self.data.remove(&reference);
                                self.data.insert(reference, Vec::new());
                                if let Some(data_vec) = data.clone() {
                                    // Append new data to our accumulated snapshot
                                    if let Some(accumulated_data) = self.ppmu.transforms.fifo_repeat_data_snapshots.get_mut(&reference) {
                                        accumulated_data.extend(data_vec);
                                    } else {
                                        self.ppmu.transforms.fifo_repeat_data_snapshots.insert(reference, data_vec);
                                    }
                                }
                                self.process_fifo_data(data, stop);
                            } else if current_repeat <= self.store_state.repeat_target {
                                // Subsequent repeats - restore from snapshot
                                let data = self.ppmu.transforms.fifo_repeat_data_snapshots.get(&reference).cloned();
                                self.process_fifo_data(data, stop);
                            }
                            
                            // Clean up after final repeat
                            if current_repeat >= self.store_state.repeat_target {
                                self.ppmu.transforms.fifo_repeat_data_snapshots.remove(&reference);
                            }
                        }
                    }
                }
                Data::Tile(_tile) => {
                    panic!("Received tile in try_fifo_load, when it should be a reference");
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

        self.token_input_end = vec![false; self.v_channels.token_input.len()];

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
                    println!("Received StopSim in VPMU at pmu {}, exiting.", self.coords);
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
        println!("Frames in use in pmu {} at cycle {} are: {}", self.coords, self.time.tick().time(), self.ppmu.memory.frame_storage.debug_bitmap());
    }
}