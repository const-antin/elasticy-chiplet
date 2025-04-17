// TODO: Something about finding neighboring free space isn't working

// TODO: Automatically allocating PMUs needs to take into account the graph and build inputs and outputs correctly

// TODO: make sure I'm chunking

// TODO: Deallocate data when reads complete

use std::{collections::{HashMap, HashSet, VecDeque}, sync::atomic::AtomicUsize};
use dam::{channel::{ChannelElement, Receiver, Sender}, context::Context, dam_macros::context_macro, types::DAMType};
use itertools::Itertools;
use super::pmu_utils::bitmap::Bitmap;
use super::pmu_utils::config::{FRAME_COUNT, FRAME_SIZE, BFS_DEPTH};
use crate::hwsim::{scalar::Scalar, types::ScalarVec};

#[derive(Debug)]
pub struct Frame {
    pub id: usize, // Unique ID for the frame
    pub data: [Scalar; FRAME_SIZE], // Data stored in the frame
    pub bits_in_frame: usize, // if you're storing a stream one by one, how many of those bits in the frame are used - do we need to find another frame yet?
}

static PMU_REFERENCE_COUNTER: AtomicUsize = AtomicUsize::new(0);

// THIS IS HOW I WILL DO ORDERING OF NEIGHBORS:
// IF THE PMU IS ON THE BOARDER, THEN THAT INDEX WILL JUST GET SKIPPED

// send_free_space_request (to): <(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)>

// LINKED
// receive_free_space_request (from): <(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)>
// send_free_space_response (to): <(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)>

// receive_free_space_response (from): <(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)>
pub struct PPMURtData {
    pub frame_bitmap: Bitmap, // bitmap of frames used in this PPMU
    pub frames: [Frame; FRAME_COUNT], // frames contained in this PPMU

    pub send_data_to_pmu_to_store: Vec<Sender<ScalarVec>>,
    pub receive_data_from_pmu_to_store: Vec<Receiver<ScalarVec>>,

    pub send_data_to_pmu_to_load: Vec<Sender<ScalarVec>>,
    pub receive_data_from_pmu_to_load: Vec<Receiver<ScalarVec>>,

    pub send_data_request_to_pmu: Vec<Sender<ScalarVec>>,
    pub receive_data_request_from_pmu: Vec<Receiver<ScalarVec>>,
    // requesting free space channels
    pub receive_free_space_request: Vec<Receiver<ScalarVec>>,  // receive request for free space
    pub send_free_space_request: Vec<Sender<ScalarVec>>,  // send request for free space
    pub receive_free_space_response: Vec<Receiver<ScalarVec>>,  // receive location of free space
    pub send_free_space_response: Vec<Sender<ScalarVec>>, // send location of free space
    
    // storing what requests have already been seen
    // (request x, request y, time stamp)
    pub already_seen: HashSet<(usize, usize, usize)>, // TODO: cap size, throw error if it runs out

    // channels for deallocation
    pub send_deallocation_request: Vec<Sender<ScalarVec>>,
    pub receive_deallocation_request: Vec<Receiver<ScalarVec>>,

    // queue of data to be loaded for asynch handling
    pub load_queue: VecDeque<(usize, usize, usize)>, // (x, y, frame)
    pub data_out: Vec<Scalar>, // data to be sent out while loading
    pub data_out_index: usize, // index of data_out to send out next
    pub data_requested_in_flight: bool, // if data is currently requested

    // This is to prevent stores from blocking
    pub space_request_in_flight: bool, 
    pub most_recent_time_seen: HashSet<(usize, usize, usize)>, // <(x, y) -> time> // most recent time of space request seen (that was self sent), so deallocates still work
    pub most_recent_count_seen: HashMap<(usize, usize, usize), usize>, // <(x, y) -> count> to know if we've gotten enough responses
    pub read_in_data: VecDeque<Scalar>, // data that was dequeued from a pcu
    pub read_in_data_from_pcu_index: usize, // which input was the data read in from

}

pub struct VPMURtConfig {
    pub stop_token: usize,
}

pub struct PPMUHwConfig {
    pub max_num_outputs: usize, // total number of channels out to pcus
    pub input_simd: usize, // TODO: MOVE TO CONFIG
    pub output_simd: usize, // TODO: MOVE TO CONFIG
    pub repeat_count: usize, 
}


pub struct PPMU {
    pub x_id: usize, // x and y coordinates of the PPMU
    pub y_id: usize,

    pub rt_data: PPMURtData, 
    pub hw_config: PPMUHwConfig,
}

pub struct VPMURtData {
    pub data: HashMap<usize, Vec<(usize, usize, usize)>>, // Ref(usize), Vec<(x, y, frame)>
    pub data_input_from_pcu: Vec<Receiver<ScalarVec>>,
    pub token_output: Vec<Option<Sender<ScalarVec>>>, 
    pub token_input: Vec<Receiver<ScalarVec>>, 
    pub data_output_to_pcu: Vec<Sender<ScalarVec>>,
    pub num_reads_before_deallocation: i32, // TODO: This is wrong, should work on a per-ref basis
    pub storage_locations: Vec<Vec<(usize, usize, usize)>>, // live as they are being loaded in, not necessary but convenient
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
        num_reads_before_deallocation: i32, 
        data_input_from_pcu: Vec<Receiver<ScalarVec>>, 
        token_output: Vec<Sender<ScalarVec>>, 
        token_input: Vec<Receiver<ScalarVec>>, 
        data_output_to_pcu: Vec<Sender<ScalarVec>>,
        rt_config: VPMURtConfig,
    
    
        ) -> VPMU {
        assert!(data_output_to_pcu.len() <= hw_config.max_num_outputs);

        let frames: [Frame; FRAME_COUNT] = std::array::from_fn(|id| Frame {
            id,
            data: [Scalar::I32(0); FRAME_SIZE],
            bits_in_frame: 0,
        });

        let vpmu_rt_data = VPMURtData {
            data: HashMap::new(),
            storage_locations: vec![Vec::new(); data_input_from_pcu.len()],
            data_input_from_pcu,
            token_output: token_output.into_iter().map(Some).collect(),
            token_input,
            data_output_to_pcu,
            num_reads_before_deallocation,
        };

        let ppmu = PPMU {
            
            rt_data: PPMURtData {
                frame_bitmap: Bitmap::new(FRAME_COUNT),
                frames,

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

                already_seen: HashSet::new(),

                load_queue: VecDeque::new(),
                data_out: Vec::new(),
                data_out_index: 0,
                data_requested_in_flight: false,

                space_request_in_flight: false,
                most_recent_time_seen: HashSet::new(),
                most_recent_count_seen: HashMap::new(),
                read_in_data: VecDeque::new(),
                read_in_data_from_pcu_index: 0,
                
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

        // VPMU will know to output it's own tokens when it sees any stop token
        if rank > self.rt_config.stop_token {
            // println!("Rank is bigger than stop token at rank: {rank}");
            self.rt_data.token_output[index].as_ref().unwrap().enqueue(&self.time, 
                ChannelElement { 
                    time: self.time.tick() + 1,
                    data: (ScalarVec { data: vec![Scalar::StopToken(rank - self.rt_config.stop_token)]})
                }).unwrap();
            return;
        }

        let storage_id: usize = PMU_REFERENCE_COUNTER.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
        // otherwise send out all the x, y, frame data we've accumulated
        self.rt_data.token_output[index].as_ref().unwrap().enqueue(&self.time, 
            ChannelElement { 
                time: self.time.tick() + 1,
                data: (ScalarVec { data: vec![Scalar::Ref(storage_id)]}) 
            }).unwrap();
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

    fn get_x_y_z_from_request(&self, r: ScalarVec) -> (usize, usize, usize) {
        let d_in = r.data;
        let x = d_in[0];
        let y = d_in[1];
        let z = d_in[2];
        if let (Scalar::Ref(x), Scalar::Ref(y), Scalar::Ref(z)) = (x, y, z) {
            return (x, y, z);
        } else {
            panic!("Error with types passed in requesting space");
        }
    }

    fn get_x_y_from_request(&self, r: ScalarVec) -> (usize, usize) {
        let d_in = r.data;
        let x = d_in[0];
        let y = d_in[1];
        if let (Scalar::Ref(x), Scalar::Ref(y)) = (x, y) {
            return (x, y);
        } else {
            panic!("Error with types passed in requesting space");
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
        match token {
            Scalar::Ref(idx) => {
                self.ppmu.rt_data.load_queue = self.rt_data.data.get(&idx).unwrap().clone().into(); 
                self.ppmu.rt_data.data_out_index = i;
                self.ppmu.rt_data.data_requested_in_flight = false;
            }
            Scalar::StopToken(val) => {
                self.ppmu.rt_data.load_queue = VecDeque::from(vec![(self.n + 1, 0, val + self.rt_config.stop_token)]);
                self.ppmu.rt_data.data_out_index = i;
                // no need to do anything
            }
            _ => panic!("Invalid token type {:?}", token),
        }
    }
}

impl Context for VPMU {
    fn init(&mut self) {}

    fn run(&mut self) {
        // setup variables
        let mut prev_frame_valid = vec![false; self.rt_data.data_input_from_pcu.len()];
        let mut prev_frame = vec![0; self.rt_data.data_input_from_pcu.len()];
        let mut prev_x = vec![self.x; self.rt_data.data_input_from_pcu.len()];
        let mut prev_y = vec![self.y; self.rt_data.data_input_from_pcu.len()];
        let mut prev_frame_num_stores = vec![0; self.rt_data.data_input_from_pcu.len()];

        let mut num_loops = 0;

        let mut num_repeats_for_repeat_static = vec![0; self.rt_data.data_input_from_pcu.len()];
        let mut prev_token = vec![Scalar::Empty; self.rt_data.data_input_from_pcu.len()];

        loop {

            // INCOMING DATA BEING LOADED
            for r in self.ppmu.rt_data.receive_data_from_pmu_to_load.iter() {
                if self.data_available(r).is_ok_and(|x| x) {
                    let d_in = r.dequeue(&self.time);
                    if !d_in.is_err() {
                        let d_in_data = d_in.unwrap().data;
                        let (x_in, y_in) = self.get_x_y_from_request(d_in_data.clone()); // target
                        if x_in == self.x && y_in == self.y {
                            self.ppmu.rt_data.data_requested_in_flight = false;
                            self.ppmu.rt_data.data_out.extend(&d_in_data.data[2..]);
                        } else {
                            // this cannot be the appropriate ppmu
                            // determine index of where to pass it to in neighbors list
                            let index = self.find_next_index_when_targetting_x_y(x_in, y_in);
                            // send the data load on back
                            self.ppmu.rt_data.send_data_to_pmu_to_load[index].enqueue(&self.time, 
                                ChannelElement {
                                    time: self.time.tick() + 1, 
                                    data: d_in_data
                                }).unwrap();
                            self.time.incr_cycles(1);
                            continue;
                        }
                    }
                }
            }

            // ACTUALLY SEND DATA TO PCU
            if !self.ppmu.rt_data.data_requested_in_flight && self.ppmu.rt_data.load_queue.is_empty() && !self.ppmu.rt_data.data_out.is_empty() {
                self.ppmu.rt_data.data_out.iter().chunks(self.ppmu.hw_config.output_simd).into_iter().enumerate().for_each(|(j, d)| {
                    let data: ScalarVec = ScalarVec {data: d.cloned().collect()};
                    self.rt_data.data_output_to_pcu[self.ppmu.rt_data.data_out_index].enqueue(&self.time, 
                        ChannelElement {
                            time: self.time.tick() + j as u64 + 1,
                            data: data.clone()
                        }).unwrap();
                });
                
                self.time.incr_cycles(1);
                self.rt_data.num_reads_before_deallocation -= 1;
                self.ppmu.rt_data.data_out.clear();
            }

            // ACCUMULATE DATA TO SEND TO PCU
            while !self.ppmu.rt_data.data_requested_in_flight && !self.ppmu.rt_data.load_queue.is_empty() {
                let (tar_x, tar_y, frame) = self.ppmu.rt_data.load_queue.pop_front().unwrap();
                if tar_x == self.n + 1 {
                    self.ppmu.rt_data.data_out = vec![Scalar::StopToken(frame)]; // this is just outputting a stop token that wasn't being stored (> rank)
                } else if tar_x == self.x && tar_y == self.y { // data is stored in this ppmu
                    self.ppmu.rt_data.data_out.extend((0..self.ppmu.rt_data.frames[frame].bits_in_frame).map(|i| self.ppmu.rt_data.frames[frame].data[i]));
                } else { // data needs to be retreived from elsewhere
                    // send request to load the data
                    self.ppmu.rt_data.data_requested_in_flight = true;
                    let index = self.find_next_index_when_targetting_x_y(tar_x, tar_y);
                    self.ppmu.rt_data.send_data_request_to_pmu[index].enqueue(&self.time, 
                        ChannelElement {
                            time: self.time.tick() + 1, 
                            // (target x, target y, frame, requester x, requester y)
                            data: ScalarVec {data: vec![Scalar::Ref(tar_x), Scalar::Ref(tar_y), Scalar::Ref(frame), Scalar::Ref(self.x), Scalar::Ref(self.y)]}
                        }).unwrap();
                    self.time.incr_cycles(1);
                }
            }

            // INCOMING LOAD REQUEST
            for r in self.ppmu.rt_data.receive_data_request_from_pmu.iter() {
                if self.data_available(r).is_ok_and(|x| x) {
                    let d_in = r.dequeue(&self.time);
                    if !d_in.is_err() {
                        let d_in_data = d_in.unwrap().data;
                        let (x_in, y_in, f) = self.get_x_y_z_from_request(d_in_data.clone()); // target
                        // this is the appropriate ppmu where data is stored
                        if x_in == self.x && y_in == self.y {
                            // load the data
                            // send data to pmu to load
                            let x_orig = d_in_data.data[3];
                            let y_orig = d_in_data.data[4];

                            let mut data_send = Vec::new();
                            data_send.push(x_orig);
                            data_send.push(y_orig);
                            data_send.extend((0..self.ppmu.rt_data.frames[f].bits_in_frame).map(|i| self.ppmu.rt_data.frames[f].data[i]));

                            if let (Scalar::Ref(x_orig), Scalar::Ref(y_orig)) = (x_orig, y_orig) {
                                let index = self.find_next_index_when_targetting_x_y(x_orig, y_orig);
                                // send the data load on back
                                self.ppmu.rt_data.send_data_to_pmu_to_load[index].enqueue(&self.time, 
                                    ChannelElement {
                                        time: self.time.tick() + 1, 
                                        data: ScalarVec { data: data_send}
                                    }).unwrap();
                                self.time.incr_cycles(1);
                            }
                            
                            continue;
                        } else { // need to pass the load request onwards
                            // determine index of where to pass it to in neighbors list
                            let index = self.find_next_index_when_targetting_x_y(x_in, y_in);
                            // send the data load on back
                            self.ppmu.rt_data.send_data_request_to_pmu[index].enqueue(&self.time, 
                                ChannelElement {
                                    time: self.time.tick() + 1, 
                                    data: d_in_data
                                }).unwrap();
                            self.time.incr_cycles(1);
                            continue;
                        }
                    }
                }
            }

            // INCOMING STORE REQUEST
            for r in self.ppmu.rt_data.receive_data_from_pmu_to_store.iter() {
                if self.data_available(r).is_ok_and(|x| x) {
                    let d_in = r.dequeue(&self.time);
                    if !d_in.is_err() {
                        let d_in_data = d_in.unwrap().data;
                        let (x_in, y_in, f) = self.get_x_y_z_from_request(d_in_data.clone());
                        // this is the appropriate ppmu
                        if x_in == self.x && y_in == self.y {
                            self.ppmu.rt_data.frame_bitmap.set(f);
                            self.ppmu.rt_data.frames[f].data[self.ppmu.rt_data.frames[f].bits_in_frame] = d_in_data.data[3];
                            self.ppmu.rt_data.frames[f].bits_in_frame += 1;
                        } else { // need to pass the store request onwards
                            // determine index of where to pass it to in neighbors list
                            let index = self.find_next_index_when_targetting_x_y(x_in, y_in);
                            self.ppmu.rt_data.send_data_to_pmu_to_store[index].enqueue(&self.time, 
                                ChannelElement {
                                    time: self.time.tick() + 1, 
                                    data: d_in_data
                                }).unwrap();
                            self.time.incr_cycles(1);
                            continue;
                        }
                    }
                }
            }

            // INCOMING DEALLOCATE REQUEST
            for r in self.ppmu.rt_data.receive_deallocation_request.iter() {
                if self.data_available(r).is_ok_and(|x| x) {
                    let d_in = r.dequeue(&self.time);
                    if !d_in.is_err() {
                        let d_in_data = d_in.unwrap().data;
                        let (x_in, y_in, f) = self.get_x_y_z_from_request(d_in_data.clone());
                        // this is the appropriate ppmu
                        if x_in == self.x && y_in == self.y {
                            self.ppmu.rt_data.frame_bitmap.clear(f);
                            self.ppmu.rt_data.frames[f].data = [Scalar::I32(0); FRAME_SIZE];
                            self.ppmu.rt_data.frames[f].bits_in_frame = 0;
                        } else { // need to pass the deallocate request onwards
                            // determine index of where to pass it to in neighbors list
                            let index = self.find_next_index_when_targetting_x_y(x_in, y_in);
                            self.ppmu.rt_data.send_deallocation_request[index].enqueue(&self.time, 
                                ChannelElement {
                                    time: self.time.tick() + 1, 
                                    data: d_in_data
                                }).unwrap();
                            self.time.incr_cycles(1);
                            continue;
                        }
                    }
                }
            }

            // FREE SPACE RESPONSE (FOUND OR EMPTY)
            for (i, r) in self.ppmu.rt_data.receive_free_space_response.iter().enumerate() {
                if self.data_available(r).is_ok_and(|x| x) {
                    let r1 = r.dequeue(&self.time).unwrap().data;
                    let (x_orig, y_orig, time_orig) = self.get_x_y_z_from_request(r1.clone());

                    // update how many responses we've received
                    self.ppmu.rt_data.most_recent_count_seen.entry((x_orig, y_orig, time_orig)).and_modify(|e| *e += 1).or_insert(1);
                    let index = self.find_next_index_when_targetting_x_y(x_orig, y_orig);

                    if let Scalar::Ref(_first_index) = r1.data[3] { // If this is a ref there is space, otherwise it would be an Empty
                        let mut x_free: usize = 0;
                        let mut y_free: usize = 0;
                        let mut f_free: usize = 0;
                        if let (Scalar::Ref(x_t), Scalar::Ref(y_t), Scalar::Ref(z_t)) = (r1.data[3], r1.data[4], r1.data[5]) {
                            x_free = x_t;
                            y_free = y_t;
                            f_free = z_t;
                        }

                        // Have other responses arrived yet? 
                        // No, this is the thing we're looking for
                        if !self.ppmu.rt_data.most_recent_time_seen.contains(&(x_orig, y_orig, time_orig)) {
                            self.ppmu.rt_data.most_recent_time_seen.insert((x_orig, y_orig, time_orig));
                            // At the origin of the request? Update prev x, y, frame

                            if x_orig == self.x && y_orig == self.y {
                                // println!("Received free space response at pmu {} {} from pmu {} {}", self.x, self.y, x_free, y_free);
                                // println!("This pmu has {} neighbors", self.num_neighbors);
                                prev_x[self.ppmu.rt_data.read_in_data_from_pcu_index] = x_free;
                                prev_y[self.ppmu.rt_data.read_in_data_from_pcu_index] = y_free;
                                prev_frame_valid[self.ppmu.rt_data.read_in_data_from_pcu_index] = true;
                                prev_frame[self.ppmu.rt_data.read_in_data_from_pcu_index] = f_free;
                                prev_frame_num_stores[self.ppmu.rt_data.read_in_data_from_pcu_index] = 0;
                                self.rt_data.storage_locations[self.ppmu.rt_data.read_in_data_from_pcu_index].push((prev_x[self.ppmu.rt_data.read_in_data_from_pcu_index], prev_y[self.ppmu.rt_data.read_in_data_from_pcu_index], prev_frame[self.ppmu.rt_data.read_in_data_from_pcu_index]));
                            } else { // Otherwise pass on the free values in correct direction
                                self.ppmu.rt_data.send_free_space_response[index].enqueue(&self.time, 
                                    ChannelElement {
                                        time: self.time.tick() + 1, 
                                        data: r1
                                    }).unwrap();
                                self.time.incr_cycles(1);
                            }
                        } else { // no, we should send deallocate back
                            // println!("Sending deallocate request from pmu {} {} to pmu {} {}", self.x, self.y, x_free, y_free);
                            self.ppmu.rt_data.send_deallocation_request[i].enqueue(&self.time, 
                                ChannelElement {
                                    time: self.time.tick() + 1, 
                                    data: ScalarVec {data: vec![Scalar::Ref(x_free), Scalar::Ref(y_free), Scalar::Ref(f_free)]}
                                }).unwrap();
                            // self.time.incr_cycles(1); // TODO: don't know if we need to increment cycles for this one
                        }

                        // check if we've recevied all the responses we should receive
                        if *self.ppmu.rt_data.most_recent_count_seen.get(&(x_orig, y_orig, time_orig)).unwrap() == self.num_neighbors {
                            self.ppmu.rt_data.most_recent_time_seen.remove(&(x_orig, y_orig, time_orig));
                            self.ppmu.rt_data.most_recent_count_seen.remove(&(x_orig, y_orig, time_orig));
                            self.ppmu.rt_data.space_request_in_flight = false;
                        }

                        
                    } else {
                        // If we've seen every request and haven't sent a response, then we are out of memory
                        if *self.ppmu.rt_data.most_recent_count_seen.get(&(x_orig, y_orig, time_orig)).unwrap() == self.num_neighbors &&
                            !self.ppmu.rt_data.most_recent_time_seen.contains(&(x_orig, y_orig, time_orig)) {
                            
                            // At origin of request?
                            if x_orig == self.x && y_orig == self.y {
                                panic!("************* OUT OF ON-CHIP MEMORY WITHIN DEPTH D AT PMU {}, {} **************", self.x, self.y);
                            } else { // otherwise pass on the message
                                self.ppmu.rt_data.send_free_space_response[index].enqueue(&self.time, 
                                ChannelElement {
                                    time: self.time.tick() + 1, 
                                    data: ScalarVec {data: vec![Scalar::Ref(x_orig), Scalar::Ref(y_orig), Scalar::Ref(time_orig), Scalar::Empty]}
                                }).unwrap();
                                self.time.incr_cycles(1);
                            }
                        } 
                        if *self.ppmu.rt_data.most_recent_count_seen.get(&(x_orig, y_orig, time_orig)).unwrap() == self.num_neighbors {
                            self.ppmu.rt_data.most_recent_time_seen.remove(&(x_orig, y_orig, time_orig));
                            self.ppmu.rt_data.most_recent_count_seen.remove(&(x_orig, y_orig, time_orig));
                            self.ppmu.rt_data.space_request_in_flight = false;
                        }
                        
                    }
                }
            }


            // INCOMING REQUEST FOR SPACE
            for (i, r) in self.ppmu.rt_data.receive_free_space_request.iter().enumerate() {
                if self.data_available(r).is_ok_and(|x| x) {
                    let d_in = r.dequeue(&self.time);
                    if !d_in.is_err() {
                        // println!("Searching for free space at pmu {} {}", self.x, self.y);
                        let d_in = d_in.unwrap().data;
                        let (x_in, y_in, time) = self.get_x_y_z_from_request(d_in.clone());

                        let mut bfs_depth = 0;
                        if let Scalar::StopToken(depth) = d_in.data[3] {
                            bfs_depth = depth;
                        }

                        // Check if the request returned to some place it that the request had already been
                        if (x_in == self.x && y_in == self.y) || self.ppmu.rt_data.already_seen.contains(&(x_in, y_in, time)){
                            self.ppmu.rt_data.send_free_space_response[i].enqueue(&self.time, 
                                ChannelElement {
                                    time: self.time.tick() + 1, 
                                    data: ScalarVec { data: vec![Scalar::Ref(x_in), Scalar::Ref(y_in), Scalar::Ref(time), Scalar::Empty] }
                                }).unwrap();
                            self.time.incr_cycles(1);
                            continue;
                        }
                        self.ppmu.rt_data.already_seen.insert((x_in, y_in, time));
                        
                        // Check for free space
                        let prev_frame_wrapped = self.ppmu.rt_data.frame_bitmap.find_free();
                        if let Some(f) = prev_frame_wrapped {
                            // println!("Found free space at pmu {} {}", self.x, self.y);
                            // Free space in this PPMU
                            // mark free space as taken, but don't yet load anything into it
                            self.ppmu.rt_data.frame_bitmap.set(f);

                            // return that there is free space
                            self.ppmu.rt_data.send_free_space_response[i].enqueue(&self.time, 
                                ChannelElement {
                                    time: self.time.tick() + 1, 
                                    data: ScalarVec { data: vec![Scalar::Ref(x_in), Scalar::Ref(y_in), Scalar::Ref(time), Scalar::Ref(self.x), Scalar::Ref(self.y), Scalar::Ref(f)] }
                                }).unwrap();
                            self.time.incr_cycles(1);
                            continue;
                        } else {
                            // There is no free space in this PPMU
                            // If no free space and we are at our depth limit, just return no free space
                            if bfs_depth >= BFS_DEPTH {
                                // println!("Exceeded bfs depth at pmu {} {}", self.x, self.y);
                                self.ppmu.rt_data.send_free_space_response[i].enqueue(&self.time, 
                                    ChannelElement {
                                        time: self.time.tick() + 1, 
                                        data: ScalarVec { data: vec![Scalar::Ref(x_in), Scalar::Ref(y_in), Scalar::Ref(time), Scalar::Empty] }
                                    }).unwrap();
                                self.time.incr_cycles(1);
                                continue;
                            }

                            // Send out other free space requests
                            for r2 in self.ppmu.rt_data.send_free_space_request.iter() {
                                let d = vec![Scalar::Ref(x_in), Scalar::Ref(y_in), Scalar::Ref(time), Scalar::StopToken(bfs_depth + 1)];
                                
                                r2.enqueue(&self.time, 
                                    ChannelElement {
                                        time: self.time.tick() + 1,
                                        data: ScalarVec { data: d.clone() }
                                }).unwrap();
                            }
                            self.time.incr_cycles(1);
                            self.ppmu.rt_data.space_request_in_flight = true;
                        }
                    }
                }
            }

            // INCOMING DATA FROM PCU
            for (i, r) in self.rt_data.data_input_from_pcu.iter().enumerate() { 
                if !self.ppmu.rt_data.space_request_in_flight && self.ppmu.rt_data.read_in_data.is_empty() && self.data_available(r).is_ok_and(|x| x) {
                    let d_in = r.dequeue(&self.time);

                    // do something with the data
                    if !d_in.is_err() {
                        let d_in = d_in.unwrap().data;
                        self.ppmu.rt_data.read_in_data = d_in.data.into();
                        self.ppmu.rt_data.read_in_data_from_pcu_index = i;
                    }
                }
            }

            // HAVE DATA WAITING TO BE STORED
            if !self.ppmu.rt_data.space_request_in_flight && !self.ppmu.rt_data.read_in_data.is_empty() {
                // go through each chunk of the input, and for each scalar in the chunk
                // TODO: storing can be chunked
                let val = *self.ppmu.rt_data.read_in_data.front().unwrap();
                let process_scalar = match val {
                    Scalar::StopToken(rank) => {
                        if rank == self.rt_config.stop_token {
                            prev_frame_valid[self.ppmu.rt_data.read_in_data_from_pcu_index] = true;
                            true
                        } else if rank < self.rt_config.stop_token {
                            true
                        } else {
                            false
                        }
                    },
                    Scalar::I32(_) | Scalar::FP32(_) | Scalar::Bit(_) => true,
                    _ => todo!()
                };
                let mut processed = false;
                if process_scalar {
                    if prev_frame_valid[self.ppmu.rt_data.read_in_data_from_pcu_index] && prev_frame_num_stores[self.ppmu.rt_data.read_in_data_from_pcu_index] < FRAME_SIZE {
                        prev_frame_num_stores[self.ppmu.rt_data.read_in_data_from_pcu_index] += 1;
                        // storing into self
                        if prev_x[self.ppmu.rt_data.read_in_data_from_pcu_index] == self.x && prev_y[self.ppmu.rt_data.read_in_data_from_pcu_index] == self.y {
                            self.ppmu.rt_data.frames[prev_frame[self.ppmu.rt_data.read_in_data_from_pcu_index]].data[self.ppmu.rt_data.frames[prev_frame[self.ppmu.rt_data.read_in_data_from_pcu_index]].bits_in_frame] = val.clone();
                            self.ppmu.rt_data.frames[prev_frame[self.ppmu.rt_data.read_in_data_from_pcu_index]].bits_in_frame += 1;
                        } else { 
                            // storing into some other ppmu
                            let index = self.find_next_index_when_targetting_x_y(prev_x[self.ppmu.rt_data.read_in_data_from_pcu_index], prev_y[self.ppmu.rt_data.read_in_data_from_pcu_index]);
                            self.ppmu.rt_data.send_data_to_pmu_to_store[index].enqueue(&self.time, 
                                ChannelElement {
                                    time: self.time.tick() + 1, 
                                    data: ScalarVec {data: vec![Scalar::Ref(prev_x[self.ppmu.rt_data.read_in_data_from_pcu_index]), Scalar::Ref(prev_y[self.ppmu.rt_data.read_in_data_from_pcu_index]), Scalar::Ref(prev_frame[self.ppmu.rt_data.read_in_data_from_pcu_index]), val.clone()]}
                                }).unwrap();
                            self.time.incr_cycles(1);
                        }
                        processed = true;
                        self.ppmu.rt_data.read_in_data.pop_front();
                        
                    } else { // need to find a new frame to store into
                        let prev_frame_wrapped = self.ppmu.rt_data.frame_bitmap.find_free();
                        if let Some(f) = prev_frame_wrapped { // can store into self
                            prev_frame[self.ppmu.rt_data.read_in_data_from_pcu_index] = f;   
                            prev_x[self.ppmu.rt_data.read_in_data_from_pcu_index] = self.x;
                            prev_y[self.ppmu.rt_data.read_in_data_from_pcu_index] = self.y;
                            prev_frame_valid[self.ppmu.rt_data.read_in_data_from_pcu_index] = true;
                            self.ppmu.rt_data.frames[prev_frame[self.ppmu.rt_data.read_in_data_from_pcu_index]].data[self.ppmu.rt_data.frames[prev_frame[self.ppmu.rt_data.read_in_data_from_pcu_index]].bits_in_frame] = val.clone();
                            self.ppmu.rt_data.frames[prev_frame[self.ppmu.rt_data.read_in_data_from_pcu_index]].bits_in_frame += 1;
                            self.ppmu.rt_data.frame_bitmap.set(f);
                            self.rt_data.storage_locations[self.ppmu.rt_data.read_in_data_from_pcu_index].push((prev_x[self.ppmu.rt_data.read_in_data_from_pcu_index], prev_y[self.ppmu.rt_data.read_in_data_from_pcu_index], prev_frame[self.ppmu.rt_data.read_in_data_from_pcu_index]));   
                            prev_frame_num_stores[self.ppmu.rt_data.read_in_data_from_pcu_index] = 1;    
                            self.ppmu.rt_data.read_in_data.pop_front();   
                            processed = true;
                        } else {
                            // println!("Need to find a new pmu to store into, searching from {} {}", self.x, self.y);
                            // send request for space to each neighbor
                            prev_frame_valid[self.ppmu.rt_data.read_in_data_from_pcu_index] = false;
                            prev_frame_num_stores[self.ppmu.rt_data.read_in_data_from_pcu_index] = 0;
                            self.ppmu.rt_data.already_seen.insert((self.x, self.y, self.time.tick().time() as usize));
                            for r in self.ppmu.rt_data.send_free_space_request.iter() {
                                // (x, y, time, depth)
                                let d = vec![Scalar::Ref(self.x), Scalar::Ref(self.y), Scalar::Ref(self.time.tick().time() as usize), Scalar::StopToken(0)];
                                
                                r.enqueue(&self.time, 
                                    ChannelElement {
                                        time: self.time.tick() + 1,
                                        data: ScalarVec { data: d.clone() }
                                }).unwrap();
                            }
                            self.ppmu.rt_data.space_request_in_flight = true;
                            // println!("Set space request in flight to be true at pmu {} {}", self.x, self.y);
                            self.time.incr_cycles(1);
                        }
                    }
                }
                if processed || !process_scalar {
                    match val {
                        Scalar::StopToken(rank) => {
                            if rank >= self.rt_config.stop_token {
                                prev_frame_valid[self.ppmu.rt_data.read_in_data_from_pcu_index] = false;
                            } 
                            if rank > self.rt_config.stop_token {
                                self.ppmu.rt_data.read_in_data.pop_front();
                            }
                            self.stop_encountered(rank, self.ppmu.rt_data.read_in_data_from_pcu_index);
                        },
                        _ => {},
                    }
                }
            }

            // LOADS
            let mut request_received = false;
            for i in 0..self.rt_data.token_input.len() {
                if self.ppmu.rt_data.load_queue.is_empty() && self.ppmu.rt_data.data_out.is_empty() {
                    if num_repeats_for_repeat_static[i] < self.ppmu.hw_config.repeat_count && prev_token[i] != Scalar::Empty {
                        self.queue_token_for_output(prev_token[i].clone(), i);
                        num_repeats_for_repeat_static[i] += 1;
                        request_received = true;
                    } else if self.data_available(&self.rt_data.token_input[i]).is_ok_and(|x| x) {
                        let request = self.rt_data.token_input[i].dequeue(&self.time).unwrap().data;
                        assert!(request.data.len() == 1); // one reference at a time
                        let request0 = request.data[0];
                        self.queue_token_for_output(request0.clone(), i);
                        prev_token[i] = request0;
                        num_repeats_for_repeat_static[i] = 1;
                        request_received = true;
                    } 

                    if num_repeats_for_repeat_static[i] == self.ppmu.hw_config.repeat_count {
                        prev_token[i] = Scalar::Empty;
                        num_repeats_for_repeat_static[i] = 0;
                    }
                }
            }

            if request_received {continue;}

            // can't close a ppmu when the computation is done, that has to be on VPMU side

            // but i need to figure out how to return somehow otherwise this runs forever??
            // Major consideration someday

            // When did this ppmu return all output?
            if self.rt_data.num_reads_before_deallocation == 0 {
                // TODO: Deallocate all data from this vpmu
                println!("All tokens sent by pmu x: {}, y: {} at cycle: {}", self.x, self.y, self.time.tick().time());
                self.rt_data.num_reads_before_deallocation -= 1; // so we don't continue printing
            }
            
            self.time.incr_cycles(1);

            num_loops += 1;
            if num_loops > 10000 {
                println!("Frames in use in pmu x: {}, y: {} are {:?}", self.x, self.y,
                    self.ppmu.rt_data.frame_bitmap.data.iter().rev()
                        .map(|byte| {
                            // Get the right length for each byte based on FRAME_COUNT
                            let remaining_bits = std::cmp::min(8, FRAME_COUNT - (self.ppmu.rt_data.frame_bitmap.data.len() - 1 - self.ppmu.rt_data.frame_bitmap.data.iter().position(|&b| b == *byte).unwrap_or(0)) * 8);
                            format!("{:0width$b}", byte, width = remaining_bits)
                        })
                        .collect::<Vec<String>>() // Collect into Vec<String>
                        .join(""));
                return;
            }
        }
    }
}


// Testing
// Note that running all tests at once doesn't pass because the atomic PMU_REFERENCE_COUNT doesn't reset between tests
#[cfg(test)]
mod tests {
    use dam::{simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions}, utility_contexts::{BroadcastContext, CheckerContext, GeneratorContext}};

    use super::*;

    #[test]
    fn test_3_pmus() {

        let mut pgb = ProgramBuilder::default();

        let (input_data_send, input_data_from_pcu) = pgb.unbounded();
        let (token_output, broadcast_rcv) = pgb.unbounded();

        let (input_data_sendx, input_data_from_pcux) = pgb.unbounded();
        let (token_outputx, token_inputx) = pgb.unbounded();

        let (broadcast_snd, token_input) = pgb.unbounded();
        let (checker_token_snd, checker_token_rcv) = pgb.unbounded();

        let (data_send_to_pcu, checker_input) = pgb.unbounded();
        let (data_send_to_pcux, checker_inputx) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_to_load_to_pmu0, receive_data_to_load_from_pmu1) = pgb.unbounded();
        let (send_data_to_load_to_pmu1, receive_data_to_load_from_pmu0) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_to_load_to_pmu1_from_2, receive_data_to_load_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_to_load_to_pmu2_from_1, receive_data_to_load_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_to_store_to_pmu0, receive_data_to_store_from_pmu1) = pgb.unbounded();
        let (send_data_to_store_to_pmu1, receive_data_to_store_from_pmu0) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_to_store_to_pmu1_from_2, receive_data_to_store_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_to_store_to_pmu2_from_1, receive_data_to_store_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_request_to_pmu1, receive_data_request_from_pmu0) = pgb.unbounded();
        let (send_data_request_to_pmu0, receive_data_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_request_to_pmu1_from_2, receive_data_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_request_to_pmu2_from_1, receive_data_request_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_free_space_request_to_pmu1, receive_free_space_request_from_pmu0) = pgb.unbounded();
        let (send_free_space_request_to_pmu0, receive_free_space_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_free_space_request_to_pmu1_from_2, receive_free_space_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_free_space_request_to_pmu2_from_1, receive_free_space_request_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_free_space_response_to_pmu1, receive_free_space_response_from_pmu0) = pgb.unbounded();
        let (send_free_space_response_to_pmu0, receive_free_space_response_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_free_space_response_to_pmu1_from_2, receive_free_space_response_from_pmu2_at_1) = pgb.unbounded();
        let (send_free_space_response_to_pmu2_from_1, receive_free_space_response_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_deallocation_request_to_pmu1, receive_deallocation_request_from_pmu0) = pgb.unbounded();
        let (send_deallocation_request_to_pmu0, receive_deallocation_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_deallocation_request_to_pmu1_from_2, receive_deallocation_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_deallocation_request_to_pmu2_from_1, receive_deallocation_request_from_pmu1_at_2) = pgb.unbounded();

        let (input_data_send1, input_data_from_pcu1) = pgb.unbounded();
        let (token_output1, token_input1) = pgb.unbounded();
        let (data_send_to_pcu1, checker_input1) = pgb.unbounded();

        let (input_data_send2, input_data_from_pcu2) = pgb.unbounded();
        let (token_output2, token_input2) = pgb.unbounded();
        let (data_send_to_pcu2, checker_input2) = pgb.unbounded();

        let gen = GeneratorContext::new(
            || 
            {0..10}.map(|x| ScalarVec { data: vec![Scalar::I32(x * 10)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(2)]})) 
            .chain({0..10}.map(|x| ScalarVec{ data: vec![Scalar::I32(x * 10)]}))
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]})) 
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(2)]})) 
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(3)]})) 
            , input_data_send);

        let genx = GeneratorContext::new(
            || 
            {0..17}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(2)]})) 
            .chain({0..17}.map(|x| ScalarVec{ data: vec![Scalar::I32(x)]}))
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]})) 
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(2)]})) 
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(3)]})) 
            , input_data_sendx);

        let mut broadcast = BroadcastContext::new(broadcast_rcv);
        broadcast.add_target(broadcast_snd);
        broadcast.add_target(checker_token_snd);

        let check_token = CheckerContext::new(
            || (0..0).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::Ref(0)]})) 
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::Ref(1)]}))
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]})) 
            , checker_token_rcv);

        let check = CheckerContext::new(
            || (0..10).map(|x| ScalarVec { data: vec![Scalar::I32(x * 10)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(2)]})) 
            .chain((0..10).map(|x| ScalarVec { data: vec![Scalar::I32(x * 10)]}))
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]})) 
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(2)]}))
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(3)]})) 
            , checker_input);

        let checkx = CheckerContext::new(
            || (0..17).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(2)]})) 
            .chain((0..17).map(|x| ScalarVec { data: vec![Scalar::I32(x)]}))
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]})) 
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(2)]}))
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(3)]})) 
            , checker_inputx);
        
        // if stoptoken < buff rank -> don't do anything, continue to bufferize
        // if stoptoken = buff rank -> emit reference (can also store or not)
        // if stoptoken > buff rank -> send stop token - buff rank as token

        let hw_config = PPMUHwConfig {
            input_simd: 1,
            output_simd: 1,
            max_num_outputs: 2,
            repeat_count: 1, 
        };

        let rt_config = VPMURtConfig { stop_token: 2 };

        let vmu00 = VPMU::new(
            // PPMU stuff
            hw_config,  
            vec![send_data_to_store_to_pmu1],
            vec![receive_data_to_store_from_pmu1],
            vec![send_data_to_load_to_pmu1],
            vec![receive_data_to_load_from_pmu1],
            vec![send_data_request_to_pmu1],
            vec![receive_data_request_from_pmu1],
            vec![receive_free_space_request_from_pmu1],
            vec![send_free_space_response_to_pmu1],
            vec![send_free_space_request_to_pmu1],
            vec![receive_free_space_response_from_pmu1],
            vec![receive_deallocation_request_from_pmu1],
            vec![send_deallocation_request_to_pmu1],
            0, 
            0,
            3,
            1,
            

            // VPMU stuff
            6,  // Not sure if this is necessary, i can check when all the token input
                                              // channels are closed that this should also be closed
            vec![input_data_from_pcu, input_data_from_pcux],
            vec![token_output, token_outputx], 
            vec![token_input, token_inputx],
            vec![data_send_to_pcu, data_send_to_pcux],
            rt_config,

        );

        let gen1 = GeneratorContext::new(
            || 
            {0..0}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            , input_data_send1);

        let check1 = CheckerContext::new(
            || (0..0).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            , checker_input1);

        
        let hw_config1 = PPMUHwConfig {
            input_simd: 1,
            output_simd: 1,
            max_num_outputs: 1,
            repeat_count: 1, 
        };

        let rt_config1 = VPMURtConfig { stop_token: 1 };

        let vmu10 = VPMU::new(
            // PPMU stuff
            hw_config1,  
            vec![send_data_to_store_to_pmu0, send_data_to_store_to_pmu2_from_1],
            vec![receive_data_to_store_from_pmu0, receive_data_to_store_from_pmu2_at_1],
            vec![send_data_to_load_to_pmu0, send_data_to_load_to_pmu2_from_1],
            vec![receive_data_to_load_from_pmu0, receive_data_to_load_from_pmu2_at_1],
            vec![send_data_request_to_pmu0, send_data_request_to_pmu2_from_1],
            vec![receive_data_request_from_pmu0, receive_data_request_from_pmu2_at_1],
            vec![receive_free_space_request_from_pmu0, receive_free_space_request_from_pmu2_at_1],
            vec![send_free_space_response_to_pmu0, send_free_space_response_to_pmu2_from_1],
            vec![send_free_space_request_to_pmu0, send_free_space_request_to_pmu2_from_1],
            vec![receive_free_space_response_from_pmu0, receive_free_space_response_from_pmu2_at_1],
            vec![receive_deallocation_request_from_pmu0, receive_deallocation_request_from_pmu2_at_1],
            vec![send_deallocation_request_to_pmu0, send_deallocation_request_to_pmu2_from_1],
            1, 
            0,
            3, 
            1, 

            // VPMU stuff
            1,  
            vec![input_data_from_pcu1],
            vec![token_output1],  
            vec![token_input1],
            vec![data_send_to_pcu1],
            rt_config1,

        );

        let gen2 = GeneratorContext::new(
            || 
            {0..0}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            , input_data_send2);

        let check2 = CheckerContext::new(
            || (0..0).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            , checker_input2);

        
        let hw_config2 = PPMUHwConfig {
            input_simd: 1,
            output_simd: 1,
            max_num_outputs: 1,
            repeat_count: 1, 
        };

        let rt_config2 = VPMURtConfig { stop_token: 1 };

        let vmu20 = VPMU::new(
            // PPMU stuff
            hw_config2,  
            vec![send_data_to_store_to_pmu1_from_2],
            vec![receive_data_to_store_from_pmu1_at_2],
            vec![send_data_to_load_to_pmu1_from_2],
            vec![receive_data_to_load_from_pmu1_at_2],
            vec![send_data_request_to_pmu1_from_2],
            vec![receive_data_request_from_pmu1_at_2],
            vec![receive_free_space_request_from_pmu1_at_2],
            vec![send_free_space_response_to_pmu1_from_2],
            vec![send_free_space_request_to_pmu1_from_2],
            vec![receive_free_space_response_from_pmu1_at_2],
            vec![receive_deallocation_request_from_pmu1_at_2],
            vec![send_deallocation_request_to_pmu1_from_2],
            2, 
            0,
            3, 
            1, 

            // VPMU stuff
            1, 
            vec![input_data_from_pcu2],
            vec![token_output2], 
            vec![token_input2],
            vec![data_send_to_pcu2],
            rt_config2,

        );
        
        pgb.add_child(gen);
        pgb.add_child(genx);
        pgb.add_child(broadcast);
        pgb.add_child(check_token);
        pgb.add_child(check);
        pgb.add_child(checkx);
        pgb.add_child(vmu00);
        pgb.add_child(vmu10);
        pgb.add_child(vmu20);
        
        pgb.add_child(gen1);
        pgb.add_child(check1);

        pgb.add_child(gen2);
        pgb.add_child(check2);

        let _executed = pgb
        .initialize(InitializationOptionsBuilder::default().build().unwrap())
        .unwrap()
        .run(RunOptions::default());

        // println!("{}", executed.elapsed_cycles().unwrap());

    }

    #[test]
    fn test_pmu_no_neighbors_read_twice() {

        let mut pgb = ProgramBuilder::default();

        let (input_data_send, input_data_from_pcu) = pgb.unbounded(); // input_data_send and token_input are not in the PMU
        let (token_output, token_input) = pgb.unbounded();

        let (data_send_to_pcu, checker_input) = pgb.unbounded();
        let (data_send_to_pcu2, checker_input2) = pgb.unbounded();

        // 2 outputs
        let (broadcast1_snd, broadcast1_rcv) = pgb.unbounded();
        let (broadcast2_snd, broadcast2_rcv) = pgb.unbounded();
        let mut broadcast1 = BroadcastContext::new(token_input);
        broadcast1.add_target(broadcast1_snd);
        broadcast1.add_target(broadcast2_snd);
        pgb.add_child(broadcast1);

        let send_data_to_pmu_to_store = Vec::new();
        let receive_data_from_pmu_to_store = Vec::new();
        let send_data_to_pmu_to_load = Vec::new();
        let receive_data_from_pmu_to_load = Vec::new();
        let send_data_request_to_pmu = Vec::new();
        let receive_data_request_from_pmu = Vec::new();
        let receive_free_space_request = Vec::new();
        let send_free_space_request = Vec::new();
        let receive_free_space_response = Vec::new();
        let send_free_space_response = Vec::new();
        let receive_deallocation_request = Vec::new();
        let send_deallocation_request = Vec::new();

        let gen = GeneratorContext::new(
            || 
            {0..10}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            .chain({0..10}.map(|x| ScalarVec{ data: vec![Scalar::I32(x)]}))
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]})) 
            , input_data_send);

        let check = CheckerContext::new(
            || (0..10).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            .chain((0..10).map(|x| ScalarVec { data: vec![Scalar::I32(x)]}))
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input);

        let check2 = CheckerContext::new(
            || (0..10).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            .chain((0..10).map(|x| ScalarVec { data: vec![Scalar::I32(x)]}))
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input2);

        
        let hw_config = PPMUHwConfig {
            input_simd: 1,
            output_simd: 1,
            max_num_outputs: 2,
            repeat_count: 1, 
        };

        let rt_config = VPMURtConfig { stop_token: 1 };

        let vmu00 = VPMU::new(
            // PPMU stuff
            hw_config,  
            send_data_to_pmu_to_store,
            receive_data_from_pmu_to_store,
            send_data_to_pmu_to_load,
            receive_data_from_pmu_to_load,
            send_data_request_to_pmu,
            receive_data_request_from_pmu,
            receive_free_space_request,
            send_free_space_response,
            send_free_space_request,
            receive_free_space_response,
            receive_deallocation_request,
            send_deallocation_request,
            0, 
            0,
            1, 
            1,

            // VPMU stuff
            4, 
            vec![input_data_from_pcu],
            vec![token_output], 
            vec![broadcast1_rcv, broadcast2_rcv],
            vec![data_send_to_pcu, data_send_to_pcu2],
            rt_config,

        );
        
        pgb.add_child(gen);
        pgb.add_child(check);
        pgb.add_child(check2);
        pgb.add_child(vmu00);

        let _executed = pgb
        .initialize(InitializationOptionsBuilder::default().build().unwrap())
        .unwrap()
        .run(RunOptions::default());

        // println!("{}", executed.elapsed_cycles().unwrap());

    }

    #[test]
    fn test_3_pmus_middle_stores_1_extra() {

        let mut pgb = ProgramBuilder::default();

        let (input_data_send, input_data_from_pcu) = pgb.unbounded();
        let (token_output, token_input) = pgb.unbounded();
        let (data_send_to_pcu, checker_input) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_to_load_to_pmu0, receive_data_to_load_from_pmu1) = pgb.unbounded();
        let (send_data_to_load_to_pmu1, receive_data_to_load_from_pmu0) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_to_load_to_pmu1_from_2, receive_data_to_load_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_to_load_to_pmu2_from_1, receive_data_to_load_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_to_store_to_pmu0, receive_data_to_store_from_pmu1) = pgb.unbounded();
        let (send_data_to_store_to_pmu1, receive_data_to_store_from_pmu0) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_to_store_to_pmu1_from_2, receive_data_to_store_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_to_store_to_pmu2_from_1, receive_data_to_store_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_request_to_pmu1, receive_data_request_from_pmu0) = pgb.unbounded();
        let (send_data_request_to_pmu0, receive_data_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_request_to_pmu1_from_2, receive_data_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_request_to_pmu2_from_1, receive_data_request_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_free_space_request_to_pmu1, receive_free_space_request_from_pmu0) = pgb.unbounded();
        let (send_free_space_request_to_pmu0, receive_free_space_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_free_space_request_to_pmu1_from_2, receive_free_space_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_free_space_request_to_pmu2_from_1, receive_free_space_request_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_free_space_response_to_pmu1, receive_free_space_response_from_pmu0) = pgb.unbounded();
        let (send_free_space_response_to_pmu0, receive_free_space_response_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_free_space_response_to_pmu1_from_2, receive_free_space_response_from_pmu2_at_1) = pgb.unbounded();
        let (send_free_space_response_to_pmu2_from_1, receive_free_space_response_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_deallocation_request_to_pmu1, receive_deallocation_request_from_pmu0) = pgb.unbounded();
        let (send_deallocation_request_to_pmu0, receive_deallocation_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_deallocation_request_to_pmu1_from_2, receive_deallocation_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_deallocation_request_to_pmu2_from_1, receive_deallocation_request_from_pmu1_at_2) = pgb.unbounded();

        let (input_data_send1, input_data_from_pcu1) = pgb.unbounded();
        let (token_output1, token_input1) = pgb.unbounded();
        let (data_send_to_pcu1, checker_input1) = pgb.unbounded();

        let (input_data_send2, input_data_from_pcu2) = pgb.unbounded();
        let (token_output2, token_input2) = pgb.unbounded();
        let (data_send_to_pcu2, checker_input2) = pgb.unbounded();

        let gen = GeneratorContext::new(
            || 
            {0..1}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , input_data_send);

        let check = CheckerContext::new(
            || (0..1).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input);
        
        let hw_config = PPMUHwConfig {
            input_simd: 1,
            output_simd: 1,
            max_num_outputs: 1,
            repeat_count: 1, 
        };

        let rt_config = VPMURtConfig { stop_token: 1 };

        let vmu00 = VPMU::new(
            // PPMU stuff
            hw_config,  
            vec![send_data_to_store_to_pmu1],
            vec![receive_data_to_store_from_pmu1],
            vec![send_data_to_load_to_pmu1],
            vec![receive_data_to_load_from_pmu1],
            vec![send_data_request_to_pmu1],
            vec![receive_data_request_from_pmu1],
            vec![receive_free_space_request_from_pmu1],
            vec![send_free_space_response_to_pmu1],
            vec![send_free_space_request_to_pmu1],
            vec![receive_free_space_response_from_pmu1],
            vec![receive_deallocation_request_from_pmu1],
            vec![send_deallocation_request_to_pmu1],
            0, 
            0,
            3,
            1,
            

            // VPMU stuff
            1, 
            vec![input_data_from_pcu],
            vec![token_output], 
            vec![token_input],
            vec![data_send_to_pcu],
            rt_config,

        );

        let gen1 = GeneratorContext::new(
            || 
            {0..33}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , input_data_send1);

        let check1 = CheckerContext::new(
            || (0..33).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input1);

        
        let hw_config1 = PPMUHwConfig {
            input_simd: 1,
            output_simd: 1,
            max_num_outputs: 1,
            repeat_count: 1, 
        };

        let rt_config1 = VPMURtConfig { stop_token: 1 };

        let vmu10 = VPMU::new(
            // PPMU stuff
            hw_config1,  
            vec![send_data_to_store_to_pmu0, send_data_to_store_to_pmu2_from_1],
            vec![receive_data_to_store_from_pmu0, receive_data_to_store_from_pmu2_at_1],
            vec![send_data_to_load_to_pmu0, send_data_to_load_to_pmu2_from_1],
            vec![receive_data_to_load_from_pmu0, receive_data_to_load_from_pmu2_at_1],
            vec![send_data_request_to_pmu0, send_data_request_to_pmu2_from_1],
            vec![receive_data_request_from_pmu0, receive_data_request_from_pmu2_at_1],
            vec![receive_free_space_request_from_pmu0, receive_free_space_request_from_pmu2_at_1],
            vec![send_free_space_response_to_pmu0, send_free_space_response_to_pmu2_from_1],
            vec![send_free_space_request_to_pmu0, send_free_space_request_to_pmu2_from_1],
            vec![receive_free_space_response_from_pmu0, receive_free_space_response_from_pmu2_at_1],
            vec![receive_deallocation_request_from_pmu0, receive_deallocation_request_from_pmu2_at_1],
            vec![send_deallocation_request_to_pmu0, send_deallocation_request_to_pmu2_from_1],
            1, 
            0,
            3, 
            1, 

            // VPMU stuff
            1, 
            vec![input_data_from_pcu1],
            vec![token_output1], 
            vec![token_input1],
            vec![data_send_to_pcu1],
            rt_config1,

        );

        let gen2 = GeneratorContext::new(
            || 
            {0..1}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , input_data_send2);

        let check2 = CheckerContext::new(
            || (0..1).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input2);

        
        let hw_config2 = PPMUHwConfig {
            input_simd: 1,
            output_simd: 1,
            max_num_outputs: 1,
            repeat_count: 1, 
        };

        let rt_config2 = VPMURtConfig { stop_token: 1 };

        let vmu20 = VPMU::new(
            // PPMU stuff
            hw_config2,  
            vec![send_data_to_store_to_pmu1_from_2],
            vec![receive_data_to_store_from_pmu1_at_2],
            vec![send_data_to_load_to_pmu1_from_2],
            vec![receive_data_to_load_from_pmu1_at_2],
            vec![send_data_request_to_pmu1_from_2],
            vec![receive_data_request_from_pmu1_at_2],
            vec![receive_free_space_request_from_pmu1_at_2],
            vec![send_free_space_response_to_pmu1_from_2],
            vec![send_free_space_request_to_pmu1_from_2],
            vec![receive_free_space_response_from_pmu1_at_2],
            vec![receive_deallocation_request_from_pmu1_at_2],
            vec![send_deallocation_request_to_pmu1_from_2],
            2, 
            0,
            3, 
            1, 

            // VPMU stuff
            1,  
            vec![input_data_from_pcu2],
            vec![token_output2],  
            vec![token_input2],
            vec![data_send_to_pcu2],
            rt_config2,

        );
        
        pgb.add_child(gen);
        pgb.add_child(check);
        pgb.add_child(vmu00);
        pgb.add_child(vmu10);
        pgb.add_child(vmu20);
        
        pgb.add_child(gen1);
        pgb.add_child(check1);

        pgb.add_child(gen2);
        pgb.add_child(check2);

        let _executed = pgb
        .initialize(InitializationOptionsBuilder::default().build().unwrap())
        .unwrap()
        .run(RunOptions::default());

        // println!("{}", executed.elapsed_cycles().unwrap());

    }

    #[test]
    // 94 extra should run out of memory because of frames
    // 88 is max 32 + 28 + 28
    fn test_3_pmus_middle_stores_56_extra() {

        let mut pgb = ProgramBuilder::default();

        let (input_data_send, input_data_from_pcu) = pgb.unbounded();
        let (token_output, token_input) = pgb.unbounded();
        let (data_send_to_pcu, checker_input) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_to_load_to_pmu0, receive_data_to_load_from_pmu1) = pgb.unbounded();
        let (send_data_to_load_to_pmu1, receive_data_to_load_from_pmu0) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_to_load_to_pmu1_from_2, receive_data_to_load_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_to_load_to_pmu2_from_1, receive_data_to_load_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_to_store_to_pmu0, receive_data_to_store_from_pmu1) = pgb.unbounded();
        let (send_data_to_store_to_pmu1, receive_data_to_store_from_pmu0) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_to_store_to_pmu1_from_2, receive_data_to_store_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_to_store_to_pmu2_from_1, receive_data_to_store_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_request_to_pmu1, receive_data_request_from_pmu0) = pgb.unbounded();
        let (send_data_request_to_pmu0, receive_data_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_request_to_pmu1_from_2, receive_data_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_request_to_pmu2_from_1, receive_data_request_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_free_space_request_to_pmu1, receive_free_space_request_from_pmu0) = pgb.unbounded();
        let (send_free_space_request_to_pmu0, receive_free_space_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_free_space_request_to_pmu1_from_2, receive_free_space_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_free_space_request_to_pmu2_from_1, receive_free_space_request_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_free_space_response_to_pmu1, receive_free_space_response_from_pmu0) = pgb.unbounded();
        let (send_free_space_response_to_pmu0, receive_free_space_response_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_free_space_response_to_pmu1_from_2, receive_free_space_response_from_pmu2_at_1) = pgb.unbounded();
        let (send_free_space_response_to_pmu2_from_1, receive_free_space_response_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_deallocation_request_to_pmu1, receive_deallocation_request_from_pmu0) = pgb.unbounded();
        let (send_deallocation_request_to_pmu0, receive_deallocation_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_deallocation_request_to_pmu1_from_2, receive_deallocation_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_deallocation_request_to_pmu2_from_1, receive_deallocation_request_from_pmu1_at_2) = pgb.unbounded();

        let (input_data_send1, input_data_from_pcu1) = pgb.unbounded();
        let (token_output1, token_input1) = pgb.unbounded();
        let (data_send_to_pcu1, checker_input1) = pgb.unbounded();

        let (input_data_send2, input_data_from_pcu2) = pgb.unbounded();
        let (token_output2, token_input2) = pgb.unbounded();
        let (data_send_to_pcu2, checker_input2) = pgb.unbounded();

        let gen = GeneratorContext::new(
            || 
            {0..1}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , input_data_send);

        let check = CheckerContext::new(
            || (0..1).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input);
        
        let hw_config = PPMUHwConfig {
            input_simd: 1,
            output_simd: 1,
            max_num_outputs: 1,
            repeat_count: 1, 
        };

        let rt_config = VPMURtConfig { stop_token: 1 };

        let vmu00 = VPMU::new(
            // PPMU stuff
            hw_config,  
            vec![send_data_to_store_to_pmu1],
            vec![receive_data_to_store_from_pmu1],
            vec![send_data_to_load_to_pmu1],
            vec![receive_data_to_load_from_pmu1],
            vec![send_data_request_to_pmu1],
            vec![receive_data_request_from_pmu1],
            vec![receive_free_space_request_from_pmu1],
            vec![send_free_space_response_to_pmu1],
            vec![send_free_space_request_to_pmu1],
            vec![receive_free_space_response_from_pmu1],
            vec![receive_deallocation_request_from_pmu1],
            vec![send_deallocation_request_to_pmu1],
            0, 
            0,
            3,
            1,
            

            // VPMU stuff
            1, 
            vec![input_data_from_pcu],
            vec![token_output], 
            vec![token_input],
            vec![data_send_to_pcu],
            rt_config,

        );

        let gen1 = GeneratorContext::new(
            || 
            {0..44}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , input_data_send1);

        let check1 = CheckerContext::new(
            || (0..44).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input1);

        
        let hw_config1 = PPMUHwConfig {
            input_simd: 1,
            output_simd: 1,
            max_num_outputs: 1,
            repeat_count: 1, 
        };

        let rt_config1 = VPMURtConfig { stop_token: 1 };

        let vmu10 = VPMU::new(
            // PPMU stuff
            hw_config1,  
            vec![send_data_to_store_to_pmu0, send_data_to_store_to_pmu2_from_1],
            vec![receive_data_to_store_from_pmu0, receive_data_to_store_from_pmu2_at_1],
            vec![send_data_to_load_to_pmu0, send_data_to_load_to_pmu2_from_1],
            vec![receive_data_to_load_from_pmu0, receive_data_to_load_from_pmu2_at_1],
            vec![send_data_request_to_pmu0, send_data_request_to_pmu2_from_1],
            vec![receive_data_request_from_pmu0, receive_data_request_from_pmu2_at_1],
            vec![receive_free_space_request_from_pmu0, receive_free_space_request_from_pmu2_at_1],
            vec![send_free_space_response_to_pmu0, send_free_space_response_to_pmu2_from_1],
            vec![send_free_space_request_to_pmu0, send_free_space_request_to_pmu2_from_1],
            vec![receive_free_space_response_from_pmu0, receive_free_space_response_from_pmu2_at_1],
            vec![receive_deallocation_request_from_pmu0, receive_deallocation_request_from_pmu2_at_1],
            vec![send_deallocation_request_to_pmu0, send_deallocation_request_to_pmu2_from_1],
            1, 
            0,
            3, 
            1, 

            // VPMU stuff
            1, 
            vec![input_data_from_pcu1],
            vec![token_output1], 
            vec![token_input1],
            vec![data_send_to_pcu1],
            rt_config1,

        );

        let gen2 = GeneratorContext::new(
            || 
            {0..1}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , input_data_send2);

        let check2 = CheckerContext::new(
            || (0..1).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input2);

        
        let hw_config2 = PPMUHwConfig {
            input_simd: 1,
            output_simd: 1,
            max_num_outputs: 1,
            repeat_count: 1, 
        };

        let rt_config2 = VPMURtConfig { stop_token: 1 };

        let vmu20 = VPMU::new(
            // PPMU stuff
            hw_config2,  
            vec![send_data_to_store_to_pmu1_from_2],
            vec![receive_data_to_store_from_pmu1_at_2],
            vec![send_data_to_load_to_pmu1_from_2],
            vec![receive_data_to_load_from_pmu1_at_2],
            vec![send_data_request_to_pmu1_from_2],
            vec![receive_data_request_from_pmu1_at_2],
            vec![receive_free_space_request_from_pmu1_at_2],
            vec![send_free_space_response_to_pmu1_from_2],
            vec![send_free_space_request_to_pmu1_from_2],
            vec![receive_free_space_response_from_pmu1_at_2],
            vec![receive_deallocation_request_from_pmu1_at_2],
            vec![send_deallocation_request_to_pmu1_from_2],
            2, 
            0,
            3, 
            1, 

            // VPMU stuff
            1,  
            vec![input_data_from_pcu2],
            vec![token_output2], 
            vec![token_input2],
            vec![data_send_to_pcu2],
            rt_config2,

        );
        
        pgb.add_child(gen);
        pgb.add_child(check);
        pgb.add_child(vmu00);
        pgb.add_child(vmu10);
        pgb.add_child(vmu20);
        
        pgb.add_child(gen1);
        pgb.add_child(check1);

        pgb.add_child(gen2);
        pgb.add_child(check2);

        let _executed = pgb
        .initialize(InitializationOptionsBuilder::default().build().unwrap())
        .unwrap()
        .run(RunOptions::default());

        // println!("{}", executed.elapsed_cycles().unwrap());

    }

    #[test]
    fn test_3_pmus_deadlock() {

        let mut pgb = ProgramBuilder::default();

        let (input_data_send, input_data_from_pcu) = pgb.unbounded();
        let (token_output, token_input) = pgb.unbounded();
        let (data_send_to_pcu, checker_input) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_to_load_to_pmu0, receive_data_to_load_from_pmu1) = pgb.unbounded();
        let (send_data_to_load_to_pmu1, receive_data_to_load_from_pmu0) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_to_load_to_pmu1_from_2, receive_data_to_load_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_to_load_to_pmu2_from_1, receive_data_to_load_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_to_store_to_pmu0, receive_data_to_store_from_pmu1) = pgb.unbounded();
        let (send_data_to_store_to_pmu1, receive_data_to_store_from_pmu0) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_to_store_to_pmu1_from_2, receive_data_to_store_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_to_store_to_pmu2_from_1, receive_data_to_store_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_data_request_to_pmu1, receive_data_request_from_pmu0) = pgb.unbounded();
        let (send_data_request_to_pmu0, receive_data_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_data_request_to_pmu1_from_2, receive_data_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_data_request_to_pmu2_from_1, receive_data_request_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_free_space_request_to_pmu1, receive_free_space_request_from_pmu0) = pgb.unbounded();
        let (send_free_space_request_to_pmu0, receive_free_space_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_free_space_request_to_pmu1_from_2, receive_free_space_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_free_space_request_to_pmu2_from_1, receive_free_space_request_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_free_space_response_to_pmu1, receive_free_space_response_from_pmu0) = pgb.unbounded();
        let (send_free_space_response_to_pmu0, receive_free_space_response_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_free_space_response_to_pmu1_from_2, receive_free_space_response_from_pmu2_at_1) = pgb.unbounded();
        let (send_free_space_response_to_pmu2_from_1, receive_free_space_response_from_pmu1_at_2) = pgb.unbounded();

        // pmu 0 to 1
        let (send_deallocation_request_to_pmu1, receive_deallocation_request_from_pmu0) = pgb.unbounded();
        let (send_deallocation_request_to_pmu0, receive_deallocation_request_from_pmu1) = pgb.unbounded();

        // pmu 1 to 2
        let (send_deallocation_request_to_pmu1_from_2, receive_deallocation_request_from_pmu2_at_1) = pgb.unbounded();
        let (send_deallocation_request_to_pmu2_from_1, receive_deallocation_request_from_pmu1_at_2) = pgb.unbounded();

        let (input_data_send1, input_data_from_pcu1) = pgb.unbounded();
        let (token_output1, token_input1) = pgb.unbounded();
        let (data_send_to_pcu1, checker_input1) = pgb.unbounded();

        let (input_data_send2, input_data_from_pcu2) = pgb.unbounded();
        let (token_output2, token_input2) = pgb.unbounded();
        let (data_send_to_pcu2, checker_input2) = pgb.unbounded();

        let gen = GeneratorContext::new(
            || 
            {0..45}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , input_data_send);

        let check = CheckerContext::new(
            || (0..45).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input);
        
        let hw_config = PPMUHwConfig {
            input_simd: 1,
            output_simd: 1,
            max_num_outputs: 1,
            repeat_count: 1, 
        };

        let rt_config = VPMURtConfig { stop_token: 1 };

        let vmu00 = VPMU::new(
            // PPMU stuff
            hw_config,  
            vec![send_data_to_store_to_pmu1],
            vec![receive_data_to_store_from_pmu1],
            vec![send_data_to_load_to_pmu1],
            vec![receive_data_to_load_from_pmu1],
            vec![send_data_request_to_pmu1],
            vec![receive_data_request_from_pmu1],
            vec![receive_free_space_request_from_pmu1],
            vec![send_free_space_response_to_pmu1],
            vec![send_free_space_request_to_pmu1],
            vec![receive_free_space_response_from_pmu1],
            vec![receive_deallocation_request_from_pmu1],
            vec![send_deallocation_request_to_pmu1],
            0, 
            0,
            3,
            1,
            

            // VPMU stuff
            1,  
            vec![input_data_from_pcu],
            vec![token_output], 
            vec![token_input],
            vec![data_send_to_pcu],
            rt_config,

        );

        let gen1 = GeneratorContext::new(
            || 
            {0..45}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , input_data_send1);

        let check1 = CheckerContext::new(
            || (0..45).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
            , checker_input1);

        
        let hw_config1 = PPMUHwConfig {
            input_simd: 1,
            output_simd: 1,
            max_num_outputs: 1,
            repeat_count: 1, 
        };

        let rt_config1 = VPMURtConfig { stop_token: 1 };

        let vmu10 = VPMU::new(
            // PPMU stuff
            hw_config1,  
            vec![send_data_to_store_to_pmu0, send_data_to_store_to_pmu2_from_1],
            vec![receive_data_to_store_from_pmu0, receive_data_to_store_from_pmu2_at_1],
            vec![send_data_to_load_to_pmu0, send_data_to_load_to_pmu2_from_1],
            vec![receive_data_to_load_from_pmu0, receive_data_to_load_from_pmu2_at_1],
            vec![send_data_request_to_pmu0, send_data_request_to_pmu2_from_1],
            vec![receive_data_request_from_pmu0, receive_data_request_from_pmu2_at_1],
            vec![receive_free_space_request_from_pmu0, receive_free_space_request_from_pmu2_at_1],
            vec![send_free_space_response_to_pmu0, send_free_space_response_to_pmu2_from_1],
            vec![send_free_space_request_to_pmu0, send_free_space_request_to_pmu2_from_1],
            vec![receive_free_space_response_from_pmu0, receive_free_space_response_from_pmu2_at_1],
            vec![receive_deallocation_request_from_pmu0, receive_deallocation_request_from_pmu2_at_1],
            vec![send_deallocation_request_to_pmu0, send_deallocation_request_to_pmu2_from_1],
            1, 
            0,
            3, 
            1, 

            // VPMU stuff
            1, 
            vec![input_data_from_pcu1],
            vec![token_output1],  
            vec![token_input1],
            vec![data_send_to_pcu1],
            rt_config1,

        );

        let gen2 = GeneratorContext::new(
            || 
            {0..0}.map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            , input_data_send2);

        let check2 = CheckerContext::new(
            || (0..0).map(|x| ScalarVec { data: vec![Scalar::I32(x)]})
            , checker_input2);

        
        let hw_config2 = PPMUHwConfig {
            input_simd: 1,
            output_simd: 1,
            max_num_outputs: 1,
            repeat_count: 1, 
        };

        let rt_config2 = VPMURtConfig { stop_token: 1 };

        let vmu20 = VPMU::new(
            // PPMU stuff
            hw_config2,  
            vec![send_data_to_store_to_pmu1_from_2],
            vec![receive_data_to_store_from_pmu1_at_2],
            vec![send_data_to_load_to_pmu1_from_2],
            vec![receive_data_to_load_from_pmu1_at_2],
            vec![send_data_request_to_pmu1_from_2],
            vec![receive_data_request_from_pmu1_at_2],
            vec![receive_free_space_request_from_pmu1_at_2],
            vec![send_free_space_response_to_pmu1_from_2],
            vec![send_free_space_request_to_pmu1_from_2],
            vec![receive_free_space_response_from_pmu1_at_2],
            vec![receive_deallocation_request_from_pmu1_at_2],
            vec![send_deallocation_request_to_pmu1_from_2],
            2, 
            0,
            3, 
            1, 

            // VPMU stuff
            1,  
            vec![input_data_from_pcu2],
            vec![token_output2], 
            vec![token_input2],
            vec![data_send_to_pcu2],
            rt_config2,

        );
        
        pgb.add_child(gen);
        pgb.add_child(check);
        pgb.add_child(vmu00);
        pgb.add_child(vmu10);
        pgb.add_child(vmu20);
        
        pgb.add_child(gen1);
        pgb.add_child(check1);

        pgb.add_child(gen2);
        pgb.add_child(check2);

        let _executed = pgb
        .initialize(InitializationOptionsBuilder::default().build().unwrap())
        .unwrap()
        .run(RunOptions::default());

        // println!("{}", executed.elapsed_cycles().unwrap());

    }


    // Using allocate_vpmus

    #[test]
    fn test_4x4_unused_pmus() {
        use crate::hwsim::hwlib::allocate_vpmus::create_vpmu_grid;
        let mut pgb = ProgramBuilder::default();
        
        // Create a 3x3 grid of VPMUs using your grid creation function
        let mut vpmu_grid = create_vpmu_grid(4, &mut pgb);
        
        // Create vectors to hold our generators and checkers so they live for the duration of the test
        let mut idx = 0;
        
        // First collect all the components we need
        for row in 0..4 {
            let row_components = std::mem::take(&mut vpmu_grid[row]);
            for elem in row_components {
                if let Some((vpmu, mut input_send, mut token_recv, mut data_req_senders, mut data_recvs)) = elem {
                    
                    // Create generator that sends data to this VPMU
                    while input_send.len() > 0 {
                        let gen = GeneratorContext::new(
                            move || {
                                (0..0).map(move |x| ScalarVec { data: vec![Scalar::I32((x + idx * 10) as i32)] })
                            },
                            input_send.remove(0)
                        );
                        pgb.add_child(gen);
                    }
                    
                    // Create checker that verifies output from this VPMU
                    while data_recvs.len() > 0 {
                        let check = CheckerContext::new(
                            move || {
                                (0..0).map(move |x| ScalarVec { data: vec![Scalar::I32((x + idx * 10) as i32)] })
                            },
                            data_recvs.remove(0)
                        );
                        pgb.add_child(check);
                    }

                    while token_recv.len() > 0 {
                        let mut broadcast = BroadcastContext::new(token_recv.remove(0));
                        broadcast.add_target(data_req_senders.remove(0));
                        pgb.add_child(broadcast);
                    }
                    
                    // Store components
                    pgb.add_child(vpmu);

                    idx += 1;
                }
            }
        }
        
        // Run the simulation
        let _executed = pgb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap()
            .run(RunOptions::default());
    }

    #[test]
    fn test_4x4_no_spill_over() {
        use crate::hwsim::hwlib::allocate_vpmus::create_vpmu_grid;
        let mut pgb = ProgramBuilder::default();
        
        // Create a 3x3 grid of VPMUs using your grid creation function
        let mut vpmu_grid = create_vpmu_grid(4, &mut pgb);
        
        // Create vectors to hold our generators and checkers so they live for the duration of the test
        let mut idx = 0;
        
        // First collect all the components we need
        for row in 0..4 {
            let row_components = std::mem::take(&mut vpmu_grid[row]);
            for elem in row_components {
                if let Some((vpmu, mut input_send, mut token_recv, mut data_req_senders, mut data_recvs)) = elem {

                    // Create generator that sends data to this VPMU
                    while input_send.len() > 0 {
                        let gen = GeneratorContext::new(
                            move || {
                                (0..15).map(move |x| ScalarVec { data: vec![Scalar::I32((x + idx * 10) as i32)] })
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
                            },
                            input_send.remove(0)
                        );
                        pgb.add_child(gen);
                    }
                    
                    // Create checker that verifies output from this VPMU
                    while data_recvs.len() > 0 {
                        let check = CheckerContext::new(
                            move || {
                                (0..15).map(move |x| ScalarVec { data: vec![Scalar::I32((x + idx * 10) as i32)] })
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
                            },
                            data_recvs.remove(0)
                        );
                        pgb.add_child(check);
                    }

                    while token_recv.len() > 0 {
                        let mut broadcast = BroadcastContext::new(token_recv.remove(0));
                        broadcast.add_target(data_req_senders.remove(0));
                        pgb.add_child(broadcast);
                    }

                    pgb.add_child(vpmu);

                    idx += 1;
                }
            }
        }
        
        // Run the simulation
        let _executed = pgb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap()
            .run(RunOptions::default());
    }

    // Using allocate_vpmus

    #[test]
    fn test_4x4_spill_over() {
        use crate::hwsim::hwlib::allocate_vpmus::create_vpmu_grid;

        let mut pgb = ProgramBuilder::default();
        
        // Create a 4x4 grid of VPMUs using your grid creation function
        let mut vpmu_grid = create_vpmu_grid(4, &mut pgb);
        
        let mut idx = 0;
        
        // First collect all the components we need
        for row in 0..4 {
            let row_components = std::mem::take(&mut vpmu_grid[row]);
            for elem in row_components {
                if let Some((vpmu, mut input_send, mut token_recv, mut data_req_senders, mut data_recvs)) = elem {
                
                    // Create generator that sends data to this VPMU
                    let mut num_stores = 7 ; // 2 * 15 left
                    if idx == 6 || idx == 9 || idx == 15 {
                        num_stores = 4 * 8 - 1;
                    }

                    // Create generator that sends data to this VPMU
                    while input_send.len() > 0 {
                        let gen = GeneratorContext::new(
                            move || {
                                (0..num_stores).map(move |x| ScalarVec { data: vec![Scalar::I32((x + idx * 10) as i32)] })
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
                            },
                            input_send.remove(0)
                        );
                        pgb.add_child(gen);
                    }
                    
                    // Create checker that verifies output from this VPMU
                    while data_recvs.len() > 0 {
                        let check = CheckerContext::new(
                            move || {
                                (0..num_stores).map(move |x| ScalarVec { data: vec![Scalar::I32((x + idx * 10) as i32)] })
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
                            },
                            data_recvs.remove(0)
                        );
                        pgb.add_child(check);
                    }

                    while token_recv.len() > 0 {
                        let mut broadcast = BroadcastContext::new(token_recv.remove(0));
                        broadcast.add_target(data_req_senders.remove(0));
                        pgb.add_child(broadcast);
                    }

                    pgb.add_child(vpmu);

                    idx += 1;
                }
            }
        }
        
        // Run the simulation
        let _executed = pgb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap()
            .run(RunOptions::default());
    }

    #[test]
    fn test_4x4_spill_over_and_repeat_reads() {
        use crate::hwsim::hwlib::allocate_vpmus::create_vpmu_grid;

        let mut pgb = ProgramBuilder::default();
        
        // Create a 4x4 grid of VPMUs using your grid creation function
        let mut vpmu_grid = create_vpmu_grid(4, &mut pgb);
        
        let mut idx = 0;
        
        // First collect all the components we need
        for row in 0..4 {
            let row_components = std::mem::take(&mut vpmu_grid[row]);
            for elem in row_components {
                if let Some((mut vpmu, mut input_send, mut token_recv, mut data_req_senders, mut data_recvs)) = elem {
                
                    // Create generator that sends data to this VPMU
                    let mut num_stores = 7 ; // 2 * 15 left
                    if idx == 6 || idx == 9 || idx == 15 {
                        num_stores = 4 * 8 - 1;
                        vpmu.ppmu.hw_config.repeat_count = 2;
                        vpmu.rt_data.num_reads_before_deallocation *= 2;
                    }

                    // Create generator that sends data to this VPMU
                    while input_send.len() > 0 {
                        let gen = GeneratorContext::new(
                            move || {
                                (0..num_stores).map(move |x| ScalarVec { data: vec![Scalar::I32((x + idx * 10) as i32)] })
                                .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
                            },
                            input_send.remove(0)
                        );
                        pgb.add_child(gen);
                    }
                    
                    // Create checker that verifies output from this VPMU
                    while data_recvs.len() > 0 {
                        if idx == 6 || idx == 9 || idx == 15 {
                            let check = CheckerContext::new(
                                move || {
                                    (0..num_stores).map(move |x| ScalarVec { data: vec![Scalar::I32((x + idx * 10) as i32)] })
                                    .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
                                    .chain((0..num_stores).map(move |x| ScalarVec { data: vec![Scalar::I32((x + idx * 10) as i32)] }))
                                    .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
                                },
                                data_recvs.remove(0)
                            );
                            pgb.add_child(check);
                        } else {
                            let check = CheckerContext::new(
                                move || {
                                    (0..num_stores).map(move |x| ScalarVec { data: vec![Scalar::I32((x + idx * 10) as i32)] })
                                    .chain(std::iter::once(ScalarVec{ data: vec![Scalar::StopToken(1)]}))
                                },
                                data_recvs.remove(0)
                            );
                            pgb.add_child(check);
                        }
                    }

                    while token_recv.len() > 0 {
                        let mut broadcast = BroadcastContext::new(token_recv.remove(0));
                        broadcast.add_target(data_req_senders.remove(0));
                        pgb.add_child(broadcast);
                    }

                    pgb.add_child(vpmu);

                    idx += 1;
                }
            }
        }
        
        // Run the simulation
        let _executed = pgb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap()
            .run(RunOptions::default());
    }
}